import MarqueeKit
import SwiftUI

/// Asks MainView to show the add-to-playlist (or, for a video, add-to-my-collection) sheet: menus
/// can't present sheets themselves.
@MainActor @Observable
final class PlaylistPicker {
    static let shared = PlaylistPicker()
    var item: Item?
}

/// A menu action that failed; MainView shows it as an alert (menus close before they could).
@MainActor @Observable
final class ActionError {
    static let shared = ActionError()
    var message: String?

    /// Runs an action, keeping what went wrong to show.
    static func run(_ work: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await work() } catch is CancellationError {} catch { shared.message = error.localizedDescription }
        }
    }
}

extension MusicPlayer {
    /// Starts a station from a track, album or artist; what went wrong, if it can't, is shown.
    func startRadio(_ item: Item, app: AppSession) { startRadio(itemID: item.id, app: app) }

    func startRadio(itemID: Int64, app: AppSession) {
        let req = RadioRequest(seed: .item, itemId: itemID, limit: 50)
        ActionError.run {
            let st = try await app.radio(req)
            guard !st.items.isEmpty else { throw MarqueeError(t("Couldn't find anything to play for this station.")) }
            self.playStation(st, radio: req)
        }
    }
}

/// The small button on a song's row: a radio seeded with that song. On the TV it's one more focus
/// target along the row. A radio needs the server, so it isn't there while offline.
struct TrackRadioButton: View {
    @Environment(AppSession.self) private var app
    @Environment(MusicPlayer.self) private var music
    private let trackID: Int64

    init(track: Item) { trackID = track.id }
    init(trackID: Int64) { self.trackID = trackID }

    var body: some View {
        if !app.isOffline {
            Button { music.startRadio(itemID: trackID, app: app) } label: {
                Image(systemName: "music.note")
                    .font(.system(size: isTV ? 22 : 13))
                    .foregroundStyle(.tertiary)
                    .frame(minWidth: isTV ? 50 : 30, minHeight: isTV ? 50 : 30)
                    .contentShape(Rectangle())
            }
            #if !os(tvOS)
            .buttonStyle(.plain)
            #endif
            .fixedSize()
            .accessibilityLabel(t("Track Radio"))
            .accessibilityIdentifier("trackRadio.\(trackID)")
        }
    }
}

/// A menu entry that opens a page. On the Mac a context menu is outside the navigation stack, so
/// it goes through MacNavigation.
struct RouteMenuItem<Label: View>: View {
    let route: Route
    @ViewBuilder let label: Label

    var body: some View {
        #if os(macOS)
        Button { MacNavigation.shared.push(route) } label: { label }
        #else
        NavigationLink(value: route) { label }
        #endif
    }
}

/// Queue and playlist actions for any item (context menus and "…" buttons).
struct ItemMenuItems: View {
    @Environment(AppSession.self) private var app
    @Environment(MusicPlayer.self) private var music
    let item: Item
    /// Watchlist and favourite entries; off where the page shows its own live buttons for them
    /// (Watched then keeps only the mark the page's button doesn't make).
    var showsLibraryState = true

    var body: some View {
        if item.isMusic {
            if [.track, .album, .artist].contains(item._type) {
                Button { music.startRadio(item, app: app) } label: { Label(t("Start Radio"), systemImage: "dot.radiowaves.left.and.right") }
            }
            if item._type == .track {
                Button { JourneyPicker.shared.from = item } label: { Label(t("Sound Journey…"), systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
            }
            Button { ActionError.run { music.playNext(try await leaves()) } } label: { Label(t("Play Next"), systemImage: "text.line.first.and.arrowtriangle.forward") }
            Button { ActionError.run { music.addToQueue(try await leaves()) } } label: { Label(t("Add to Queue"), systemImage: "text.line.last.and.arrowtriangle.forward") }
            if item._type != .track {
                Button { ActionError.run { music.play(try await leaves(), shuffle: true, source: item.title) } } label: { Label(t("Shuffle"), systemImage: "shuffle") }
            }
        }
        if item._type == .episode, let show = item.grandparentId {
            // Continue Watching, On Deck and episode tiles: the show's page.
            RouteMenuItem(route: .item(show)) { Label(t("Go to Show"), systemImage: "tv") }
        }
        if item.isMusic {
            Button { PlaylistPicker.shared.item = item } label: { Label(t("Add to Playlist…"), systemImage: "text.badge.plus") }
        } else if CollectionLibraries.shared.takes(item) {
            // One of the person's own collections in the item's library (USER-23).
            Button { PlaylistPicker.shared.item = item } label: { Label(t("Add to My Collection…"), systemImage: "rectangle.stack.badge.plus") }
        }
        if item._type == .track, let album = item.parentId {
            RouteMenuItem(route: .item(album)) { Label(t("Go to Album"), systemImage: "square.stack") }
        }
        if item._type == .track || item._type == .album, let artist = item._type == .track ? item.grandparentId : item.parentId {
            RouteMenuItem(route: .item(artist)) { Label(t("Go to Artist"), systemImage: "music.mic") }
        }
        if showsLibraryState, FavoriteStore.canFavorite(item) {
            // The heart (USER-12): this session's change counts (the tile's data may be older).
            let fav = FavoriteStore.shared.isFavorite(item)
            Button { FavoriteStore.shared.set(item, !fav, app: app) } label: {
                Label(fav ? t("Remove from favourites") : t("Add to favourites"), systemImage: fav ? "heart.slash" : "heart")
            }
        }
        ThumbsDownMenuItem(item: item)
        if showsLibraryState, [.movie, .show, .episode, .video].contains(item._type) {
            let listed = WatchlistStore.shared.isListed(item)
            Button { WatchlistStore.shared.set(item, !listed, app: app) } label: {
                Label(listed ? t("Remove from Watchlist") : t("Add to Watchlist"), systemImage: listed ? "bookmark.slash" : "bookmark")
            }
        }
        if item.isPlayableVideo || item._type == .show || item._type == .season {
            // This session's marks count (the tile's own data may be older). Something part-way
            // through (Continue Watching) offers both. A page with its own Watched button leaves
            // out the one that button does.
            let store = WatchStore.shared
            let pageButtonWatches: Bool? = showsLibraryState ? nil : !store.watched(item)
            if !store.fullyWatched(item), pageButtonWatches != true {
                Button { store.mark(item, watched: true, app: app) } label: {
                    Label(t("Mark Watched"), systemImage: "checkmark.circle")
                }
            }
            if store.hasWatchState(item), pageButtonWatches != false {
                Button { store.mark(item, watched: false, app: app) } label: {
                    Label(t("Mark Unwatched"), systemImage: "circle")
                }
            }
        }
    }

    private func leaves() async throws -> [Item] {
        item._type == .track ? [item] : try await app.leaves(item.id)
    }
}

/// Pick or create a playlist for a music item; for a video one, a collection of the person's
/// own in the item's library (USER-23). The item goes in as it is: a show stays a show.
struct AddToPlaylistSheet: View {
    @Environment(AppSession.self) private var app
    @Environment(\.dismiss) private var dismiss
    let item: Item
    @State private var playlists: [Playlist] = []
    @State private var newTitle = ""
    @State private var error: String?
    @State private var done: String?
    /// From a tap until the sheet closes: a second tap would add the item twice (or make two
    /// playlists).
    @State private var working = false

    private var collection: Bool { !item.isMusic }
    private var kind: Schemas.PlaylistKind { collection ? .video : .audio }
    /// A collection belongs to the item's library.
    private var libraryID: Int64? { collection ? item.libraryId : nil }

    var body: some View {
        NavigationStack {
            List {
                if let done { Label(t("Added to {title}", ["title": done]), systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                if let error { ErrorBanner(message: error) }
                Section(collection ? t("New collection") : t("New playlist")) {
                    HStack {
                        TextField(t("Name"), text: $newTitle)
                        Button(t("Create")) {
                            let title = newTitle.trimmingCharacters(in: .whitespaces)
                            run { try await app.createPlaylist(title: title, kind: kind, libraryId: libraryID, items: [item.id]).title }
                        }
                        .disabled(working || newTitle.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                Section(collection ? t("My collections") : t("Playlists")) {
                    ForEach(playlists, id: \.id) { p in
                        Button {
                            run {
                                try await app.addToPlaylist(p.id, items: [item.id])
                                return p.title
                            }
                        } label: {
                            LabeledContent(p.title, value: "\(p.itemCount)")
                        }
                        .disabled(working)
                    }
                }
            }
            .fittingNavigationTitle(collection ? t("Add to My Collection") : t("Add to Playlist"))
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(t("Cancel")) { dismiss() } } }
            // Ones shared with this person can't be changed by them.
            .task { playlists = ((try? await app.playlists(kind: kind, libraryId: libraryID)) ?? []).filter { $0.readOnly != true } }
        }
    }

    /// Adds (or creates), once: says where it went and closes. A failure lets the person try again.
    private func run(_ add: @escaping @MainActor () async throws -> String) {
        guard !working else { return }
        working = true
        error = nil
        Task {
            do {
                done = try await add()
                // Playlist pages that are open show it (an editor saving a list from before the
                // add would take it out again).
                PlaylistChanges.shared.changed()
                try? await Task.sleep(for: .milliseconds(700))
                dismiss()
            } catch {
                self.error = error.localizedDescription
                working = false
            }
        }
    }
}
