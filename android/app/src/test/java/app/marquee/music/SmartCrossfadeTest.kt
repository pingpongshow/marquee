package app.marquee.music

import app.marquee.api.models.MixPoints
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Smart crossfade (MUSIC-9): when to start the fade, how long it runs, where the next track starts. */
class SmartCrossfadeTest {
    private val dur = 240_000L
    private val points = MixPoints(1, startMs = 400, mixOutMs = 226_000, endMs = 236_000)

    @Test fun withoutPointsFadesOverTheLastSeconds() {
        assertNull(SmartCrossfade.plan(233_000, dur, 6, null))
        assertEquals(SmartCrossfade.Plan(6000, null), SmartCrossfade.plan(234_000, dur, 6, null))
        assertEquals(6000L, SmartCrossfade.plan(234_000, dur, 6, null)!!.fadeFrom(234_500))
    }

    @Test fun shortTracksAndCrossfadeOffNeverFade() {
        assertNull(SmartCrossfade.plan(17_000, 18_000, 6, null))
        assertNull(SmartCrossfade.plan(17_000, 18_000, 6, points.copy(mixOutMs = 10_000, endMs = 17_500)))
        assertNull(SmartCrossfade.plan(239_000, dur, 0, points))
    }

    @Test fun withPointsWaitsForTheMixOutAndEndsWhereTheSoundDoes() {
        // dur - 6 s has passed, but the mix-out bar hasn't.
        assertNull(SmartCrossfade.plan(225_000, dur, 6, points))
        val plan = SmartCrossfade.plan(226_100, dur, 6, points)!!
        assertEquals(236_000L, plan.endMs)
        assertEquals(9900L, plan.fadeMs)
        // Measured again when the tail is audibly playing.
        assertEquals(9500L, plan.fadeFrom(226_500))
        assertEquals(SmartCrossfade.MIN_FADE_MS, plan.fadeFrom(235_900))
    }

    @Test fun pastTheMixOutStartsAtOnceUnlessTheSoundHasEnded() {
        assertEquals(6000L, SmartCrossfade.plan(230_000, dur, 6, points)!!.fadeMs)
        // Under a second before the end of the sound: the plain rule takes over.
        assertEquals(SmartCrossfade.Plan(6000, null), SmartCrossfade.plan(235_500, dur, 6, points))
    }

    @Test fun badPointsAreIgnored() {
        assertNull(SmartCrossfade.usable(points.copy(startMs = -1), dur))
        assertNull(SmartCrossfade.usable(points.copy(startMs = 226_000), dur))
        assertNull(SmartCrossfade.usable(points.copy(mixOutMs = 236_000), dur))
        assertNull(SmartCrossfade.usable(points.copy(endMs = 241_001), dur))
        assertNull(SmartCrossfade.usable(points.copy(mixOutMs = 235_500), dur)) // under 1 s
        assertNull(SmartCrossfade.usable(points.copy(mixOutMs = 210_000), dur)) // over 25 s
        assertEquals(points, SmartCrossfade.usable(points.copy(), dur))
        assertEquals(points.copy(endMs = 241_000), SmartCrossfade.usable(points.copy(endMs = 241_000), dur))
        // The plain fade, as if there were none: not yet 6 s from the end.
        assertNull(SmartCrossfade.plan(230_000, dur, 6, points.copy(mixOutMs = 236_000)))
    }

    @Test fun incomingTrackStartsWhereItsSoundDoes() {
        assertEquals(400L, SmartCrossfade.incomingStartMs(points, dur))
        // Duration not known yet: the other checks still apply.
        assertEquals(400L, SmartCrossfade.incomingStartMs(points, 0))
        assertEquals(0L, SmartCrossfade.incomingStartMs(points.copy(startMs = 0), dur))
        assertEquals(0L, SmartCrossfade.incomingStartMs(points.copy(endMs = 300_000), dur))
        assertEquals(0L, SmartCrossfade.incomingStartMs(null, dur))
    }
}
