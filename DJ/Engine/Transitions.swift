import Foundation

/// Beat-sync (DJ-5): the tempo ratio that matches one deck to another, and how far to move it
/// so the beats (or bars) line up.
public enum Sync {
    /// The rate for `follower` to play at the leader's effective tempo, counting half and double
    /// time; nil when they're too far apart (more than 12 %).
    public static func rate(leaderBPM: Double, followerBPM: Double) -> Double? {
        guard leaderBPM > 0, followerBPM > 0 else { return nil }
        let candidates = [1.0, 2.0, 0.5].map { leaderBPM / (followerBPM * $0) }
        let best = candidates.min { abs($0 - 1) < abs($1 - 1) }!
        return abs(best - 1) <= 0.12 ? best : nil
    }

    /// How far (seconds of the follower's track) to move the follower so its beat phase matches
    /// the leader's; with `bars`, its bar phase. Within half a beat (or half a bar) either way.
    public static func phaseShift(leader: BeatGrid, leaderAt: Double, follower: BeatGrid, followerAt: Double, bars: Bool = false) -> Double {
        let unit = bars ? Double(leader.beatsPerBar) : 1
        let lb = leader.beat(at: leaderAt) - (bars ? leader.downbeatIndex : 0)
        let fb = follower.beat(at: followerAt) - (bars ? follower.downbeatIndex : 0)
        let lp = (lb / unit).truncatingRemainder(dividingBy: 1)
        let fp = (fb / unit).truncatingRemainder(dividingBy: 1)
        var d = (lp < 0 ? lp + 1 : lp) - (fp < 0 ? fp + 1 : fp)
        if d > 0.5 { d -= 1 }
        if d < -0.5 { d += 1 }
        return d * unit * 60 / follower.bpm(at: followerAt)
    }
}

/// A planned transition (DJ-9): where it starts on each track, how long it lasts, and the moves.
public struct TransitionPlan: Codable, Sendable, Hashable {
    public enum Move: String, Codable, Sendable, CaseIterable {
        case blend, bassSwap, filter, echoOut, cut

        public var name: String {
            switch self {
            case .blend: "Blend"
            case .bassSwap: "Bass swap"
            case .filter: "Filter out"
            case .echoOut: "Echo out"
            case .cut: "Cut"
            }
        }
    }

    /// Seconds into the outgoing track where it starts (a downbeat), and into the incoming one.
    public var outStart: Double
    public var inStart: Double
    public var bars: Int
    public var moves: Set<Move>
    /// The incoming deck's rate, to match the outgoing tempo (1 for a cut between far tempos).
    public var incomingRate: Double
    /// Seconds per beat of the outgoing track as it plays.
    public var beat: Double
    /// Whether the beats line up (both tracks have beat grids).
    public var beatMatched: Bool
    public var reason: String

    public init(outStart: Double, inStart: Double, bars: Int, moves: Set<Move>, incomingRate: Double, beat: Double, beatMatched: Bool, reason: String) {
        self.outStart = outStart; self.inStart = inStart; self.bars = bars; self.moves = moves
        self.incomingRate = incomingRate; self.beat = beat; self.beatMatched = beatMatched; self.reason = reason
    }

    /// How long it lasts, in seconds of the outgoing track at its rate.
    public var length: Double { Double(bars * 4) * beat }

    /// The controls' movements, in seconds from the start (outgoing deck `a`, incoming `b`).
    public func lanes(a: Int, b: Int) -> [Control: [(Double, Double)]] {
        let d = length, bt = beat
        var out: [Control: [(Double, Double)]] = [:]
        if moves.contains(.cut) {
            let t = moves.contains(.echoOut) ? bt / 2 : 0
            out[.volume(b)] = [(0, 0), (0.02, 1)]
            out[.volume(a)] = [(0, 1), (0.03, 0)]
            if moves.contains(.echoOut) {
                out[.echo(a)] = [(-t, 0), (-t + 0.05, 0.7), (0, 0.7), (0.05, 0)]
            }
            out[.low(b)] = [(0, 0)]
            return out
        }
        let half = (d / 2 / (4 * bt)).rounded(.down) * 4 * bt // the bar nearest the middle
        if moves.contains(.bassSwap) {
            out[.low(b)] = [(0, -1), (half - bt / 2, -1), (half, 0)]
            out[.low(a)] = [(0, 0), (half - bt / 2, 0), (half, -1)]
            out[.volume(b)] = [(0, 0), (half * 0.75, 0.8), (half, 1)]
            out[.volume(a)] = [(0, 1), (d * 0.75, 1), (d, 0)]
        } else {
            out[.low(b)] = [(0, 0)]
            out[.volume(b)] = [(0, 0), (d / 2, 1)]
            out[.volume(a)] = [(0, 1), (d / 2, 1), (d, 0)]
        }
        if moves.contains(.filter) {
            out[.filter(a)] = [(0, 0), (half, 0), (d, 0.65)]
        }
        if moves.contains(.echoOut) {
            out[.echo(a)] = [(0, 0), (d - bt, 0), (d - bt * 0.75, 0.8), (d, 0.8), (d + 0.05, 0)]
            out[.volume(a)] = [(0, 1), (d * 0.75, 1), (d - 0.02, 0.6), (d, 0)]
        }
        return out
    }
}

/// What the planner needs to know about a deck's track.
public struct PlannerTrack: Sendable {
    public var analysis: TrackAnalysis
    public var duration: Double
    public init(analysis: TrackAnalysis, duration: Double) { self.analysis = analysis; self.duration = duration }
}

/// Picks a transition the way a DJ would (DJ-9): the outgoing track's mix-out phrase, the
/// incoming one's mix-in, 8, 16 or 32 bars depending on how long the outro and intro are, and
/// the moves: a bass swap on a bar, a high-pass sweep out, an echo-out when the outgoing track
/// is still singing or busy, a quick cut when the tempos are too far apart to blend.
public enum TransitionPlanner {
    public static func plan(outgoing a: PlannerTrack, at aPosition: Double, rate aRate: Double,
                            incoming b: PlannerTrack, lead: Double = 4, bars preferred: Int? = nil) -> TransitionPlan? {
        let earliest = aPosition + lead * max(0.5, aRate)
        guard let ga = a.analysis.grid, let gb = b.analysis.grid, !a.analysis.estimated, !b.analysis.estimated else {
            // No beat grids: a plain crossfade near the end.
            let len = 10.0
            let start = max(earliest, a.duration - len - 4)
            guard start + 1 < a.duration else { return nil }
            return TransitionPlan(outStart: start, inStart: b.analysis.cuePoints["mix_in"] ?? 0, bars: 4, moves: [.blend],
                                  incomingRate: 1, beat: len / 16, beatMatched: false, reason: "Crossfade (no beat grid yet)")
        }
        let bpmA = ga.bpm(at: max(aPosition, ga.firstBeat)) * aRate
        let beat = 60 / bpmA
        let barSec = beat * aRate * Double(ga.beatsPerBar) // a bar in outgoing track seconds
        var inStart = b.analysis.cuePoints["mix_in"] ?? gb.firstDownbeat
        inStart = gb.time(ofBar: gb.bar(at: inStart).rounded())
        if inStart < 0 { inStart = gb.time(ofBar: gb.bar(at: 0).rounded(.up)) }
        let syncRate = Sync.rate(leaderBPM: bpmA, followerBPM: gb.bpm(at: inStart))
        // Too far apart to blend: a cut on the next bar after the mix-out.
        guard let rate = syncRate else {
            var t = a.analysis.cuePoints["mix_out"] ?? (a.duration - 16 * barSec)
            if t < earliest { t = ga.nextPhrase(after: earliest, bars: 1) }
            t = ga.time(ofBar: ga.bar(at: t).rounded())
            if t < earliest { t = ga.nextPhrase(after: earliest, bars: 1) }
            let sung = a.analysis.sung(at: t)
            var moves: Set<TransitionPlan.Move> = [.cut]
            let kind: Section.Kind = a.analysis.section(at: t)?.kind ?? .body
            if sung || kind != .outro { moves.insert(.echoOut) }
            return TransitionPlan(outStart: t, inStart: inStart, bars: 1, moves: moves, incomingRate: 1, beat: beat,
                                  beatMatched: false, reason: "Cut on the bar (tempos too far apart to blend)")
        }
        // How long: the outgoing outro and the incoming intro.
        let outro = a.analysis.sections.last { $0.kind == .outro }
        let intro = b.analysis.sections.first { $0.kind == .intro }
        let introBars = intro.map { max(4, Int(((gb.bar(at: $0.end) - gb.bar(at: inStart))).rounded())) } ?? 16
        var outStart = a.analysis.cuePoints["mix_out"] ?? outro?.start ?? (a.duration - 32 * barSec)
        var bars = preferred ?? [32, 16, 8].first { $0 <= max(8, introBars) } ?? 16
        func fits(_ s: Double, _ n: Int) -> Bool { s + Double(n) * barSec <= a.duration - barSec * 0.5 }
        outStart = ga.time(ofBar: ga.bar(at: outStart).rounded())
        if outStart < earliest {
            // Past the mix-out already: the next phrase that still fits.
            outStart = ga.nextPhrase(after: earliest, bars: 8)
            if !fits(outStart, bars) { outStart = ga.nextPhrase(after: earliest, bars: 4) }
        }
        while bars > 8 && !fits(outStart, bars) { bars /= 2 }
        if !fits(outStart, bars) {
            outStart = ga.time(ofBar: (ga.bar(at: a.duration) - Double(bars)).rounded(.down))
            if outStart < earliest { outStart = ga.nextPhrase(after: earliest, bars: 1); bars = 4 }
        }
        var moves: Set<TransitionPlan.Move> = []
        if bars >= 8 { moves.insert(.bassSwap) } else { moves.insert(.blend) }
        if bars >= 16 { moves.insert(.filter) }
        let end = outStart + Double(bars) * barSec
        let lastKind: Section.Kind = a.analysis.section(at: end - barSec)?.kind ?? .outro
        let busyEnd = a.analysis.sung(at: end - barSec) || lastKind == .drop || lastKind == .body
        if busyEnd && end < a.duration - 4 * barSec { moves.insert(.echoOut) }
        var why = "\(bars) bars"
        if let outro, abs(outStart - outro.start) < barSec * 2 {
            why += " over the outro"
        } else if a.analysis.cuePoints["mix_out"] != nil {
            why += " from the mix-out"
        } else {
            why += " on the next phrase"
        }
        if moves.contains(.bassSwap) { why += ", bass swap at bar \(bars / 2)" }
        if moves.contains(.filter) { why += ", filter out" }
        if moves.contains(.echoOut) { why += ", echo out" }
        if abs(rate - 1) > 0.005 { why += String(format: ", %+.1f%% tempo", (rate - 1) * 100) }
        return TransitionPlan(outStart: outStart, inStart: inStart, bars: bars, moves: moves, incomingRate: rate, beat: beat,
                              beatMatched: true, reason: why)
    }
}

public extension MixEngine {
    /// Where deck `d` will be (seconds into its track) at engine time `t`, if it keeps playing.
    func position(of d: Int, atSample t: Int64) -> Double {
        let deck = decks[d]
        let stamp = deck.stamp.value
        let p = deck.position.value
        guard deck.isPlaying.value != 0 else { return p }
        return p + Double(t - stamp) / sampleRate * deck.rate.value
    }

    /// Performs a plan from deck `a` (playing) to deck `b` (loaded): schedules `b` to start on
    /// the outgoing track's out point to the sample, and the controls to move (DJ-9). Returns the
    /// engine time it starts, or nil when the out point has passed.
    @discardableResult
    func perform(_ p: TransitionPlan, from a: Int, to b: Int) -> Int64? {
        let now = sampleTime.value
        let aPos = position(of: a, atSample: now)
        let wait = (p.outStart - aPos) / max(0.01, decks[a].rate.value)
        guard wait >= 0 || p.moves.contains(.cut) && wait > -0.05 else { return nil }
        let start = now + Int64(max(0, wait) * sampleRate)
        decks[b].setRate(p.incomingRate)
        decks[b].setKeyLock(true)
        decks[b].schedulePlay(atSample: start, from: p.inStart)
        channels[a].echoDelay.value = p.beat * 0.75
        var lanes: [Control: Lane] = [:]
        for (c, pts) in p.lanes(a: a, b: b) {
            lanes[c] = Lane(pts.map { (start + Int64($0.0 * sampleRate), $0.1) })
        }
        // The crossfader to the middle over a beat, so both faders are heard.
        if abs(crossfader.value) > 0.01 {
            lanes[.crossfader] = Lane([(start - Int64(p.beat * sampleRate), crossfader.value), (start, 0)])
        }
        // Set the incoming channel's starting values now, so it comes in quietly.
        if let v = lanes[.volume(b)]?.points.first?.v { channels[b].volume.value = v }
        if let v = lanes[.low(b)]?.points.first?.v { channels[b].low.value = v }
        channels[b].filter.value = 0
        automate(lanes)
        let end = start + Int64((p.length + 0.1) * sampleRate)
        decks[a].scheduleStop(atSample: end + (p.moves.contains(.cut) ? 0 : Int64(0.05 * sampleRate)))
        return start
    }
}
