"""Tests for the DJ analysis's worker processes (run with: python3 -m unittest test_djpool).
Workers really crash here (a segfault, as on a server after a restart); needs nothing but Python."""

import os
import signal
import tempfile
import threading
import time
import unittest

from djpool import Retry, Workers


def double(x):
    return x * 2


def analyse(path, once_marker=""):
    """Stands in for dj.analyze_file. "bad" always crashes the worker, "once" only the first
    time (a crash that isn't the file's), "killed" is killed from outside each time (as for
    memory); the rest take a moment."""
    if path == "bad" or (path == "once" and not os.path.exists(once_marker)):
        if once_marker:
            open(once_marker, "w").close()
        time.sleep(0.3)
        os.kill(os.getpid(), signal.SIGSEGV)
    if path == "killed":
        time.sleep(0.3)
        os.kill(os.getpid(), signal.SIGKILL)
    time.sleep(0.8)
    return path


def beats(seed):
    """librosa's beat tracker (numba-compiled and cached), and where this worker's cache is."""
    import numpy as np
    import librosa
    import numba

    sr = 22050
    t = np.arange(sr * 12) / sr
    y = (np.sin(2 * np.pi * 60 * t) * (np.mod(t + seed * 0.01, 0.5) < 0.05)).astype(np.float32)
    _, b = librosa.beat.beat_track(y=y, sr=sr)
    return len(b), numba.config.CACHE_DIR


def refuse_to_start():
    raise SystemExit(1)


def together(w, paths, *extra):
    out = {}

    def one(p):
        try:
            out[p] = w.run(analyse, p, *extra)
        except Exception as e:  # noqa: BLE001
            out[p] = e

    threads = [threading.Thread(target=one, args=(p,)) for p in paths]
    for t in threads:
        t.start()
    for t in threads:
        t.join(60)
    return out


class WorkersTest(unittest.TestCase):
    def workers(self, n, **kw):
        w = Workers(n, **kw)
        self.addCleanup(w.shutdown)
        return w

    def test_runs_in_a_worker(self):
        self.assertEqual(self.workers(2).run(double, 21), 42)

    def test_a_file_that_crashes_fails_alone(self):
        w = self.workers(4)
        w.run(double, 1)  # workers started
        out = together(w, ["bad", "a", "b", "c"])
        self.assertIsInstance(out["bad"], RuntimeError)
        self.assertIn("crashes the analysis", str(out["bad"]))
        for p in "abc":
            self.assertEqual(out[p], p, f"{p} was in the pool when it died, and should be analysed again")
        self.assertEqual([w.run(analyse, p) for p in "de"], ["d", "e"])
        left = [f for f in os.listdir(w.folder) if f.endswith(".crash") and os.path.getsize(os.path.join(w.folder, f))]
        self.assertEqual(left, [], "a crash is cleared once it's been dealt with")

    def test_a_crash_that_isnt_the_files(self):
        w = self.workers(4)
        marker = os.path.join(tempfile.mkdtemp(), "crashed")
        out = together(w, ["once", "a", "b"], marker)
        self.assertEqual(out, {"once": "once", "a": "a", "b": "b"})

    def test_workers_killed_each_time_mean_retry(self):
        w = self.workers(2)
        with self.assertRaises(Retry):
            w.run(analyse, "killed")
        self.assertEqual(w.run(analyse, "a"), "a")

    def test_workers_that_cant_start_mean_retry(self):
        with self.assertRaises(Retry):
            self.workers(1, initializer="test_djpool:refuse_to_start").run(double, 1)


class NumbaCacheTest(unittest.TestCase):
    """Workers started together that wrote one numba cache corrupted it, and every worker
    started after crashed on every track. Each has its own now."""

    def test_workers_started_together_then_more(self):
        try:
            import librosa  # noqa: F401
        except ImportError:
            self.skipTest("librosa isn't installed")
        shared = tempfile.mkdtemp()
        old = os.environ.get("NUMBA_CACHE_DIR")
        os.environ["NUMBA_CACHE_DIR"] = shared  # as in the container
        self.addCleanup(lambda: os.environ.__setitem__("NUMBA_CACHE_DIR", old) if old else os.environ.pop("NUMBA_CACHE_DIR", None))
        for _ in range(2):  # a first pool, then a new one as after a restart
            w = Workers(6)
            try:
                out = together_fn(w, beats, range(12))
            finally:
                w.shutdown()
            for seed, r in out.items():
                self.assertIsInstance(r, tuple, f"task {seed}: {r!r}")
                self.assertGreater(r[0], 10)
                self.assertTrue(r[1].startswith(w.folder), r[1])
        self.assertEqual(os.listdir(shared), [], "the shared cache is never written")


def together_fn(w, fn, args):
    out = {}

    def one(a):
        try:
            out[a] = w.run(fn, a)
        except Exception as e:  # noqa: BLE001
            out[a] = e

    threads = [threading.Thread(target=one, args=(a,)) for a in args]
    for t in threads:
        t.start()
    for t in threads:
        t.join(300)
    return out


if __name__ == "__main__":
    unittest.main()
