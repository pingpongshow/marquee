import AppKit
import DJEngine
import Foundation
import MarqueeKit
import Observation
import UniformTypeIdentifiers

extension UTType {
    static let djSet = UTType(exportedAs: "app.marquee.dj.set", conformingTo: .package)
}

/// A set file (DJ-8): the app's own document, a package with set.json inside. Not a Marquee
/// playlist, and never synced to one.
struct SetFile: Codable, Equatable {
    var version = 1
    var name = "Untitled set"
    /// The server it belongs to, by Marquee's server id (its address can change).
    var serverID: String?
    var serverName: String?
    var created = Date()
    var modified = Date()
    var tracks: [SetTrack] = []
    /// transitions[i] goes from tracks[i] to tracks[i + 1].
    var transitions: [SetTransition] = []
    var goal: SetGoal?
    /// How much of each track is played (MixStyle raw value; nil: the app's choice).
    var mixStyle: String?
    /// Mashups while it plays (MashupMode raw value; nil: the app's choice).
    var mashups: String?
}

struct SetTrack: Codable, Equatable, Identifiable {
    var uid = UUID()
    var itemID: Int64
    var title: String
    var artist: String
    var album: String
    var durationMs: Int64
    var musicBrainzID: String?
    var notes = ""
    /// The set's own copy of the hot cues (it wins in the set; the library cues stay as they are).
    var cues: [SetCue] = []
    var id: UUID { uid }

    init(_ t: DJTrack) {
        itemID = t.id
        title = t.title
        artist = t.artist
        album = t.album
        durationMs = t.durationMs
        musicBrainzID = t.musicBrainzId
    }
}

struct SetCue: Codable, Equatable {
    var slot: Int
    var seconds: Double
    var loopBeats: Double?
}

/// How a transition is played. Nil fields are worked out when it's played.
struct SetTransition: Codable, Equatable {
    var bars: Int?
    var moves: [String]?
    var outStart: Double?
    var inStart: Double?
    var notes = ""

    var moveSet: Set<TransitionPlan.Move>? { moves.map { Set($0.compactMap(TransitionPlan.Move.init(rawValue:))) } }
}

struct SetGoal: Codable, Equatable {
    var arc: [ArcPoint]
    var durationMinutes: Int
    var explanation: String
    var genres: [String] = []

    struct ArcPoint: Codable, Equatable {
        var minute: Int
        var energy: Double
    }

    func energy(at minute: Double) -> Double {
        guard let first = arc.first else { return 0.5 }
        if minute <= Double(first.minute) { return first.energy }
        for i in 1..<arc.count where minute <= Double(arc[i].minute) {
            let a = arc[i - 1], b = arc[i]
            let f = (minute - Double(a.minute)) / Double(max(1, b.minute - a.minute))
            return a.energy + f * (b.energy - a.energy)
        }
        return arc.last!.energy
    }
}

enum SetSelection: Hashable {
    case track(Int)
    case transition(Int)
}

/// The open set: editing with undo, autosave, revert, recents, and finding moved tracks again.
@MainActor @Observable
final class SetModel {
    @ObservationIgnored unowned let app: AppModel
    private(set) var file = SetFile()
    private(set) var fileURL: URL?
    private(set) var dirty = false
    /// Tracks' DJ data (tempo, key, energy), by item id.
    private(set) var info: [Int64: DJTrack] = [:]
    private(set) var missing: Set<UUID> = []
    var selection: SetSelection?
    private(set) var recents: [URL] = []
    @ObservationIgnored private var undoStack: [SetFile] = []
    @ObservationIgnored private var redoStack: [SetFile] = []
    @ObservationIgnored private var autosaveTask: Task<Void, Never>?

    init(app: AppModel) {
        self.app = app
        loadRecents()
    }

    var trackIDs: [Int64] { file.tracks.map(\.itemID) }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var isEmpty: Bool { file.tracks.isEmpty }

    /// The whole set's length, counting the overlaps.
    var durationSeconds: Double {
        var total = 0.0
        let play = MixStyle(rawValue: file.mixStyle ?? "")?.playLength
        for (i, t) in file.tracks.enumerated() {
            let d = Double(t.durationMs) / 1000
            total += play.map { min(d, $0 + 15) } ?? d
            if i < file.transitions.count { total -= overlap(i) }
        }
        return max(0, total)
    }

    /// Seconds the two tracks of transition i play together.
    func overlap(_ i: Int) -> Double {
        guard i < file.tracks.count - 1 else { return 0 }
        let bars = Double(file.transitions[safe: i]?.bars ?? 16)
        let bpm = info[file.tracks[i].itemID]?.bpm ?? 124
        return bars * 4 * 60 / bpm
    }

    // MARK: Editing

    private func change(_ f: (inout SetFile) -> Void) {
        undoStack.append(file)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
        f(&file)
        normalise()
        file.modified = Date()
        dirty = true
        scheduleAutosave()
    }

    private func normalise() {
        let need = max(0, file.tracks.count - 1)
        if file.transitions.count > need { file.transitions.removeLast(file.transitions.count - need) }
        while file.transitions.count < need { file.transitions.append(SetTransition()) }
    }

    func undo() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(file)
        file = prev
        dirty = true
        scheduleAutosave()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(file)
        file = next
        dirty = true
        scheduleAutosave()
    }

    func add(_ tracks: [DJTrack], at index: Int? = nil) {
        let playable = tracks.filter(\.playable)
        if playable.count < tracks.count { app.message("Tracks in formats the app can't play weren't added.") }
        guard !playable.isEmpty else { return }
        for t in playable { info[t.id] = t }
        change { f in
            let at = min(index ?? f.tracks.count, f.tracks.count)
            f.tracks.insert(contentsOf: playable.map(SetTrack.init), at: at)
            if f.serverID == nil { f.serverID = app.session.server?.id; f.serverName = app.session.server?.name }
        }
        Task { await app.prioritize(playable.filter { !$0.isAnalysed }.map(\.id)) }
    }

    func remove(at i: Int) {
        guard file.tracks.indices.contains(i) else { return }
        change { $0.tracks.remove(at: i) }
        selection = nil
    }

    func move(from: Int, to: Int) {
        guard file.tracks.indices.contains(from), to >= 0, to <= file.tracks.count, from != to else { return }
        change { f in
            let t = f.tracks.remove(at: from)
            f.tracks.insert(t, at: to > from ? to - 1 : to)
            // A moved track's transitions no longer fit: back to automatic.
            f.transitions = f.transitions.map { _ in SetTransition() }
        }
    }

    func replace(at i: Int, with t: DJTrack) {
        guard file.tracks.indices.contains(i), t.playable else { return }
        info[t.id] = t
        let old = file.tracks[i]
        change { f in
            var n = SetTrack(t)
            n.notes = old.notes
            f.tracks[i] = n
        }
        missing.remove(old.uid)
    }

    func setTransition(_ i: Int, _ edit: (inout SetTransition) -> Void) {
        guard file.transitions.indices.contains(i) else { return }
        change { edit(&$0.transitions[i]) }
    }

    func setNotes(track i: Int, _ text: String) {
        guard file.tracks.indices.contains(i), file.tracks[i].notes != text else { return }
        change { $0.tracks[i].notes = text }
    }

    func rename(_ name: String) {
        guard name != file.name, !name.isEmpty else { return }
        change { $0.name = name }
    }

    func setGoal(_ g: SetGoal?) { change { $0.goal = g } }

    func setMixStyle(_ m: MixStyle?) {
        guard m?.rawValue != file.mixStyle else { return }
        change { $0.mixStyle = m?.rawValue }
    }

    func setMashups(_ m: MashupMode?) {
        guard m?.rawValue != file.mashups else { return }
        change { $0.mashups = m?.rawValue }
    }

    /// Copies a deck's pads into the set's copy for that track.
    func keepCues(from deck: DeckModel) {
        guard let id = deck.track?.id, let i = file.tracks.firstIndex(where: { $0.itemID == id }) else { return }
        change { f in
            f.tracks[i].cues = deck.padsForSet.map { SetCue(slot: $0.key, seconds: $0.value.seconds, loopBeats: $0.value.loopBeats) }
        }
    }

    // MARK: Files

    /// Starts an empty set; false if the person kept the open one (cancelled saving it).
    @discardableResult
    func new() -> Bool {
        guard confirmDiscard() else { return false }
        file = SetFile()
        file.serverID = app.session.server?.id
        file.serverName = app.session.server?.name
        fileURL = nil
        dirty = false
        undoStack = []
        redoStack = []
        missing = []
        selection = nil
        return true
    }

    /// Asks before throwing away unsaved changes (never while audio plays: the decks matter more).
    private func confirmDiscard() -> Bool {
        guard dirty, !file.tracks.isEmpty else { return true }
        if fileURL != nil { save(); return true }
        if app.decks.contains(where: \.playing) { app.message("Save the set first: changes are kept until you do."); return false }
        let a = NSAlert()
        a.messageText = "Save changes to “\(file.name)”?"
        a.addButton(withTitle: "Save…")
        a.addButton(withTitle: "Don't Save")
        a.addButton(withTitle: "Cancel")
        switch a.runModal() {
        case .alertFirstButtonReturn: return saveAs()
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    func openPanel() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.djSet]
        p.treatsFilePackagesAsDirectories = false
        if p.runModal() == .OK, let url = p.url { open(url) }
    }

    func open(_ url: URL) {
        guard confirmDiscard() else { return }
        do {
            let data = try Data(contentsOf: url.appending(path: "set.json"))
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            var f = try dec.decode(SetFile.self, from: data)
            if f.version > 1 { app.message("This set was saved by a newer Marquee DJ; some of it may not show.") }
            f.version = 1
            file = f
            normalise()
            fileURL = url
            dirty = false
            undoStack = []
            redoStack = []
            selection = nil
            addRecent(url)
            if let sid = f.serverID, app.serverReady, sid != app.session.server?.id {
                app.message("This set was made with \(f.serverName ?? "another server"); tracks are matched on this one.")
            }
            Task { await resolveTracks() }
        } catch {
            app.message("Couldn't open \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    @discardableResult
    func save() -> Bool {
        guard let url = fileURL else { return saveAs() }
        return write(to: url)
    }

    @discardableResult
    func saveAs() -> Bool {
        let p = NSSavePanel()
        p.allowedContentTypes = [.djSet]
        p.nameFieldStringValue = file.name
        guard p.runModal() == .OK, let url = p.url else { return false }
        if file.name == "Untitled set" { file.name = url.deletingPathExtension().lastPathComponent }
        fileURL = url
        addRecent(url)
        return write(to: url)
    }

    func duplicate() {
        guard fileURL != nil else { _ = saveAs(); return }
        file.name += " copy"
        fileURL = nil
        _ = saveAs()
    }

    func revert() {
        guard let url = fileURL else { return }
        dirty = false
        open(url)
    }

    private func write(to url: URL) -> Bool {
        do {
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let wrapper = FileWrapper(directoryWithFileWrappers: ["set.json": FileWrapper(regularFileWithContents: try enc.encode(file))])
            try wrapper.write(to: url, options: .atomic, originalContentsURL: nil)
            dirty = false
            return true
        } catch {
            app.message("Couldn't save the set: \(error.localizedDescription)")
            return false
        }
    }

    private func scheduleAutosave() {
        guard fileURL != nil else { return }
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.dirty else { return }
            _ = self.save()
        }
    }

    // MARK: Tracks on this server

    /// Looks the set's tracks up; a track whose id is gone is found again by its MusicBrainz id
    /// or title and artist, or shown as missing to replace.
    func resolveTracks() async {
        let ids = file.tracks.map(\.itemID)
        guard !ids.isEmpty, let found = try? await app.library.fetch(ids: ids) else { return }
        for t in found { info[t.id] = t }
        var missingNow: Set<UUID> = []
        var fixes: [(Int, DJTrack)] = []
        for (i, st) in file.tracks.enumerated() where info[st.itemID] == nil {
            var q = TrackQuery(q: st.title, limit: 50)
            q.playable = true
            // Found again on this Mac or the server (a set can move between them).
            var candidates = app.localOn ? app.local.list(q).items : []
            if app.serverReady { candidates += (try? await app.session.djTracks(q).items) ?? [] }
            if let m = candidates.first(where: { st.musicBrainzID != nil && $0.musicBrainzId == st.musicBrainzID })
                ?? candidates.first(where: { $0.title.caseInsensitiveCompare(st.title) == .orderedSame && $0.artist.caseInsensitiveCompare(st.artist) == .orderedSame }) {
                fixes.append((i, m))
            } else {
                missingNow.insert(st.uid)
            }
        }
        for (i, t) in fixes {
            info[t.id] = t
            file.tracks[i].itemID = t.id
            dirty = true
        }
        missing = missingNow
        if !missingNow.isEmpty { app.message("\(missingNow.count) track\(missingNow.count == 1 ? " isn't" : "s aren't") on the server any more: replace \(missingNow.count == 1 ? "it" : "them") in the set.") }
    }

    func track(_ i: Int) -> DJTrack? { file.tracks.indices.contains(i) ? info[file.tracks[i].itemID] : nil }

    // MARK: Recents

    private func loadRecents() {
        let datas = UserDefaults.standard.array(forKey: "recentSets") as? [Data] ?? []
        recents = datas.compactMap { d in
            var stale = false
            return try? URL(resolvingBookmarkData: d, options: [.withoutUI], bookmarkDataIsStale: &stale)
        }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func addRecent(_ url: URL) {
        recents.removeAll { $0.standardizedFileURL == url.standardizedFileURL }
        recents.insert(url, at: 0)
        recents = Array(recents.prefix(12))
        let datas = recents.compactMap { try? $0.bookmarkData() }
        UserDefaults.standard.set(datas, forKey: "recentSets")
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
