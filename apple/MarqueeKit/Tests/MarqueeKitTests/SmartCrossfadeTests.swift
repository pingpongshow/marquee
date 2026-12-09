@testable import MarqueeKit
import Testing

/// Smart crossfades (MUSIC-9): when the fade starts, how long it runs, where the next track
/// comes in, and which points are trusted.
struct SmartCrossfadeTests {
    private let p = CrossfadePoints(startMs: 1500, mixOutMs: 200_000, endMs: 208_000)

    @Test func implausiblePointsAreIgnored() {
        #expect(p.plausible(duration: 215))
        #expect(p.plausible(duration: nil))
        #expect(p.plausible(duration: 207.5)) // within a second of the end
        #expect(!p.plausible(duration: 206))
        #expect(!CrossfadePoints(startMs: -1, mixOutMs: 2000, endMs: 5000).plausible(duration: 10))
        #expect(!CrossfadePoints(startMs: 3000, mixOutMs: 3000, endMs: 9000).plausible(duration: 10))
        #expect(!CrossfadePoints(startMs: 0, mixOutMs: 9000, endMs: 9500).plausible(duration: 10)) // under a second
        #expect(!CrossfadePoints(startMs: 0, mixOutMs: 10_000, endMs: 40_000).plausible(duration: 60)) // over 25 s
    }

    @Test func withoutPointsItFadesOverTheLastSeconds() {
        #expect(!SmartCrossfade.shouldPrepare(time: 200, duration: 215, secs: 6, points: nil))
        #expect(SmartCrossfade.shouldPrepare(time: 205.5, duration: 215, secs: 6, points: nil))
        #expect(!SmartCrossfade.shouldPrepare(time: 214.5, duration: 215, secs: 6, points: nil))
        #expect(SmartCrossfade.handOver(duration: 215, secs: 6, points: nil) == 209)
        #expect(SmartCrossfade.fadeLength(from: 209, secs: 6, points: nil) == 6)
        #expect(SmartCrossfade.incomingStart(nil) == 0)
    }

    @Test func withPointsItMixesOutOnTheBarAndEndsWithTheSound() {
        #expect(!SmartCrossfade.shouldPrepare(time: 195, duration: 215, secs: 6, points: p))
        #expect(SmartCrossfade.shouldPrepare(time: 196.5, duration: 215, secs: 6, points: p))
        #expect(SmartCrossfade.handOver(duration: 215, secs: 6, points: p) == 200)
        #expect(SmartCrossfade.fadeLength(from: 200, secs: 6, points: p) == 8)
        // The hand-over came late: never shorter than half a second.
        #expect(SmartCrossfade.fadeLength(from: 207.9, secs: 6, points: p) == SmartCrossfade.minFade)
        #expect(SmartCrossfade.incomingStart(p) == 1.5)
        #expect(SmartCrossfade.incomingStart(CrossfadePoints(startMs: 0, mixOutMs: 2000, endMs: 5000)) == 0)
    }

    @Test func pastTheMixOutPointItFadesStraightAway() {
        // After a seek past the mix-out point, more than a second before the end: now.
        #expect(SmartCrossfade.outgoing(p, from: 204) == p)
        #expect(SmartCrossfade.shouldPrepare(time: 204, duration: 215, secs: 6, points: p))
        #expect(204 >= SmartCrossfade.handOver(duration: 215, secs: 6, points: p))
        // A second or less of sound left: it plays out as before.
        #expect(SmartCrossfade.outgoing(p, from: 207.2) == nil)
    }

    @Test func eachTrackIsAskedAboutOncePerLength() {
        var cache = CrossfadePointsCache()
        #expect(cache.claim([1, 2], seconds: 6) == [1, 2])
        #expect(cache.claim([2, 3], seconds: 6) == [3])
        #expect(cache.claim([2], seconds: 8) == [2])
        cache.store([(id: 2, points: p)], seconds: 6, generation: cache.generation)
        #expect(cache.points(for: 2, seconds: 6, duration: 215) == p)
        #expect(cache.points(for: 2, seconds: 8, duration: 215) == nil)
        #expect(cache.points(for: 2, seconds: 6, duration: 100) == nil) // not for a track that short
        // An answer from before a reset (another server) is dropped.
        let old = cache.generation
        cache.reset()
        cache.store([(id: 1, points: p)], seconds: 6, generation: old)
        #expect(cache.points(for: 1, seconds: 6, duration: 215) == nil)
        #expect(cache.claim([1], seconds: 6) == [1])
    }
}
