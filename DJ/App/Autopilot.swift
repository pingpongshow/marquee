import DJEngine
import Foundation
import MarqueeAPI
import MarqueeKit
import Observation

/// Fully AI mode (DJ-11), and playing sets as written or as a guide (DJ-8): keeps two or three
/// tracks planned ahead, downloads and analyses them early, plans each transition and performs
/// it to the beat. Re-plans on skip, ban, more or less energy, or a new request.
@MainActor @Observable
final class Autopilot {
    enum Source: Equatable {
        /// Picks tracks itself towards the goal.
        case goal
        /// Plays the open set: exactly as written, as a guide (you mix), or adapted (AI may change it).
        case set(SetPlay)
    }

    enum SetPlay: Equatable { case asWritten, guide, adapted }

    struct Planned: Identifiable, Equatable {
        let track: DJTrack
        var reasons: [String]
        var setIndex: Int?
        /// The key shift the server expects it to be played with (the transition decides).
        var keyShift = 0
        /// Chosen by the person (Play next), not by Autopilot.
        var chosen = false
        var id: Int64 { track.id }
        static func == (a: Planned, b: Planned) -> Bool { a.track.id == b.track.id && a.reasons == b.reasons && a.keyShift == b.keyShift }
    }

    /// How many tracks Autopilot keeps planned ahead.
    static let planned = 4

    @ObservationIgnored unowned let app: AppModel
    private(set) var running = false
    private(set) var source: Source = .goal
    private(set) var queue: [Planned] = []
    private(set) var preparedIDs: Set<Int64> = []
    @ObservationIgnored private var prepared: [Int64: PreparedTrack] = [:]
    @ObservationIgnored private var preparing: Set<Int64> = []
    private(set) var plan: TransitionPlan?
    private(set) var planStart: Int64?
    private(set) var planFrom = 0
    private(set) var planTo = 1
    /// Whether the scheduled plan could use stems, and the bars it was asked for (to plan it
    /// again once both tracks' stems are ready).
    @ObservationIgnored private var planHadStems = false
    @ObservationIgnored private var planBars: Int?
    /// Guide mode: the transition Autopilot suggests for you to mix (not scheduled), from deck
    /// `from` into `to`. Shown on the waveforms like a scheduled one.
    private(set) var suggested: (plan: TransitionPlan, from: Int, to: Int)?
    private(set) var thinking = false
    private(set) var status = ""
    /// The set's goal: an energy arc over time (from a preset or the AI service), and the
    /// rest of the goal (genres, tempo, era…).
    private(set) var arc: SetGoal?
    private(set) var baseGoal = DJGoal()
    private(set) var explanation: String?
    private(set) var startedAt: Date?
    private(set) var energyNudge: Double = 0
    private(set) var setIndex = 0
    private(set) var playedThisSet: [Int64] = []
    /// The songs played this set, so no other file of one comes back (a remaster, a compilation's copy).
    @ObservationIgnored private var playedSongs = SongSet()
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var filling = false
    /// Bumped by a re-plan: a suggestion asked for before it is dropped.
    @ObservationIgnored private var fillGeneration = 0
    /// Steering this set: tracks whose sound the person wants more, or less, of; and tracks
    /// turned down for now ("Something else", "Don't play this now"), not suggested again.
    private(set) var liked: [DJTrack] = []
    private(set) var avoided: [DJTrack] = []
    @ObservationIgnored private var declined: Set<Int64> = []

    /// Autopilot mixes between decks A and B; C and D stay yours.
    private var decks: [DeckModel] { Array(app.decks.prefix(2)) }
    private func partner(of d: DeckModel) -> DeckModel? { decks.first { $0.index != d.index } }

    init(app: AppModel) { self.app = app }

    /// The mix style in use: a playing set's own, or the app's.
    var style: MixStyle {
        if running, case .set = source, let m = MixStyle(rawValue: app.setModel.file.mixStyle ?? "") { return m }
        return app.mixStyle
    }

    // MARK: Control

    func start(_ source: Source = .goal) {
        self.source = source
        if !running { liked = []; avoided = []; declined = [] }
        running = true
        startedAt = startedAt ?? Date()
        if case .set = source {
            setIndex = 0
            queue = app.setModel.file.tracks.enumerated().compactMap { i, st in
                app.setModel.info[st.itemID].map { Planned(track: $0, reasons: st.notes.isEmpty ? [] : [st.notes], setIndex: i) }
            }
            if let g = app.setModel.file.goal { arc = g }
        }
        status = "Starting"
        step()
    }

    func stop() {
        running = false
        cancelPlan()
        suggested = nil
        status = ""
    }

    /// The mix was paused from `since` until now: the set's clock (its arc) waits with it.
    func waited(since: Date) {
        if let s = startedAt { startedAt = s.addingTimeInterval(Date().timeIntervalSince(max(since, s))) }
    }

    /// Take over: the decks stay exactly as they are; the person plays from here.
    func takeOver() {
        running = false
        status = ""
        app.aiMode = .assist
        app.workspace = .mix
    }

    func choosePreset(_ p: Preset) {
        arc = p.goal
        explanation = p.description
        baseGoal = DJGoal()
        replan()
    }

    /// "Tell the DJ…": the request goes to the server's language model, which turns it into
    /// goals; an energy arc and the rest.
    func tell(_ text: String) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        thinking = true
        defer { thinking = false }
        do {
            let minutes = Int((startedAt.map { Date().timeIntervalSince($0) } ?? 0) / 60)
            let p = try await app.session.plan(text, playedMinutes: minutes, set: playedThisSet)
            arc = SetGoal(arc: p.arc.map { .init(minute: $0.minute, energy: $0.energy) }, durationMinutes: p.durationMinutes,
                          explanation: p.explanation, genres: p.goal.genres ?? [])
            baseGoal = p.goal
            baseGoal.energy = nil
            explanation = p.explanation
            startedAt = Date()
            energyNudge = 0
            replan()
        } catch {
            app.message("The DJ didn't understand: \(error.localizedDescription)")
        }
    }

    /// The Music choice changed: plan what's next again.
    func musicChanged() { replan() }

    func moreEnergy() { energyNudge = (energyNudge + 0.1).clamped(-0.5, 0.5); replan() }
    func lessEnergy() { energyNudge = (energyNudge - 0.1).clamped(-0.5, 0.5); replan() }

    /// Mix into the next track now (on the next bar), or skip a planned one.
    func mixNow() {
        guard let live = liveDeck else { step(); return }
        if let start = planStart, start > app.engine.sampleTime.value + Int64(0.2 * app.engine.sampleRate) {
            cancelPlan()
        } else if planStart != nil {
            return // already mixing
        }
        if let t = live.track { app.history.skipped(t.id) }
        schedule(lead: 1, preferredBars: 8)
    }

    /// Never play this track again; if it's playing, mix out of it.
    func ban(_ id: Int64) {
        app.history.ban(id)
        if liveDeck?.track?.id == id {
            mixNow()
        } else if let i = queue.firstIndex(where: { $0.id == id }) {
            if i == 0 { cancelPlan() }
            queue.remove(at: i)
            fill()
        }
    }

    func remove(_ id: Int64) {
        guard !(queue.first?.id == id && firstLocked) else { app.message("That one is already mixing in."); return }
        if queue.first?.id == id { cancelPlan() }
        declined.insert(id)
        queue.removeAll { $0.id == id }
        fill()
    }

    // MARK: Steering

    /// The first planned track is past changing: its transition is under way or starts within 10 s.
    private var firstLocked: Bool {
        guard let s = planStart else { return false }
        return s <= app.engine.sampleTime.value + Int64(app.engine.sampleRate * 10)
    }

    /// Plays a track next (from the browser, or moved up from the list): after the transition
    /// already under way, if there is one.
    func playNext(_ t: DJTrack) {
        guard t.playable else { app.message("\(t.title): the DJ app can't play \(t.format) files."); return }
        guard liveDeck?.track?.id != t.id else { return }
        let old = queue.first { $0.id == t.id }
        if queue.first?.id == t.id { return }
        queue.removeAll { $0.id == t.id }
        let at = firstLocked ? min(1, queue.count) : 0
        if at == 0 { cancelPlan() }
        var p = old ?? Planned(track: t, reasons: ["You chose this"])
        p.chosen = true
        queue.insert(p, at: at)
        declined.remove(t.id)
        // Keep the list to its length: Autopilot's own last picks give way.
        while queue.count > Self.planned, let i = queue.lastIndex(where: { !$0.chosen }), i > at { queue.remove(at: i) }
        prepare(t)
        app.message("Next\(at == 1 ? " after this transition" : ""): \(t.title)")
    }

    /// Moves a planned track one place up (−1) or down (+1).
    func move(_ id: Int64, by delta: Int) {
        guard let i = queue.firstIndex(where: { $0.id == id }) else { return }
        let j = i + delta
        guard queue.indices.contains(j), !((i == 0 || j == 0) && firstLocked) else { return }
        if i == 0 || j == 0 { cancelPlan() }
        queue.swapAt(i, j)
        for p in queue.prefix(2) { prepare(p.track) }
    }

    /// Replaces a planned track, in its place, with another that follows on from the one before.
    func somethingElse(_ id: Int64) {
        guard let i = queue.firstIndex(where: { $0.id == id }), !(i == 0 && firstLocked) else { return }
        if i == 0 { cancelPlan() }
        declined.insert(id)
        let before = i > 0 ? queue[i - 1] : nil
        queue.remove(at: i)
        let gen = fillGeneration
        Task {
            let after = before?.track.id ?? liveDeck?.track?.id
            let shift = before?.keyShift ?? liveDeck?.keyShift ?? 0
            if let p = try? await suggestion(after: after, shift: shift, position: i), running, gen == fillGeneration, !taken(p.track) {
                queue.insert(p, at: min(i, queue.count))
                prepare(p.track)
            } else {
                fill()
            }
        }
    }

    /// More of this sound for the rest of the set (or less of it): the plan after what's
    /// already mixing is made again.
    func moreLike(_ t: DJTrack) {
        avoided.removeAll { $0.id == t.id }
        if !liked.contains(where: { $0.id == t.id }) { liked.append(t) }
        replan()
    }

    func lessLike(_ t: DJTrack) {
        liked.removeAll { $0.id == t.id }
        if !avoided.contains(where: { $0.id == t.id }) { avoided.append(t) }
        if queue.contains(where: { $0.id == t.id }) { declined.insert(t.id) }
        replan()
    }

    func forgetTaste(_ id: Int64) {
        liked.removeAll { $0.id == id }
        avoided.removeAll { $0.id == id }
        replan()
    }

    /// The goal changed: keep what's already mixing, plan the rest again.
    private func replan() {
        guard running else { return }
        if case .set(.asWritten) = source { return }
        if case .set(.guide) = source { return }
        let keep = firstLocked ? queue.first : nil
        if keep == nil { cancelPlan() }
        // What the person chose stays; Autopilot's own picks are made again.
        queue = (keep.map { [$0] } ?? []) + queue.dropFirst(keep == nil ? 0 : 1).filter(\.chosen)
        // A suggestion still on its way was asked for the old plan: it's dropped when it comes.
        fillGeneration += 1
        filling = false
        fill()
    }

    private func cancelPlan() {
        if planStart != nil {
            app.engine.decks[planTo].cancelSchedule()
            app.engine.decks[planFrom].cancelSchedule()
            app.engine.clearAutomation()
            app.engine.channels[planFrom].volume.value = 1
            app.engine.channels[planFrom].low.value = 0
            app.engine.channels[planFrom].filter.value = 0
            app.engine.channels[planFrom].echoSend.value = 0
            // A stem plan set the incoming deck's stems to their starting levels.
            for c in [planFrom, planTo] where app.decks.indices.contains(c) { app.decks[c].stemLevels = [1, 1, 1, 1] }
        }
        plan = nil
        planStart = nil
    }

    // MARK: The loop

    func tick() {
        guard running else { return }
        if app.mixPaused {
            status = "Paused"
            return
        }
        ticks += 1
        if ticks % 15 == 0 { step() }
        // A suggested transition is gone once its mix is over.
        if let s = suggested, app.decks.indices.contains(s.from) {
            let d = app.decks[s.from]
            if !d.hasTrack || d.position > s.plan.outStart + s.plan.length * d.deck.rate.value + 1 { suggested = nil }
        }
    }

    func trackEnded(_ d: DeckModel) {
        guard running else { return }
        if planStart == nil { startNext(on: partner(of: d) ?? d) }
    }

    private var liveDeck: DeckModel? { decks.filter(\.playing).max { $0.volume < $1.volume } }

    private func step() {
        guard running else { return }
        let now = app.engine.sampleTime.value
        // A transition finished: the outgoing deck has stopped.
        if let start = planStart, now > start, !app.engine.decks[planFrom].isPlayingNow {
            finishTransition()
        }
        fill()
        for p in queue.prefix(2) { prepare(p.track) }
        guard let live = liveDeck else {
            if planStart == nil, let first = queue.first, prepared[first.id] != nil { startNext(on: app.decks[0]) }
            status = queue.isEmpty ? "Choosing the first track" : "Getting the first track ready"
            return
        }
        if planStart == nil {
            if case .set(.guide) = source {
                guideNext(after: live)
            } else {
                schedule(lead: 4, preferredBars: nil)
            }
        } else if !planHadStems, !firstLocked, let next = queue.first, stemsReady(live, next.id) {
            // Planned before the stems were ready: plan it again with them.
            let bars = planBars
            cancelPlan()
            schedule(lead: 4, preferredBars: bars)
        }
        updateStatus(live)
    }

    private func updateStatus(_ live: DeckModel) {
        if let start = planStart, let p = plan {
            let wait = Double(start - app.engine.sampleTime.value) / app.engine.sampleRate
            status = wait > 0 ? "Mixing in \(formatTime(wait)): \(p.reason)" : "Mixing: \(p.reason)"
        } else if let next = queue.first {
            status = prepared[next.id] == nil ? "Getting \(next.track.title) ready" : "Next: \(next.track.title)"
        } else {
            status = "Choosing what's next"
        }
    }

    /// Starts the first queued track on a deck, from its mix-in point.
    private func startNext(on d: DeckModel) {
        guard let first = queue.first, let p = prepared[first.id] else { return }
        let start = p.analysis.cuePoints["mix_in"] ?? 0
        d.load(prepared: p, at: start)
        d.volume = 1; d.low = 0; d.mid = 0; d.high = 0; d.filter = 0
        app.crossfader = 0
        if let o = partner(of: d) { o.volume = 0 }
        d.play()
        played(first)
        queue.removeFirst()
    }

    private func played(_ p: Planned) {
        playedThisSet.append(p.id)
        playedSongs.insert(Self.song(p.track), recording: p.track.musicBrainzId)
        app.history.played(p.id)
        app.nowAudible(p.track)
        if let i = p.setIndex { setIndex = i }
    }

    /// Whether stem moves can be planned: the playing track and the next both have stems.
    private func stemsReady(_ live: DeckModel, _ next: Int64) -> Bool {
        app.stems.isOn && live.hasStems && app.stems.state(next) == .ready
    }

    /// Plans and schedules the transition from the live deck into the next track.
    private func schedule(lead: Double, preferredBars: Int?) {
        guard let live = liveDeck, let a = live.track, let next = queue.first, let p = prepared[next.id] else { return }
        guard let incoming = partner(of: live), !incoming.playing else { return }
        var bars = preferredBars
        var moves: Set<TransitionPlan.Move>?
        var t: SetTransition?
        if case .set = source, let si = next.setIndex, si > 0 {
            t = app.setModel.file.transitions[safe: si - 1]
            bars = bars ?? t?.bars
            moves = t?.moveSet
        }
        let out = PlannerTrack(analysis: live.analysis, duration: live.duration)
        let inn = PlannerTrack(analysis: p.analysis, duration: p.audio.duration)
        // Stem moves only when both tracks have their stems (DJ-10).
        let stems = stemsReady(live, next.id)
        guard var tp = TransitionPlanner.plan(outgoing: out, at: live.position, rate: live.deck.rate.value, incoming: inn, lead: lead, bars: bars,
                                                    style: style, entry: live.entry, stems: stems) else {
            return
        }
        if let moves, !moves.isEmpty {
            tp.moves = moves
            if !stems && moves.contains(where: \.needsStems) {
                // Written with stems that aren't ready: the EQ bass swap instead.
                tp.moves.subtract([.stems, .vocalSwap])
                tp.moves.insert(tp.bars >= 8 ? .bassSwap : .blend)
            }
        }
        if preferredBars == nil, let o = t?.outStart, o > live.position + 2 { tp.outStart = o }
        if let i = t?.inStart { tp.inStart = i }
        incoming.load(prepared: p, at: tp.inStart)
        incoming.low = 0; incoming.mid = 0; incoming.high = 0; incoming.filter = 0
        // Harmonic mixing: a semitone up or down when that makes the keys mix (not for a set
        // played exactly as written).
        if app.keyShifting, source != .set(.asWritten), let outKey = live.key, let inKey = incoming.baseKey,
           let s = Camelot.shift(toMix: inKey, with: outKey, limit: 1) {
            incoming.keyShift = s
        }
        guard let start = app.engine.perform(tp, from: live.index, to: incoming.index) else { return }
        plan = tp
        planStart = start
        planHadStems = stems
        planBars = preferredBars
        planFrom = live.index
        planTo = incoming.index
        _ = a
    }

    /// Guide mode: the next set track goes on the idle deck at its mix-in, and you mix.
    private func guideNext(after live: DeckModel) {
        guard let next = queue.first, let p = prepared[next.id],
              let incoming = partner(of: live), !incoming.playing,
              incoming.track?.id != next.id else { return }
        incoming.load(prepared: p, at: p.analysis.cuePoints["mix_in"] ?? 0)
        let out = PlannerTrack(analysis: live.analysis, duration: live.duration)
        if let tp = TransitionPlanner.plan(outgoing: out, at: live.position, rate: live.deck.rate.value,
                                           incoming: PlannerTrack(analysis: p.analysis, duration: p.audio.duration),
                                           style: style, entry: live.entry) {
            app.message("Next: \(next.track.title). Mix in at \(formatTime(tp.outStart)) on deck \(live.name): \(tp.reason).")
            suggested = (tp, live.index, incoming.index)
        }
        played(next)
        queue.removeFirst()
    }

    private func finishTransition() {
        if let next = queue.first { played(next); queue.removeFirst() }
        let out = app.decks[planFrom]
        out.volume = 1; out.low = 0; out.filter = 0
        app.engine.channels[planFrom].echoSend.value = 0
        plan = nil
        planStart = nil
    }

    // MARK: Choosing tracks

    static func song(_ t: DJTrack) -> SongKey { SongKey(title: t.title, artist: t.artist) }

    /// Whether a track is, or is another file of, a song played this set, planned or on a deck.
    private func taken(_ t: DJTrack) -> Bool {
        var songs = playedSongs
        for p in queue { songs.insert(Self.song(p.track), recording: p.track.musicBrainzId) }
        for d in app.decks { if let x = d.track { songs.insert(Self.song(x), recording: x.musicBrainzId) } }
        return playedThisSet.contains(t.id) || declined.contains(t.id) || queue.contains { $0.id == t.id } || app.decks.contains { $0.track?.id == t.id }
            || songs.contains(Self.song(t), recording: t.musicBrainzId)
    }

    /// The next track after `after` (played `shift` semitones off its key), for place `position`
    /// in the plan: the goal at that time, the set so far and what the person steered.
    private func suggestion(after: Int64?, shift: Int, position: Int) async throws -> Planned? {
        var goal = baseGoal
        app.applyMusic(&goal)
        let minutesAhead = (startedAt.map { Date().timeIntervalSince($0) } ?? 0) / 60 + Double(position + 1) * 4
        if let arc {
            goal.energy = (arc.energy(at: minutesAhead) + energyNudge).clamped(0, 1)
        } else if energyNudge != 0, let e = liveDeck?.track?.energy {
            goal.energy = (e + energyNudge).clamped(0, 1)
        }
        let exclude = playedThisSet + queue.map(\.id) + app.decks.compactMap { $0.track?.id } + Array(declined)
        let s = try await app.session.suggest(current: after, set: exclude, recent: app.history.recent, banned: app.history.banned, goal: goal, count: 8,
                                              like: liked.map(\.id), avoid: avoided.map(\.id), keyShift: app.keyShifting, currentShift: shift)
        guard let pick = s.first(where: { $0.track.playable && !taken($0.track) }) else { return nil }
        return Planned(track: pick.track, reasons: pick.reasons, keyShift: pick.keyShift ?? 0)
    }

    /// Keeps four tracks planned, one suggestion at a time. (Two asked at once, from the same
    /// set so far, could both come back with the same track: it then played twice.) Each pick
    /// is checked against the set as it is when the suggestion arrives.
    private func fill() {
        guard running, !filling, queue.count < Self.planned else { return }
        if case .set(.asWritten) = source { return }
        if case .set(.guide) = source { return }
        filling = true
        let gen = fillGeneration
        Task {
            defer { if gen == fillGeneration { filling = false } }
            while running, gen == fillGeneration, queue.count < Self.planned {
                let after = queue.last?.track.id ?? liveDeck?.track?.id
                let shift = queue.last?.keyShift ?? liveDeck?.keyShift ?? 0
                do {
                    let p = try await suggestion(after: after, shift: shift, position: queue.count)
                    guard running, gen == fillGeneration else { return }
                    guard let p, !taken(p.track) else {
                        if queue.isEmpty { status = "Nothing left that fits the goal" }
                        return
                    }
                    queue.append(p)
                    prepare(p.track)
                } catch {
                    status = "Server unreachable: playing on with what's downloaded"
                    return
                }
            }
        }
    }

    private func prepare(_ t: DJTrack) {
        guard prepared[t.id] == nil, !preparing.contains(t.id) else { return }
        preparing.insert(t.id)
        Task {
            defer { preparing.remove(t.id) }
            do {
                let p = try await app.prepare(t)
                prepared[t.id] = p
                preparedIDs.insert(t.id)
                app.stems.prepare(p.track, audio: p.audio, order: queue.firstIndex { $0.id == t.id } ?? queue.count)
                // Keep memory in check: only what's queued or on a deck.
                let keep = Set(queue.map(\.id) + app.decks.compactMap { $0.track?.id })
                for k in prepared.keys where !keep.contains(k) { prepared[k] = nil; preparedIDs.remove(k) }
            } catch {
                app.message("\(t.title): \(error.localizedDescription)")
                queue.removeAll { $0.id == t.id }
                fill()
            }
        }
    }

    /// Writes a whole set from a goal, for editing, saving and playing later. With a starting
    /// track the set opens with it and each next track follows on from the one before; with no
    /// shape or request it keeps the starting track's energy.
    func buildSet(minutes: Int, preset: Preset?, request: String?, from seed: DJTrack? = nil, style: MixStyle? = nil) async {
        let style = style ?? app.mixStyle
        func played(_ t: DJTrack) -> Double { max(45, style.playLength.map { min($0 + 15, t.durationSeconds - 45) } ?? (t.durationSeconds - 45)) }
        thinking = true
        defer { thinking = false }
        let seed = seed?.playable == true ? seed : nil
        let request = request?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let gentle: [SetGoal.ArcPoint] = [.init(minute: 0, energy: 0.45), .init(minute: minutes / 2, energy: 0.75), .init(minute: minutes, energy: 0.55)]
        var goal: SetGoal
        if let preset {
            goal = preset.goal
            goal.durationMinutes = minutes
            goal.arc = goal.arc.map { .init(minute: $0.minute * minutes / max(1, preset.goal.durationMinutes), energy: $0.energy) }
        } else if let seed {
            let e = seed.energy ?? 0.5
            goal = SetGoal(arc: [.init(minute: 0, energy: e), .init(minute: minutes, energy: e)], durationMinutes: minutes,
                           explanation: "Follows on from \(seed.title), keeping its energy.")
        } else {
            goal = SetGoal(arc: gentle, durationMinutes: minutes, explanation: "")
        }
        var base = DJGoal()
        if !request.isEmpty {
            do {
                let text = seed.map { "Starting from \($0.artist) – \($0.title): \(request)" } ?? request
                let p = try await app.session.plan(text, playedMinutes: 0, set: seed.map { [$0.id] } ?? [])
                goal = SetGoal(arc: p.arc.map { .init(minute: $0.minute, energy: $0.energy) }, durationMinutes: p.durationMinutes,
                               explanation: p.explanation, genres: p.goal.genres ?? [])
                base = p.goal
                base.energy = nil
            } catch {
                app.message("The DJ didn't understand: \(error.localizedDescription). \(seed == nil ? "Using a gentle arc instead." : "Keeping the track's energy instead.")")
            }
        }
        var tracks: [DJTrack] = seed.map { [$0] } ?? []
        var songs = SongSet()
        if let seed { songs.insert(Self.song(seed), recording: seed.musicBrainzId) }
        var elapsed = seed.map(played) ?? 0
        var current = seed?.id
        while elapsed < Double(goal.durationMinutes) * 60, tracks.count < 200 {
            var g = base
            app.applyMusic(&g)
            g.energy = goal.energy(at: elapsed / 60)
            guard let s = try? await app.session.suggest(current: current, set: tracks.map(\.id), recent: app.history.recent,
                                                         banned: app.history.banned, goal: g, count: 6),
                  let pick = s.first(where: { $0.track.playable && !songs.contains(Self.song($0.track), recording: $0.track.musicBrainzId) }) else { break }
            tracks.append(pick.track)
            songs.insert(Self.song(pick.track), recording: pick.track.musicBrainzId)
            current = pick.track.id
            elapsed += played(pick.track)
        }
        guard tracks.count > (seed == nil ? 0 : 1) else {
            app.message(seed == nil ? "No tracks fit that goal." : "No tracks follow on from \(seed!.title) yet: try again once more of the library is analysed.")
            return
        }
        guard app.setModel.new() else { return }
        let name = !request.isEmpty ? String(request.prefix(60)) : seed.map { "From \($0.title)" } ?? preset?.name ?? "AI set"
        app.setModel.rename(name)
        app.setModel.add(tracks)
        app.setModel.setGoal(goal)
        app.setModel.setMixStyle(style)
        app.workspace = .set
        app.message("A \(tracks.count)-track set: edit it, save it, play it.")
    }
}

/// Set goal presets.
enum Preset: String, CaseIterable, Identifiable {
    case warmUp, peakTime, coolDown, allNight
    var id: String { rawValue }
    var name: String {
        switch self {
        case .warmUp: "Warm-up"
        case .peakTime: "Peak time"
        case .coolDown: "Cool-down"
        case .allNight: "All night"
        }
    }

    var description: String {
        switch self {
        case .warmUp: "Starts low and rises slowly over an hour."
        case .peakTime: "Stays high: big tracks, steady energy."
        case .coolDown: "Brings the energy down gently."
        case .allNight: "A long arc: warm up, peak around the middle, then ease off."
        }
    }

    var goal: SetGoal {
        switch self {
        case .warmUp: SetGoal(arc: [.init(minute: 0, energy: 0.3), .init(minute: 60, energy: 0.6)], durationMinutes: 60, explanation: description)
        case .peakTime: SetGoal(arc: [.init(minute: 0, energy: 0.78), .init(minute: 60, energy: 0.9)], durationMinutes: 60, explanation: description)
        case .coolDown: SetGoal(arc: [.init(minute: 0, energy: 0.7), .init(minute: 45, energy: 0.3)], durationMinutes: 45, explanation: description)
        case .allNight: SetGoal(arc: [.init(minute: 0, energy: 0.35), .init(minute: 90, energy: 0.65), .init(minute: 150, energy: 0.9),
                                      .init(minute: 210, energy: 0.8), .init(minute: 240, energy: 0.5)], durationMinutes: 240, explanation: description)
        }
    }
}

extension Deck {
    var isPlayingNow: Bool { isPlaying.value != 0 || scheduledStart != nil }
}
