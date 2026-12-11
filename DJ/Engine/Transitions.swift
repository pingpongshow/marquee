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
        /// With both tracks' stems (DJ-10): the incoming drums first, its melody by the middle,
        /// the basslines swapped there (stems, not EQ), the outgoing drums out by three quarters.
        case stems
        /// With stems: the outgoing vocals out as the incoming ones come in, so they never clash.
        case vocalSwap
        /// A mashup (DJ-10): a whole vocal section of the incoming track alone over the outgoing
        /// track's music, in time and in key, on its phrases; then its own music takes over.
        case mashupIn
        /// A mashup the other way: the incoming music takes over and the outgoing vocals carry
        /// on over it to the end of their section.
        case mashupOut
        /// Not a transition: another track's vocals over the playing track for a while, on a
        /// third deck, then the playing track carries on as it was (Autopilot's mashups
        /// within tracks).
        case interlude
        /// The outgoing track held through its last fill or roll and cut on the downbeat it
        /// lands on, with a short echo of its last beat (no low end), as the incoming track
        /// carries the beat on: for a busy ending, instead of fading or echoing out mid-roll.
        case dropSwap

        public var name: String {
            switch self {
            case .blend: "Blend"
            case .bassSwap: "Bass swap"
            case .filter: "Filter out"
            case .echoOut: "Echo out"
            case .cut: "Cut"
            case .stems: "Stem blend"
            case .vocalSwap: "Vocal swap"
            case .mashupIn: "Mashup in"
            case .mashupOut: "Mashup out"
            case .interlude: "Mashup"
            case .dropSwap: "Drop swap"
            }
        }

        /// Whether the move needs both tracks' stems.
        public var needsStems: Bool { ![.blend, .bassSwap, .filter, .echoOut, .cut, .dropSwap].contains(self) }

        /// Whether it's a mashup.
        public var isMashup: Bool { self == .mashupIn || self == .mashupOut || self == .interlude }

        /// The moves a set's transition can be given (an interlude isn't a transition).
        public static var transitions: [Move] { allCases.filter { $0 != .interlude } }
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
    /// Seconds from the start where the outgoing track is cut on the one: a drop swap's cut
    /// (the end when nil), or where a mashup's music changes over when that's moved to land
    /// with a fill (a mashup in: the last bar's downbeat when nil; a mashup out: the start).
    public var cutAt: Double?

    public init(outStart: Double, inStart: Double, bars: Int, moves: Set<Move>, incomingRate: Double, beat: Double, beatMatched: Bool,
                reason: String, cutAt: Double? = nil) {
        self.outStart = outStart; self.inStart = inStart; self.bars = bars; self.moves = moves
        self.incomingRate = incomingRate; self.beat = beat; self.beatMatched = beatMatched; self.reason = reason; self.cutAt = cutAt
    }

    /// How long it lasts, in seconds of the outgoing track at its rate.
    public var length: Double { Double(bars * 4) * beat }

    /// Until the outgoing track stops: a drop swap can cut it up to a bar after the end, on
    /// the downbeat its fill lands on.
    public var span: Double { moves.contains(.dropSwap) ? max(length, cutAt ?? length) : length }

    /// The controls' movements, in seconds from the start (outgoing deck `a`, incoming `b`).
    public func lanes(a: Int, b: Int) -> [Control: [(Double, Double)]] {
        let d = length, bt = beat
        var out: [Control: [(Double, Double)]] = [:]
        if moves.contains(.cut) {
            let t = moves.contains(.echoOut) ? bt : 0
            out[.volume(b)] = [(0, 0), (0.02, 1)]
            out[.volume(a)] = [(0, 1), (0.03, 0)]
            if moves.contains(.echoOut) {
                out[.echo(a)] = [(-t, 0), (-t + 0.05, 0.7), (0, 0.7), (0.05, 0)]
            }
            out[.low(b)] = [(0, 0)]
            return out
        }
        func stem(_ deck: Int, _ s: Stem) -> Control { .stem(deck, s) }
        // Its stems back up once a deck has stopped, for its next track.
        let after = span + 0.3
        func back(_ pts: [(Double, Double)]) -> [(Double, Double)] { pts + [(after, pts.last!.1), (after + 0.01, 1)] }
        if moves.contains(.interlude) {
            // The other track's vocals alone, echoing out as they end; the playing track's own
            // vocals out meanwhile.
            out[.volume(b)] = [(0, 0), (0.03, 1), (d - 0.02, 1), (d, 0)]
            out[.low(b)] = [(0, 0)]
            for s in [Stem.drums, .bass, .other] { out[stem(b, s)] = [(0, 0)] }
            out[stem(b, .vocals)] = [(0, 1)]
            out[.echo(b)] = [(0, 0), (d - bt, 0), (d - bt * 0.75, 0.7), (d, 0.7), (d + 0.05, 0)]
            out[stem(a, .vocals)] = [(0, 1), (0.02, 0), (d, 0), (d + 0.02, 1)]
            return out
        }
        if moves.contains(.mashupIn) {
            // A bar's lead-in (its vocals' pickup), then its vocals alone over the outgoing
            // music, whose own vocals are out; on the last bar's downbeat its own music takes
            // over in one go and the outgoing music echoes out.
            let m = cutAt ?? d - 4 * bt
            out[.volume(b)] = [(0, 0), (0.03, 1)]
            out[.low(b)] = [(0, 0)]
            out[stem(b, .vocals)] = [(0, 1)]
            for s in [Stem.drums, .bass, .other] { out[stem(b, s)] = [(0, 0), (m - 0.02, 0), (m, 1)] }
            out[stem(a, .vocals)] = back([(0, 1), (0.02, 0)])
            out[.echo(a)] = [(0, 0), (m - bt, 0), (m - bt + 0.05, 0.6), (m, 0.6), (m + 0.05, 0)]
            out[.volume(a)] = [(0, 1), (m - 0.012, 1), (m, 0)]
            return out
        }
        if moves.contains(.mashupOut) {
            // On the downbeat its music takes over from the outgoing music in one go, and the
            // outgoing vocals carry on over it to the end of their section; then they echo out
            // as its own vocals come in.
            let m = d - 4 * bt
            // Where the music changes over: the start, or the downbeat a fill under way there
            // lands on.
            let c = cutAt ?? 0
            out[.volume(b)] = [(0, 0), (0.02, 1)]
            out[.low(b)] = [(0, 0)]
            for s in [Stem.drums, .bass, .other] { out[stem(b, s)] = c > 0.03 ? [(0, 0), (c - 0.02, 0), (c, 1)] : [(0, 1)] }
            out[stem(b, .vocals)] = [(0, 0), (m - 0.02, 0), (m, 1)]
            for s in [Stem.drums, .bass, .other] { out[stem(a, s)] = back(c > 0.03 ? [(0, 1), (c - 0.012, 1), (c, 0)] : [(0, 1), (0.02, 0)]) }
            out[.echo(a)] = [(0, 0), (m - bt, 0), (m - bt + 0.05, 0.6), (m, 0.6), (m + 0.05, 0)]
            out[.volume(a)] = [(0, 1), (m, 1), (m + 0.03, 0)]
            return out
        }
        let half = (d / 2 / (4 * bt)).rounded(.down) * 4 * bt // the bar nearest the middle
        if moves.contains(.stems) {
            // Bars nearest a quarter and three quarters of the way.
            let quarter = max(4 * bt, (d / 4 / (4 * bt)).rounded(.down) * 4 * bt)
            let late = max(half + 4 * bt, (d * 0.75 / (4 * bt)).rounded(.down) * 4 * bt)
            // The incoming track: its drums alone, then its melody, then its bass at the middle.
            out[.volume(b)] = [(0, 0), (quarter, 1)]
            out[.low(b)] = [(0, 0)]
            out[stem(b, .drums)] = [(0, 1)]
            out[stem(b, .other)] = [(0, 0), (quarter, 0), (half, 1)]
            out[stem(b, .bass)] = [(0, 0), (half - bt / 2, 0), (half, 1)]
            // Its vocals once the outgoing ones are gone (vocal swap), or from the middle.
            out[stem(b, .vocals)] = moves.contains(.vocalSwap) ? [(0, 0), (half, 0), (half + bt, 1)] : [(0, 0), (half - bt, 0), (half, 1)]
            // The outgoing track: its bass out at the middle, its drums by three quarters, the
            // rest with the fader; its stems back up once it has stopped, for its next track.
            out[stem(a, .bass)] = [(0, 1), (half - bt / 2, 1), (half, 0), (after, 0), (after + 0.01, 1)]
            out[stem(a, .drums)] = [(0, 1), (late - bt, 1), (late, 0), (after, 0), (after + 0.01, 1)]
            if moves.contains(.vocalSwap) {
                out[stem(a, .vocals)] = [(0, 1), (half - bt, 1), (half, 0), (after, 0), (after + 0.01, 1)]
            }
            out[.volume(a)] = [(0, 1), (late, 1), (d, 0)]
        } else if moves.contains(.bassSwap) {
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
            out[.echo(a)] = [(0, 0), (d - bt, 0), (d - bt + 0.05, 0.7), (d, 0.7), (d + 0.05, 0)]
            out[.volume(a)] = [(0, 1), (d * 0.75, 1), (d - 0.02, 0.6), (d, 0)]
        }
        if moves.contains(.dropSwap) {
            // Held through its fill (a little down from a bar before), cut on the downbeat it
            // lands on, its last beat thrown into the echo; the basslines swapped at the middle.
            let c = cutAt ?? d
            let hold = max(0, c - 4 * bt)
            out[.volume(a)] = [(0, 1), (min(d * 0.75, hold), 1), (hold, 0.85), (c - 0.012, 0.85), (c, 0)]
            out[.echo(a)] = [(0, 0), (c - bt, 0), (c - bt + 0.05, 0.6), (c, 0.6), (c + 0.05, 0)]
            if moves.contains(.stems) {
                out[stem(a, .drums)] = [(0, 1), (c - 0.012, 1), (c, 0), (after, 0), (after + 0.01, 1)]
            } else if !moves.contains(.bassSwap) {
                out[.low(b)] = [(0, -1), (half - bt / 2, -1), (half, 0)]
                out[.low(a)] = [(0, 0), (half - bt / 2, 0), (half, -1)]
            }
            if moves.contains(.filter) { out[.filter(a)] = [(0, 0), (half, 0), (c, 0.4)] }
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

/// How much of each track Autopilot plays (DJ-11).
public enum MixStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    /// To the outro, like a club DJ playing whole tracks.
    case full
    /// About three minutes a track: out after the main part or a drop.
    case club
    /// About a minute and a quarter: between peaks, the next drop landing as the mix ends.
    case quick

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .full: "Full tracks"
        case .club: "Club"
        case .quick: "Quick mix"
        }
    }

    public var explanation: String {
        switch self {
        case .full: "Plays each track to its outro, mixing over the outro and the next intro."
        case .club: "About 3 minutes a track: mixes out after the main part or a drop."
        case .quick: "About 1–1½ minutes a track: cuts between peaks, landing the next drop as the mix ends."
        }
    }

    /// About how long each track plays, in seconds of the track (nil: to its outro).
    public var playLength: Double? {
        switch self {
        case .full: nil
        case .club: 180
        case .quick: 75
        }
    }
}

/// Picks a transition the way a DJ would (DJ-9): the outgoing track's mix-out phrase, the
/// incoming one's mix-in, 8, 16 or 32 bars depending on how long the outro and intro are, and
/// the moves: a bass swap on a bar, a high-pass sweep out, an echo-out when the outgoing track
/// is still singing or busy, a quick cut when the tempos are too far apart to blend.
public enum TransitionPlanner {
    /// Where to start mixing out of a track: for full tracks its mix-out (or outro); for the
    /// shorter styles the end of a section (a drop, the main part, a breakdown) or else an
    /// 8-bar phrase near the style's length from where the track came in, never later than
    /// the full-track point.
    public static func exitPoint(_ a: PlannerTrack, entry: Double, style: MixStyle) -> Double {
        let outro = a.analysis.sections.last { $0.kind == .outro }
        guard let g = a.analysis.grid else { return a.analysis.cuePoints["mix_out"] ?? outro?.start ?? max(0, a.duration - 20) }
        let barSec = 60 / g.bpm(at: max(entry, g.firstBeat)) * Double(g.beatsPerBar)
        let full = a.analysis.cuePoints["mix_out"] ?? outro?.start ?? (a.duration - 32 * barSec)
        guard let len = style.playLength else { return full }
        let want = entry + len
        let earliest = entry + len * 0.6
        let latest = full - 4 * barSec
        guard latest > earliest else { return full }
        // Section ends count for more: leaving as a drop or the main part ends sounds intended.
        var candidates: [(t: Double, bonus: Double)] = a.analysis.sections
            .filter { [.drop, .body, .breakdown].contains($0.kind) }
            .map { (g.time(ofBar: g.bar(at: $0.end).rounded()), len * 0.25) }
        var t = g.nextPhrase(after: earliest, bars: 8)
        while t < latest && candidates.count < 200 {
            candidates.append((t, 0))
            t = g.nextPhrase(after: t + barSec / 2, bars: 8)
        }
        let ok = candidates.filter { $0.t >= earliest && $0.t <= latest }
        guard let best = ok.min(by: { abs($0.t - want) - $0.bonus < abs($1.t - want) - $1.bonus }) else { return full }
        return best.t
    }

    /// Where to cut a track on the one near `t` (DJ-9): when it's in the middle of a fill
    /// there, the downbeat the fill lands on (if that's by `latest`), or else the downbeat
    /// before the fill (if that's from `earliest`); nil when `t` is clear of fills.
    static func onTheOne(_ x: TrackAnalysis, _ g: BeatGrid, near t: Double, earliest: Double, latest: Double) -> Double? {
        let beat = 60 / g.bpm(at: t)
        guard let f = x.fill(across: t, margin: beat * 0.25) else { return nil }
        if f.end <= latest + 0.01 { return f.end }
        let before = g.time(ofBar: (g.bar(at: f.start) + 0.01).rounded(.down))
        return before >= earliest - 0.01 && before < t ? before : nil
    }

    /// How far apart two tempos can be for a mashup: further, and a voice sounds stretched.
    public static let mashupTempo = 0.06

    /// The key shift, within `limit` semitones, that lets vocals in key `vocals` sit over music
    /// in `key`; nil when they'd clash.
    public static func mashupShift(_ vocals: String?, over key: String?, limit: Int) -> Int? {
        guard let vocals, let key, let s = Camelot.shift(toMix: vocals, with: key, limit: max(1, limit)), abs(s) <= limit else { return nil }
        return s
    }

    /// A track's sung phrases of at least 8 bars starting between `from` and `to`: where each
    /// starts (on its bar) and how many whole bars it lasts. Spans less than a bar apart count
    /// as one.
    public static func vocalPhrases(_ x: TrackAnalysis, from: Double = 0, to: Double = .infinity) -> [(start: Double, bars: Int)] {
        guard let g = x.grid else { return [] }
        let barSec = 60 / g.mainBPM * Double(g.beatsPerBar)
        var spans: [Span] = []
        for v in x.vocals.sorted(by: { $0.start < $1.start }) {
            if let last = spans.last, v.start - last.end <= barSec * 1.25 { spans[spans.count - 1].end = max(last.end, v.end) } else { spans.append(v) }
        }
        return spans.compactMap { v in
            guard v.start >= from - 0.5, v.start < to else { return nil }
            let bar = (g.bar(at: v.start) + 0.1).rounded(.down)
            let n = Int((g.bar(at: v.end) - bar).rounded(.down))
            return n >= 8 ? (g.time(ofBar: bar), n) : nil
        }
    }

    /// A mashup for a transition (DJ-10), when the tempos are close: the incoming track's first
    /// whole vocal section over the outgoing music, then its own music takes over; or else the
    /// outgoing track's vocal section, starting near its mix-out, over the incoming music.
    private static func mashup(_ a: PlannerTrack, _ ga: BeatGrid, _ b: PlannerTrack, _ gb: BeatGrid, outStart: Double, inStart: Double,
                               earliest: Double, entry: Double, barSec: Double, rate: Double, beat: Double, style: MixStyle,
                               short: Bool) -> TransitionPlan? {
        // At most 32 of this track's bars (16 in a quick mix or a short transition).
        let most = short || style == .quick ? 16 : 32
        let bpmA = 60 / beat
        // Its bars in this track's: a vocal in half time lasts twice as many, in double time half.
        let per = bpmA / (gb.bpm(at: inStart) * rate)
        let inBar = 60 / gb.bpm(at: inStart) * Double(gb.beatsPerBar)
        let tempo = abs(rate - 1) > 0.005 ? String(format: ", %+.1f%% tempo", (rate - 1) * 100) : ""
        // Its vocals over this track's music: their whole section from where they first come
        // in, on one of this track's 8-bar phrases (at a section's start, over its main part if
        // it can), with a bar's lead-in; its own music takes over as the section ends, near
        // where the mix would have been anyway.
        let from = b.analysis.cuePoints["mix_in"] ?? gb.firstDownbeat
        for v in vocalSections(b.analysis, from: from, to: b.duration * 0.66, most: max(8, Int(Double(most) / per)), clean: false) {
            let n = Int((Double(v.bars) * per).rounded())
            let vStart = gb.time(ofBar: v.bar)
            guard n >= 8, n <= most, vStart + (Double(v.bars) + 16) * inBar < b.duration,
                  let t = bed(a, ga, bars: n, barSec: barSec, notBefore: earliest + barSec, end: a.duration - barSec * 1.5,
                              handover: outStart + 8 * barSec) else { continue }
            // The music changes over on the last bar's downbeat, or, when this track is in the
            // middle of a fill there, on the downbeat it lands on (or the one before it).
            let swap = t + Double(n) * barSec
            var cut: Double?, why = ""
            if let c = onTheOne(a.analysis, ga, near: swap, earliest: t + 2 * barSec, latest: swap + barSec) {
                cut = (c - (t - barSec)) / (barSec / (beat * Double(ga.beatsPerBar)))
                why = c > swap ? ", as this track's roll lands" : ", before this track's roll"
            }
            return TransitionPlan(outStart: t - barSec, inStart: vStart - 4 * beat * rate, bars: n + 2, moves: [.mashupIn], incomingRate: rate,
                                  beat: beat, beatMatched: true,
                                  reason: "Mashup: its vocals over this track's music for \(n) bars, then its own music takes over" + why + tempo,
                                  cutAt: cut)
        }
        // This track's vocals carrying on over its music: a whole section starting near the
        // mix-out, its music taking over as it starts; its own vocals come in as these end
        // (started so they do, when its intro is long enough).
        let notBefore = max(earliest, entry + (style.playLength ?? 0) * 0.5)
        let near = vocalSections(a.analysis, from: notBefore, to: a.duration, most: most)
            .map { (t: ga.time(ofBar: $0.bar), bars: $0.bars) }
            .filter { $0.t >= earliest && $0.t + Double($0.bars + 1) * barSec <= a.duration - barSec / 2 && abs($0.t - outStart) <= 24 * barSec }
            .min { abs($0.t - outStart) < abs($1.t - outStart) }
        if let near {
            let during = Double(near.bars) * 4 * beat * rate
            var start = inStart
            if let first = vocalSections(b.analysis, from: inStart, to: b.duration * 0.66, most: 64, clean: false).first {
                let s = gb.time(ofBar: first.bar) - during
                if s >= gb.firstDownbeat - 0.01 { start = s }
            }
            if start + during + 16 * inBar < b.duration {
                // Its music takes over on the one: where a fill under way lands, if there is one.
                let c = onTheOne(a.analysis, ga, near: near.t, earliest: .infinity, latest: near.t + barSec)
                return TransitionPlan(outStart: near.t, inStart: start, bars: near.bars + 1, moves: [.mashupOut], incomingRate: rate,
                                      beat: beat, beatMatched: true,
                                      reason: "Mashup: these vocals carry on over its music for \(near.bars) bars, then its own come in"
                                        + (c != nil ? ", its music taking over as this track's roll lands" : "") + tempo,
                                      cutAt: c.map { ($0 - near.t) / (barSec / (beat * Double(ga.beatsPerBar))) })
            }
        }
        return nil
    }

    /// Where `bars` of a track's music go best under another track's vocals: on an 8-bar phrase
    /// from `notBefore`, ending by `end`, preferring its main part (no intro, breakdown or
    /// outro), a section's start, and a handover near `handover`.
    private static func bed(_ a: PlannerTrack, _ ga: BeatGrid, bars n: Int, barSec: Double, notBefore: Double, end: Double,
                            handover: Double) -> Double? {
        var best: (t: Double, score: Double)?
        var t = ga.nextPhrase(after: notBefore, bars: 8)
        while t + Double(n) * barSec <= end {
            var thin = 0.0
            for i in 0..<n {
                let k = a.analysis.section(at: t + (Double(i) + 0.5) * barSec)?.kind
                if k == .intro || k == .outro || k == .breakdown { thin += 1 }
            }
            let atSection = a.analysis.sections.contains { abs($0.start - t) < barSec / 2 }
            // The music changing over as one of its fills lands sounds intended (one in the
            // middle of a fill is moved onto the one anyway).
            let swap = t + Double(n) * barSec
            let landing = a.analysis.fill(landingNear: swap, from: swap - 0.05, to: swap + 0.05) != nil
            // Lining up with its arrangement counts most: a section's start is worth 10 bars.
            let score = abs(swap - handover) / barSec + thin * 0.75 - (atSection ? 10 : 0) - (landing ? 2 : 0)
            if best.map({ score < $0.score }) ?? true { best = (t, score) }
            t = ga.nextPhrase(after: t + barSec / 2, bars: 8)
        }
        return best?.t
    }

    /// A track's whole vocal sections (DJ-10): `bar`, the bar a section's phrase starts on (a
    /// pickup sung just before it is its lead-in), and its length in bars. A section of at
    /// most `most` bars is taken whole, rounded up to 4 bars; a longer one is cut at the
    /// latest 4-bar boundary where a line ends and none is sung across it, or (unless it must
    /// end cleanly) at an 8-bar boundary.
    public static func vocalSections(_ x: TrackAnalysis, from: Double = 0, to: Double = .infinity, most: Int,
                                     clean: Bool = true) -> [(bar: Double, bars: Int)] {
        guard let g = x.grid else { return [] }
        let barSec = 60 / g.mainBPM * Double(g.beatsPerBar)
        var groups: [[Span]] = []
        for v in x.vocals.sorted(by: { $0.start < $1.start }) {
            if let last = groups.last?.last, v.start - last.end <= barSec * 1.25 { groups[groups.count - 1].append(v) } else { groups.append([v]) }
        }
        var out: [(bar: Double, bars: Int)] = []
        for lines in groups {
            guard lines[0].start >= from - 0.5, lines[0].start < to else { continue }
            let k = g.bar(at: lines[0].start).rounded()
            let starts = lines.map { g.bar(at: $0.start) - k }, ends = lines.map { g.bar(at: $0.end) - k }
            let total = ends.max() ?? 0
            guard total >= 7.5 else { continue }
            if total <= Double(most) + 0.25 {
                out.append((k, max(8, Int(((total - 0.25) / 4).rounded(.up)) * 4)))
                continue
            }
            func across(_ n: Double) -> Bool { zip(starts, ends).contains { $0.0 < n - 0.25 && $0.1 > n + 0.25 } }
            var n = most / 4 * 4
            while n >= 8 {
                let e = Double(n)
                if !across(e), ends.contains(where: { $0 > e - 2 && $0 <= e + 0.25 }) { break }
                n -= 4
            }
            if n >= 8 {
                out.append((k, n))
            } else if !clean, most >= 8 {
                out.append((k, most / 8 * 8))
            }
        }
        return out
    }

    /// A mashup within a track (DJ-10): `c`'s longest vocal over the playing track `a` for 16
    /// bars (8 in a quick mix, or when 16 don't fit), on an 8-bar phrase at least `lead`
    /// seconds ahead that ends 8 bars before `before` (where a's transition starts), where `a`
    /// sings least and is at its fullest; nil when nothing fits.
    public static func interlude(over a: PlannerTrack, at aPosition: Double, rate aRate: Double, before: Double,
                                 vocals c: PlannerTrack, lead: Double = 15, style: MixStyle = .club) -> TransitionPlan? {
        guard let ga = a.analysis.grid, let gc = c.analysis.grid, !a.analysis.estimated, !c.analysis.estimated else { return nil }
        let bpmA = ga.bpm(at: max(aPosition, ga.firstBeat)) * aRate
        let beat = 60 / bpmA
        let barSec = beat * aRate * Double(ga.beatsPerBar)
        let most = style == .quick ? 16 : 32
        guard let rate0 = Sync.rate(leaderBPM: bpmA, followerBPM: gc.mainBPM) else { return nil }
        let per0 = bpmA / (gc.mainBPM * rate0)
        // Its whole vocal sections, longest first, each ending where a line does.
        for v in vocalSections(c.analysis, most: max(8, Int(Double(most) / per0))).sorted(by: { $0.bars > $1.bars }) {
            let vStart = gc.time(ofBar: v.bar)
            guard let rate = Sync.rate(leaderBPM: bpmA, followerBPM: gc.bpm(at: vStart)), abs(rate - 1) <= mashupTempo else { continue }
            // In this track's bars: a vocal in half time lasts twice as many, in double time half.
            let n = Int((Double(v.bars) * bpmA / (gc.bpm(at: vStart) * rate)).rounded())
            guard n >= 8, n <= most else { continue }
            // On one of this track's 8-bar phrases (with a bar's lead-in before it) where it
            // sings least, in its main part, at a section's start if it can.
            var best: (t: Double, score: Double)?
            var t = ga.nextPhrase(after: aPosition + lead * aRate + barSec, bars: 8)
            while t + Double(n + 8) * barSec <= before {
                let end = t + Double(n) * barSec
                let sung = a.analysis.vocals.reduce(0.0) { $0 + max(0, min($1.end, end) - max($1.start, t)) }
                let kind = a.analysis.section(at: t + barSec)?.kind
                let atSection = a.analysis.sections.contains { abs($0.start - t) < barSec / 2 }
                let score = sung + (kind == .drop || kind == .body ? 0 : 4 * barSec) - (atSection ? 2 * barSec : 0)
                if best.map({ score < $0.score }) ?? true { best = (t, score) }
                t = ga.nextPhrase(after: t + barSec / 2, bars: 8)
            }
            if let best {
                return TransitionPlan(outStart: best.t - barSec, inStart: vStart - 4 * beat * rate, bars: n + 1, moves: [.interlude],
                                      incomingRate: rate, beat: beat, beatMatched: true,
                                      reason: "Mashup: its vocals over this track for \(n) bars")
            }
        }
        return nil
    }

    /// Camelot keys that mix: the same, one step round the wheel, or the relative key.
    static func keysMix(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b, let na = Int(a.dropLast()), let nb = Int(b.dropLast()), let la = a.last, let lb = b.last else { return false }
        let step = ((nb - na) % 12 + 12) % 12
        return na == nb || (la == lb && (step == 1 || step == 11))
    }

    public static func plan(outgoing a: PlannerTrack, at aPosition: Double, rate aRate: Double,
                            incoming b: PlannerTrack, lead: Double = 4, bars preferred: Int? = nil,
                            style: MixStyle = .full, entry: Double? = nil, stems: Bool = false,
                            mashups: Bool = false) -> TransitionPlan? {
        let earliest = aPosition + lead * max(0.5, aRate)
        let entry = entry ?? a.analysis.cuePoints["mix_in"] ?? 0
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
            var t = style == .full ? (a.analysis.cuePoints["mix_out"] ?? (a.duration - 16 * barSec)) : exitPoint(a, entry: entry, style: style)
            if t < earliest { t = ga.nextPhrase(after: earliest, bars: 1) }
            t = ga.time(ofBar: ga.bar(at: t).rounded())
            if t < earliest { t = ga.nextPhrase(after: earliest, bars: 1) }
            // Not in the middle of a roll: on the downbeat it lands on.
            var on = "Cut on the bar"
            if let f = a.analysis.fill(across: t, margin: barSec / 16), f.end <= t + 2 * barSec, f.end < a.duration - barSec {
                t = f.end
                on = "Cut on the one as its roll lands"
            } else if a.analysis.fill(landingNear: t, from: t - 0.05, to: t + 0.05) != nil {
                on = "Cut on the one as its fill lands"
            }
            let sung = a.analysis.sung(at: t)
            var moves: Set<TransitionPlan.Move> = [.cut]
            let kind: Section.Kind = a.analysis.section(at: t)?.kind ?? .body
            if sung || kind != .outro { moves.insert(.echoOut) }
            return TransitionPlan(outStart: t, inStart: inStart, bars: 1, moves: moves, incomingRate: 1, beat: beat,
                                  beatMatched: false, reason: on + " (tempos too far apart to blend)")
        }
        // How long: the outgoing outro and the incoming intro.
        let outro = a.analysis.sections.last { $0.kind == .outro }
        let intro = b.analysis.sections.first { $0.kind == .intro }
        let introBars = intro.map { max(4, Int(((gb.bar(at: $0.end) - gb.bar(at: inStart))).rounded())) } ?? 16
        var outStart = exitPoint(a, entry: entry, style: style)
        var bars: Int
        switch style {
        case .full: bars = preferred ?? [32, 16, 8].first { $0 <= max(8, introBars) } ?? 16
        case .club: bars = preferred ?? [16, 8].first { $0 <= max(8, introBars) } ?? 8
        // Quick: 8 bars, or 16 layered when the keys mix.
        case .quick: bars = preferred ?? (keysMix(a.analysis.camelot, b.analysis.camelot) ? 16 : 8)
        }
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
        // Quick: start the incoming track so its first drop lands as the mix ends.
        var dropLands = false
        func alignDrop() {
            guard style == .quick, let drop = b.analysis.sections.first(where: { $0.kind == .drop && $0.start > inStart }) else { return }
            let s = gb.time(ofBar: gb.bar(at: drop.start).rounded() - Double(bars))
            if s >= gb.firstDownbeat - 0.01 { inStart = s; dropLands = true }
        }
        alignDrop()
        // A mashup, when the caller has found the keys fit: not for full tracks, whose mixes
        // stay over the outro and intro.
        if stems, mashups, style != .full, abs(rate - 1) <= mashupTempo,
           let m = mashup(a, ga, b, gb, outStart: outStart, inStart: inStart, earliest: earliest, entry: entry, barSec: barSec,
                          rate: rate, beat: beat, style: style, short: (preferred ?? 16) < 12) {
            return m
        }
        // Two singers at once: with stems, their vocals swap at the middle; without, the
        // shorter styles keep them apart with a short mix and an echo out.
        var vocalsApart = false, vocalSwap = false
        do {
            let inLen = Double(bars) * 60 / gb.bpm(at: inStart) * Double(gb.beatsPerBar)
            func sung(_ x: TrackAnalysis, _ lo: Double, _ hi: Double) -> Bool { x.vocals.contains { $0.start < hi && $0.end > lo } }
            if sung(a.analysis, outStart, outStart + Double(bars) * barSec) && sung(b.analysis, inStart, inStart + inLen) {
                if stems {
                    vocalSwap = true
                } else if style != .full, preferred == nil {
                    bars = 4
                    vocalsApart = true
                    alignDrop()
                }
            }
        }
        var moves: Set<TransitionPlan.Move> = []
        if stems {
            moves.insert(.stems)
            if vocalSwap { moves.insert(.vocalSwap) }
        } else if bars >= 8 { moves.insert(.bassSwap) } else { moves.insert(.blend) }
        if vocalsApart { moves.insert(.echoOut) }
        if bars >= 16 { moves.insert(.filter) }
        let end = outStart + Double(bars) * barSec
        let lastKind: Section.Kind = a.analysis.section(at: end - barSec)?.kind ?? .outro
        let busyEnd = a.analysis.sung(at: end - barSec) || lastKind == .drop || lastKind == .body
        if busyEnd && end < a.duration - 4 * barSec { moves.insert(.echoOut) }
        // A busy ending with a fill near it: held through the fill and cut on the downbeat it
        // lands on (up to a bar after the end, unless that would keep two singers together),
        // or on the downbeat before a roll that lands later; not faded or echoed out mid-roll.
        var cutAt: Double?, cutWhy = ""
        if moves.contains(.echoOut) {
            let lo = max(outStart + Double(bars) * barSec * 0.6, end - 4 * barSec)
            let hi = min(vocalsApart ? end : end + barSec, a.duration - barSec / 2)
            if let c = onTheOne(a.analysis, ga, near: end, earliest: lo, latest: hi) {
                cutAt = c
                cutWhy = c > end ? ", cut on the one as its roll lands" : ", cut on the one before its roll"
            } else if let f = a.analysis.fill(landingNear: end, from: lo, to: hi) {
                cutAt = f.end
                cutWhy = ", cut on the one as its fill lands"
            }
            if cutAt != nil {
                moves.remove(.echoOut)
                moves.insert(.dropSwap)
            }
        }
        var why = "\(bars) bars"
        if style != .full, let k = a.analysis.sections.first(where: { abs($0.end - outStart) < barSec / 2 })?.kind, k != .outro, k != .intro {
            why += k == .drop ? " after the drop" : k == .breakdown ? " after the breakdown" : " after the main part"
        } else if style != .full, outro.map({ abs(outStart - $0.start) >= barSec * 2 }) ?? true {
            why += " on the phrase"
        } else if let outro, abs(outStart - outro.start) < barSec * 2 {
            why += " over the outro"
        } else if a.analysis.cuePoints["mix_out"] != nil {
            why += " from the mix-out"
        } else {
            why += " on the next phrase"
        }
        if moves.contains(.bassSwap) { why += ", bass swap at bar \(bars / 2)" }
        if moves.contains(.stems) { why += ", stems: its drums first, basslines swapped at bar \(bars / 2)" }
        if vocalSwap { why += ", vocals swapped so they don't clash" }
        if moves.contains(.filter) { why += ", filter out" }
        if moves.contains(.echoOut) { why += vocalsApart ? ", echo out to keep the vocals apart" : ", echo out" }
        why += cutWhy
        if dropLands { why += ", its drop lands as the mix ends" }
        if abs(rate - 1) > 0.005 { why += String(format: ", %+.1f%% tempo", (rate - 1) * 100) }
        return TransitionPlan(outStart: outStart, inStart: inStart, bars: bars, moves: moves, incomingRate: rate, beat: beat,
                              beatMatched: true, reason: why, cutAt: cutAt.map { ($0 - outStart) / max(0.01, aRate) })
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
        let interlude = p.moves.contains(.interlude)
        decks[b].setRate(p.incomingRate)
        decks[b].setKeyLock(true)
        decks[b].schedulePlay(atSample: start, from: p.inStart)
        // The echo on the beat, so its repeats land with the next track's.
        channels[interlude ? b : a].echoDelay.value = p.beat
        channels[interlude ? b : a].echoFeedback.value = 0.5
        var lanes: [Control: Lane] = [:]
        for (c, pts) in p.lanes(a: a, b: b) {
            lanes[c] = Lane(pts.map { (start + Int64($0.0 * sampleRate), $0.1) })
        }
        // The crossfader to the middle over a beat, so both faders are heard.
        if !interlude, abs(crossfader.value) > 0.01 {
            lanes[.crossfader] = Lane([(start - Int64(p.beat * sampleRate), crossfader.value), (start, 0)])
        }
        // Set the incoming channel's starting values now, so it comes in quietly.
        if let v = lanes[.volume(b)]?.points.first?.v { channels[b].volume.value = v }
        if let v = lanes[.low(b)]?.points.first?.v { channels[b].low.value = v }
        for s in Stem.allCases { channels[b].stems[s.rawValue].value = lanes[.stem(b, s)]?.points.first?.v ?? 1 }
        channels[b].filter.value = 0
        automate(lanes)
        let end = start + Int64((p.span + 0.1) * sampleRate)
        // A mashup within a track stops its own deck; a transition, the outgoing one.
        decks[interlude ? b : a].scheduleStop(atSample: end + (p.moves.contains(.cut) ? 0 : Int64(0.05 * sampleRate)))
        return start
    }
}
