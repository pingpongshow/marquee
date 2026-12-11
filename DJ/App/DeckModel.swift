import DJEngine
import Foundation
import MarqueeKit
import Observation

/// A track's state, shown the same way everywhere (plan 4.8).
enum TrackState: Equatable {
    case empty, downloading(Double), decoding, ready, failed(String)
}

/// A hot cue or saved loop on a pad (DJ-6).
struct Pad: Equatable, Codable {
    var seconds: Double
    var loopBeats: Double?
    var name: String?
}

/// One deck as the interface sees it: the track, its analysis and waveform, cues, loops and
/// sync, driving a `Deck` in the engine (DJ-5, DJ-6).
@MainActor @Observable
final class DeckModel {
    let index: Int
    @ObservationIgnored unowned let app: AppModel
    @ObservationIgnored var deck: Deck { app.engine.decks[index] }
    @ObservationIgnored var channel: Channel { app.engine.channels[index] }

    private(set) var track: DJTrack?
    private(set) var analysis = TrackAnalysis()
    private(set) var waveform: Waveform?
    private(set) var overview: Waveform?
    private(set) var state: TrackState = .empty
    /// When the person's cues were set on another version of the file.
    private(set) var cuesMayBeOff = false
    /// The person's tempo and downbeat from track prep (DJ-6); nil: the analysis's. The downbeat
    /// is in the track's time before the grid nudge.
    private(set) var gridBPM: Double?
    private(set) var gridDownbeat: Double?
    /// The server's grid without the person's corrections (for "Back to the analysis").
    @ObservationIgnored private var analysedGrid: BeatGrid?
    private var taps: [Date] = []

    // Updated ~30 times a second from the engine.
    private(set) var position: Double = 0
    private(set) var playing = false
    private(set) var duration: Double = 0

    var syncOn = false
    var keyLock = true { didSet { deck.setKeyLock(keyLock) } }
    /// Semitones the track plays higher (+) or lower (−), keeping its tempo (harmonic mixing).
    /// Kept to ±6 here, not in a didSet: with @Observable, a didSet that assigns its own
    /// property calls itself without end (it crashed the app on every track load).
    var keyShift: Int {
        get { shiftSemitones }
        set {
            shiftSemitones = min(6, max(-6, newValue))
            deck.setKeyShift(shiftSemitones)
        }
    }
    private(set) var shiftSemitones = 0
    /// Pitch fader in percent of the range (±8 % by default).
    var pitchRange: Double = 8
    private(set) var pitch: Double = 0
    var cuePoint: Double = 0
    private(set) var pads: [Int: Pad] = [:]
    private(set) var loopBeats: Double?
    /// How far beat jump moves (beats).
    var jumpBeats: Double = 16
    /// The loop roll held down (beats), and where the track would be without it.
    private(set) var rollBeats: Double?
    @ObservationIgnored private var roll: (from: Double, at: Int64, loop: ClosedRange<Double>?, beats: Double?)?
    /// Where the track came in (for the shorter mix styles' exit point).
    private(set) var entry: Double = 0
    /// When the track was put on the deck and how far it got (for play reporting).
    @ObservationIgnored private var furthest: Double = 0
    @ObservationIgnored private var saveCuesTask: Task<Void, Never>?
    @ObservationIgnored private var analysisPoll: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    // Mixer controls mirrored for the interface (the engine's atomics are the truth).
    var volume: Double = 1 { didSet { channel.volume.value = volume } }
    var low: Double = 0 { didSet { channel.low.value = low } }
    var mid: Double = 0 { didSet { channel.mid.value = mid } }
    var high: Double = 0 { didSet { channel.high.value = high } }
    var filter: Double = 0 { didSet { channel.filter.value = filter } }
    var trim: Double = 0 { didSet { channel.trim.value = trim } }
    var cue = false { didSet { channel.cue.value = cue ? 1 : 0 } }
    /// The crossfader side: 0 A, 1 B, 2 thru (decks C and D start on thru).
    var crossfaderSide: Int {
        get { access(keyPath: \.crossfaderSide); return Int(channel.crossfaderSide.value) }
        set { withMutation(keyPath: \.crossfaderSide) { channel.crossfaderSide.value = Int64(newValue) } }
    }
    private(set) var level: Double = 0
    /// Each stem's level 0…1 (DJ-10), in `Stem` order: heard once the track has its stems.
    var stemLevels: [Double] = [1, 1, 1, 1] {
        didSet { for (i, v) in stemLevels.enumerated() { channel.stems[i].value = v } }
    }
    /// Whether the track on the deck has its stems.
    private(set) var hasStems = false

    // The beat effect (DJ-5), kept per deck on this Mac.
    var fxKind: FXKind = .echo {
        didSet {
            channel.fxKind.value = Int64(fxKind.rawValue)
            if !fxKind.beatChoices.isEmpty && !fxKind.beatChoices.contains(fxBeats) { fxBeats = fxKind.defaultBeats }
            UserDefaults.standard.set(fxKind.rawValue, forKey: "fx.\(index).kind")
        }
    }
    var fxOn = false { didSet { channel.fxOn.value = fxOn ? 1 : 0 } }
    var fxDepth: Double = 0.5 {
        didSet { channel.fxDepth.value = fxDepth; UserDefaults.standard.set(fxDepth, forKey: "fx.\(index).depth") }
    }
    var fxBeats: Double = 0.5 {
        didSet { channel.fxBeats.value = fxBeats; UserDefaults.standard.set(fxBeats, forKey: "fx.\(index).beats") }
    }

    // The second effect slot, the same way.
    var fx2Kind: FXKind = .reverb {
        didSet {
            channel.fx2Kind.value = Int64(fx2Kind.rawValue)
            if !fx2Kind.beatChoices.isEmpty && !fx2Kind.beatChoices.contains(fx2Beats) { fx2Beats = fx2Kind.defaultBeats }
            UserDefaults.standard.set(fx2Kind.rawValue, forKey: "fx2.\(index).kind")
        }
    }
    var fx2On = false { didSet { channel.fx2On.value = fx2On ? 1 : 0 } }
    var fx2Depth: Double = 0.5 {
        didSet { channel.fx2Depth.value = fx2Depth; UserDefaults.standard.set(fx2Depth, forKey: "fx2.\(index).depth") }
    }
    var fx2Beats: Double = 1 {
        didSet { channel.fx2Beats.value = fx2Beats; UserDefaults.standard.set(fx2Beats, forKey: "fx2.\(index).beats") }
    }
    /// What the effects play on: the whole track (nil) or one stem (DJ-10).
    var fxTarget: Stem? { didSet { channel.fxTarget.value = Int64(fxTarget?.rawValue ?? -1) } }
    /// The X/Y pad held: the slots' on states before it, to go back to.
    @ObservationIgnored private var xyBefore: (Bool, Bool)?
    private(set) var xyHeld = false

    /// Slip mode: loops, rolls and scratching hold the playhead while the track carries on
    /// underneath, and the deck drops back in where it would have been.
    var slip = false { didSet { deck.setSlip(slip) } }
    /// Where the track is underneath while slip holds it (nil when it doesn't).
    private(set) var slipPosition: Double?

    /// What the eight pads do.
    enum PadMode: String, CaseIterable { case cues, stems, sampler }
    var padMode: PadMode = .cues { didSet { UserDefaults.standard.set(padMode.rawValue, forKey: "pads.\(index).mode") } }
    /// The stems looping on their own (DJ-10), and how long a stem loop is (beats).
    private(set) var stemLoops: Set<Stem> = []
    var stemLoopBeats: Double = 4 { didSet { UserDefaults.standard.set(stemLoopBeats, forKey: "stemLoop.\(index).beats") } }
    static let stemLoopSizes: [Double] = [1, 2, 4, 8, 16]

    static let rollSizes: [Double] = [0.125, 0.25, 0.5, 1]

    init(index: Int, app: AppModel) {
        self.index = index
        self.app = app
        let d = UserDefaults.standard
        fxKind = FXKind(rawValue: d.integer(forKey: "fx.\(index).kind")) ?? .echo
        fxDepth = d.object(forKey: "fx.\(index).depth") as? Double ?? 0.5
        fxBeats = d.object(forKey: "fx.\(index).beats") as? Double ?? fxKind.defaultBeats
        if !fxKind.beatChoices.isEmpty && !fxKind.beatChoices.contains(fxBeats) { fxBeats = fxKind.defaultBeats }
        channel.fxKind.value = Int64(fxKind.rawValue)
        channel.fxDepth.value = fxDepth
        channel.fxBeats.value = fxBeats
        fx2Kind = d.object(forKey: "fx2.\(index).kind").flatMap { ($0 as? Int).flatMap(FXKind.init(rawValue:)) } ?? .reverb
        fx2Depth = d.object(forKey: "fx2.\(index).depth") as? Double ?? 0.5
        fx2Beats = d.object(forKey: "fx2.\(index).beats") as? Double ?? fx2Kind.defaultBeats
        if !fx2Kind.beatChoices.isEmpty && !fx2Kind.beatChoices.contains(fx2Beats) { fx2Beats = fx2Kind.defaultBeats }
        channel.fx2Kind.value = Int64(fx2Kind.rawValue)
        channel.fx2Depth.value = fx2Depth
        channel.fx2Beats.value = fx2Beats
        padMode = d.string(forKey: "pads.\(index).mode").flatMap(PadMode.init(rawValue:)) ?? .cues
        stemLoopBeats = d.object(forKey: "stemLoop.\(index).beats") as? Double ?? 4
    }

    /// The second slot's length one step shorter (−1) or longer (+1).
    func fx2BeatsStep(_ delta: Int) {
        let c = fx2Kind.beatChoices
        guard !c.isEmpty else { return }
        let i = c.firstIndex(of: fx2Beats) ?? c.firstIndex { $0 >= fx2Beats } ?? 0
        fx2Beats = c[max(0, min(c.count - 1, i + delta))]
    }

    /// The X/Y pad (DJ-5): held, both slots play, the first's depth across, the second's up;
    /// let go, they go back to how they were.
    func xy(_ x: Double, _ y: Double) {
        if xyBefore == nil { xyBefore = (fxOn, fx2On); xyHeld = true }
        fxDepth = min(1, max(0, x))
        fx2Depth = min(1, max(0, y))
        if !fxOn { fxOn = true }
        if !fx2On { fx2On = true }
    }

    func xyRelease() {
        guard let b = xyBefore else { return }
        xyBefore = nil
        xyHeld = false
        fxOn = b.0
        fx2On = b.1
    }

    /// The effects on one stem alone, on (toggling it off again), or on the whole track (nil).
    func stemFX(_ s: Stem) {
        if fxTarget == s && fxOn {
            fxOn = false
            fxTarget = nil
        } else {
            fxTarget = s
            fxOn = true
        }
    }

    /// Loops one stem on its own for `stemLoopBeats` from the beat it's in (a bar line for
    /// longer loops), while the rest plays on; again, it's let go (DJ-10).
    func toggleStemLoop(_ s: Stem) {
        guard hasStems else { app.message("Stem loops need this track's stems."); return }
        if stemLoops.contains(s) {
            deck.setStemLoop(s, nil)
            stemLoops.remove(s)
            return
        }
        let beats = stemLoopBeats
        let start: Double, end: Double
        if let g = analysis.grid {
            let q = min(beats, Double(g.beatsPerBar))
            let b = (g.beat(at: position) / q).rounded(.down) * q
            start = g.time(ofBeat: b)
            end = g.time(ofBeat: b + beats)
        } else {
            let beat = 60 / max(40, analysis.bpm ?? track?.bpm ?? 120)
            start = position
            end = position + beats * beat
        }
        deck.setStemLoop(s, start...end)
        stemLoops.insert(s)
    }

    /// The effect's length one step shorter (−1) or longer (+1).
    func fxBeatsStep(_ delta: Int) {
        let c = fxKind.beatChoices
        guard !c.isEmpty else { return }
        let i = c.firstIndex(of: fxBeats) ?? c.firstIndex { $0 >= fxBeats } ?? 0
        fxBeats = c[max(0, min(c.count - 1, i + delta))]
    }

    /// The next effect (a controller's select button).
    func fxNext() {
        let all = FXKind.allCases
        fxKind = all[((all.firstIndex(of: fxKind) ?? 0) + 1) % all.count]
    }

    var name: String { Theme.deckName(index) }
    var timeLeft: Double { max(0, duration - position) }
    var hasTrack: Bool { track != nil }
    var isReady: Bool { state == .ready }

    /// The tempo as it plays.
    var bpm: Double? {
        guard let base = analysis.grid?.bpm(at: position) ?? analysis.bpm ?? track?.bpm else { return nil }
        return base * deck.rate.value
    }

    var section: Section? { analysis.section(at: position) }

    /// The track's own key (Camelot), and the key it's heard in with the key shift.
    var baseKey: String? { analysis.camelot ?? track?.camelot }
    var key: String? { baseKey.map { Camelot.shifted($0, by: keyShift) } }

    /// Shifts the key (up to two semitones) so it mixes with the deck playing; says when it can't.
    func matchKey() {
        guard let mine = baseKey, let o = other, o.hasTrack, let theirs = o.key else {
            app.message("Match key needs both tracks' keys.")
            return
        }
        guard let s = Camelot.shift(toMix: mine, with: theirs, limit: 2) else {
            app.message("\(mine) can't be brought within two semitones of \(theirs).")
            return
        }
        keyShift = s
    }

    /// "Drop in 8 bars": the next section change, counted in bars.
    var phraseText: String? {
        guard let g = analysis.grid, playing || position > 0 else { return nil }
        guard let next = analysis.sections.first(where: { $0.start > position + 0.05 }) else { return nil }
        let bars = Int((g.bar(at: next.start) - g.bar(at: position)).rounded(.up))
        guard bars > 0, bars <= 64 else { return nil }
        return "\(next.kind.rawValue.capitalized) in \(bars) bar\(bars == 1 ? "" : "s")"
    }

    // MARK: Engine polling

    func tick() {
        let p = deck.position.value
        if p != position { position = p }
        let pl = deck.isPlaying.value != 0
        if pl != playing { playing = pl }
        let lv = channel.peak.value
        if abs(lv - level) > 0.01 { level = lv }
        let st = deck.hasStems.value != 0
        if st != hasStems { hasStems = st }
        let sp = deck.slipPosition.value
        let slipAt: Double? = sp >= 0 ? sp : nil
        if slipAt.map({ abs($0 - (slipPosition ?? -9)) > 0.02 }) ?? (slipPosition != nil) { slipPosition = slipAt }
        // A mashup asked for before the stems were ready.
        if mashupWhenReady, hasStems, let o = other, o.playing, o.hasStems {
            mashupWhenReady = false
            mashup()
        }
        furthest = max(furthest, p)
        if deck.ended.value != 0 {
            deck.ended.value = 0
            app.trackEnded(on: self)
        }
        // Follow the automation.
        if app.engine.isAutomating {
            func follow(_ a: AtomicDouble, _ v: inout Double) { if abs(a.value - v) > 0.002 { v = a.value } }
            var vv = volume, l = low, m = mid, h = high, f = filter
            follow(channel.volume, &vv); follow(channel.low, &l); follow(channel.mid, &m); follow(channel.high, &h); follow(channel.filter, &f)
            var sl = stemLevels
            for i in 0..<4 { follow(channel.stems[i], &sl[i]) }
            if sl != stemLevels { stemLevels = sl }
            if vv != volume { volume = vv }
            if l != low { low = l }
            if m != mid { mid = m }
            if h != high { high = h }
            if f != filter { filter = f }
        }
        let r = deck.rate.value
        let pc = (r - 1) * 100
        if abs(pc - pitch) > 0.001 { pitch = pc }
        // The beat the effect locks to: the grid's, from the 8-bar phrase the playhead is in.
        if let g = analysis.grid {
            channel.fxBeatLength.value = 60 / g.bpm(at: p)
            channel.fxBarStart.value = g.time(ofBar: (g.bar(at: p) / 8).rounded(.down) * 8)
        } else {
            channel.fxBeatLength.value = 60 / max(40, analysis.bpm ?? track?.bpm ?? 120)
            channel.fxBarStart.value = 0
        }
    }

    /// The person moved a control: it leaves the automation.
    func touched(_ c: Control) { app.engine.takeOver(c) }

    func stemLevel(_ s: Stem) -> Double { stemLevels[s.rawValue] }

    /// Sets a stem's level (the person moved it: it leaves the automation).
    func setStem(_ s: Stem, _ v: Double) {
        touched(.stem(index, s))
        stemLevels[s.rawValue] = min(1, max(0, v))
    }

    /// Mutes a stem, or brings it back.
    func toggleStem(_ s: Stem) { setStem(s, stemLevel(s) > 0.5 ? 0 : 1) }

    // MARK: Mashups (DJ-10)

    /// The deck whose music this one's vocals are mashed up over, or nil.
    private(set) var mashupOver: Int?
    /// A mashup asked for before this track's (or the other deck's) stems were ready.
    var mashupWhenReady = false

    /// Mashup: this track's vocals alone over the other deck's music (its own vocals out), in
    /// time and in key, starting on the other deck's next phrase if this deck isn't playing.
    /// Pressed again, both decks get all their stems back.
    func mashup() {
        if mashupOver != nil || mashupWhenReady {
            endMashup()
            return
        }
        guard hasTrack else { return }
        guard let o = other, o.hasTrack, o.playing else {
            app.message("Mashup: play a track on the other deck first, then this one's vocals go over it.")
            return
        }
        guard hasStems, o.hasStems else {
            mashupWhenReady = true
            app.message("Mashup: as soon as \(hasStems ? "deck \(o.name)'s" : "this track's") stems are ready.")
            return
        }
        guard let mine = analysis.grid?.bpm(at: position) ?? analysis.bpm, let theirs = o.bpm,
              let r = Sync.rate(leaderBPM: theirs, followerBPM: mine) else {
            app.message("Mashup: the tempos are too far apart.")
            return
        }
        if abs(r - 1) > TransitionPlanner.mashupTempo {
            app.message(String(format: "Mashup: %+.0f%% tempo, so the vocals may sound stretched.", (r - 1) * 100))
        }
        keyLock = true
        if let k = baseKey, let ok = o.key {
            if let s = TransitionPlanner.mashupShift(k, over: ok, limit: 2) {
                keyShift = s
            } else {
                app.message("Mashup: \(k) and \(ok) clash, even shifted, so the vocals may sound off-key.")
            }
        }
        sync()
        guard syncOn else { return }
        for s in Stem.allCases { setStem(s, s == .vocals ? 1 : 0) }
        o.setStem(.vocals, 0)
        if volume < 0.1 { volume = 1 }
        mashupOver = o.index
        if !playing { startOnPhrase(over: o) }
    }

    func endMashup() {
        mashupWhenReady = false
        guard let o = mashupOver else { return }
        mashupOver = nil
        for s in Stem.allCases { setStem(s, 1) }
        if app.allDecks.indices.contains(o) { app.allDecks[o].setStem(.vocals, 1) }
    }

    /// Cues this track's next long vocal (or its first) and starts it on the other deck's next
    /// 4-bar phrase, or its next bar when that's a long way off.
    private func startOnPhrase(over o: DeckModel) {
        guard let g = analysis.grid, let og = o.analysis.grid else { play(); return }
        // Its next whole vocal section (or its first), from its stems, on the other deck's next
        // 4-bar phrase (its next bar when that's a long way off), with a bar's lead-in for the
        // pickup.
        let sung = app.stems.analysis(analysis, of: track?.id)
        let bar = (TransitionPlanner.vocalSections(sung, from: max(0, position - 1), most: 64, clean: false).first
            ?? TransitionPlanner.vocalSections(sung, most: 64, clean: false).first)?.bar ?? g.bar(at: position).rounded()
        let now = app.engine.sampleTime.value
        let oPos = app.engine.position(of: o.index, atSample: now)
        let rate = max(0.01, o.deck.rate.value)
        let oBar = 60 / og.bpm(at: oPos) * Double(og.beatsPerBar)
        var next = og.nextPhrase(after: oPos + oBar + 0.3 * rate, bars: 4)
        if (next - oPos) / rate > 12 + oBar / rate { next = og.nextPhrase(after: oPos + oBar + 0.3 * rate, bars: 1) }
        // A bar of the other deck before its phrase, in this track's seconds.
        let leadIn = oBar / rate * deck.rate.value
        let from = g.time(ofBar: bar) - leadIn
        cuePoint = max(0, from)
        deck.seek(max(0, from))
        deck.schedulePlay(atSample: now + Int64(((next - oPos) / rate - oBar / rate) * app.engine.sampleRate), from: from)
    }

    /// Only this stem (the others muted), or all back when it's already alone.
    func soloStem(_ s: Stem) {
        let alone = Stem.allCases.allSatisfy { ($0 == s) == (stemLevel($0) > 0.5) }
        for o in Stem.allCases { setStem(o, alone || o == s ? 1 : 0) }
    }

    // MARK: Loading

    /// Puts a track on the deck: downloads the original if needed, decodes it, fetches the
    /// analysis and the person's cues, and asks the server to analyse it first if it hasn't yet.
    func load(_ t: DJTrack, at seconds: Double? = nil, thenPlay: Bool = false) {
        guard t.playable else {
            app.message("\(t.title): the DJ app can't play \(t.format) files.")
            return
        }
        reportPlayIfHeard()
        loadTask?.cancel()
        analysisPoll?.cancel()
        deck.load(nil)
        track = t
        analysis = t.roughAnalysis
        waveform = nil
        overview = nil
        pads = [:]
        loopBeats = nil
        cuePoint = 0
        furthest = 0
        cuesMayBeOff = false
        gridBPM = nil
        gridDownbeat = nil
        analysedGrid = nil
        keyShift = 0
        stemLevels = [1, 1, 1, 1]
        stemLoops = []
        fxTarget = nil
        mashupOver = nil
        mashupWhenReady = false
        duration = t.durationSeconds
        position = 0
        state = .downloading(0)
        channel.trackGain.value = t.trackGainDb ?? 0
        let session = app.session
        let app = self.app
        let sr = app.engine.sampleRate
        loadTask = Task { [weak self] in
            guard let self else { return }
            if !t.isAnalysed { await app.prioritize([t.id]) }
            async let detail = try? app.djTrack(t.id)
            do {
                let progressWatch = Task { @MainActor [weak self] in
                    while !Task.isCancelled {
                        if let p = TrackCache.shared.progress[t.id] { self?.state = .downloading(p) }
                        try? await Task.sleep(for: .milliseconds(200))
                    }
                }
                let url = try await TrackCache.shared.fetch(t, session: session)
                progressWatch.cancel()
                guard !Task.isCancelled, self.track?.id == t.id else { return }
                self.state = .decoding
                let (audio, wave) = try await Task.detached(priority: .userInitiated) {
                    let a = try TrackAudio.decode(url: url, sampleRate: sr)
                    return (a, Waveform.make(a))
                }.value
                guard !Task.isCancelled, self.track?.id == t.id else { return }
                let d = await detail
                if let d { self.apply(d) }
                self.waveform = wave
                self.overview = wave.overview(1200)
                self.duration = audio.duration
                let start = seconds ?? self.analysis.cuePoints["mix_in"] ?? 0
                self.cuePoint = start
                self.entry = start
                self.deck.load(audio, at: start)
                self.deck.setKeyLock(self.keyLock)
                self.deck.setRate(1)
                self.position = start
                self.state = .ready
                if self.syncOn { self.sync() }
                if thenPlay { self.play() }
                self.app.deckLoaded(self)
                if d?.value1.analysis != .ready { self.pollAnalysis(t.id) }
            } catch {
                guard self.track?.id == t.id else { return }
                self.state = .failed(error.localizedDescription)
                self.app.message("\(t.title): \(error.localizedDescription)")
            }
        }
    }

    /// Puts an already decoded track straight on (Autopilot prepares them ahead).
    func load(prepared p: PreparedTrack, at seconds: Double) {
        reportPlayIfHeard()
        loadTask?.cancel()
        analysisPoll?.cancel()
        track = p.track
        analysis = p.analysis
        waveform = p.waveform
        overview = p.waveform.overview(1200)
        duration = p.audio.duration
        pads = [:]
        loopBeats = nil
        furthest = 0
        keyShift = 0
        stemLevels = [1, 1, 1, 1]
        stemLoops = []
        fxTarget = nil
        mashupOver = nil
        mashupWhenReady = false
        gridBPM = nil
        gridDownbeat = nil
        analysedGrid = nil
        if let d = p.detail { apply(d) }
        analysis = p.analysis
        channel.trackGain.value = p.track.trackGainDb ?? 0
        cuePoint = seconds
        entry = seconds
        deck.load(p.audio, at: seconds)
        deck.setKeyLock(keyLock)
        position = seconds
        state = .ready
        app.deckLoaded(self)
    }

    func eject() {
        reportPlayIfHeard()
        loadTask?.cancel()
        analysisPoll?.cancel()
        deck.load(nil)
        track = nil
        analysis = TrackAnalysis()
        waveform = nil
        overview = nil
        pads = [:]
        stemLoops = []
        fxTarget = nil
        state = .empty
        position = 0
        duration = 0
    }

    private func apply(_ d: DJDetail) {
        analysis = d.analysis
        analysedGrid = d.analysedGrid
        gridBPM = d.value2.cues?.gridBpm
        gridDownbeat = d.value2.cues?.gridDownbeatMs.map { $0 / 1000 }
        pads = [:]
        if let c = d.value2.cues {
            cuesMayBeOff = c.fileChanged == true
            for q in c.cues where (1...8).contains(q.slot) {
                pads[q.slot] = Pad(seconds: q.ms / 1000, loopBeats: q.kind == .loop ? q.lengthBeats : nil, name: q.name)
            }
        }
    }

    /// While the server is still analysing the track, look again now and then.
    private func pollAnalysis(_ id: Int64) {
        analysisPoll = Task { [weak self] in
            // This Mac analyses a track in seconds; a server takes longer.
            let local = AppModel.isLocal(id)
            for _ in 0..<(local ? 150 : 40) {
                try? await Task.sleep(for: .seconds(local ? 2 : 15))
                guard let self, !Task.isCancelled, self.track?.id == id else { return }
                let d = try? await self.app.djTrack(id)
                if local, let d, d.value1.analysis == .failed {
                    self.app.message("\(d.value1.title) couldn't be analysed: \(self.app.local.track(id)?.error ?? "unknown error").")
                    return
                }
                if let d, d.value1.analysis == .ready {
                    let keep = self.pads
                    self.apply(d)
                    if self.pads.isEmpty { self.pads = keep }
                    self.track = d.value1
                    self.app.message("\(d.value1.title): analysis ready, beat grid on.")
                    return
                }
            }
        }
    }

    private func reportPlayIfHeard() {
        guard let t = track, furthest > 30 else { return }
        let finished = furthest > duration * 0.5
        let app = self.app
        let ms = Int64(furthest * 1000)
        Task { await app.reportPlay(t.id, positionMs: ms, finished: finished) }
        app.history.played(t.id)
        furthest = 0
    }

    // MARK: Transport

    /// The deck to sync and match keys with: the loudest other deck playing, or else another
    /// with a track (with two decks, simply the other one).
    var other: DeckModel? {
        let others = app.decks.filter { $0.index != index }
        return others.filter(\.playing).max { $0.volume < $1.volume } ?? others.first { $0.hasTrack } ?? others.first
    }

    func play() {
        guard isReady else { return }
        // Play on a paused mix plays the mix again.
        if app.mixPaused { app.resumeMix() }
        // With sync on and the other deck playing, start in phase on the next beat.
        if syncOn, let o = other, o.playing, let g = analysis.grid, let og = o.analysis.grid {
            sync()
            let now = app.engine.sampleTime.value
            let lead = Int64(0.05 * app.engine.sampleRate)
            let t = now + lead
            let oPos = app.engine.position(of: o.index, atSample: t)
            let shift = Sync.phaseShift(leader: og, leaderAt: oPos, follower: g, followerAt: position, bars: app.quantizeBars)
            deck.schedulePlay(atSample: t, from: max(0, position + shift))
            return
        }
        deck.play()
    }

    func pause() { deck.pause() }

    /// On a paused mix, play plays the mix again rather than stopping this deck.
    func togglePlay() {
        if app.mixPaused && playing { app.resumeMix(); return }
        playing ? pause() : play()
    }

    /// CDJ-style cue: playing → back to the cue point and stop; stopped → set it here (on the beat).
    func cueButton() {
        guard isReady else { return }
        if playing {
            deck.pause()
            deck.seek(cuePoint)
        } else {
            cuePoint = app.quantize ? (analysis.grid?.nearestBeat(position) ?? position) : position
            deck.seek(cuePoint)
        }
    }

    func seek(_ t: Double) {
        guard isReady else { return }
        deck.seek(t.clamped(0, max(0, duration - 0.1)))
        position = t
    }

    /// Jumps by beats (or seconds without a grid).
    func jump(beats: Double) {
        if let g = analysis.grid {
            seek(g.time(ofBeat: g.beat(at: position) + beats))
        } else {
            seek(position + beats * 0.5)
        }
    }

    /// Beat jump: on or back by `jumpBeats` on the grid, keeping the phase. A loop that's on
    /// moves with it.
    func beatJump(forward: Bool) {
        guard isReady else { return }
        let beats = forward ? jumpBeats : -jumpBeats
        if roll == nil, let l = deck.loop, let lb = loopBeats {
            let start: Double
            if let g = analysis.grid { start = g.time(ofBeat: g.beat(at: l.lowerBound) + beats) } else { start = l.lowerBound + beats * 60 / (analysis.bpm ?? 120) }
            if start >= 0 && start < duration - 0.5 { setLoop(start: start, beats: lb) }
        }
        jump(beats: beats)
    }

    /// Loop roll: while held, a short loop from the beat (or part of one) the playhead is in;
    /// let go and the track carries on from where it would have been without the loop.
    func rollStart(_ beats: Double) {
        guard isReady, playing else { return }
        if roll == nil { roll = (position, app.engine.sampleTime.value, deck.loop, loopBeats) }
        let start: Double
        if let g = analysis.grid {
            start = g.time(ofBeat: (g.beat(at: position) / beats).rounded(.down) * beats)
        } else {
            start = position
        }
        setLoop(start: start, beats: beats)
        rollBeats = beats
    }

    func rollEnd(_ beats: Double) {
        guard let r = roll, rollBeats == beats else { return }
        roll = nil
        rollBeats = nil
        var to = r.from + Double(app.engine.sampleTime.value - r.at) / app.engine.sampleRate * deck.rate.value
        if let l = r.loop, let b = r.beats {
            deck.setLoop(l)
            loopBeats = b
            let len = l.upperBound - l.lowerBound
            if to >= l.upperBound, len > 0 { to = l.lowerBound + (to - l.lowerBound).truncatingRemainder(dividingBy: len) }
        } else {
            deck.setLoop(nil)
            loopBeats = nil
        }
        seek(to)
    }

    /// A short push or pull into phase (the jog wheel or the arrow keys).
    func nudge(_ amount: Double) {
        guard playing else { seek(position + amount * 0.02); return }
        deck.shift(amount * 0.004)
    }

    func setPitch(_ percent: Double) {
        syncOn = false
        deck.setRate(1 + percent.clamped(-pitchRange, pitchRange) / 100)
        pitch = (deck.rate.value - 1) * 100
    }

    /// Matches tempo (and phase, if both are playing) to the other deck.
    func sync() {
        guard let o = other, o.hasTrack else { return }
        guard let mine = analysis.grid?.bpm(at: position) ?? analysis.bpm,
              let theirs = o.bpm else {
            app.message("Sync needs both tracks' tempo.")
            syncOn = false
            return
        }
        guard let r = Sync.rate(leaderBPM: theirs, followerBPM: mine) else {
            app.message(String(format: "%.0f and %.0f BPM are too far apart to sync.", mine, theirs))
            syncOn = false
            return
        }
        deck.setRate(r)
        pitch = (r - 1) * 100
        syncOn = true
        if playing, o.playing, let g = analysis.grid, let og = o.analysis.grid {
            let now = app.engine.sampleTime.value
            let shift = Sync.phaseShift(leader: og, leaderAt: app.engine.position(of: o.index, atSample: now), follower: g,
                                        followerAt: app.engine.position(of: index, atSample: now), bars: false)
            deck.shift(shift)
        }
    }

    // MARK: Hot cues and loops (DJ-6)

    func padPressed(_ slot: Int) {
        guard isReady else { return }
        if let p = pads[slot] {
            if let beats = p.loopBeats {
                setLoop(start: p.seconds, beats: beats)
                seek(p.seconds)
            } else if playing {
                seek(p.seconds)
            } else {
                seek(p.seconds)
                cuePoint = p.seconds
            }
        } else {
            let t = app.quantize ? (analysis.grid?.nearestBeat(position) ?? position) : position
            if let l = deck.loop, let beats = loopBeats {
                pads[slot] = Pad(seconds: l.lowerBound, loopBeats: beats)
            } else {
                pads[slot] = Pad(seconds: t)
            }
            saveCues()
        }
    }

    func deletePad(_ slot: Int) {
        pads[slot] = nil
        saveCues()
    }

    /// The jog wheel's top touched (scratch) or let go.
    func touchPlatter(_ on: Bool) {
        guard isReady || !on else { return }
        deck.scratch(on)
    }

    /// Loop in marks where a loop starts; loop out closes it there (or exits a loop that's on;
    /// with no loop in, it makes a 4-beat loop). Reloop exits a loop, or brings the last back.
    @ObservationIgnored private var loopInPoint: Double?
    @ObservationIgnored private var lastLoop: (range: ClosedRange<Double>, beats: Double)?

    func loopIn() {
        guard isReady else { return }
        loopInPoint = app.quantize ? (analysis.grid?.nearestBeat(position) ?? position) : position
    }

    func loopOut() {
        guard isReady else { return }
        if deck.loop != nil { loop(nil); return }
        guard let a = loopInPoint else { loop(4); return }
        let b = app.quantize ? (analysis.grid?.nearestBeat(position) ?? position) : position
        guard b > a + 0.05 else { return }
        deck.setLoop(a...b)
        loopBeats = analysis.grid.map { $0.beat(at: b) - $0.beat(at: a) } ?? (b - a) * (analysis.bpm ?? 120) / 60
        loopInPoint = nil
    }

    func reloop() {
        guard isReady else { return }
        if deck.loop != nil { loop(nil); return }
        guard let l = lastLoop else { return }
        deck.setLoop(l.range)
        loopBeats = l.beats
        if !l.range.contains(position) { seek(l.range.lowerBound) }
    }

    /// A loop of `beats` from the beat nearest the playhead (or the given start); nil exits.
    func loop(_ beats: Double?) {
        guard let beats else {
            if let l = deck.loop { lastLoop = (l, loopBeats ?? 4) }
            deck.setLoop(nil)
            loopBeats = nil
            return
        }
        let start = analysis.grid.map { g in g.time(ofBeat: g.beat(at: position).rounded(.down)) } ?? position
        setLoop(start: start, beats: beats)
    }

    private func setLoop(start: Double, beats: Double) {
        let len: Double
        if let g = analysis.grid {
            len = g.time(ofBeat: g.beat(at: start) + beats) - start
        } else {
            len = beats * 60 / (analysis.bpm ?? 120)
        }
        deck.setLoop(start...(start + len))
        loopBeats = beats
    }

    func halveLoop() { if let b = loopBeats, b > 1.0 / 32 { reloop(b / 2) } }
    func doubleLoop() { if let b = loopBeats, b < 64 { reloop(b * 2) } }

    private func reloop(_ beats: Double) {
        guard let l = deck.loop else { return }
        setLoop(start: l.lowerBound, beats: beats)
    }

    /// Moves the beat grid by `ms` (the person's correction, saved with their cues).
    func nudgeGrid(ms: Double) {
        guard var g = analysis.grid else { return }
        g.offset = (g.offset + ms / 1000).clamped(-2, 2)
        analysis.grid = g
        saveCues()
    }

    func resetGrid() {
        guard var g = analysis.grid else { return }
        g.offset = 0
        analysis.grid = g
        saveCues()
    }

    // MARK: Track prep (DJ-6)

    /// Whether the grid is the person's (a tempo or downbeat they set, or a nudge).
    var gridIsCorrected: Bool { gridBPM != nil || gridDownbeat != nil || (analysis.grid?.offset ?? 0) != 0 }

    /// The track's own tempo by its grid (not the playing rate).
    var trackBPM: Double? { analysis.grid?.bpm(at: position) ?? analysis.bpm ?? track?.bpm }

    /// A steady tempo for the whole track, through the downbeat (theirs, or the analysed one, or
    /// the beat nearest the playhead).
    func setGridTempo(_ bpm: Double) {
        guard isReady else { return }
        let offset = analysis.grid?.offset ?? 0
        if gridDownbeat == nil {
            gridDownbeat = analysis.grid.map { $0.time(ofBar: 0) - offset } ?? position
        }
        gridBPM = ((bpm * 100).rounded() / 100).clamped(20, 300)
        rebuildGrid()
    }

    /// Bars count from here. With the person's tempo the grid runs exactly through the
    /// playhead; with the analysed beats, from the beat nearest it.
    func setDownbeat(at t: Double) {
        guard isReady else { return }
        let offset = analysis.grid?.offset ?? 0
        if gridBPM != nil || analysis.grid == nil {
            if analysis.grid == nil { gridBPM = analysis.bpm ?? track?.bpm ?? 120 }
            gridDownbeat = max(0, t - offset)
        } else if let g = analysis.grid {
            gridDownbeat = g.nearestBeat(t) - offset
        }
        rebuildGrid()
    }

    /// Tap tempo: the average of the last taps (a pause of two seconds starts again).
    func tap() {
        let now = Date()
        if let last = taps.last, now.timeIntervalSince(last) > 2 { taps = [] }
        taps.append(now)
        taps = Array(taps.suffix(9))
        guard taps.count >= 4, let first = taps.first, let last = taps.last else { return }
        let beat = last.timeIntervalSince(first) / Double(taps.count - 1)
        guard beat > 0.2, beat < 2 else { return }
        setGridTempo(60 / beat)
    }

    var tapCount: Int { taps.count }

    /// Back to the analysis: no tempo, downbeat or nudge of theirs.
    func resetGridToAnalysis() {
        gridBPM = nil
        gridDownbeat = nil
        taps = []
        analysis.grid = analysedGrid
        analysis.bpm = analysedGrid?.mainBPM ?? track?.bpm
        saveCues()
    }

    private func rebuildGrid() {
        let offset = analysis.grid?.offset ?? 0
        analysis.grid = BeatGrid.corrected(analysedGrid, bpm: gridBPM, downbeat: gridDownbeat, offset: offset)
        if let b = gridBPM { analysis.bpm = b }
        if syncOn { sync() }
        saveCues()
    }

    /// Names a hot cue (track prep).
    func renamePad(_ slot: Int, _ name: String) {
        guard var p = pads[slot] else { return }
        let n = String(name.prefix(60))
        p.name = n.isEmpty ? nil : n
        pads[slot] = p
        saveCues()
    }

    /// Moves a hot cue to the playhead (on the beat, with quantise on).
    func movePad(_ slot: Int) {
        guard isReady, var p = pads[slot] else { return }
        p.seconds = app.quantize ? (analysis.grid?.nearestBeat(position) ?? position) : position
        pads[slot] = p
        saveCues()
    }

    private func saveCues() {
        guard let t = track else { return }
        let cues: [DJCue] = pads.sorted { $0.key < $1.key }.map { slot, p in
            DJCue(slot: slot, ms: p.seconds * 1000, kind: p.loopBeats == nil ? .hot : .loop, lengthBeats: p.loopBeats, colour: nil, name: p.name)
        }
        let body = DJCues(cues: cues, gridOffsetMs: (analysis.grid?.offset ?? 0) * 1000, gridBpm: gridBPM,
                          gridDownbeatMs: gridDownbeat.map { $0 * 1000 }, fileChanged: nil)
        let app = self.app
        saveCuesTask?.cancel()
        saveCuesTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            do { try await app.saveCues(t.id, body) } catch { self?.app.message("Cues not saved: \(error.localizedDescription)") }
        }
    }

    /// The pads as a set keeps them (its own copy).
    var padsForSet: [Int: Pad] { pads }

    /// Where Autopilot would start mixing out of this track in the current mix style.
    var exitPoint: Double? {
        guard hasTrack, duration > 0 else { return nil }
        return TransitionPlanner.exitPoint(PlannerTrack(analysis: analysis, duration: duration), entry: entry, style: app.autopilot.style)
    }
}
