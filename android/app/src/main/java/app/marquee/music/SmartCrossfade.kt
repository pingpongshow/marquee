package app.marquee.music

import app.marquee.api.models.MixPoints

/**
 * Smart crossfade (MUSIC-9): where to fade, from the server's beat analysis (/music/transitions).
 * The outgoing track fades from its mix-out bar to where its sound ends, and the incoming one
 * starts where its sound starts. Without points the fade covers the track's last seconds as before.
 */
object SmartCrossfade {
    /** The shortest fade, so a late start still blends rather than cuts. */
    const val MIN_FADE_MS = 500L
    /** Closer than this to the end of the sound, it's too late for a smart fade. */
    private const val TOO_LATE_MS = 1000L

    /** How a crossfade starting now runs: [fadeMs] from now, or to [endMs] of the outgoing track when it has points. */
    data class Plan(val fadeMs: Long, val endMs: Long?) {
        /** The fade's length when it actually starts, at [positionMs] of the outgoing track. */
        fun fadeFrom(positionMs: Long): Long = endMs?.let { (it - positionMs).coerceAtLeast(MIN_FADE_MS) } ?: fadeMs
    }

    /**
     * Points that make sense for a track of [durationMs] (0 or less: not known yet), else null:
     * a bad analysis falls back to the plain fade rather than cutting a track short.
     */
    fun usable(m: MixPoints?, durationMs: Long): MixPoints? {
        m ?: return null
        val ordered = m.startMs >= 0 && m.startMs < m.mixOutMs && m.mixOutMs < m.endMs
        val fits = durationMs <= 0 || m.endMs <= durationMs + 1000
        val fade = m.endMs - m.mixOutMs
        return m.takeIf { ordered && fits && fade in 1000..25_000 }
    }

    /**
     * Whether to start crossfading out of a track now, at [positionMs] of [durationMs], with a
     * crossfade of [seconds]; null to wait. Short tracks never crossfade, as before.
     */
    fun plan(positionMs: Long, durationMs: Long, seconds: Int, points: MixPoints?): Plan? {
        if (seconds <= 0 || durationMs <= seconds * 3000L) return null
        val m = usable(points, durationMs)
        // With points, wait for the mix-out bar; past it (a seek, or points arriving late) start
        // straight away, unless the sound has all but ended, when the plain rule takes over.
        if (m != null && positionMs < m.endMs - TOO_LATE_MS) {
            return if (positionMs >= m.mixOutMs) Plan(m.endMs - positionMs, m.endMs) else null
        }
        return if (durationMs - positionMs <= seconds * 1000L) Plan(seconds * 1000L, null) else null
    }

    /** Where a track started by a crossfade begins: where its sound starts, else the top. */
    fun incomingStartMs(points: MixPoints?, durationMs: Long): Long = usable(points, durationMs)?.startMs ?: 0
}
