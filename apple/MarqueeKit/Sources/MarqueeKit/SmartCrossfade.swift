import Foundation

/// Smart crossfades (MUSIC-9): from the server's beat analysis, where a track's sound starts,
/// where the mix into the next track begins (on a bar line) and where its sound ends.
public struct CrossfadePoints: Sendable, Equatable {
    public let startMs: Int64
    public let mixOutMs: Int64
    public let endMs: Int64

    public init(startMs: Int64, mixOutMs: Int64, endMs: Int64) {
        self.startMs = startMs
        self.mixOutMs = mixOutMs
        self.endMs = endMs
    }

    public var start: Double { Double(startMs) / 1000 }
    public var mixOut: Double { Double(mixOutMs) / 1000 }
    public var end: Double { Double(endMs) / 1000 }

    /// Whether the points make sense for a track of `duration` seconds (nil or 0: not known).
    /// Anything else is ignored, and the track fades over its last seconds as before.
    public func plausible(duration: Double?) -> Bool {
        guard startMs >= 0, startMs < mixOutMs, mixOutMs < endMs else { return false }
        if let duration, duration > 0, Double(endMs) > duration * 1000 + 1000 { return false }
        return (1000...25000).contains(endMs - mixOutMs)
    }
}

/// When and how long a crossfade runs, with the server's points or without them (pure, for
/// the tests).
public enum SmartCrossfade {
    /// The fading tail starts loading this long before the hand-over (loading can take seconds
    /// on a slow server).
    public static let lead = 4.0
    /// The shortest fade, even when the sound has all but ended.
    public static let minFade = 0.5

    /// The outgoing track's points, if they're still of use from `time` (where the crossfade
    /// was first lined up): with a second or less of sound left, it plays out as before.
    public static func outgoing(_ points: CrossfadePoints?, from time: Double) -> CrossfadePoints? {
        guard let points, time < points.end - 1 else { return nil }
        return points
    }

    /// Whether to start lining up the fading tail now.
    public static func shouldPrepare(time: Double, duration: Double, secs: Double, points: CrossfadePoints?) -> Bool {
        if let points { return points.mixOut - time <= lead && points.end - time > 1 }
        return duration - time <= secs + lead && duration - time > 1
    }

    /// Where the outgoing track hands over to the next: at its mix-out point, else `secs`
    /// before its end. Already past it (after a seek): straight away.
    public static func handOver(duration: Double, secs: Double, points: CrossfadePoints?) -> Double {
        points?.mixOut ?? duration - secs
    }

    /// How long the fade runs, from where the outgoing track is when it begins: until its sound
    /// ends, else `secs`.
    public static func fadeLength(from position: Double, secs: Double, points: CrossfadePoints?) -> Double {
        guard let points, position.isFinite else { return secs }
        return max(minFade, points.end - position)
    }

    /// Where the incoming track starts when a crossfade brings it in: where its sound starts.
    public static func incomingStart(_ points: CrossfadePoints?) -> Double {
        guard let points, points.startMs > 0 else { return 0 }
        return points.start
    }
}

/// The points fetched so far, per track and crossfade length. Each track is asked about once
/// per length, whatever the answer (none, or a failed request), so nothing is asked again and again.
struct CrossfadePointsCache {
    private struct Key: Hashable {
        let id: Int64
        let seconds: Int
    }
    private var points: [Key: CrossfadePoints] = [:]
    private var asked: Set<Key> = []
    /// Bumped by `reset()`, so an answer that was on its way (from another server) is dropped.
    private(set) var generation = 0

    /// The ids not asked about yet for this length, noted as asked.
    mutating func claim(_ ids: [Int64], seconds: Int) -> [Int64] {
        // A long session asks about many tracks: start afresh now and then.
        if asked.count > 2000 {
            asked.removeAll()
            points.removeAll()
        }
        var out: [Int64] = []
        for id in ids where asked.insert(Key(id: id, seconds: seconds)).inserted { out.append(id) }
        return out
    }

    mutating func store(_ items: [(id: Int64, points: CrossfadePoints)], seconds: Int, generation: Int) {
        guard generation == self.generation else { return }
        for item in items { points[Key(id: item.id, seconds: seconds)] = item.points }
    }

    /// A track's points for this length, when they make sense for its duration.
    func points(for id: Int64, seconds: Int, duration: Double?) -> CrossfadePoints? {
        guard let p = points[Key(id: id, seconds: seconds)], p.plausible(duration: duration) else { return nil }
        return p
    }

    /// Signing out or switching server: the ids may mean other tracks now.
    mutating func reset() {
        points.removeAll()
        asked.removeAll()
        generation += 1
    }
}
