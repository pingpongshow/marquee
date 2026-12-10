"""Tests for the DJ analysis (dj.py) on synthetic tracks with a known tempo, key and form."""

import numpy as np
import pytest

import dj

SR = dj.SR


def synth(bpm=128.0, minutes=1.5, offset=0.37, key_root=57, minor=True, form=None):
    """A four-to-the-floor track: kick on every beat (louder on downbeats), hats off-beat, and
    a sustained triad. form lists (bars, level) parts; level 0 drops the drums (a breakdown)."""
    n = int(minutes * 60 * SR)
    y = np.zeros(n, dtype=np.float32)
    period = 60.0 / bpm
    t = np.arange(int(0.12 * SR)) / SR
    kick = (np.sin(2 * np.pi * 55 * t * np.exp(-t * 8)) * np.exp(-t * 25)).astype(np.float32)
    hat = (np.random.default_rng(1).standard_normal(int(0.03 * SR)) * np.exp(-np.arange(int(0.03 * SR)) / 200)).astype(np.float32) * 0.2
    levels = []
    for bars, level in form or [(10_000, 1.0)]:
        levels += [level] * bars
    i = 0
    beat = offset
    while beat < minutes * 60 - 0.2:
        s = int(beat * SR)
        bar = i // 4
        level = levels[bar] if bar < len(levels) else levels[-1]
        if level > 0:
            amp = 1.0 if i % 4 == 0 else 0.55
            y[s:s + len(kick)] += kick[: n - s] * amp * level
            h = int((beat + period / 2) * SR)
            y[h:h + len(hat)] += hat[: max(0, n - h)] * level
        i += 1
        beat += period
    third = 3 if minor else 4
    tt = np.arange(n) / SR
    for semis in (0, third, 7):
        f = 440 * 2 ** ((key_root + semis - 69) / 12)
        y += 0.08 * np.sin(2 * np.pi * f * tt).astype(np.float32)
    return y / np.abs(y).max()


def test_tempo_grid_and_key():
    r = dj.analyze(synth())
    assert r["bpm"] == pytest.approx(128, abs=0.1)
    assert r["camelot"] == "8A" and r["key"] == "A minor"
    # The grid lines up with the kicks (first at 0.37 s).
    period_ms = 60_000 / 128
    off = (r["beatGrid"]["firstBeatMs"] - 370) % period_ms
    assert min(off, period_ms - off) < 25
    # The downbeat is a louder kick: a whole number of bars after 0.37 s.
    bar_ms = period_ms * 4
    d = (r["beatGrid"]["firstDownbeatMs"] - 370) % bar_ms
    assert min(d, bar_ms - d) < 25
    assert r["bpmConfidence"] > 0.8
    assert len(r["beatGrid"]["segments"]) == 1


def test_half_and_double_time_fold_into_dj_range():
    assert dj.fold_bpm(64) == 128
    assert dj.fold_bpm(256) == 128
    assert dj.fold_bpm(174) == 174


def test_camelot():
    assert dj.camelot("A", "minor") == "8A"
    assert dj.camelot("C", "major") == "8B"
    assert dj.camelot("F#", "major") == "2B"


def test_sections_find_a_breakdown_and_mix_points():
    # 16 bars of pads (intro), 16 full, 8 without drums, 16 full, 8 of pads (outro): about
    # 2 minutes at 124 BPM.
    form = [(16, 0.0), (16, 1.0), (8, 0.0), (16, 1.0), (8, 0.0)]
    r = dj.analyze(synth(bpm=124, minutes=2.1, offset=0.0, form=form))
    kinds = [s["kind"] for s in r["sections"]]
    assert "breakdown" in kinds and "drop" in kinds
    assert kinds[0] == "intro" and kinds[-1] == "outro"
    bar_ms = 4 * 60_000 / 124
    breakdown = next(x for x in r["sections"] if x["kind"] == "breakdown")
    assert abs(breakdown["startMs"] - 32 * bar_ms) < 60 and breakdown["bars"] == 8
    assert abs(r["sections"][1]["startMs"] - 16 * bar_ms) < 60
    cues = {c["kind"] for c in r["cuePoints"]}
    assert {"mix_in", "mix_out"} <= cues
    # Sections cover the track in order without gaps.
    for a, b in zip(r["sections"], r["sections"][1:]):
        assert a["endMs"] == b["startMs"]
    assert len(r["energyCurve"]) > 50


def test_vocal_spans_are_relative_and_snapped():
    bars = np.arange(0, 120, 2.0)
    spans = dj.vocal_spans([0.05, 0.6, 0.7, 0.1, 0.05, 0.65], 10.0, 60.0, bars)
    assert spans == [{"startMs": 10_000, "endMs": 30_000}, {"startMs": 50_000, "endMs": 60_000}]


def test_too_short():
    with pytest.raises(RuntimeError):
        dj.analyze(np.zeros(SR * 2, dtype=np.float32))


def test_rises_tells_a_build_from_a_jump():
    assert dj.rises(np.linspace(0.2, 0.7, 8), 0.7)
    assert not dj.rises(np.array([0.16] * 7 + [0.33]), 0.67)


@pytest.mark.skipif(__import__("shutil").which("ffmpeg") is None, reason="needs FFmpeg")
def test_worker_process_matches(tmp_path):
    """A track analysed in a worker process (as app.py's pool does, started with spawn) gives
    exactly what analysing the same decode in this process gives."""
    import multiprocessing
    import wave
    from concurrent.futures import ProcessPoolExecutor

    y = synth(minutes=0.5)
    path = tmp_path / "t.wav"
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes((np.clip(y, -1, 1) * 32767).astype("<i2").tobytes())
    d = len(y) / SR
    probs = [0.1, 0.9, 0.2]
    here = dj.analyze(dj.decode_whole(str(path), d + 1, SR), SR, probs, 10.0)
    with ProcessPoolExecutor(max_workers=1, mp_context=multiprocessing.get_context("spawn"), initializer=dj.worker_init) as pool:
        there = pool.submit(dj.analyze_file, str(path), d, probs, 10.0).result()
    assert there.pop("path") == str(path)
    assert there == here


def test_long_tracks_are_refused():
    dj.check_length(14 * 60)
    with pytest.raises(RuntimeError, match="longer than 15 minutes"):
        dj.check_length(15 * 60 + 1)
    with pytest.raises(RuntimeError, match="longer than 20 minutes"):
        dj.check_length(21 * 60, 20)
    dj.check_length(3 * 3600, 0)  # 0: every length
