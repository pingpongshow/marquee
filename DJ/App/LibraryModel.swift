import DJEngine
import Foundation
import MarqueeAPI
import MarqueeKit
import Observation

/// A crate: the app's own list of tracks, kept on this Mac and never synced (plan 4.2). A smart
/// crate has rules instead, and fills itself with the tracks that match them (DJ-5).
struct Crate: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var serverID: String?
    var trackIDs: [Int64]
    var rules: CrateRules?
    /// A smart crate's rules pick from the music on this Mac (otherwise the server's).
    var onMac: Bool?

    var isSmart: Bool { rules != nil }
}

/// What a smart crate holds. The server does the matching, except for the length and the
/// tracks played this session, which the app leaves out itself.
struct CrateRules: Codable, Hashable {
    /// Title, artist or album contains this.
    var text = ""
    var bpmMin: Double?
    var bpmMax: Double?
    /// Camelot keys (8A, 9A…); empty: any key.
    var keys: [String] = []
    /// Energy levels 1–10.
    var energyMin = 1
    var energyMax = 10
    var genre = ""
    /// Longest length, in minutes (nil: any).
    var maxMinutes: Double?
    var analysedOnly = false
    var skipPlayed = false

    /// The rules as a query to the server, over the browser's sort.
    func query(sort: TrackSort, descending: Bool, limit: Int = 500, offset: Int? = nil) -> TrackQuery {
        var q = TrackQuery(sort: sort.api, desc: descending, limit: limit, offset: offset)
        let t = text.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty { q.q = t }
        if let v = bpmMin, v > 0 { q.bpmMin = v }
        if let v = bpmMax, v > 0 { q.bpmMax = v }
        if !keys.isEmpty { q.camelot = keys.joined(separator: ",") }
        // Level L covers energies above (L−1)/10 up to L/10; 0 and 1 mean no limit.
        if energyMin > 1 { q.energyMin = Double(energyMin - 1) / 10 + 0.0001 }
        if energyMax < 10 { q.energyMax = Double(energyMax) / 10 }
        let g = genre.trimmingCharacters(in: .whitespaces)
        if !g.isEmpty { q.genre = g }
        if analysedOnly { q.analysed = true }
        q.playable = true
        return q
    }

    /// The rules the server can't apply (and the text, when the browser's search took the
    /// server's text match).
    func keeps(_ t: DJTrack, played: Set<Int64>) -> Bool {
        let want = text.trimmingCharacters(in: .whitespaces)
        if !want.isEmpty && ![t.title, t.artist, t.album].contains(where: { $0.localizedCaseInsensitiveContains(want) }) { return false }
        if let m = maxMinutes, m > 0, t.durationSeconds > m * 60 { return false }
        if skipPlayed && played.contains(t.id) { return false }
        return true
    }

    /// "120–128 BPM · 8A 9A · energy 6–10", for the list.
    var summary: String {
        var parts: [String] = []
        switch (bpmMin, bpmMax) {
        case let (a?, b?): parts.append("\(Int(a))–\(Int(b)) BPM")
        case let (a?, nil): parts.append("\(Int(a))+ BPM")
        case let (nil, b?): parts.append("up to \(Int(b)) BPM")
        default: break
        }
        if !keys.isEmpty { parts.append(keys.joined(separator: " ")) }
        if energyMin > 1 || energyMax < 10 { parts.append("energy \(energyMin)–\(energyMax)") }
        if !genre.isEmpty { parts.append(genre) }
        if !text.isEmpty { parts.append("“\(text)”") }
        if let m = maxMinutes { parts.append("up to \(Int(m)) min") }
        if analysedOnly { parts.append("analysed") }
        if skipPlayed { parts.append("not played this session") }
        return parts.isEmpty ? "All playable tracks" : parts.joined(separator: " · ")
    }
}

enum LibrarySource: Hashable {
    /// The Marquee server's music.
    case library
    /// The music on this Mac.
    case mac
    case history
    case playlist(Int64, String)
    case crate(UUID)
}

enum TrackSort: String, CaseIterable, Identifiable {
    case added, title, artist, bpm, key, energy, duration
    var id: String { rawValue }
    var name: String { rawValue == "bpm" ? "BPM" : rawValue.capitalized }
    var api: TrackQuery.SortPayload { TrackQuery.SortPayload(rawValue: rawValue) ?? .added }
}

/// The browser's list: the library, Marquee playlists (read only), crates and search (DJ-5).
@MainActor @Observable
final class LibraryModel {
    @ObservationIgnored weak var app: AppModel?

    var source: LibrarySource = .library { didSet { if source != oldValue { Task { await reload() } } } }
    /// The person picked the list (so the server coming online doesn't switch away from it).
    @ObservationIgnored var cameFromPerson = false
    /// The list shows tracks on this Mac (which a scan or an analysis changes).
    var showsMac: Bool {
        switch source {
        case .mac: true
        case let .crate(id): crates.first { $0.id == id }?.onMac == true || crates.first { $0.id == id }?.isSmart == false
        case .history: true
        default: false
        }
    }
    var search = "" { didSet { scheduleReload() } }
    var sort: TrackSort = .added { didSet { Task { await reload() } } }
    var descending = true { didSet { Task { await reload() } } }
    /// Only tracks that mix with the playing one (otherwise they're just highlighted).
    var compatibleOnly = false
    /// The track selected in the browser (for "Replace with…" in the set).
    var selectionHint: Int64?
    /// The browser's selected tracks (a controller's browse knob moves it).
    var selection = Set<Int64>() { didSet { selectionHint = selection.count == 1 ? selection.first : nil } }

    /// Moves the selection `delta` tracks down (up when negative).
    func browse(by delta: Int) {
        let list = visibleTracks
        guard !list.isEmpty, delta != 0 else { return }
        let i = selection.first.flatMap { id in list.firstIndex { $0.id == id } } ?? -1
        let j = max(0, min(list.count - 1, i + delta))
        selection = [list[j].id]
    }

    /// Loads the selected track on a deck (−1: the deck that's free).
    func loadSelected(on deck: Int) {
        guard let app, let id = selection.first, let t = app.knownTrack(id) else { return }
        if deck < 0 { app.load(t) } else if app.decks.indices.contains(deck) { app.load(t, preferring: app.decks[deck]) }
    }

    private(set) var tracks: [DJTrack] = [] { didSet { index = Dictionary(tracks.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a }) } }
    /// Where each track is in `tracks` (finding one in a library of 30,000 by scanning was slow).
    @ObservationIgnored private var index: [Int64: Int] = [:]
    private(set) var total = 0
    private(set) var loading = false
    /// The rest of a long list loading after its first page (the server sends 500 at a time).
    private(set) var filling = false
    @ObservationIgnored private var fillTask: Task<Void, Never>?
    private(set) var error: String?
    private(set) var playlists: [Playlist] = []
    private(set) var crates: [Crate] = []
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    init() { loadCrates() }

    /// A track in the list, by id.
    func track(_ id: Int64) -> DJTrack? { index[id].map { tracks[$0] } }

    func clear() {
        fillTask?.cancel()
        generation += 1
        tracks = []
        total = 0
        playlists = []
    }

    private func scheduleReload() {
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await self?.reload()
        }
    }

    /// The server's playlists (none without a server).
    func reloadPlaylists() async {
        guard let app, app.serverReady else { playlists = []; return }
        playlists = (try? await app.session.playlists(kind: .audio)) ?? []
    }

    /// Loads the list again where it stands (this Mac's library changed under it).
    func refresh() async {
        guard !filling else { return }
        await reload()
    }

    func reload() async {
        guard let app else { return }
        fillTask?.cancel()
        filling = false
        generation += 1
        let gen = generation
        loading = true
        error = nil
        defer { if gen == generation { loading = false } }
        if playlists.isEmpty && app.serverReady { await reloadPlaylists() }
        do {
            var q = TrackQuery(sort: sort.api, desc: descending, limit: 500)
            if !search.trimmingCharacters(in: .whitespaces).isEmpty { q.q = search }
            switch source {
            case .library:
                let r = try await app.djTracks(q, onMac: false)
                guard gen == generation else { return }
                tracks = r.items
                total = r.total
            case .mac:
                // This Mac's library comes whole: it's in memory.
                q.limit = nil
                let r = try await app.djTracks(q, onMac: true)
                guard gen == generation else { return }
                tracks = r.items
                total = r.total
            case .history:
                let ids = Array(app.history.current.reversed())
                tracks = try await fetch(ids: ids, query: q)
                total = tracks.count
            case let .playlist(id, _):
                let entries = try await app.session.playlistItems(id)
                tracks = try await fetch(ids: entries.map(\.item.id), query: q)
                total = tracks.count
            case let .crate(id):
                if let crate = crates.first(where: { $0.id == id }), let rules = crate.rules {
                    var rq = rules.query(sort: sort, descending: descending)
                    if let s = q.q { rq.q = s }
                    if crate.onMac == true { rq.limit = nil }
                    let r = try await app.djTracks(rq, onMac: crate.onMac == true)
                    guard gen == generation else { return }
                    tracks = r.items
                    total = r.total
                } else {
                    tracks = try await fetch(ids: crates.first { $0.id == id }?.trackIDs ?? [], query: q)
                    total = tracks.count
                }
            }
        } catch {
            guard gen == generation else { return }
            self.error = error.localizedDescription
            return
        }
        guard gen == generation else { return }
        fill(gen)
    }

    /// Loads the rest of the library or a smart crate a page at a time, so the whole list is
    /// there to scroll and search through rather than only what's been scrolled to.
    private func fill(_ gen: Int) {
        guard tracks.count < total, nextQuery() != nil else { return }
        filling = true
        fillTask = Task { [weak self] in
            var failures = 0
            var page = 5000
            while let self, gen == self.generation, !Task.isCancelled, self.tracks.count < self.total, var q = self.nextQuery(),
                  let session = self.app?.session, self.app?.serverReady == true {
                // Each page costs the server a pass over the whole library, so large pages: a
                // 30,000-track library comes in about seven. A server before 1.16.1 sends 100 for
                // a page over 500, so then pages of 500 (the next starts after what came: nothing
                // is skipped either way).
                q.limit = page
                do {
                    let r = try await session.djTracks(q)
                    guard gen == self.generation, !Task.isCancelled else { return }
                    // The library changed under the list (tracks removed): stop rather than loop.
                    if r.items.isEmpty { break }
                    self.tracks += r.items.filter { self.index[$0.id] == nil }
                    self.total = r.total
                    if page > 500 && r.items.count < 500 && self.tracks.count < r.total { page = 500 }
                    failures = 0
                } catch {
                    failures += 1
                    if failures >= 3 { break }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            if let self, gen == self.generation { self.filling = false }
        }
    }

    /// The next page of the library or a smart crate (nil for lists loaded whole).
    private func nextQuery() -> TrackQuery? {
        var q: TrackQuery
        switch source {
        case .library:
            q = TrackQuery(sort: sort.api, desc: descending, limit: 500, offset: tracks.count)
        case let .crate(id):
            guard let crate = crates.first(where: { $0.id == id }), crate.onMac != true, let rules = crate.rules else { return nil }
            q = rules.query(sort: sort, descending: descending, offset: tracks.count)
        default: return nil
        }
        if !search.trimmingCharacters(in: .whitespaces).isEmpty { q.q = search }
        return q
    }

    /// Tracks by id, in the given order (a playlist's or crate's).
    func fetch(ids: [Int64], query: TrackQuery = TrackQuery()) async throws -> [DJTrack] {
        guard let app else { return [] }
        return try await app.djTracks(ids: ids, query: query)
    }

    /// Carries on loading the list if it stopped short (after a network error).
    func loadMore() async {
        guard tracks.count < total, !loading, !filling else { return }
        fill(generation)
    }

    /// How many tracks rules match (for the editor), or nil if the server can't say.
    func count(_ rules: CrateRules, onMac: Bool) async -> Int? {
        guard let app else { return nil }
        return try? await app.djTracks(rules.query(sort: .added, descending: true, limit: 1), onMac: onMac).total
    }

    /// Where a new smart crate picks from: this Mac when that's what's shown, or there's no server.
    var newCratesOnMac: Bool {
        guard let app else { return false }
        if !app.serverReady { return true }
        if case .library = source { return false }
        return app.localOn && showsMac
    }

    /// Mixes with the track playing: tempo within 6 % (or half/double) and a compatible key.
    func compatible(_ t: DJTrack) -> Bool {
        guard let live = app?.liveDeck, live.hasTrack, live.track?.id != t.id, let lb = live.bpm, let tb = t.bpm, t.playable else { return false }
        guard let r = Sync.rate(leaderBPM: lb, followerBPM: tb), abs(r - 1) <= 0.06 else { return false }
        return Camelot.compatible(live.key, t.camelot)
    }

    var visibleTracks: [DJTrack] {
        var list = tracks
        if case let .crate(id) = source, let rules = crates.first(where: { $0.id == id })?.rules {
            let played = Set(app?.history.current ?? [])
            list = list.filter { rules.keeps($0, played: played) }
        }
        return compatibleOnly ? list.filter(compatible) : list
    }

    /// The smart crate being shown, if any.
    var smartCrate: Crate? {
        guard case let .crate(id) = source else { return nil }
        return crates.first { $0.id == id && $0.isSmart }
    }

    // MARK: Crates

    private var cratesURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "app.marquee.DJ")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "crates.json")
    }

    private func loadCrates() {
        if let data = try? Data(contentsOf: cratesURL), let c = try? JSONDecoder().decode([Crate].self, from: data) { crates = c }
    }

    private func saveCrates() {
        if let data = try? JSONEncoder().encode(crates) { try? data.write(to: cratesURL, options: .atomic) }
    }

    @discardableResult
    func newCrate(_ name: String) -> Crate {
        let c = Crate(name: name.isEmpty ? "New crate" : name, serverID: app?.serverReady == true ? app?.session.server?.id : nil, trackIDs: [])
        crates.append(c)
        saveCrates()
        return c
    }

    /// A new smart crate, shown at once.
    @discardableResult
    func newSmartCrate(_ name: String, rules: CrateRules) -> Crate {
        let mac = newCratesOnMac
        let c = Crate(name: name.isEmpty ? "Smart crate" : name, serverID: mac ? nil : app?.session.server?.id, trackIDs: [], rules: rules, onMac: mac)
        crates.append(c)
        saveCrates()
        source = .crate(c.id)
        return c
    }

    func update(_ crate: UUID, name: String, rules: CrateRules) {
        guard let i = crates.firstIndex(where: { $0.id == crate }) else { return }
        crates[i].name = name.isEmpty ? crates[i].name : name
        crates[i].rules = rules
        saveCrates()
        if source == .crate(crate) { Task { await reload() } }
    }

    func add(_ ids: [Int64], to crate: UUID) {
        guard let i = crates.firstIndex(where: { $0.id == crate }), !crates[i].isSmart else { return }
        for id in ids where !crates[i].trackIDs.contains(id) { crates[i].trackIDs.append(id) }
        saveCrates()
        if source == .crate(crate) { Task { await reload() } }
    }

    func remove(_ ids: [Int64], from crate: UUID) {
        guard let i = crates.firstIndex(where: { $0.id == crate }) else { return }
        crates[i].trackIDs.removeAll { ids.contains($0) }
        saveCrates()
        if source == .crate(crate) { tracks.removeAll { ids.contains($0.id) } }
    }

    func rename(_ crate: UUID, to name: String) {
        guard let i = crates.firstIndex(where: { $0.id == crate }) else { return }
        crates[i].name = name
        saveCrates()
    }

    func delete(_ crate: UUID) {
        crates.removeAll { $0.id == crate }
        saveCrates()
        if source == .crate(crate) { source = app?.serverReady == true ? .library : .mac }
    }

    /// Crates for the server signed in to, and this Mac's.
    var serverCrates: [Crate] {
        let sid = app?.serverReady == true ? app?.session.server?.id : nil
        let mac = app?.localOn == true
        return crates.filter { c in
            if c.onMac == true { return mac }
            return c.serverID == nil || c.serverID == sid
        }
    }
}
