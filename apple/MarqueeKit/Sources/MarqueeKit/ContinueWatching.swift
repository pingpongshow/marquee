import Foundation
import MarqueeAPI

public typealias ContinueEntry = Components.Schemas.ContinueEntry

/// Continue Watching with library titles and films and episodes on demand together (Home's row
/// and the page with all of them; LIVE-6, USER-12).
@MainActor
public extension AppSession {
    private var continueAPI: Client {
        get throws {
            guard let client else { throw MarqueeError(t("Not connected")) }
            return client
        }
    }

    /// A page of the whole list, newest first, with how many there are in all.
    func continueWatching(offset: Int = 0, limit: Int = 50) async throws -> (entries: [ContinueEntry], total: Int) {
        let page = try await continueAPI.continueWatching(query: .init(offset: offset, limit: limit)).ok.body.json
        return (page.entries, page.total)
    }

#if !MARQUEE_APP_STORE
    /// Takes a film on demand, or an episode's whole show, off Continue Watching until it's played again.
    func removeVodFromContinueWatching(_ entry: ContinueEntry) async throws {
        if let m = entry.vodMovie {
            try await removeVodMovieFromContinueWatching(m.id)
        } else if let e = entry.vodEpisode {
            try await removeVodEpisodeFromContinueWatching(e.id)
        }
    }

    /// Marks a film or episode on demand watched or unwatched (unwatched forgets the resume
    /// point); either way it leaves Continue Watching.
    func setVodWatched(_ entry: ContinueEntry, _ watched: Bool) async throws {
        if let m = entry.vodMovie {
            try await setVodWatched(m.id, watched)
        } else if let e = entry.vodEpisode {
            try await setVodEpisodeWatched(e.id, watched)
        }
    }

    /// Takes a film on demand off Continue Watching (VOD Movies' row as well as Home's).
    func removeVodMovieFromContinueWatching(_ movieId: Int64) async throws {
        try await removeVod(.init(kind: .movie, vodId: movieId))
    }

    /// Takes an episode's whole show off Continue Watching until it's played again (VOD Shows'
    /// row passes the show's next episode).
    func removeVodEpisodeFromContinueWatching(_ episodeId: Int64) async throws {
        try await removeVod(.init(kind: .episode, vodId: episodeId))
    }

    private func removeVod(_ path: Operations.RemoveVodFromContinueWatching.Input.Path) async throws {
        switch try await continueAPI.removeVodFromContinueWatching(path: path) {
        case .noContent: return
        case .notFound: throw MarqueeError(t("This isn't in Continue Watching any more."))
        default: throw MarqueeError(t("Couldn't remove it from Continue Watching."))
        }
    }
#endif
}

public extension ContinueEntry {
    /// The first line: the film's or video's title, or an episode's show.
    var title: String {
        if let item { return item._type == .episode ? (item.grandparentTitle ?? item.title) : item.title }
        if let vodMovie { return vodMovie.title }
        return vodEpisode?.seriesTitle ?? ""
    }

#if !MARQUEE_APP_STORE
    /// The second line for one on demand: "VOD · 1985", "VOD · S1 · E3 · Pilot".
    var vodSubtitle: String {
        if let m = vodMovie { return (["VOD"] + [m.year.map(String.init)].compactMap { $0 }).joined(separator: " · ") }
        if let e = vodEpisode { return (["VOD", e.label] + (e.title.isEmpty ? [] : [e.title])).joined(separator: " · ") }
        return ""
    }

    /// Wide artwork for one on demand (server-relative): the film's backdrop, else the episode's
    /// still, else its show's poster.
    var vodArtPath: String? {
        if let m = vodMovie { return "/api/v1/livetv/vod/movies/\(m.id)/image?kind=backdrop" }
        return vodEpisode?.stillUrl ?? seriesPosterUrl
    }
#endif

    /// How far through (0…1) for the progress bar; nil when not started or the length is unknown.
    var progress: Double? {
        let total = durationMs > 0 ? durationMs : (vodMovie?.runtimeMs ?? vodEpisode?.runtimeMs ?? item?.durationMs ?? 0)
        guard positionMs > 0, total > 0 else { return nil }
        return min(1, max(0.02, Double(positionMs) / Double(total)))
    }

    /// The show an episode belongs to (library or on demand), as "lib:<id>" / "vod:<id>".
    var showKey: String? {
        if let item, item._type == .episode, let show = item.grandparentId { return "lib:\(show)" }
        if let e = vodEpisode { return "vod:\(e.seriesId)" }
        return nil
    }

    /// Whether taking this entry off Continue Watching takes `other` with it: itself, and for an
    /// episode, the rest of its show (the server hides the whole show).
    func removes(_ other: ContinueEntry) -> Bool {
        if other.key == key { return true }
        guard let show = showKey else { return false }
        return other.showKey == show
    }
}

public extension Array where Element == ContinueEntry {
    /// Ids for the row's tiles that stay the same when a show moves on to its next episode
    /// (the show's, when it's in the row once). On the TV the tile that had the focus then
    /// stays where it is and plays the new episode: one swapped for another under the focus
    /// looked focused but did nothing until the focus moved off it and back.
    func stableIDs() -> [ContinueRowEntry] {
        var shows: [String: Int] = [:]
        for e in self { if let s = e.showKey { shows[s, default: 0] += 1 } }
        return map { e in
            if let s = e.showKey, shows[s] == 1 { return ContinueRowEntry(id: "show:" + s, entry: e) }
            return ContinueRowEntry(id: e.key, entry: e)
        }
    }
}

/// A Continue Watching entry with its tile's id (see `stableIDs`).
public struct ContinueRowEntry: Identifiable {
    public let id: String
    public let entry: ContinueEntry
}
