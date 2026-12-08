"""Which language a film's or episode's audio track is spoken in, for tracks whose file
doesn't say (Whisper's language identification).

Eight short stretches spread across the track are heard (not the whole track), the quiet ones
(silence, a title card) and those without speech (music, effects) left out. Each gives
Whisper's odds for every language and votes for its most likely one. A language counts only
when at least two stretches vote for it and they're most of those heard, so one scene in
another language doesn't decide the whole track; the server also wants the voters' averaged
odds to be clear. (The server cuts the stretches; for 5.1 and 7.1 it sends the centre channel,
where the dialogue is, so music and effects don't drown it.)
"""

import numpy as np

SR = 16_000        # Whisper's sample rate
CLIP = 20.0        # seconds per stretch (Whisper hears up to 30 s at once)
SPOTS = (0.15, 0.25, 0.35, 0.45, 0.55, 0.65, 0.75, 0.85)  # where in the track, as shares of its length
MIN_RMS = 0.01     # quieter than this (about -40 dBFS) isn't worth hearing
# Whisper's odds that a stretch has no speech in it (music, effects, a tone): above this it's
# left out, or a music-only track would get a language. Speech scores under 0.01, music
# from about 0.6.
NO_SPEECH = 0.3
AGREE = 2          # stretches that must agree on the language (and be most of those heard)


def spots(duration: float):
    """Start times of the stretches heard; a track too short for them all gets fewer."""
    if duration <= CLIP:
        return [0.0]
    if duration <= CLIP * len(SPOTS):
        return [i * CLIP for i in range(int(duration // CLIP))]
    return [max(0.0, duration * f - CLIP / 2) for f in SPOTS]


def loud_enough(clip: np.ndarray) -> bool:
    if len(clip) < SR * 2:
        return False
    return float(np.sqrt(np.mean(np.square(clip, dtype=np.float64)))) >= MIN_RMS


def combine(odds: list[dict[str, float]]):
    """The stretches' verdict: (language, its averaged share of the odds in the stretches that
    voted for it, stretches heard, stretches that voted for it). Each stretch votes for its own
    most likely language. No language unless at least AGREE stretches, and most of those heard,
    voted for the same one."""
    if not odds:
        return None, 0.0, 0, 0
    votes: dict[str, int] = {}
    shares: dict[str, float] = {}
    for o in odds:
        top = max(o, key=o.get)
        votes[top] = votes.get(top, 0) + 1
        shares[top] = shares.get(top, 0.0) + o[top]
    lang = max(votes, key=lambda l: (votes[l], shares[l]))
    agree = votes[lang]
    share = shares[lang] / agree
    if agree < AGREE or agree * 2 <= len(odds):
        return None, share, len(odds), agree
    return lang, share, len(odds), agree
