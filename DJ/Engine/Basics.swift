import Foundation
import os
import Synchronization

/// A Double shared between the audio thread and the interface without locks.
public final class AtomicDouble: @unchecked Sendable {
    private let bits: Atomic<UInt64>
    public init(_ value: Double = 0) { bits = Atomic(value.bitPattern) }
    public var value: Double {
        get { Double(bitPattern: bits.load(ordering: .relaxed)) }
        set { bits.store(newValue.bitPattern, ordering: .relaxed) }
    }
}

public final class AtomicInt: @unchecked Sendable {
    private let v: Atomic<Int64>
    public init(_ value: Int64 = 0) { v = Atomic(value) }
    public var value: Int64 {
        get { v.load(ordering: .relaxed) }
        set { v.store(newValue, ordering: .relaxed) }
    }
    @discardableResult public func add(_ d: Int64) -> Int64 { v.add(d, ordering: .relaxed).newValue }
}

/// The audio thread takes this only if it's free (it never waits); the interface waits briefly.
final class RenderLock: @unchecked Sendable {
    private let l: UnsafeMutablePointer<os_unfair_lock>
    init() {
        l = .allocate(capacity: 1)
        l.initialize(to: os_unfair_lock())
    }
    deinit { l.deallocate() }
    @inline(__always) func tryLock<R>(_ body: () -> R) -> R? {
        guard os_unfair_lock_trylock(l) else { return nil }
        defer { os_unfair_lock_unlock(l) }
        return body()
    }
    @inline(__always) func lock<R>(_ body: () throws -> R) rethrows -> R {
        os_unfair_lock_lock(l)
        defer { os_unfair_lock_unlock(l) }
        return try body()
    }
}

/// A track section from the server's analysis.
public struct Section: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable { case intro, build, drop, breakdown, body, outro }
    public var start: Double
    public var end: Double
    public var kind: Kind
    public var bars: Int
    public init(start: Double, end: Double, kind: Kind, bars: Int) {
        self.start = start; self.end = end; self.kind = kind; self.bars = bars
    }
}

public struct Span: Codable, Sendable, Hashable {
    public var start: Double
    public var end: Double
    public init(start: Double, end: Double) { self.start = start; self.end = end }
}

/// What the server worked out about a track (DJ-2), in seconds.
public struct TrackAnalysis: Codable, Sendable, Hashable {
    public var bpm: Double?
    public var grid: BeatGrid?
    public var camelot: String?
    public var energy: Double?
    public var sections: [Section] = []
    public var vocals: [Span] = []
    /// mix_in, intro_end, drop, mix_out.
    public var cuePoints: [String: Double] = [:]
    /// Energy per bar, 0–1.
    public var energyCurve: [Float] = []
    /// Drum fills and rolls: from where each gets busy to the downbeat it lands on (found on
    /// the Mac, see `Fills`).
    public var fills: [Span] = []
    /// From Soundprint's excerpt rather than a full analysis: no exact grid.
    public var estimated = false

    public init(bpm: Double? = nil, grid: BeatGrid? = nil, camelot: String? = nil, energy: Double? = nil, sections: [Section] = [],
                vocals: [Span] = [], cuePoints: [String: Double] = [:], energyCurve: [Float] = [], estimated: Bool = false) {
        self.bpm = bpm; self.grid = grid; self.camelot = camelot; self.energy = energy; self.sections = sections
        self.vocals = vocals; self.cuePoints = cuePoints; self.energyCurve = energyCurve; self.estimated = estimated
    }

    public func section(at t: Double) -> Section? { sections.first { t >= $0.start && t < $0.end } }
    public func sung(at t: Double) -> Bool { vocals.contains { t >= $0.start && t < $0.end } }
    /// The fill under way at `t`: busy before it and landing after it (more than `margin`
    /// either side).
    public func fill(across t: Double, margin: Double) -> Span? { fills.first { $0.start < t - margin && $0.end > t + margin } }
    /// The fill landing nearest `t` between `from` and `to`.
    public func fill(landingNear t: Double, from: Double, to: Double) -> Span? {
        fills.filter { $0.end >= from - 0.01 && $0.end <= to + 0.01 }.min { abs($0.end - t) < abs($1.end - t) }
    }
}

/// The tempo map: beats from the first beat on, tempo segments where it changes, and a person's
/// nudge (`offset`, seconds; positive moves the grid later).
public struct BeatGrid: Codable, Sendable, Hashable {
    public struct Segment: Codable, Sendable, Hashable {
        public var start: Double
        public var bpm: Double
        public init(start: Double, bpm: Double) { self.start = start; self.bpm = bpm }
    }

    public var firstBeat: Double
    public var firstDownbeat: Double
    public var beatsPerBar: Int
    public var segments: [Segment]
    public var offset: Double = 0

    public init(firstBeat: Double, firstDownbeat: Double, beatsPerBar: Int = 4, segments: [Segment], offset: Double = 0) {
        self.firstBeat = firstBeat
        self.firstDownbeat = firstDownbeat
        self.beatsPerBar = max(1, beatsPerBar)
        self.segments = segments.isEmpty ? [Segment(start: firstBeat, bpm: 120)] : segments.sorted { $0.start < $1.start }
        self.offset = offset
    }

    /// A steady grid.
    public init(bpm: Double, firstBeat: Double) {
        self.init(firstBeat: firstBeat, firstDownbeat: firstBeat, segments: [Segment(start: firstBeat, bpm: bpm)])
    }

    /// A steady grid at `bpm` through a downbeat (seconds), beats counted back to the start.
    public init(bpm: Double, downbeat: Double) {
        let beat = 60 / max(1, bpm)
        let first = downbeat - (downbeat / beat).rounded(.down) * beat
        self.init(firstBeat: first, firstDownbeat: downbeat, segments: [Segment(start: first, bpm: bpm)])
    }

    /// The analysed grid with a person's corrections from track prep (DJ-6): with `bpm`, a
    /// steady grid at that tempo through their downbeat (or the analysed one); with only a
    /// downbeat, the analysed beats with bars counted from it. `offset` nudges either. The
    /// downbeat is in the track's time before the nudge.
    public static func corrected(_ analysed: BeatGrid?, bpm: Double?, downbeat: Double?, offset: Double) -> BeatGrid? {
        var g: BeatGrid?
        if let bpm, bpm > 0 {
            g = BeatGrid(bpm: bpm, downbeat: max(0, downbeat ?? analysed?.firstDownbeat ?? 0))
        } else if var a = analysed {
            if let downbeat { a.firstDownbeat = downbeat }
            g = a
        }
        g?.offset = offset
        return g
    }

    /// Beat number at each segment's start (beat 0 is the first beat).
    private var starts: [(t: Double, beat: Double, bpm: Double)] {
        var out: [(Double, Double, Double)] = []
        var beat = 0.0
        var prev: (Double, Double)? = nil
        for (i, s) in segments.enumerated() {
            let t = i == 0 ? firstBeat : max(s.start, firstBeat)
            if let p = prev { beat += (t - p.0) * p.1 / 60 }
            out.append((t, beat, max(1, s.bpm)))
            prev = (t, max(1, s.bpm))
        }
        return out
    }

    public var mainBPM: Double { segments.first?.bpm ?? 120 }

    public func bpm(at t: Double) -> Double {
        let tt = t - offset
        return segments.last { $0.start <= tt }?.bpm ?? mainBPM
    }

    /// The fractional beat at a time (negative before the first beat).
    public func beat(at t: Double) -> Double {
        let tt = t - offset
        let ss = starts
        let s = ss.last { $0.t <= tt } ?? ss[0]
        return s.beat + (tt - s.t) * s.bpm / 60
    }

    public func time(ofBeat b: Double) -> Double {
        let ss = starts
        let s = ss.last { $0.beat <= b } ?? ss[0]
        return s.t + (b - s.beat) * 60 / s.bpm + offset
    }

    /// The beat number of the first downbeat (bars count from there).
    public var downbeatIndex: Double { (beat(at: firstDownbeat + offset)).rounded() }

    /// The fractional bar at a time (bar 0 starts at the first downbeat).
    public func bar(at t: Double) -> Double { (beat(at: t) - downbeatIndex) / Double(beatsPerBar) }

    public func time(ofBar bar: Double) -> Double { time(ofBeat: downbeatIndex + bar * Double(beatsPerBar)) }

    /// The next bar line at or after t that starts a phrase of `bars` bars (bar 0, 8, 16…).
    public func nextPhrase(after t: Double, bars: Int = 8) -> Double {
        let b = bar(at: t)
        let n = (b / Double(bars)).rounded(.up) * Double(bars)
        return time(ofBar: n)
    }

    public func nearestBeat(_ t: Double) -> Double { time(ofBeat: beat(at: t).rounded()) }
}

public extension Double {
    func clamped(_ lo: Double, _ hi: Double) -> Double { Swift.min(hi, Swift.max(lo, self)) }
}

/// "3:07", or "−0:42" for time left.
public func formatTime(_ seconds: Double, negative: Bool = false) -> String {
    let s = max(0, Int(seconds.rounded(.down)))
    return (negative ? "−" : "") + String(format: "%d:%02d", s / 60, s % 60)
}
