"""The DJ analysis's worker processes (see app.py and dj.py), and what happens when one dies.

A worker can die: a crash in a native library, or the system killing it for memory. Python's
process pool then takes no more work, ever, so before this every track after a crash failed
at once and was stored as failed (25,000 on one server, 50 seconds after a restart).

Now the pool is replaced and the tracks that were in it are analysed again. Each worker notes
the file it's on, and Python's fault handler writes where it crashed: the file that was in the
crashed worker is tried once more on its own, and fails only if it crashes again; the others
go straight back into the new pool. The crash is logged with where it happened.

Each worker has its own numba cache (librosa's compiled beat tracker and the like). Workers
started together and writing one shared cache at the same moment corrupt it, and every worker
started after that crashes on every track: that's what stopped the first parallel analysis.
A worker compiles its own copy once when it starts (some seconds), and only reads it after.
"""

from __future__ import annotations

import faulthandler
import glob
import importlib
import logging
import multiprocessing
import os
import shutil
import tempfile
import threading
from concurrent.futures import ProcessPoolExecutor
from concurrent.futures.process import BrokenProcessPool

log = logging.getLogger("soundprint")


class Retry(Exception):
    """Soundprint's trouble, not the file's: the server tries the track again later."""


# ---- In the worker processes ----

_crash_file = None  # kept open: the fault handler writes to it when the process crashes


def _init(folder: str, initializer: str | None, initargs) -> None:
    global _crash_file
    _crash_file = open(os.path.join(folder, f"{os.getpid()}.crash"), "w")
    faulthandler.enable(file=_crash_file)
    # Before anything imports numba, which reads it once.
    os.environ["NUMBA_CACHE_DIR"] = os.path.join(folder, f"{os.getpid()}.numba")
    if initializer:
        module, name = initializer.split(":")
        getattr(importlib.import_module(module), name)(*initargs)


def _task(folder: str, key: str, fn, args):
    note = os.path.join(folder, f"{os.getpid()}.task")
    with open(note, "w") as f:
        f.write(key)
    try:
        return fn(*args)
    finally:
        try:
            os.remove(note)
        except OSError:
            pass


def _alive() -> int:
    return os.getpid()


# ---- In Soundprint ----


def _running(pid: int) -> bool:
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except OSError:
        return True


class Workers:
    """A pool of `n` worker processes, started fresh ("spawn": nothing of the parent's GPU
    state is copied) on first use, each set up by `initializer` ("module:function", imported
    in the worker after its numba cache is set)."""

    def __init__(self, n: int, initializer: str | None = None, initargs=()):
        self.n = n
        self.initializer, self.initargs = initializer, initargs
        self.folder = tempfile.mkdtemp(prefix="dj-workers-")
        self._pool: ProcessPoolExecutor | None = None
        self._mu = threading.Lock()
        self._alone = threading.Lock()

    def _new(self, n: int) -> ProcessPoolExecutor:
        # One thread each for numpy and numba in the workers: the parallelism is the workers.
        for k in ("OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS", "NUMBA_NUM_THREADS"):
            os.environ.setdefault(k, "1")
        return ProcessPoolExecutor(max_workers=n, mp_context=multiprocessing.get_context("spawn"),
                                   initializer=_init, initargs=(self.folder, self.initializer, self.initargs))

    def pool(self) -> ProcessPoolExecutor:
        with self._mu:
            if self._pool is None:
                self._pool = self._new(self.n)
                log.info("DJ analysis: %d worker processes", self.n)
            return self._pool

    def _replace(self, broken: ProcessPoolExecutor) -> set[str]:
        """Starts over after a worker died, and returns the files that were in a worker that
        crashed. Every track that was in the pool asks; the first one does the work."""
        with self._mu:
            done = getattr(broken, "crashed_files", None)
            if done is not None:
                return done
            crashed: set[str] = set()
            for crash in glob.glob(os.path.join(self.folder, "*.crash")):
                pid = int(os.path.basename(crash).split(".")[0])
                try:
                    with open(crash) as f:
                        where = f.read().strip()
                except OSError:
                    where = ""
                note = os.path.join(self.folder, f"{pid}.task")
                if where:
                    try:
                        with open(note) as f:
                            key = f.read()
                    except OSError:
                        key = ""
                    if key:
                        crashed.add(key)
                    log.warning("DJ analysis: a worker crashed on %s:\n%s", key or "no file", where[:2000])
                if where or not _running(pid):
                    for p in (crash, note):
                        try:
                            os.remove(p)
                        except OSError:
                            pass
                    shutil.rmtree(os.path.join(self.folder, f"{pid}.numba"), ignore_errors=True)
            if not crashed:
                log.warning("DJ analysis: a worker process died (killed, perhaps for memory); starting new ones")
            broken.crashed_files = crashed
            if self._pool is broken:
                self._pool = None
        broken.shutdown(wait=False, cancel_futures=True)
        return crashed

    def run(self, fn, *args):
        """fn(*args) in a worker; args[0] names the file. Raises RuntimeError if the file
        crashes the analysis twice, and Retry if workers keep dying for other reasons."""
        key = str(args[0]) if args else ""
        for _ in range(3):
            pool = self.pool()
            try:
                return pool.submit(_task, self.folder, key, fn, args).result()
            except BrokenProcessPool:
                if key in self._replace(pool):
                    return self._on_its_own(key, fn, args)
        raise Retry("the analysis's worker processes keep dying")

    def _on_its_own(self, key: str, fn, args):
        """Once more for a file that was in a worker that crashed, alone, so a crash now is
        surely this file's."""
        with self._alone:
            alone = self._new(1)
            pid = 0
            try:
                try:
                    pid = alone.submit(_alive).result()
                except BrokenProcessPool as e:
                    raise Retry(f"couldn't start a worker process: {e}") from None
                try:
                    return alone.submit(_task, self.folder, key, fn, args).result()
                except BrokenProcessPool:
                    log.warning("DJ analysis crashed again on %s: it fails", key)
                    raise RuntimeError("this file crashes the analysis") from None
            finally:
                alone.shutdown(wait=False, cancel_futures=True)
                for ext in ("crash", "task"):
                    try:
                        os.remove(os.path.join(self.folder, f"{pid}.{ext}"))
                    except OSError:
                        pass
                shutil.rmtree(os.path.join(self.folder, f"{pid}.numba"), ignore_errors=True)

    def shutdown(self) -> None:
        with self._mu:
            if self._pool is not None:
                self._pool.shutdown(wait=True, cancel_futures=True)
                self._pool = None
        shutil.rmtree(self.folder, ignore_errors=True)
