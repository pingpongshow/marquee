import Foundation
import MarqueeAPI
import OpenAPIRuntime

public typealias Library = Components.Schemas.Library
public typealias Hub = Components.Schemas.Hub
public typealias HomeEntry = Components.Schemas.HomeEntry
public typealias Playlist = Components.Schemas.Playlist
public typealias PlaylistEntry = Components.Schemas.PlaylistEntry
public typealias PlaylistSharing = Components.Schemas.PlaylistSharing
public typealias PlaylistShareTarget = Components.Schemas.PlaylistShareTarget
public typealias PlaylistFolder = Components.Schemas.PlaylistFolder
public typealias ItemPage = Components.Schemas.ItemPage
public typealias Person = Components.Schemas.PersonDetail
public typealias SearchResults = Components.Schemas.SearchResults
public typealias PlaybackSession = Components.Schemas.PlaybackSession
public typealias Marker = Components.Schemas.Marker
public typealias LibraryFilters = Components.Schemas.LibraryFilters
public typealias ItemSort = Components.Parameters.Sort
public typealias Review = Components.Schemas.Review
public typealias ItemReviews = Components.Schemas.ItemReviews
public typealias CommunityRating = Components.Schemas.CommunityRating
public typealias ItemTrailer = Components.Schemas.ItemTrailer

/// Data access used by the app screens.
@MainActor
public extension AppSession {
    private var api: Client {
        get throws {
            guard let client else { throw MarqueeError(t("Not connected")) }
            return client
        }
    }

    func libraries() async throws -> [Library] { try await api.listLibraries().ok.body.json }

    /// Home's rows. `vod` adds Watch on VOD (id vod-suggestions, its titles in vodEntries);
    /// `mixed` puts films and series on demand into the suggestion rows instead (in
    /// mixedEntries), leaving that row out.
    func hubs(vod: Bool = false, mixed: Bool = false) async throws -> [Hub] {
        try await api.homeHubs(query: .init(vod: vod ? true : nil, mixed: mixed ? true : nil)).ok.body.json
    }

    /// One Home row in full, for its See all: up to `limit` library titles, and with `mixed` as
    /// many on demand again (in mixedEntries).
    func hub(_ id: String, mixed: Bool = true, limit: Int = 100) async throws -> Hub {
        switch try await api.homeHub(path: .init(hubId: id), query: .init(mixed: mixed ? true : nil, limit: limit)) {
        case .ok(let ok): return try ok.body.json
        case .notFound: throw MarqueeError(t("This row isn't on your Home any more."))
        default: throw MarqueeError(t("The server didn't answer"))
        }
    }

    func items(library: Int64, sort: ItemSort = .title, offset: Int = 0, limit: Int = 100,
               watch: Operations.ListLibraryItems.Input.Query.WatchPayload? = nil, genre: String? = nil,
               type: Schemas.ItemType? = nil, decade: Int? = nil, minMyRating: Int? = nil,
               favorites: Bool = false, seed: Int64? = nil) async throws -> Schemas.ItemPage {
        // minMyRating: only what this person rated at least that (0–10; 8 = 4 stars).
        // favorites: only this person's favourites (the heart, USER-12).
        // seed: with the Random sort, the same shuffle on every page (BROWSE-2).
        try await api.listLibraryItems(path: .init(libraryId: library),
                                       query: .init(_type: type, sort: sort, offset: offset, limit: limit, watch: watch, genre: genre,
                                                    decade: decade, minMyRating: minMyRating, favorites: favorites ? true : nil, seed: seed)).ok.body.json
    }

    func filters(library: Int64, type: Schemas.ItemType? = nil) async throws -> LibraryFilters {
        try await api.libraryFilters(path: .init(libraryId: library), query: .init(_type: type)).ok.body.json
    }

    func item(_ id: Int64) async throws -> ItemDetail { try await api.getItem(path: .init(itemId: id)).ok.body.json }

    func children(_ id: Int64) async throws -> [Item] {
        try await api.listItemChildren(path: .init(itemId: id), query: .init(limit: 500)).ok.body.json.items
    }

    /// An artist's most-listened tracks in the library (MUSIC-15).
    func popularTracks(_ artistID: Int64) async throws -> [Item] {
        try await api.listPopularTracks(path: .init(itemId: artistID)).ok.body.json.items
    }

    /// An artist's top songs for this person (MUSIC-24): their favourites, songs they rated 3.5
    /// stars or more, and what's popular, best first.
    func topSongs(_ artistID: Int64, offset: Int = 0, limit: Int) async throws -> ItemPage {
        try await api.listTopSongs(path: .init(itemId: artistID), query: .init(offset: offset, limit: limit)).ok.body.json
    }

    /// Playable items under a container, in play order.
    func leaves(_ id: Int64, shuffle: Bool = false, unwatched: Bool = false) async throws -> [Item] {
        try await api.itemLeaves(path: .init(itemId: id), query: .init(shuffle: shuffle, unwatched: unwatched)).ok.body.json
    }

    func related(_ id: Int64) async throws -> [Item] { try await api.relatedItems(path: .init(itemId: id)).ok.body.json }

    /// A movie's or show's trailer (PLAY-22): a local trailer extra, or TMDB's YouTube trailer;
    /// nil when it has none. UI tests fake a YouTube one with -marquee-test-youtube-trailer.
    func trailer(_ id: Int64) async throws -> ItemTrailer? {
        if ProcessInfo.processInfo.arguments.contains("-marquee-test-youtube-trailer") {
            return ItemTrailer(source: .youtube, youtubeKey: "dQw4w9WgXcQ",
                               url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ", name: "Test Trailer")
        }
        switch try await api.getItemTrailer(path: .init(itemId: id)) {
        case let .ok(ok): return try ok.body.json
        case .notFound: return nil
        default: throw MarqueeError(t("Couldn't look up the trailer"))
        }
    }

    func person(_ id: Int64) async throws -> Person { try await api.getPerson(path: .init(personId: id)).ok.body.json }

    func search(_ q: String, limit: Int = 20) async throws -> SearchResults {
        try await api.search(query: .init(q: q, limit: limit)).ok.body.json
    }

    func next(after episode: Int64) async -> Item? {
        guard case let .ok(ok) = try? await api.nextItem(path: .init(itemId: episode)) else { return nil }
        return try? ok.body.json
    }

    /// Marks watched or unwatched. Kept on the device and sent later when the server can't be
    /// reached (USER-18): returns false then.
    @discardableResult
    func setWatched(_ id: Int64, _ watched: Bool) async throws -> Bool {
        try await OfflineSync.shared.submit(.watched(id, watched))
    }

    /// Hides a movie or video, or an episode's whole show, from Continue Watching until it's
    /// watched again; the resume position is kept (USER-6).
    func removeFromContinueWatching(_ id: Int64) async throws {
        switch try await api.removeFromContinueWatching(path: .init(itemId: id)) {
        case .noContent: return
        case .notFound(let r): throw MarqueeError((try? r.body.json.message) ?? t("This can't be removed from Continue Watching."))
        default: throw MarqueeError(t("Couldn't remove it from Continue Watching."))
        }
    }

    /// Adds to or removes from the watchlist (USER-8); kept to sync later when offline.
    @discardableResult
    func setWatchlist(_ id: Int64, _ on: Bool) async throws -> Bool {
        try await OfflineSync.shared.submit(.watchlist(id, on))
    }

    /// Makes an item one of this person's favourites (the heart) or not (USER-12); kept to sync
    /// later when offline (returns false then).
    @discardableResult
    func setItemFavorite(_ id: Int64, _ on: Bool) async throws -> Bool {
        try await OfflineSync.shared.submit(.favorite(id, on))
    }

    /// Gives a song this person's thumbs down, or takes it back (MUSIC-25). Kept to send later
    /// when the server can't be reached (USER-18). Returns true when the server took it.
    @discardableResult
    func setDisliked(_ id: Int64, _ on: Bool) async throws -> Bool {
        try await OfflineSync.shared.submit(.dislike(id, on))
    }

    /// Gives a song, film or show this person's thumbs up, or takes it back (USER-21); an
    /// episode's goes on its show. Kept to send later when the server can't be reached (USER-18).
    @discardableResult
    func setLiked(_ id: Int64, _ on: Bool) async throws -> Bool {
        try await OfflineSync.shared.submit(.like(id, on))
    }

    func watchlist() async throws -> [Item] { try await api.getWatchlist().ok.body.json }

    /// Not interested (USER-16): stops suggesting a movie or show to this person (on), or
    /// suggests it again.
    func setNotInterested(_ id: Int64, _ on: Bool) async throws {
        if on {
            _ = try await api.markNotInterested(path: .init(itemId: id)).noContent
        } else {
            _ = try await api.unmarkNotInterested(path: .init(itemId: id)).noContent
        }
    }

    /// Music playlists (`kind: .audio`), or the person's collections of a video library
    /// (`kind: .video` with the library, USER-23): their own and the ones shared that they accepted.
    func playlists(kind: Schemas.PlaylistKind? = nil, libraryId: Int64? = nil) async throws -> [Playlist] {
        try await api.listPlaylists(query: .init(kind: kind, libraryId: libraryId)).ok.body.json
    }

    /// Everyone's ratings and comments on an item, with the average.
    func reviews(_ id: Int64) async throws -> ItemReviews {
        try await api.itemReviews(path: .init(itemId: id)).ok.body.json
    }

    /// Sets your comment on an item (up to 2000 characters); an empty one removes it.
    /// Kept to sync later when offline (returns false then).
    @discardableResult
    func setComment(_ id: Int64, _ comment: String) async throws -> Bool {
        try await OfflineSync.shared.submit(.comment(id, comment))
    }

    /// Removes a person's comment and rating (your own, or anyone's for an administrator).
    /// Kept to sync later when offline (returns false then).
    @discardableResult
    func deleteReview(_ id: Int64, userID: Int64) async throws -> Bool {
        try await OfflineSync.shared.submit(.deleteReview(id, user: userID))
    }

    func playlist(_ id: Int64) async throws -> Playlist {
        switch try await api.getPlaylist(path: .init(playlistId: id)) {
        case let .ok(ok): return try ok.body.json
        case .notFound: throw MarqueeError(t("It's gone: deleted, or no longer shared with you."))
        default: throw MarqueeError(t("The server didn't answer as expected."))
        }
    }

    /// Every entry of the playlist. The server sends at most 2000 at a time: the rest are asked
    /// for until its total is reached (the editor saves the list it was given, and one page of a
    /// longer playlist dropped everything after it).
    func playlistItems(_ id: Int64) async throws -> [PlaylistEntry] {
        var all: [PlaylistEntry] = []
        var seen = Set<Int64>()
        var offset = 0
        while true {
            let page = try await api.listPlaylistItems(path: .init(playlistId: id), query: .init(offset: offset, limit: 2000)).ok.body.json
            // An entry sent twice (the playlist changed between pages) is kept once.
            for e in page.items where seen.insert(e.entryId).inserted { all.append(e) }
            offset += page.items.count
            if page.items.isEmpty || offset >= page.total { return all }
        }
    }

    func addToPlaylist(_ playlist: Int64, items: [Int64]) async throws {
        switch try await api.addPlaylistItems(path: .init(playlistId: playlist), body: .json(.init(itemIds: items))) {
        case .ok: return
        case .badRequest(let r): throw MarqueeError((try? r.body.json.message) ?? t("Those items can't go in this playlist."))
        default: throw MarqueeError(t("Couldn't add to the playlist."))
        }
    }

    /// A music playlist, or a collection (`kind: .video`) in the video library given: a
    /// collection belongs to one library and holds only its titles (USER-23).
    func createPlaylist(title: String, kind: Schemas.PlaylistKind, libraryId: Int64? = nil, items: [Int64]) async throws -> Playlist {
        let collection = kind == .video
        switch try await api.createPlaylist(body: .json(.init(title: title, kind: kind, itemIds: items, libraryId: libraryId))) {
        case let .created(r): return try r.body.json
        case let .badRequest(r): throw MarqueeError((try? r.body.json.message) ?? (collection ? t("This library doesn't take collections.") : t("Couldn't make the playlist.")))
        default: throw MarqueeError(collection ? t("Couldn't make the collection.") : t("Couldn't make the playlist."))
        }
    }

    func renamePlaylist(_ id: Int64, title: String) async throws -> Playlist {
        switch try await api.updatePlaylist(path: .init(playlistId: id), body: .json(.init(title: title))) {
        case let .ok(r): return try r.body.json
        case let .badRequest(r): throw MarqueeError((try? r.body.json.message) ?? t("That name can't be used."))
        case .notFound: throw MarqueeError(t("It's gone."))
        default: throw MarqueeError(t("Couldn't rename it."))
        }
    }

    // MARK: A playlist's or collection's own picture (MUSIC-30)

    /// Gives it a picture from an image file's bytes (JPEG, PNG or WebP, up to 20 MB), in place
    /// of the mosaic. Only its owner can.
    func uploadPlaylistImage(_ id: Int64, data: Data) async throws -> Playlist {
        switch try await api.uploadPlaylistImage(path: .init(playlistId: id), body: .image_Ast_(HTTPBody(data))) {
        case let .ok(r): return try r.body.json
        case let .badRequest(r): throw MarqueeError((try? r.body.json.message) ?? t("That image can't be used."))
        case .notFound: throw MarqueeError(t("Only its owner can change the picture."))
        default: throw MarqueeError(t("Couldn't save the picture."))
        }
    }

    /// Gives it the picture at a web address: the server downloads it and keeps its own copy.
    func setPlaylistImageLink(_ id: Int64, url: String) async throws -> Playlist {
        switch try await api.setPlaylistImageLink(path: .init(playlistId: id), body: .json(.init(url: url))) {
        case let .ok(r): return try r.body.json
        case let .badRequest(r): throw MarqueeError((try? r.body.json.message) ?? t("That link can't be used."))
        case .notFound: throw MarqueeError(t("Only its owner can change the picture."))
        default: throw MarqueeError(t("Couldn't save the picture."))
        }
    }

    /// Back to the mosaic of what's in it.
    func removePlaylistImage(_ id: Int64) async throws -> Playlist {
        switch try await api.removePlaylistImage(path: .init(playlistId: id)) {
        case let .ok(r): return try r.body.json
        case .notFound: throw MarqueeError(t("Only its owner can change the picture."))
        default: throw MarqueeError(t("Couldn't remove the picture."))
        }
    }

    /// Takes one entry out of a playlist or collection.
    func removePlaylistItem(_ playlist: Int64, entryID: Int64) async throws {
        switch try await api.removePlaylistItem(path: .init(playlistId: playlist, entryId: entryID)) {
        case .noContent, .notFound: return
        default: throw MarqueeError(t("Couldn't remove it."))
        }
    }

    func deletePlaylist(_ id: Int64) async throws {
        switch try await api.deletePlaylist(path: .init(playlistId: id)) {
        case .noContent, .notFound: return
        default: throw MarqueeError(t("Couldn't delete it."))
        }
    }

    // MARK: Editing and combining playlists (MUSIC-29)

    /// Saves a playlist's new order in one go: the entries listed stay, in that order, and the
    /// rest are removed (the editor's sort, drag, remove duplicates and delete).
    @discardableResult
    func setPlaylistItems(_ playlist: Int64, entryIDs: [Int64]) async throws -> Playlist {
        switch try await api.setPlaylistItems(path: .init(playlistId: playlist), body: .json(.init(entryIds: entryIDs))) {
        case let .ok(ok): return try ok.body.json
        case let .badRequest(r): throw MarqueeError((try? r.body.json.message) ?? t("This playlist can't be changed."))
        case .notFound: throw MarqueeError(t("This playlist is gone."))
        default: throw MarqueeError(t("Couldn't save the playlist."))
        }
    }

    /// Combines playlists, in the order given, into a new one (`title`) or the end of one of
    /// this person's (`into`). Returns the playlist they went into.
    func mergePlaylists(_ sources: [Int64], into: Int64?, title: String?, skipDuplicates: Bool, deleteSources: Bool) async throws -> Playlist {
        let body = Schemas.PlaylistMerge(sourceIds: sources, intoId: into, title: title, skipDuplicates: skipDuplicates, deleteSources: deleteSources)
        switch try await api.mergePlaylists(body: .json(body)) {
        case let .ok(ok): return try ok.body.json
        case let .badRequest(r): throw MarqueeError((try? r.body.json.message) ?? t("Those playlists can't be combined."))
        case .notFound: throw MarqueeError(t("One of those playlists is gone."))
        default: throw MarqueeError(t("Couldn't combine the playlists."))
        }
    }

    // MARK: Sharing playlists (MUSIC-24)

    /// Who your playlist is shared with.
    func playlistSharing(_ id: Int64) async throws -> PlaylistSharing {
        try await api.getPlaylistSharing(path: .init(playlistId: id)).ok.body.json
    }

    /// Chooses who your playlist is shared with. They see it once they accept. `all` (everyone
    /// on the server) is for admins; the server refuses it from anyone else, and nil leaves it.
    func setPlaylistSharing(_ id: Int64, userIDs: [Int64], all: Bool?) async throws -> PlaylistSharing {
        switch try await api.setPlaylistSharing(path: .init(playlistId: id), body: .json(.init(userIds: userIDs, all: all))) {
        case let .ok(ok): return try ok.body.json
        case let .forbidden(r): throw MarqueeError((try? r.body.json.message) ?? t("Only an administrator can share a playlist with everyone."))
        case .notFound: throw MarqueeError(t("This playlist is gone."))
        default: throw MarqueeError(t("Couldn't save who it's shared with."))
        }
    }

    /// The people on this server you can share a playlist with.
    func playlistShareTargets() async throws -> [PlaylistShareTarget] {
        try await api.listPlaylistShareTargets().ok.body.json
    }

    /// Playlists shared with you that you haven't accepted yet.
    func playlistInvites() async throws -> [Playlist] {
        try await api.listPlaylistInvites().ok.body.json
    }

    /// Accepts a playlist shared with you: it joins your playlists, read-only.
    func acceptPlaylistShare(_ id: Int64) async throws -> Playlist {
        switch try await api.acceptPlaylistShare(path: .init(playlistId: id)) {
        case let .ok(ok): return try ok.body.json
        case .notFound: throw MarqueeError(t("This playlist is no longer shared with you."))
        default: throw MarqueeError(t("Couldn't accept the playlist."))
        }
    }

    /// Declines a playlist shared with you, or removes it from your playlists. The owner's stays;
    /// getting it back takes them sharing it again.
    func removePlaylistShare(_ id: Int64) async throws {
        switch try await api.removePlaylistShare(path: .init(playlistId: id)) {
        case .noContent, .notFound: return
        default: throw MarqueeError(t("Couldn't remove the playlist."))
        }
    }

    // MARK: Playlist folders (MUSIC-28)

    /// Your playlist folders, by name. Each playlist's `folderId` says which one it's in.
    func playlistFolders() async throws -> [PlaylistFolder] {
        try await api.listPlaylistFolders().ok.body.json
    }

    func createPlaylistFolder(name: String) async throws -> PlaylistFolder {
        switch try await api.createPlaylistFolder(body: .json(.init(name: name))) {
        case let .created(r): return try r.body.json
        default: throw MarqueeError(t("Couldn't make the folder."))
        }
    }

    func renamePlaylistFolder(_ id: Int64, name: String) async throws -> PlaylistFolder {
        switch try await api.renamePlaylistFolder(path: .init(folderId: id), body: .json(.init(name: name))) {
        case let .ok(r): return try r.body.json
        case .notFound: throw MarqueeError(t("This folder is gone."))
        default: throw MarqueeError(t("Couldn't rename the folder."))
        }
    }

    /// Deletes a folder. Its playlists aren't deleted: they go back to the top level.
    func deletePlaylistFolder(_ id: Int64) async throws {
        switch try await api.deletePlaylistFolder(path: .init(folderId: id)) {
        case .noContent, .notFound: return
        default: throw MarqueeError(t("Couldn't delete the folder."))
        }
    }

    /// Puts a playlist in a folder, taking it out of any other.
    func addPlaylistToFolder(_ folder: Int64, playlist: Int64) async throws {
        switch try await api.addPlaylistToFolder(path: .init(folderId: folder, playlistId: playlist)) {
        case .noContent: return
        case .notFound: throw MarqueeError(t("That folder or playlist is gone."))
        default: throw MarqueeError(t("Couldn't move the playlist."))
        }
    }

    /// Takes a playlist out of its folder, back to the top level.
    func removePlaylistFromFolder(_ folder: Int64, playlist: Int64) async throws {
        switch try await api.removePlaylistFromFolder(path: .init(folderId: folder, playlistId: playlist)) {
        case .noContent, .notFound: return
        default: throw MarqueeError(t("Couldn't take the playlist out of the folder."))
        }
    }

    func approveQuickConnect(code: String) async throws -> String {
        switch try await api.authorizeQuickConnect(body: .json(.init(code: code))) {
        case .ok(let ok): return try ok.body.json.deviceName
        case .notFound(let r): throw MarqueeError((try? r.body.json.message) ?? t("That code isn't valid."))
        case .tooManyRequests: throw MarqueeError(t("Too many attempts. Wait a minute."))
        default: throw MarqueeError(t("Couldn't link the device."))
        }
    }

    func switchableProfiles() async throws -> [Schemas.Profile] { try await api.listProfiles().ok.body.json }
}

// MARK: - Display helpers

public extension Components.Schemas.ItemSummary {
    var isPlayableVideo: Bool { _type == .movie || _type == .episode || _type == .video }
    var isMusic: Bool { _type == .track || _type == .album || _type == .artist }
    var progress: Double? {
        guard let off = viewOffsetMs, off > 0, let d = durationMs, d > 0 else { return nil }
        return min(1, Double(off) / Double(d))
    }
    var watched: Bool {
        switch _type {
        case .show, .season: leafCount > 0 && (watchedLeafCount ?? 0) >= leafCount
        default: (viewCount ?? 0) > 0
        }
    }
    /// Watched with nothing left to finish: a played video not part-way through a rewatch, or a
    /// show or season with every episode played. Mark Watched is offered when this is false.
    var isFullyWatched: Bool {
        switch _type {
        case .show, .season: watched
        default: watched && (viewOffsetMs ?? 0) == 0
        }
    }
    /// Whether there's anything to mark unwatched: a video played or part-way through (as in
    /// Continue Watching), or a show or season with an episode played.
    var hasWatchState: Bool {
        switch _type {
        case .show, .season: (watchedLeafCount ?? 0) > 0
        default: (viewCount ?? 0) > 0 || (viewOffsetMs ?? 0) > 0
        }
    }
    var unwatchedCount: Int {
        (_type == .show || _type == .season) ? max(0, leafCount - (watchedLeafCount ?? 0)) : 0
    }
    /// The line under a poster.
    var subtitle: String {
        switch _type {
        case .episode:
            let s = parentTitle.map { "\($0) · " } ?? ""
            return s + t("E{episode}", ["episode": index ?? 0])
        case .season: return tn("{count} episode", "{count} episodes", leafCount)
        case .show: return tn("{count} season", "{count} seasons", childCount)
        case .album: return [artistCredit ?? parentTitle, year.map(String.init)].compactMap { $0 }.joined(separator: " · ")
        case .artist: return tn("{count} album", "{count} albums", childCount)
        case .track: return artistCredit ?? grandparentTitle ?? ""
        default: return year.map(String.init) ?? ""
        }
    }
}

public func formatDuration(ms: Int64?) -> String {
    guard let ms, ms > 0 else { return "" }
    let m = Int(ms / 60000)
    return m >= 60 ? t("{hours} hr {minutes} min", ["hours": m / 60, "minutes": m % 60]) : t("{minutes} min", ["minutes": m])
}

public func formatTime(seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let s = Int(seconds)
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

/// ItemDetail is generated as allOf(summary, details); these name the two halves.
public extension Components.Schemas.ItemDetail {
    var base: Item { value1 }
    var info: Value2Payload { value2 }
    var id: Int64 { value1.id }
    var title: String { value1.title }
    var type: Schemas.ItemType { value1._type }
}

extension Components.Schemas.ItemSummary: Identifiable {}
extension Components.Schemas.Profile: Identifiable {}
extension Components.Schemas.Playlist: Identifiable {}
