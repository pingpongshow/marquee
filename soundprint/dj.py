"""Full-track analysis for DJm Studio, the Mac DJ app (DJ-2).

Unlike the Soundprint analysis, which hears three short excerpts, this hears the whole track,
because mixing needs to know where every beat, bar and phrase is:

- the beat grid: tempo (BPM), where the first beat and the first downbeat fall, and tempo
  segments when the tempo drifts (live drummers) — fitted to librosa's beat tracker;
- the key (Krumhansl–Schmuckler over the whole track), with its Camelot code and a confidence;
- energy per bar (loudness, rhythmic drive and brightness, like the Soundprint energy);
- sections on phrase boundaries (intro, build, drop, breakdown, body, outro), from where the
  bar-level sound changes most;
- where vocals are, from a probability per stretch the caller works out (app.py uses AST's
  singing classes);
- suggested mix points: where to mix in and out, and the drops.

Everything here is numpy and librosa, so it's tested without the models.
"""

from __future__ import annotations

import numpy as np
import librosa

# Bumping this re-analyses every track (the server stores it with each analysis).
VERSION = "dj#1"
SR = 22_050
HOP = 512
BEATS_PER_BAR = 4
PHRASE_BARS = 8

# Tracks longer than this aren't analysed (app.py's DJ_MAX_MINUTES changes it). Analysing an
# hour-long recording takes 10–15 GB, and a few at once ran a server out of memory; a DJ
# doesn't mix those anyway.
MAX_MINUTES = 15.0

NOTES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
MAJOR = np.array([6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88])
MINOR = np.array([6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17])
# Camelot numbers by tonic for major (B) and minor (A) keys.
CAMELOT_MAJOR = {"B": 1, "F#": 2, "C#": 3, "G#": 4, "D#": 5, "A#": 6, "F": 7, "C": 8, "G": 9, "D": 10, "A": 11, "E": 12}
CAMELOT_MINOR = {"G#": 1, "D#": 2, "A#": 3, "F": 4, "C": 5, "G": 6, "D": 7, "A": 8, "E": 9, "B": 10, "F#": 11, "C#": 12}


def camelot(tonic: str, mode: str) -> str:
    if mode == "major":
        return f"{CAMELOT_MAJOR[tonic]}B"
    return f"{CAMELOT_MINOR[tonic]}A"


def fold_bpm(bpm: float) -> float:
    """Folds a tempo into 70–180 BPM, where DJs count it (a tracker can hear half or double)."""
    if bpm <= 0:
        return bpm
    while bpm < 70:
        bpm *= 2
    while bpm >= 180:
        bpm /= 2
    return bpm


def fit_grid(beat_times: np.ndarray, duration: float):
    """Fits a constant beat grid to tracked beats. The tracker's beats sit on analysis frames
    (about 23 ms apart), so the period comes from a regression over the beats' indices, grown
    from the first few beats to all of them so no index is miscounted, with stray beats left
    out. The tempo is snapped to a whole BPM when it's that close (most produced music is).
    Returns (bpm, first beat seconds, confidence 0–1, residuals), or None without a beat."""
    if len(beat_times) < 8:
        return None
    period = float(np.median(np.diff(beat_times)))
    t0 = float(beat_times[0])
    n = min(16, len(beat_times))
    while True:
        sub = beat_times[:n]
        idx = np.round((sub - t0) / period)
        keep = np.abs(sub - (t0 + idx * period)) < 0.25 * period
        if keep.sum() >= 4 and len(np.unique(idx[keep])) >= 4:
            period, t0 = (float(v) for v in np.polyfit(idx[keep], sub[keep], 1))
        if n == len(beat_times):
            break
        n = min(len(beat_times), n * 2)
    folded = fold_bpm(60.0 / period)
    if abs(folded - round(folded)) < 0.06:
        folded = float(round(folded))
    period = 60.0 / folded  # the grid runs at the folded tempo
    # Phase: the offset that best fits the tracked beats (circular mean of their phases).
    phases = (beat_times % period) / period * 2 * np.pi
    mean = np.angle(np.mean(np.exp(1j * phases)))
    offset = (mean % (2 * np.pi)) / (2 * np.pi) * period
    grid = offset + period * np.round((beat_times - offset) / period)
    resid = beat_times - grid
    within = float(np.mean(np.abs(resid) < 0.03))
    return folded, float(offset), within, resid


def tempo_segments(beat_times: np.ndarray, bpm: float, first: float, duration: float):
    """Splits the grid where the tempo drifts for a while, as with live drummers: two windows
    of 32 well-tracked beats in a row agreeing on a tempo more than 1 % away. Produced music
    gives one segment."""
    segments = [{"startMs": int(round(first * 1000)), "bpm": round(float(bpm), 2)}]
    win = 32
    if len(beat_times) < 3 * win:
        return segments
    local = []
    for i in range(0, len(beat_times) - win, win // 2):
        chunk = beat_times[i:i + win]
        x = np.arange(len(chunk))
        slope, icpt = np.polyfit(x, chunk, 1)
        steady = np.std(chunk - (icpt + slope * x)) < 0.015
        local.append((float(chunk[0]), fold_bpm(60.0 / slope) if steady else None))
    current = float(bpm)
    for (t, a), (_, b) in zip(local, local[1:]):
        if a and b and abs(a - b) / a < 0.005 and abs(a - current) / current > 0.01:
            current = round(float(a), 2)
            segments.append({"startMs": int(round(t * 1000)), "bpm": current})
    return segments if len(segments) <= 16 else segments[:1]


def on_the_beat(y: np.ndarray, sr: int, offset: float, period: float, duration: float, low_y: np.ndarray | None = None) -> float:
    """Trackers sometimes lock onto the off-beats (hi-hats between the kicks). Kicks carry the
    beat, so the grid is moved half a beat when the kick band is stronger there. `low_y` is
    the kick band (lowpass(y, sr)) when the caller has it already."""
    low = librosa.onset.onset_strength(y=lowpass(y, sr) if low_y is None else low_y, sr=sr, hop_length=HOP)

    def strength(start):
        times = np.arange(start, duration, period)
        frames = librosa.time_to_frames(times, sr=sr, hop_length=HOP)
        frames = frames[frames < len(low)]
        # The strongest frame within ±2 frames of each beat (the grid is only that exact).
        return float(np.mean([low[max(f - 2, 0):f + 3].max() for f in frames])) if len(frames) else 0.0

    shifted = (offset + period / 2) % period
    return shifted if strength(shifted) > 1.15 * strength(offset) else offset


def downbeat_phase(beats: np.ndarray, y: np.ndarray, sr: int, low_y: np.ndarray | None = None) -> int:
    """Which of every four beats is the bar's first: the one with the most low-end punch
    (kick drums land on downbeats), helped by where the harmony changes."""
    if len(beats) < 8:
        return 0
    low = librosa.feature.rms(y=lowpass(y, sr) if low_y is None else low_y, hop_length=HOP)[0]
    chroma = librosa.feature.chroma_stft(y=y, sr=sr, hop_length=HOP)
    frames = np.clip(librosa.time_to_frames(beats, sr=sr, hop_length=HOP), 0, len(low) - 1)
    punch = low[frames]
    change = np.r_[0, np.linalg.norm(np.diff(chroma[:, frames], axis=1), axis=0)]
    score = punch / (punch.max() + 1e-9) + 0.5 * change / (change.max() + 1e-9)
    return int(np.argmax([score[p::BEATS_PER_BAR].mean() for p in range(BEATS_PER_BAR)]))


def lowpass(y: np.ndarray, sr: int, cutoff: float = 150.0) -> np.ndarray:
    """A cheap low-pass (FFT mask) for the kick-drum band."""
    spec = np.fft.rfft(y)
    freqs = np.fft.rfftfreq(len(y), 1 / sr)
    spec[freqs > cutoff] = 0
    return np.fft.irfft(spec, n=len(y)).astype(np.float32)


def detect_key(y: np.ndarray, sr: int):
    """The key over the whole track, its Camelot code, and how clearly it beats the next best
    key (0–1)."""
    chroma = librosa.feature.chroma_cqt(y=y, sr=sr, hop_length=2048).mean(axis=1)
    scores = []
    for i in range(12):
        for mode, prof in (("major", MAJOR), ("minor", MINOR)):
            scores.append((float(np.corrcoef(chroma, np.roll(prof, i))[0, 1]), i, mode))
    scores.sort(reverse=True)
    best, second = scores[0], scores[1]
    confidence = float(np.clip((best[0] - second[0]) * 5 + 0.3 * best[0], 0, 1))
    tonic = NOTES[best[1]]
    return f"{tonic} {best[2]}", camelot(tonic, best[2]), round(confidence, 3)


def bar_energy(y: np.ndarray, sr: int, bars: np.ndarray, duration: float) -> np.ndarray:
    """Raw energy (0–1) per bar: loudness, rhythmic drive and brightness, as in Soundprint."""
    rms = librosa.feature.rms(y=y, hop_length=HOP)[0]
    onset = librosa.onset.onset_strength(y=y, sr=sr, hop_length=HOP)
    cent = librosa.feature.spectral_centroid(y=y, sr=sr, hop_length=HOP)[0]
    edges = np.r_[bars, duration]
    out = []
    for a, b in zip(edges[:-1], edges[1:]):
        fa, fb = librosa.time_to_frames([a, b], sr=sr, hop_length=HOP)
        fb = max(fb, fa + 1)
        r = rms[fa:fb]
        if len(r) == 0:
            out.append(0.0)
            continue
        loud = np.clip((20 * np.log10(np.sqrt(np.mean(r ** 2)) + 1e-9) + 30) / 20, 0, 1)
        drive = np.clip(onset[fa:fb].mean() / 1.8, 0, 1)
        bright = np.clip((cent[fa:fb].mean() - 800) / 2700, 0, 1)
        out.append(float(0.35 * loud + 0.45 * drive + 0.2 * bright))
    return np.array(out, dtype=np.float32)


def bar_features(y: np.ndarray, sr: int, bars: np.ndarray, duration: float) -> np.ndarray:
    """A short description of how each bar sounds (timbre and harmony), to find where the
    track changes."""
    mfcc = librosa.feature.mfcc(y=y, sr=sr, hop_length=HOP, n_mfcc=13)
    chroma = librosa.feature.chroma_stft(y=y, sr=sr, hop_length=HOP)
    feats = np.vstack([mfcc / (np.abs(mfcc).max(axis=1, keepdims=True) + 1e-9), chroma])
    edges = librosa.time_to_frames(np.r_[bars, duration], sr=sr, hop_length=HOP)
    out = []
    for a, b in zip(edges[:-1], edges[1:]):
        b = max(b, a + 1)
        out.append(feats[:, a:b].mean(axis=1))
    return np.array(out)


def novelty(feats: np.ndarray, kernel: int = 4) -> np.ndarray:
    """Foote novelty on the bars' self-similarity: high where the music before and after a
    bar differ."""
    n = len(feats)
    if n < 2 * kernel:
        return np.zeros(n)
    f = feats - feats.mean(axis=0)
    f /= np.linalg.norm(f, axis=1, keepdims=True) + 1e-9
    ssm = f @ f.T
    sign = np.r_[-np.ones(kernel), np.ones(kernel)]
    checker = np.outer(sign, sign)  # +1 within each side, -1 across
    out = np.zeros(n)
    for i in range(kernel, n - kernel):
        out[i] = np.sum(ssm[i - kernel:i + kernel, i - kernel:i + kernel] * checker)
    return np.maximum(out, 0)


def rises(e: np.ndarray, main: float) -> bool:
    """A steady climb across a part (a build), not just a jump in its last bar: the fitted
    rise is a quarter of the main level or more, and the energy follows the line closely."""
    x = np.arange(len(e))
    if len(e) < 4 or np.std(e) < 1e-6:
        return False
    slope = np.polyfit(x, e, 1)[0]
    return slope * (len(e) - 1) >= 0.25 * main and np.corrcoef(x, e)[0, 1] > 0.8


def sections(bars: np.ndarray, energy: np.ndarray, nov: np.ndarray, duration: float):
    """Splits the track on phrase boundaries where it changes most, then names each part from
    its energy and position."""
    n = len(bars)
    if n == 0:
        return []
    candidates = list(range(PHRASE_BARS, n, PHRASE_BARS))
    picked = [0]
    if candidates:
        # How much the sound changes at each phrase boundary, and how much the energy does.
        nv = nov / (nov.max() + 1e-9)
        jump = np.array([abs(energy[c:c + 4].mean() - energy[max(c - 4, 0):c].mean()) for c in candidates])
        jump = jump / (jump.max() + 1e-9) if jump.max() > 0.02 else np.zeros(len(candidates))
        scores = np.array([nv[max(c - 1, 0):c + 2].max() for c in candidates]) + jump
        line = scores.mean() + 0.25 * scores.std()
        for c, s in sorted(zip(candidates, scores), key=lambda x: -x[1]):
            if s >= line and all(abs(c - p) >= PHRASE_BARS for p in picked):
                picked.append(c)
    # Long stretches with no change still get split every 32 bars, so they can be mixed.
    picked.sort()
    filled = []
    for a, b in zip(picked, picked[1:] + [n]):
        filled.append(a)
        k = a + 32
        while k < b - 8:
            filled.append(k)
            k += 32
    picked = filled
    # Parts are named against the track's main level (its louder stretches), in order: a
    # drop is the music coming back in full after a breakdown or build.
    main = float(np.percentile(energy, 80)) or 1e-6
    out = []
    for j, (a, b) in enumerate(zip(picked, picked[1:] + [n])):
        e = float(energy[a:b].mean())
        start = bars[a]
        end = bars[b] if b < n else duration
        prev = out[-1]["kind"] if out else None
        if j == 0 and e < 0.85 * main:
            kind = "intro"
        elif b == n and j > 0 and e < 0.85 * main:
            kind = "outro"
        elif e < 0.7 * main:
            kind = "breakdown"
        elif e >= 0.92 * main and prev in ("breakdown", "build"):
            kind = "drop"
        else:
            kind = "body"
        out.append({"startMs": int(round(start * 1000)), "endMs": int(round(end * 1000)), "kind": kind, "bars": int(b - a)})
    # A part that rises into a drop is its build.
    for j in range(1, len(out)):
        if out[j]["kind"] == "drop" and out[j - 1]["kind"] in ("body", "breakdown"):
            a = picked[j - 1]
            b = picked[j]
            if b - a >= 4 and rises(energy[a:b], main):
                out[j - 1]["kind"] = "build"
    # Neighbours with the same name are one part.
    merged = []
    for s in out:
        if merged and merged[-1]["kind"] == s["kind"]:
            merged[-1]["endMs"] = s["endMs"]
            merged[-1]["bars"] += s["bars"]
        else:
            merged.append(dict(s))
    return merged


def vocal_spans(probs: list[float], window: float, duration: float, bars: np.ndarray):
    """Stretches with vocals, from a probability per window (relative: above half the track's
    strongest, and above 0.2), snapped to bars."""
    if not probs:
        return []
    p = np.array(probs)
    line = max(0.2, 0.5 * float(p.max()))
    on = p >= line
    spans = []
    start = None
    for i, v in enumerate(np.r_[on, False]):
        if v and start is None:
            start = i
        elif not v and start is not None:
            spans.append((start * window, min(i * window, duration)))
            start = None

    def snap(t):
        if len(bars) == 0:
            return t
        return float(bars[np.argmin(np.abs(bars - t))])

    out = []
    for a, b in spans:
        a, b = snap(a), snap(b) if b < duration else duration
        if b - a >= 1:
            out.append({"startMs": int(round(a * 1000)), "endMs": int(round(b * 1000))})
    return out


def cue_points(parts: list[dict], audible_bar: float, bar_len: float, duration: float):
    """Where to mix in (the first bar with sound, and the end of the intro), where to mix out
    (the outro, or 32 bars before the end), and the drops."""
    cues = [{"ms": int(round(audible_bar * 1000)), "kind": "mix_in"}]
    if parts and parts[0]["kind"] == "intro" and len(parts) > 1:
        cues.append({"ms": parts[1]["startMs"], "kind": "intro_end"})
    outro = next((p for p in reversed(parts) if p["kind"] == "outro"), None)
    if outro:
        cues.append({"ms": outro["startMs"], "kind": "mix_out"})
    else:
        t = max(audible_bar, duration - 32 * bar_len)
        cues.append({"ms": int(round(t * 1000)), "kind": "mix_out"})
    for p in parts:
        if p["kind"] == "drop":
            cues.append({"ms": p["startMs"], "kind": "drop"})
    return sorted(cues, key=lambda c: c["ms"])


def audible_bar(y: np.ndarray, sr: int, bars: np.ndarray) -> float:
    """The first bar with sound (above -40 dB of the track's loudest stretch)."""
    rms = librosa.feature.rms(y=y, hop_length=HOP)[0]
    db = 20 * np.log10(rms + 1e-9)
    t = float(librosa.frames_to_time(np.argmax(db > db.max() - 40), sr=sr, hop_length=HOP))
    before = bars[bars <= t + 0.05]
    return float(before[-1]) if len(before) else float(bars[0])


def analyze(y: np.ndarray, sr: int = SR, vocal_probs: list[float] | None = None, vocal_window: float = 10.0) -> dict:
    """Everything the DJ app needs about a track, from its whole audio (mono float32)."""
    duration = len(y) / sr
    if duration < 5:
        raise RuntimeError("too short to analyse for DJ")
    oenv = librosa.onset.onset_strength(y=y, sr=sr, hop_length=HOP)
    _, beat_frames = librosa.beat.beat_track(onset_envelope=oenv, sr=sr, hop_length=HOP, units="frames")
    beat_times = librosa.frames_to_time(beat_frames, sr=sr, hop_length=HOP)
    fit = fit_grid(beat_times, duration)
    if fit is None:
        raise RuntimeError("no steady beat")
    bpm, offset, within, _ = fit
    period = 60.0 / bpm
    # The kick band, filtered once for both uses (a whole-track FFT: the slowest step).
    low_y = lowpass(y, sr)
    offset = on_the_beat(y, sr, offset, period, duration, low_y)
    # The grid's beats from the first audible beat to the end.
    # The grid covers the whole track, beatless intros too (offset is the first beat ≥ 0).
    # The downbeat is judged where the drums are, then carried back to the start.
    first = offset
    beats = np.arange(first, duration, period)
    drums_from = librosa.frames_to_time(np.argmax(oenv > 0.2 * oenv.max()), sr=sr, hop_length=HOP)
    k0 = int(max(0, np.floor((drums_from - first) / period)))
    phase = (k0 + downbeat_phase(beats[k0:], y, sr, low_y)) % BEATS_PER_BAR
    first_downbeat = float(beats[phase]) if len(beats) > phase else float(first)
    bar_len = period * BEATS_PER_BAR
    bars = np.arange(first_downbeat, duration - bar_len * 0.5, bar_len)
    if len(bars) == 0:
        bars = np.array([first_downbeat])
    key, cam, key_conf = detect_key(y, sr)
    energy = bar_energy(y, sr, bars, duration)
    nov = novelty(bar_features(y, sr, bars, duration))
    vocals = vocal_spans(vocal_probs or [], vocal_window, duration, bars)
    parts = sections(bars, energy, nov, duration)
    segs = tempo_segments(beat_times, bpm, first, duration)
    return {
        "duration": round(duration, 3),
        "bpm": round(float(bpm), 2),
        "bpmConfidence": round(within, 3),
        "beatGrid": {"firstBeatMs": round(float(first) * 1000, 1), "firstDownbeatMs": round(float(first_downbeat) * 1000, 1),
                     "beatsPerBar": BEATS_PER_BAR, "segments": segs},
        "key": key,
        "camelot": cam,
        "keyConfidence": key_conf,
        "energy": round(float(np.average(energy, weights=np.maximum(energy, 1e-3))), 3) if len(energy) else None,
        "energyCurve": [round(float(e), 4) for e in energy],
        "sections": parts,
        "vocals": vocals,
        "cuePoints": cue_points(parts, audible_bar(y, sr, bars), bar_len, duration),
    }


# ---- Worker processes (app.py's pool) ----
#
# The analysis is numpy and librosa on the CPU, much of it holding Python's interpreter lock,
# so threads barely run side by side. app.py runs it in a pool of processes instead, started
# fresh ("spawn": nothing of the parent's GPU state is copied) and importing only this module.
# They run at low priority, so the server's streaming and transcoding always come first.


def worker_init(nice: int = 10) -> None:
    """Runs once in each worker process."""
    import os

    try:
        os.nice(nice)
    except OSError:
        pass


def decode_whole(path: str, seconds: float, sr: int, ffmpeg: str = "ffmpeg") -> np.ndarray:
    """The whole track as mono float32, decoded exactly as app.decode(path, 0, seconds, sr) does."""
    import subprocess

    cmd = [ffmpeg, "-v", "error", "-ss", "0.00", "-t", f"{seconds:.2f}", "-i", path,
           "-vn", "-ac", "1", "-ar", str(sr), "-f", "f32le", "pipe:1"]
    out = subprocess.run(cmd, capture_output=True, timeout=120)
    if out.returncode != 0:
        raise RuntimeError(out.stderr.decode(errors="replace").strip()[:300])
    return np.frombuffer(out.stdout, dtype=np.float32)


def check_length(seconds: float, max_minutes: float = MAX_MINUTES) -> None:
    """Refuses a track too long to analyse, before anything is decoded."""
    if max_minutes > 0 and seconds > max_minutes * 60:
        raise RuntimeError(f"longer than {max_minutes:g} minutes, so not analysed for DJ")


def analyze_file(path: str, duration: float, vocal_probs: list[float], vocal_window: float, ffmpeg: str = "ffmpeg") -> dict:
    """Decodes and analyses one track (in a worker process): what app.dj_one did in a thread."""
    y = decode_whole(path, duration + 1, SR, ffmpeg)
    r = analyze(y, SR, vocal_probs, vocal_window)
    r["path"] = path
    return r
