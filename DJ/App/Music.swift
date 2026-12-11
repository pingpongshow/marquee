import DJEngine
import Foundation
import MarqueeAPI
import MarqueeKit

/// Where the music comes from (DJ-3, DJ-5): a Marquee server, the library on this Mac, or
/// both. Tracks on this Mac have negative ids, so a track's id says where to ask about it;
/// suggestions, genres and plans come from both when both are on.
@MainActor
extension AppModel {
    /// Signed in to a Marquee server that lets this person DJ.
    var serverReady: Bool { session.state == .signedIn && status != nil && status?.error == nil }

    /// Music on this Mac is used.
    var localOn: Bool { local.enabled }

    static func isLocal(_ id: Int64) -> Bool { id < 0 }

    // MARK: Tracks

    /// A list of tracks: this Mac's, or the server's.
    func djTracks(_ q: TrackQuery, onMac: Bool) async throws -> (items: [DJTrack], total: Int) {
        if onMac { return local.list(q) }
        guard serverReady else { return ([], 0) }
        return try await session.djTracks(q)
    }

    /// Tracks by id from either place, in the order given (filtered by the query's rules).
    func djTracks(ids: [Int64], query: TrackQuery = TrackQuery()) async throws -> [DJTrack] {
        guard !ids.isEmpty else { return [] }
        var byID: [Int64: DJTrack] = [:]
        let mine = ids.filter(Self.isLocal)
        if !mine.isEmpty {
            var q = query
            q.ids = mine.map(String.init).joined(separator: ",")
            q.limit = nil
            q.offset = nil
            q.sort = nil
            for t in local.list(q).items { byID[t.id] = t }
        }
        let theirs = ids.filter { !Self.isLocal($0) }
        if !theirs.isEmpty && serverReady {
            for chunk in stride(from: 0, to: theirs.count, by: 400).map({ Array(theirs[$0..<min($0 + 400, theirs.count)]) }) {
                var q = query
                q.ids = chunk.map(String.init).joined(separator: ",")
                q.limit = 500
                q.sort = nil
                for t in try await session.djTracks(q).items { byID[t.id] = t }
            }
        }
        var seen = Set<Int64>()
        return ids.compactMap { id in
            guard seen.insert(id).inserted else { return nil }
            return byID[id]
        }
    }

    /// A track with its whole analysis and the person's cues.
    func djTrack(_ id: Int64) async throws -> DJDetail {
        if Self.isLocal(id) { return try local.detail(id) }
        return try await session.djTrack(id)
    }

    @discardableResult
    func saveCues(_ id: Int64, _ cues: DJCues) async throws -> DJCues {
        if Self.isLocal(id) { return try local.saveCues(id, cues) }
        return try await session.saveCues(id, cues)
    }

    /// Analyses these tracks next.
    func prioritize(_ ids: [Int64]) async {
        let mine = ids.filter(Self.isLocal)
        if !mine.isEmpty { local.prioritize(mine) }
        let theirs = ids.filter { !Self.isLocal($0) }
        if !theirs.isEmpty && serverReady { await session.prioritize(theirs) }
    }

    /// Counts a play: in the server's history, or this Mac's library.
    func reportPlay(_ id: Int64, positionMs: Int64, finished: Bool) async {
        if Self.isLocal(id) { local.played(id); return }
        await session.reportPlay(id, positionMs: positionMs, finished: finished)
    }

    /// A track's or album's picture.
    func imageURL(_ artworkID: Int64?, width: Int) -> URL? {
        guard let artworkID else { return nil }
        if Self.isLocal(artworkID) {
            let u = local.artworkURL(artworkID)
            return FileManager.default.fileExists(atPath: u.path) ? u : nil
        }
        return session.imageURL(artworkID, width: width)
    }

    // MARK: Genres

    /// The genres of every library in use, counted together.
    func libraryGenres() async -> DJGenres? {
        let server = serverReady ? await session.djGenres() : nil
        guard localOn else { return server }
        let mine = local.genres()
        guard let server else { return mine }
        var fams: [GenreFamily: Int] = [:]
        for f in server.families + mine.families { fams[f.id, default: 0] += f.tracks }
        var genres: [String: Components.Schemas.DjGenre] = [:]
        for g in server.genres + mine.genres {
            let k = g.name.lowercased()
            if var e = genres[k] { e.tracks += g.tracks; genres[k] = e } else { genres[k] = g }
        }
        return DJGenres(families: fams.map { .init(id: $0.key, tracks: $0.value) }.sorted { $0.tracks > $1.tracks },
                        genres: Array(genres.values.sorted { $0.tracks != $1.tracks ? $0.tracks > $1.tracks : $0.name < $1.name }.prefix(300)))
    }

    // MARK: Suggestions and plans

    /// What to play next, from the server and this Mac's library (the best of both).
    func suggest(current: Int64?, set: [Int64], recent: [Int64], banned: [Int64], goal: DJGoal?, count: Int = 12,
                 like: [Int64] = [], avoid: [Int64] = [], keyShift: Bool = false, currentShift: Int = 0) async throws -> [DJSuggestion] {
        var out: [DJSuggestion] = []
        var failure: Error?
        let serverIDs = { (ids: [Int64]) in ids.filter { !Self.isLocal($0) } }
        if serverReady && (current.map { !Self.isLocal($0) } ?? true) {
            do {
                out += try await session.suggest(current: current, set: serverIDs(set), recent: serverIDs(recent), banned: serverIDs(banned),
                                                 goal: goal, count: count, like: serverIDs(like), avoid: serverIDs(avoid),
                                                 keyShift: keyShift, currentShift: currentShift)
            } catch {
                if Task.isCancelled { throw error }
                failure = error
            }
        }
        if localOn {
            let cur: DJTrack? = current.flatMap { id in Self.isLocal(id) ? local.track(id).map(local.djTrack) : knownTrack(id) }
            let partners = history.partners(of: current)
            out += local.suggest(current: cur, currentSound: current.flatMap { local.track($0)?.sound }, set: set, recent: recent, banned: banned,
                                 goal: goal, count: count, like: like, avoid: avoid, keyShift: keyShift, currentShift: currentShift,
                                 known: { [weak self] in self?.knownTrack($0) },
                                 coPlay: { _, b in min(1, Double(partners[b] ?? 0) / 2) })
        }
        if out.isEmpty, let failure { throw failure }
        return Array(out.sorted { $0.score > $1.score }.prefix(count))
    }

    /// Asking for a set in words works: the server's AI, or Apple Intelligence on this Mac.
    var aiAvailable: Bool { (serverReady && status?.aiAvailable == true) || LocalPlanner.available }

    var aiUnavailableReason: String {
        serverReady ? "The server's AI isn't turned on, and \(LocalPlanner.unavailableReason.prefix(1).lowercased() + LocalPlanner.unavailableReason.dropFirst())"
            : LocalPlanner.unavailableReason
    }

    /// A set's goals from what the person asked for.
    func plan(_ text: String, playedMinutes: Int, set: [Int64]) async throws -> DJPlan {
        if serverReady && status?.aiAvailable == true {
            return try await session.plan(text, playedMinutes: playedMinutes, set: set.filter { !Self.isLocal($0) })
        }
        if genres == nil { await loadGenres() }
        return try await LocalPlanner.plan(text, playedMinutes: playedMinutes, setCount: set.count, libraryGenres: genres?.genres.map(\.name) ?? [])
    }
}

extension PlayHistory {
    /// The tracks played straight before or after a track, and how often.
    func partners(of id: Int64?) -> [Int64: Int] {
        guard let id else { return [:] }
        var out: [Int64: Int] = [:]
        for s in sessions {
            let t = s.tracks
            for i in t.indices where t[i] == id {
                if i > 0 { out[t[i - 1], default: 0] += 1 }
                if i + 1 < t.count { out[t[i + 1], default: 0] += 1 }
            }
        }
        return out
    }
}
