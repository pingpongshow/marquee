import AppKit
import DJEngine
import Foundation
import MarqueeAPI
import MarqueeKit
import Observation

enum Workspace: String, CaseIterable, Identifiable {
    case mix, set, autopilot, prep, library
    var id: String { rawValue }
    var name: String { ["mix": "Mix", "set": "Set", "autopilot": "Autopilot", "prep": "Prep", "library": "Library"][rawValue]! }
}

enum AIMode: String, CaseIterable, Identifiable {
    case off, assist, autopilot
    var id: String { rawValue }
    var name: String { ["off": "Off", "assist": "Assist", "autopilot": "Autopilot"][rawValue]! }
}

/// A track downloaded, decoded and analysed, ready to go on a deck.
struct PreparedTrack {
    let track: DJTrack
    let detail: DJDetail?
    let audio: TrackAudio
    let waveform: Waveform
    var analysis: TrackAnalysis { detail?.analysis ?? track.roughAnalysis }
}

/// Everything the window shows.
@MainActor @Observable
final class AppModel {
    let session = AppSession()
    let discovery = ServerDiscovery()
    let engine = MixEngine(decks: 4)
    /// All four decks; `decks` are those in use (two, or four: DJ-13).
    private(set) var allDecks: [DeckModel] = []
    var decks: [DeckModel] { Array(allDecks.prefix(deckCount)) }
    /// Two decks or four. Going back to two stops and empties C and D.
    var deckCount = UserDefaults.standard.integer(forKey: "deckCount") == 4 ? 4 : 2 {
        didSet {
            UserDefaults.standard.set(deckCount, forKey: "deckCount")
            if deckCount == 2 { for d in allDecks.dropFirst(2) where d.hasTrack { d.pause(); d.eject() } }
        }
    }
    let library: LibraryModel
    /// The music on this Mac (DJ-5): used with or without a Marquee server.
    let local = LocalLibrary()
    let history = PlayHistory()
    private(set) var setModel: SetModel!
    private(set) var autopilot: Autopilot!
    private(set) var midi: MIDIController!
    /// Stems separated on this Mac (DJ-10).
    private(set) var stems: StemsModel!
    /// The sampler's pads (DJ-5).
    private(set) var sampler: SamplerModel!

    var workspace: Workspace = .mix {
        didSet { if workspace != .mix && performance { performance = false } }
    }
    /// The deck track prep works on (DJ-6).
    var prepDeck = 0
    var aiMode: AIMode = .off {
        didSet {
            if aiMode == .autopilot { autopilot.start() } else if oldValue == .autopilot { autopilot.stop() }
            if aiMode != .off { refreshSuggestions() }
        }
    }

    private(set) var status: DJStatus?
    private(set) var statusError: String?
    private(set) var suggestions: [DJSuggestion] = []
    private(set) var suggesting = false
    /// Goal for suggestions in Assist (energy direction).
    var assistDirection: DJGoal.DirectionPayload = .steady { didSet { refreshSuggestions() } }

    private(set) var messages: [String] = []
    private(set) var outputs: [OutputDevice] = []
    private(set) var output: OutputDevice?
    private(set) var engineRunning = false
    private(set) var recordingStarted: Date?
    @ObservationIgnored private var recordingURL: URL?
    @ObservationIgnored private var tracklist: [(Double, String)] = []
    var browserLarge = false
    /// The performance layout (DJ-5): full screen, the waveforms large and in high contrast, the
    /// decks and mixer below, the browser only while Tab holds it open.
    var performance = false {
        didSet {
            guard performance != oldValue else { return }
            if performance { workspace = .mix; browserLarge = false }
            setFullScreen(performance)
        }
    }
    /// Whether the performance layout put the window in full screen (so leaving it does too).
    @ObservationIgnored private var enteredFullScreen = false

    private func setFullScreen(_ on: Bool) {
        guard let w = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" && $0.isVisible })
            ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else { return }
        let isFull = w.styleMask.contains(.fullScreen)
        if on && !isFull {
            enteredFullScreen = true
            w.toggleFullScreen(nil)
        } else if !on && isFull && enteredFullScreen {
            enteredFullScreen = false
            w.toggleFullScreen(nil)
        }
    }
    /// The Build with AI sheet, and the track it starts from (nil: AI picks the first).
    var buildingSet = false
    var buildSeed: DJTrack?

    func buildSet(from t: DJTrack?) {
        buildSeed = t?.playable == true ? t : nil
        buildingSet = true
    }

    // Settings.
    var quantize = UserDefaults.standard.object(forKey: "quantize") as? Bool ?? true { didSet { UserDefaults.standard.set(quantize, forKey: "quantize") } }
    var quantizeBars = UserDefaults.standard.bool(forKey: "quantizeBars") { didSet { UserDefaults.standard.set(quantizeBars, forKey: "quantizeBars") } }
    var waveformStyle = WaveformStyle(rawValue: UserDefaults.standard.string(forKey: "waveformStyle") ?? "") ?? .threeBand {
        didSet { UserDefaults.standard.set(waveformStyle.rawValue, forKey: "waveformStyle") }
    }
    var waveformZoom = UserDefaults.standard.object(forKey: "waveformZoom") as? Double ?? 10 { didSet { UserDefaults.standard.set(waveformZoom, forKey: "waveformZoom") } }
    var recordingFormat = MixEngine.RecordingFormat(rawValue: UserDefaults.standard.string(forKey: "recordingFormat") ?? "") ?? .wav {
        didSet { UserDefaults.standard.set(recordingFormat.rawValue, forKey: "recordingFormat") }
    }
    var largerText = UserDefaults.standard.bool(forKey: "largerText") { didSet { UserDefaults.standard.set(largerText, forKey: "largerText") } }
    /// Autopilot may play a track a semitone higher or lower so its key mixes (on by default).
    var keyShifting = UserDefaults.standard.object(forKey: "keyShifting") as? Bool ?? true {
        didSet { UserDefaults.standard.set(keyShifting, forKey: "keyShifting"); autopilot.musicChanged() }
    }
    var crossfaderSharp = UserDefaults.standard.bool(forKey: "crossfaderSharp") {
        didSet { UserDefaults.standard.set(crossfaderSharp, forKey: "crossfaderSharp"); engine.crossfaderCurve.value = crossfaderSharp ? 1 : 0 }
    }
    /// How much of each track Autopilot plays (a set's own style wins while it plays).
    var mixStyle = MixStyle(rawValue: UserDefaults.standard.string(forKey: "mixStyle") ?? "") ?? .full {
        didSet { UserDefaults.standard.set(mixStyle.rawValue, forKey: "mixStyle") }
    }
    /// Mashups in Autopilot (DJ-10): at transitions, or within tracks as well (a set's own
    /// choice wins while it plays).
    var mashups = MashupMode(rawValue: UserDefaults.standard.string(forKey: "mashups") ?? "") ?? .off {
        didSet { UserDefaults.standard.set(mashups.rawValue, forKey: "mashups"); autopilot.musicChanged() }
    }
    // What the AI plays (genre families and genres; empty: all music), only or preferred.
    var musicFamilies: [GenreFamily] = (UserDefaults.standard.stringArray(forKey: "musicFamilies") ?? []).compactMap(GenreFamily.init(rawValue:)) {
        didSet { UserDefaults.standard.set(musicFamilies.map(\.rawValue), forKey: "musicFamilies"); musicChanged() }
    }
    var musicGenres: [String] = UserDefaults.standard.stringArray(forKey: "musicGenres") ?? [] {
        didSet { UserDefaults.standard.set(musicGenres, forKey: "musicGenres"); musicChanged() }
    }
    var genresOnly = UserDefaults.standard.object(forKey: "genresOnly") as? Bool ?? true {
        didSet { UserDefaults.standard.set(genresOnly, forKey: "genresOnly"); musicChanged() }
    }
    /// The library's genres (for the Music choice); nil until loaded or on older servers.
    private(set) var genres: DJGenres?
    private(set) var genresLoaded = false

    var allMusic: Bool { musicFamilies.isEmpty && musicGenres.isEmpty }

    /// "All music", "Electronic", "Electronic, Pop", "Deep House +2"…
    var musicSummary: String {
        if allMusic { return "All music" }
        let names = musicFamilies.map(\.name) + musicGenres
        let head = names.prefix(2).joined(separator: ", ")
        return (names.count > 2 ? "\(head) +\(names.count - 2)" : head) + (genresOnly ? "" : " (preferred)")
    }

    /// Adds the Music choice to a goal; with all music, the goal's own genres (from a request) stay.
    func applyMusic(_ g: inout DJGoal) {
        guard !allMusic else { return }
        g.families = musicFamilies.isEmpty ? nil : musicFamilies
        g.genres = musicGenres.isEmpty ? nil : musicGenres
        g.genresOnly = genresOnly
    }

    func loadGenres() async {
        genres = await libraryGenres()
        genresLoaded = true
    }

    private func musicChanged() {
        if aiMode != .off { refreshSuggestions() }
        autopilot?.musicChanged()
    }

    var shownTips = UserDefaults.standard.bool(forKey: "shownTips") { didSet { UserDefaults.standard.set(shownTips, forKey: "shownTips") } }

    var crossfader: Double = 0 { didSet { engine.crossfader.value = crossfader } }
    var master: Double = 0.85 { didSet { engine.master.value = master } }
    var cueMix: Double = 0.3 { didSet { engine.cueMix.value = cueMix } }
    var headphones: Double = 0.8 { didSet { engine.headphones.value = headphones } }
    private(set) var masterLevel: Double = 0
    private(set) var clipping = false
    private(set) var cpu: Double = 0
    private(set) var dropouts: Int64 = 0

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    @ObservationIgnored private var suggestTask: Task<Void, Never>?
    @ObservationIgnored private var localChangeTask: Task<Void, Never>?

    init() {
        library = LibraryModel()
        allDecks = (0..<4).map { DeckModel(index: $0, app: self) }
        setModel = SetModel(app: self)
        autopilot = Autopilot(app: self)
        midi = MIDIController(app: self)
        stems = StemsModel(app: self)
        sampler = SamplerModel(app: self)
        library.app = self
        engine.crossfaderCurve.value = crossfaderSharp ? 1 : 0
        reloadOutputs()
        AudioDevices.observe { Task { @MainActor in self.reloadOutputs() } }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { _ in
            MainActor.assumeIsolated { self.tick() }
        }
        session.onUserChange = { [weak self] in self?.signedOutOrChanged() }
        discovery.start()
        local.onChange = { [weak self] in self?.localChanged() }
        if local.enabled { Task { await self.localReady() } }
    }

    // MARK: Fills (DJ-9)

    private struct FillKey: Hashable { let id: Int64; let grid: BeatGrid; let drums: Bool }
    @ObservationIgnored private var fillCache: [FillKey: [Span]] = [:]

    /// A track's drum fills and rolls, for cutting it on the one: heard in its drum stem once
    /// that's made, else in its audio (a few milliseconds, then kept for its grid).
    func fills(_ id: Int64?, _ a: TrackAnalysis, audio: TrackAudio?) -> [Span] {
        guard let id, let g = a.grid, !a.estimated else { return [] }
        let drums = stems.audio(id)
        let key = FillKey(id: id, grid: g, drums: drums != nil)
        if let f = fillCache[key] { return f }
        let starts = a.sections.map(\.start)
        let f: [Span]
        if let drums, let audio, drums.frames == audio.frames {
            f = drums.fills(grid: g, sections: starts)
        } else if let audio {
            f = Fills.find(in: audio, grid: g, sections: starts)
        } else {
            return []
        }
        if fillCache.count > 48 { fillCache.removeAll() }
        fillCache[key] = f
        return f
    }

    /// The library on this Mac is in use: the app can start without a server.
    func useLocalLibrary() {
        local.enabled = true
        Task { await localReady() }
    }

    func localReady() async {
        guard local.enabled else { return }
        startEngineIfNeeded()
        if !serverReady { library.source = .mac }
        await library.reload()
        await loadGenres()
    }

    /// Tracks found or analysed on this Mac: the browser and genres follow (a moment later,
    /// while a scan or analysis keeps changing them).
    private func localChanged() {
        // At most every 1.5 s, but surely: a scan or an analysis changes the library every moment.
        guard localChangeTask == nil else { return }
        localChangeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self else { return }
            self.localChangeTask = nil
            if self.library.showsMac { await self.library.refresh() }
            self.genres = await self.libraryGenres()
        }
    }

    // MARK: Server

    enum Phase { case signIn, connecting, blocked(String), ready }

    /// With music on this Mac the app is ready whatever the server says (its music joins in
    /// once it can be used).
    var phase: Phase {
        if local.enabled { return .ready }
        switch session.state {
        case .noServer, .signedOut: return .signIn
        case .connecting: return .connecting
        case .signedIn:
            guard let status else { return statusError.map { .blocked($0) } ?? .connecting }
            if let why = serverBlockedReason { return .blocked(why) }
            return .ready
        }
    }

    /// Why the server's music can't be used, if it can't.
    var serverBlockedReason: String? {
        switch status?.error {
        case .djDisabled?: "The DJ app isn't turned on for this server. An admin can turn it on in Marquee's Settings → Music → DJ app."
        case .djNotAllowed?: "You don't have permission to use the DJ app on this server. An admin can allow it in Marquee's Settings → Users."
        default: nil
        }
    }

    /// Checks /dj/status (when signed in), then now and then.
    func refreshStatus() async {
        guard session.state == .signedIn else { return }
        do {
            let wasReady = serverReady
            status = try await session.djStatus()
            statusError = nil
            if serverReady {
                startEngineIfNeeded()
                if !wasReady {
                    // The server's music joins this Mac's: show it, and count its genres in.
                    if library.source == .mac && !library.cameFromPerson { library.source = .library }
                    await library.reloadPlaylists()
                    await loadGenres()
                }
                if library.tracks.isEmpty { await library.reload() }
                if !genresLoaded { await loadGenres() }
            }
        } catch {
            statusError = error is DJError ? error.localizedDescription : "Couldn't reach \(session.server?.name ?? "the server"): \(error.localizedDescription)"
        }
    }

    func watchStatus() {
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshStatus()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func signedOutOrChanged() {
        status = nil
        guard local.enabled else {
            for d in decks { d.eject() }
            genres = nil
            genresLoaded = false
            library.clear()
            autopilot.stop()
            aiMode = .off
            return
        }
        // This Mac's music carries on: only the server's tracks go.
        for d in decks where d.track.map({ !Self.isLocal($0.id) }) ?? false { d.eject() }
        library.clear()
        library.source = .mac
        Task { await library.reload(); await loadGenres() }
    }

    // MARK: Engine

    private func startEngineIfNeeded() {
        guard !engineRunning else { return }
        do {
            if let uid = UserDefaults.standard.string(forKey: "outputUID"), let d = outputs.first(where: { $0.uid == uid }) {
                try engine.setOutput(d.id)
            } else {
                try engine.start()
            }
            engineRunning = true
            updateOutput()
        } catch {
            message("Audio couldn't start: \(error.localizedDescription)")
        }
    }

    func reloadOutputs() {
        outputs = AudioDevices.outputs()
        updateOutput()
    }

    func choose(output d: OutputDevice?) {
        do {
            try engine.setOutput(d?.id)
            UserDefaults.standard.set(d?.uid, forKey: "outputUID")
            engineRunning = true
            updateOutput()
        } catch {
            message("Couldn't switch to \(d?.name ?? "the default output"): \(error.localizedDescription)")
        }
    }

    private func updateOutput() {
        let id = engine.outputDevice
        output = outputs.first { $0.id == id } ?? AudioDevices.device(id)
        if let o = output, o.isDelayed {
            message("\(o.name) adds about \(o.transport == .airPlay ? "2 s" : String(format: "%.1f s", max(o.latency, 0.2))) of delay: fine for AI mode and listening; for mixing by ear use a wired output or an audio interface.")
        }
    }

    private func tick() {
        for d in decks { d.tick() }
        sampler.tick()
        let ml = engine.masterPeak.value
        if abs(ml - masterLevel) > 0.01 { masterLevel = ml }
        if engine.clipped.value != 0 {
            engine.clipped.value = 0
            clipping = true
            Task { try? await Task.sleep(for: .seconds(1)); clipping = false }
        }
        if abs(engine.crossfader.value - crossfader) > 0.002 { crossfader = engine.crossfader.value }
        let c = engine.load.value
        if abs(c - cpu) > 0.02 { cpu = c }
        let dr = engine.dropouts.value
        if dr != dropouts { dropouts = dr }
        autopilot.tick()
        midi.tick()
    }

    // MARK: Events from decks

    func deckLoaded(_ d: DeckModel) {
        stems.want(d)
        if aiMode != .off { refreshSuggestions() }
        if let t = d.track, recordingStarted != nil, d.playing || decks.allSatisfy({ !$0.playing }) {
            addToTracklist(t)
        }
    }

    func trackEnded(on d: DeckModel) {
        if aiMode == .autopilot { autopilot.trackEnded(d) }
    }

    /// Called when a deck starts being heard (for the recording's tracklist).
    func nowAudible(_ t: DJTrack) { if recordingStarted != nil { addToTracklist(t) } }

    // MARK: Suggestions (DJ-9)

    /// The deck you'd mix out of: the one playing loudest.
    var liveDeck: DeckModel? {
        decks.filter { $0.playing }.max { $0.volume < $1.volume } ?? decks.first { $0.hasTrack }
    }

    /// Whether a track's vocals could go over the playing deck's music (DJ-10): tempos within
    /// 6 %, and keys that fit within two semitones.
    func canMashup(_ t: DJTrack) -> Bool {
        guard stems.isOn, let live = liveDeck, live.playing, live.track?.id != t.id, let theirs = live.bpm, let mine = t.bpm,
              let r = Sync.rate(leaderBPM: theirs, followerBPM: mine), abs(r - 1) <= TransitionPlanner.mashupTempo else { return false }
        return TransitionPlanner.mashupShift(t.camelot, over: live.key, limit: 2) != nil
    }

    /// Loads a track on the free deck and mashes its vocals over the playing deck once its
    /// stems are ready.
    func mashup(_ t: DJTrack) {
        guard let d = idleDeck, !d.playing else { return }
        load(t, preferring: d)
        if d.track?.id == t.id { d.mashupWhenReady = true }
        message("Mashup: \(t.title)'s vocals go over deck \(liveDeck?.name ?? "A") once its stems are ready.")
    }

    var idleDeck: DeckModel? {
        if let live = liveDeck { return decks.first { $0.index != live.index && !$0.playing } }
        return decks.first { !$0.hasTrack } ?? decks.first
    }

    func refreshSuggestions() {
        guard case .ready = phase, aiMode != .off else { return }
        suggestTask?.cancel()
        suggestTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            suggesting = true
            defer { suggesting = false }
            let current = liveDeck?.track?.id
            let inSet = decks.compactMap { $0.track?.id } + setModel.trackIDs
            var goal = DJGoal()
            goal.direction = assistDirection
            applyMusic(&goal)
            do {
                suggestions = try await suggest(current: current, set: inSet, recent: history.recent, banned: history.banned, goal: goal)
            } catch {
                // A newer request replaced this one: nothing went wrong.
                guard !Task.isCancelled, (error as? URLError)?.code != .cancelled,
                      (error as NSError).code != NSURLErrorCancelled, !"\(error)".contains("Code=-999") else { return }
                message("Suggestions: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Pausing the whole mix

    /// The whole mix is paused: both decks, a transition under way and Autopilot's plan hold
    /// where they are, and carry on together when it plays again.
    private(set) var mixPaused = false
    private(set) var pausedSince: Date?

    var canPauseMix: Bool { mixPaused || decks.contains(where: \.playing) }

    func toggleMixPause() { mixPaused ? resumeMix() : pauseMix() }

    func pauseMix() {
        guard !mixPaused, decks.contains(where: \.playing) else { return }
        mixPaused = true
        pausedSince = Date()
        engine.paused.value = 1
    }

    func resumeMix() {
        guard mixPaused else { return }
        mixPaused = false
        engine.paused.value = 0
        if let since = pausedSince {
            // The recording leaves the pause out, and a set's arc waits for it.
            if let r = recordingStarted { recordingStarted = r.addingTimeInterval(Date().timeIntervalSince(max(since, r))) }
            autopilot.waited(since: since)
        }
        pausedSince = nil
    }

    // MARK: Recording (DJ-8)

    func toggleRecording() {
        if recordingStarted != nil { stopRecording() } else { startRecording() }
    }

    private func startRecording() {
        let folder: URL
        if let set = setModel.fileURL {
            folder = set.deletingLastPathComponent()
        } else {
            folder = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0].appending(path: "Marquee DJ Recordings")
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = Date().formatted(.iso8601.year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: false).timeSeparator(.omitted))
        let base = (setModel.fileURL?.deletingPathExtension().lastPathComponent ?? "Mix") + " " + stamp.replacingOccurrences(of: "T", with: " ")
        let ext = recordingFormat == .aac ? "m4a" : recordingFormat.rawValue
        let url = folder.appending(path: "\(base).\(ext)")
        do {
            try engine.startRecording(to: url, format: recordingFormat)
            recordingURL = url
            recordingStarted = Date()
            tracklist = []
            for d in decks where d.playing { if let t = d.track { addToTracklist(t) } }
            message("Recording to \(url.lastPathComponent)")
        } catch {
            message("Recording couldn't start: \(error.localizedDescription)")
        }
    }

    private func addToTracklist(_ t: DJTrack) {
        guard let s = recordingStarted else { return }
        let line = "\(t.artist) – \(t.title)"
        if tracklist.last?.1 == line { return }
        tracklist.append((Date().timeIntervalSince(s), line))
    }

    private func stopRecording() {
        engine.stopRecording()
        guard let url = recordingURL else { return }
        // A text tracklist and a CUE sheet beside the recording.
        var text = ""
        var cue = "TITLE \"\(url.deletingPathExtension().lastPathComponent)\"\nFILE \"\(url.lastPathComponent)\" \(recordingFormat == .wav ? "WAVE" : "MP3")\n"
        for (i, (t, line)) in tracklist.enumerated() {
            text += "\(formatTime(t))  \(line)\n"
            let parts = line.components(separatedBy: " – ")
            let frames = Int(t * 75)
            cue += String(format: "  TRACK %02d AUDIO\n    PERFORMER \"%@\"\n    TITLE \"%@\"\n    INDEX 01 %02d:%02d:%02d\n",
                          i + 1, parts.first ?? "", parts.dropFirst().joined(separator: " – "), frames / 75 / 60, frames / 75 % 60, frames % 75)
        }
        try? text.write(to: url.deletingPathExtension().appendingPathExtension("txt"), atomically: true, encoding: .utf8)
        try? cue.write(to: url.deletingPathExtension().appendingPathExtension("cue"), atomically: true, encoding: .utf8)
        message("Recording saved: \(url.lastPathComponent), with its tracklist")
        recordingStarted = nil
        recordingURL = nil
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: Dragging tracks

    /// Tracks the window knows about, by id (for drops).
    func knownTrack(_ id: Int64) -> DJTrack? {
        library.track(id) ?? suggestions.first { $0.track.id == id }?.track
            ?? autopilot.queue.first { $0.id == id }?.track ?? setModel.info[id]
    }

    static let dragPrefix = "marquee-dj-track:"

    /// The track a drag carries, if it's one.
    func draggedTrack(_ items: [String]) -> DJTrack? {
        guard let s = items.first, s.hasPrefix(Self.dragPrefix), let id = Int64(s.dropFirst(Self.dragPrefix.count)) else { return nil }
        return knownTrack(id)
    }

    func dropTrack(_ items: [String], on d: DeckModel) -> Bool {
        guard let t = draggedTrack(items) else { return false }
        if d.playing {
            message("Deck \(d.name) is playing: pause it first.")
            return false
        }
        d.load(t)
        return true
    }

    func load(_ t: DJTrack, preferring d: DeckModel? = nil) {
        // In track prep, a track goes on the deck being prepared.
        let prep = workspace == .prep && decks.indices.contains(prepDeck) ? decks[prepDeck] : nil
        guard let target = d ?? prep ?? idleDeck else { return }
        if target.playing {
            message(decks.count == 2 ? "Both decks are playing." : "Deck \(target.name) is playing.")
            return
        }
        target.load(t)
    }

    // MARK: Status bar

    func message(_ text: String) {
        messages.append(text)
        if messages.count > 20 { messages.removeFirst(messages.count - 20) }
    }

    func dismissMessage() { if !messages.isEmpty { messages.removeLast() } }

    // MARK: Preparing tracks ahead (Autopilot, sets)

    func prepare(_ t: DJTrack) async throws -> PreparedTrack {
        if !t.isAnalysed { await prioritize([t.id]) }
        let url = try await TrackCache.shared.fetch(t, session: session)
        let sr = engine.sampleRate
        let (audio, wave) = try await Task.detached(priority: .utility) {
            let a = try TrackAudio.decode(url: url, sampleRate: sr)
            return (a, Waveform.make(a))
        }.value
        var detail = try? await djTrack(t.id)
        if detail?.value1.analysis != .ready {
            // Give a prioritised analysis a moment (on this Mac, a few seconds).
            for _ in 0..<(Self.isLocal(t.id) ? 30 : 6) {
                try? await Task.sleep(for: .seconds(Self.isLocal(t.id) ? 2 : 10))
                detail = try? await djTrack(t.id)
                if detail?.value1.analysis == .ready || (Self.isLocal(t.id) && detail?.value1.analysis == .failed) { break }
            }
        }
        return PreparedTrack(track: detail?.value1 ?? t, detail: detail, audio: audio, waveform: wave)
    }
}

/// Played-set history, kept on this Mac (not on the server): recent tracks are sent with
/// suggestion requests so they aren't suggested again, and banned tracks never are.
@MainActor @Observable
final class PlayHistory {
    struct Session: Codable {
        var date: Date
        var tracks: [Int64]
        var skips: [Int64]
    }

    private(set) var sessions: [Session] = []
    private(set) var banned: [Int64] = []
    private let url: URL

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "app.marquee.DJ")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appending(path: "history.json")
        if let data = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(Stored.self, from: data) {
            sessions = s.sessions
            banned = s.banned
        }
        // A new session each launch (or after six hours).
        if sessions.last.map({ Date().timeIntervalSince($0.date) > 6 * 3600 }) ?? true {
            sessions.append(Session(date: Date(), tracks: [], skips: []))
        }
    }

    private struct Stored: Codable {
        var sessions: [Session]
        var banned: [Int64]
    }

    /// Tracks played in the last four sessions.
    var recent: [Int64] { Array(sessions.suffix(4).flatMap(\.tracks).suffix(2000)) }

    var current: [Int64] { sessions.last?.tracks ?? [] }

    func played(_ id: Int64) {
        if sessions.isEmpty { sessions.append(Session(date: Date(), tracks: [], skips: [])) }
        if sessions[sessions.count - 1].tracks.last != id { sessions[sessions.count - 1].tracks.append(id) }
        save()
    }

    func skipped(_ id: Int64) {
        if !sessions.isEmpty { sessions[sessions.count - 1].skips.append(id) }
        save()
    }

    func ban(_ id: Int64) {
        if !banned.contains(id) { banned.append(id) }
        save()
    }

    func unban(_ id: Int64) {
        banned.removeAll { $0 == id }
        save()
    }

    private func save() {
        let keep = Array(sessions.suffix(50))
        if let data = try? JSONEncoder().encode(Stored(sessions: keep, banned: banned)) { try? data.write(to: url, options: .atomic) }
    }
}
