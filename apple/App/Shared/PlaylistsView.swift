import MarqueeKit
import SwiftUI

/// Bumped when a playlist leaves or joins the person's own (accepted, or removed from a pushed
/// page): the lists showing them load again.
@MainActor @Observable
final class PlaylistChanges {
    static let shared = PlaylistChanges()
    var version = 0

    func changed() {
        version += 1
        HomeChanges.shared.version += 1
    }
}

/// A playlist's or collection's artwork: the picture its owner gave it, or a mosaic of what's in it.
struct PlaylistMosaic: View {
    @Environment(AppSession.self) private var app
    let playlist: Playlist
    var size: CGFloat

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.25))
            Image(systemName: playlist.isCollection ? "rectangle.stack" : "music.note.list").font(.title).foregroundStyle(.secondary)
            if let own = app.playlistImageURL(playlist, width: Int(size)) {
                // Its owner's picture (MUSIC-30), in place of the mosaic.
                CachedImage(fill: own)
            } else if playlist.imageIds.count >= 4 {
                Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                    GridRow { tile(0); tile(1) }
                    GridRow { tile(2); tile(3) }
                }
            } else if let first = playlist.imageIds.first {
                CachedImage(fill: app.imageURL(first, width: Int(size)))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func tile(_ i: Int) -> some View {
        CachedImage(fill: app.imageURL(playlist.imageIds[i], width: Int(size / 2)))
            .frame(width: size / 2, height: size / 2).clipped()
    }
}

/// A playlist's (or one of the person's collections') cover, title and length; opens it.
struct PlaylistCard: View {
    let playlist: Playlist
    var size: CGFloat

    var body: some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink(value: Route.playlist(playlist.id)) { PlaylistMosaic(playlist: playlist, size: size) }
                .buttonStyle(.card)
                .accessibilityLabel(playlist.title)
            titles
        }
        .frame(width: size)
        #else
        NavigationLink(value: Route.playlist(playlist.id)) {
            VStack(alignment: .leading, spacing: 6) {
                PlaylistMosaic(playlist: playlist, size: size)
                titles
            }
            .frame(width: size)
        }
        .buttonStyle(.plain)
        #endif
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(playlist.title).font(.subheadline.weight(.medium)).lineLimit(1)
            Text(playlist.countText).font(.caption).foregroundStyle(.secondary)
            if let owner = playlist.sharedBy {
                Text(owner).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .accessibilityIdentifier("playlist.sharedBy")
            }
        }
    }
}

extension Playlist {
    /// A video playlist is one of the person's collections (USER-23): titles of one video
    /// library that open their own pages. Only music playlists are called playlists.
    var isCollection: Bool { kind == .video }

    /// "12 tracks", or "3 titles" for a collection.
    var countText: String {
        isCollection ? tn("{count} title", "{count} titles", itemCount) : tn("{count} track", "{count} tracks", itemCount)
    }

    /// "Shared by <owner>", on a playlist someone else shared with this person.
    var sharedBy: String? {
        guard readOnly == true else { return nil }
        return ownerName.map { t("Shared by {name}", ["name": $0]) } ?? t("Shared with you")
    }
}

/// A playlist or collection someone shared with this person, waiting for them to accept (MUSIC-24).
struct PlaylistInviteRow: View {
    let playlist: Playlist
    let accept: () -> Void
    let decline: () -> Void

    #if os(tvOS)
    private let cover: CGFloat = 140
    #else
    private let cover: CGFloat = 64
    #endif

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                titles
                Spacer(minLength: 16)
                buttons
            }
            VStack(alignment: .leading, spacing: 10) {
                titles
                buttons
            }
        }
        .padding(isTV ? 24 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playlistInvite.\(playlist.id)")
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private var titles: some View {
        HStack(spacing: 12) {
            PlaylistMosaic(playlist: playlist, size: cover)
            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(playlist.sharedBy ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(playlist.countText)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: isTV ? 24 : 10) {
            Button(t("Accept"), action: accept)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("playlistInvite.accept")
            Button(t("Decline"), action: decline)
                .buttonStyle(.bordered)
                .accessibilityIdentifier("playlistInvite.decline")
        }
        .fixedSize()
    }
}

/// The person's music playlists, in the Music area. (Video ones are collections, kept in their
/// library: USER-23.)
struct PlaylistsView: View {
    @Environment(AppSession.self) private var app
    /// Shows the playlists in this folder of the person's (MUSIC-28); nil, the top level.
    var folderID: Int64? = nil
    @State private var playlists: [Playlist] = []
    /// Playlists shared with this person, waiting for an answer (MUSIC-24).
    @State private var invites: [Playlist] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var naming = false
    @State private var renaming = false
    @State private var confirmingDelete = false
    /// The playlist a new folder from its menu is for.
    @State private var filing: Playlist?
    /// Combine Playlists is open (MUSIC-29).
    @State private var combining = false
    @Environment(\.dismiss) private var dismiss

    private var folders: PlaylistFolders { PlaylistFolders.shared }
    private var folder: PlaylistFolder? { folders.folder(folderID) }

    /// The folder a playlist shows in: one that's gone (or not loaded yet) leaves it at the top level.
    private func shownFolder(_ p: Playlist) -> Int64? {
        folders.folder(p.folderId)?.id
    }

    private var shown: [Playlist] { playlists.filter { shownFolder($0) == folderID } }

    var body: some View {
        ScrollView {
            #if os(tvOS)
            folderButtons.padding(.horizontal, sidePadding).padding(.top, sidePadding)
            #endif
            if folderID == nil, !invites.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(t("Shared with you")).font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    ForEach(invites, id: \.id) { p in
                        PlaylistInviteRow(playlist: p, accept: { accept(p) }, decline: { decline(p) })
                    }
                }
                .padding(.horizontal, sidePadding)
                .padding(.top, sidePadding)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: cell), spacing: 16, alignment: .top)], alignment: .leading, spacing: 20) {
                if folderID == nil, !folders.list.isEmpty {
                    Section {
                        ForEach(folders.list, id: \.id) { f in
                            PlaylistFolderCard(folder: f, count: playlists.filter { $0.folderId == f.id }.count, size: cell)
                        }
                    } header: {
                        Text(t("Folders")).font(.title2.bold()).frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("playlists.folders")
                    }
                }
                section
            }
            .padding(sidePadding)
            if let error, playlists.isEmpty {
                ContentUnavailableView {
                    Label(t("Couldn't load playlists"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button(t("Try Again")) { Task { await load() } }
                }
            } else if !loaded {
                ProgressView().padding(.top, 60)
            } else if folderID != nil, shown.isEmpty {
                ContentUnavailableView(folder == nil ? t("This folder is gone") : t("Nothing in this folder"), systemImage: "folder",
                                       description: Text(folder == nil ? "" : t("Use Folder on a playlist to put it here.")))
                    #if os(tvOS)
                    .focusable()
                    #endif
            } else if playlists.isEmpty, invites.isEmpty, folders.list.isEmpty {
                ContentUnavailableView(t("No playlists"), systemImage: "music.note.list", description: Text(t("Use “Add to Playlist” on any song, album or artist.")))
                    #if os(tvOS)
                    // Something to hold focus: with nothing focusable the TV's sidebar closed
                    // onto an empty page, and Back then left the app instead of reopening it.
                    .focusable()
                    #endif
            }
        }
        .navigationTitle(folder?.name ?? t("Playlists"))
        #if !os(tvOS)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { folderButtons }
            if folderID == nil, playlists.count >= 2 {
                ToolbarItem(placement: .primaryAction) {
                    Button { combining = true } label: { Label(t("Combine Playlists"), systemImage: "arrow.triangle.merge") }
                        .accessibilityIdentifier("playlists.combine")
                }
            }
        }
        .sheet(isPresented: $combining) { CombinePlaylistsSheet(playlists: playlists).macSheetFrame() }
        #endif
        .playlistFolderNamePrompt(isPresented: $naming, putting: filing)
        .playlistFolderRenamePrompt(isPresented: $renaming, folder: folder)
        .alert(t("Delete “{title}”?", ["title": folder?.name ?? ""]), isPresented: $confirmingDelete) {
            Button(t("Delete Folder"), role: .destructive) { deleteFolder() }
            Button(t("Cancel"), role: .cancel) {}
        } message: {
            Text(t("Its playlists aren't deleted: they go back to Playlists."))
        }
        .task {
            if !loaded {
                await load()
            } else {
                await loadInvites() // each time the page is back: someone may have shared one
            }
        }
        .refreshable { await load() }
        .onChange(of: PlaylistChanges.shared.version) { Task { await load() } }
    }

    /// New Folder at the top level; Rename and Delete in a folder.
    @ViewBuilder private var folderButtons: some View {
        if let folder {
            Menu {
                Button(t("Rename Folder…"), systemImage: "pencil") { renaming = true }
                Button(t("Delete Folder…"), systemImage: "trash", role: .destructive) { confirmingDelete = true }
            } label: {
                Label(t("Folder"), systemImage: "folder")
            }
            .accessibilityIdentifier("folder.menu")
            .accessibilityLabel(t("{name} folder", ["name": folder.name]))
        } else if folderID == nil {
            Button { filing = nil; naming = true } label: { Label(t("New Folder"), systemImage: "folder.badge.plus") }
                .accessibilityIdentifier("playlists.newFolder")
        }
    }

    private func deleteFolder() {
        guard let folderID else { return }
        ActionError.run {
            try await app.deletePlaylistFolder(folderID)
            await folders.load(app)
            PlaylistChanges.shared.changed()
            dismiss()
        }
    }

    private func accept(_ p: Playlist) {
        invites.removeAll { $0.id == p.id }
        ActionError.run {
            do {
                _ = try await app.acceptPlaylistShare(p.id)
                PlaylistChanges.shared.changed()
            } catch {
                await loadInvites()
                throw error
            }
        }
    }

    private func decline(_ p: Playlist) {
        invites.removeAll { $0.id == p.id }
        ActionError.run {
            do {
                try await app.removePlaylistShare(p.id)
            } catch {
                await loadInvites()
                throw error
            }
        }
    }

    private func loadInvites() async {
        // A collection's invitation shows in its library.
        if let list = try? await app.playlistInvites() { invites = list.filter { !$0.isCollection } }
    }

    @ViewBuilder private var section: some View {
        let list = shown
        if !list.isEmpty {
            Section {
                ForEach(list, id: \.id) { p in
                    PlaylistCard(playlist: p, size: cell)
                        .contextMenu {
                            Menu {
                                PlaylistFolderMenuItems(playlist: p) { filing = p; naming = true }
                            } label: {
                                Label(p.folderId == nil ? t("Add to Folder") : t("Move to Folder"), systemImage: "folder")
                            }
                        }
                }
            } header: {
                // Headed only when there are folders above.
                if folderID == nil, !folders.list.isEmpty {
                    Text(t("Playlists")).font(.title2.bold()).frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("playlists.audio")
                }
            }
        }
    }

    private func load() async {
        async let asked: Void = loadInvites()
        async let filed: Void = folders.load(app)
        do {
            playlists = try await app.playlists(kind: .audio)
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
        await asked
        await filed
        loaded = true
    }

    #if os(tvOS)
    private let cell: CGFloat = 260
    #else
    private let cell: CGFloat = 150
    #endif
}

/// A music playlist's page; or, for a video one, one of the person's collections (USER-23): a
/// grid of titles that open their own pages. Nothing plays through a collection.
struct PlaylistView: View {
    @Environment(AppSession.self) private var app
    @Environment(MusicPlayer.self) private var music
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    #if !os(tvOS)
    @Environment(Downloads.self) private var downloads
    #endif
    let id: Int64
    @State private var playlist: Playlist?
    @State private var entries: [PlaylistEntry] = []
    @State private var loaded = false
    @State private var error: String?
    /// Someone else's playlist, shared with this person: asking whether to remove it.
    @State private var confirmingRemove = false
    /// A collection's new name being typed, and asking whether to delete it.
    @State private var renaming = false
    @State private var newTitle = ""
    @State private var confirmingDelete = false
    @State private var changingPicture = false
    #if !os(tvOS)
    @State private var sharing = false
    /// The editor is open (MUSIC-29).
    @State private var editing = false
    /// Combine is open, with the library's collections to choose from.
    @State private var combining = false
    @State private var siblings: [Playlist] = []
    #endif

    private var isCollection: Bool { playlist?.isCollection == true }

    var body: some View {
        Group {
            if let p = playlist, p.isCollection { collection(p) } else { tracks }
        }
        .overlay {
            if let error, playlist == nil {
                ContentUnavailableView {
                    Label(t("Couldn't load this"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button(t("Try Again")) { Task { await load() } }
                }
            } else if !loaded {
                ProgressView()
            }
        }
        // No word for it until it has loaded: a collection is never called a playlist.
        // Not on the TV either: there it would stay at the top over the page as it scrolls (the
        // header has the title).
        .navigationTitle(ownTitle(playlist?.title))
        .task { if !loaded { await load() } }
        .refreshable { await load() }
        .onChange(of: PlaylistChanges.shared.version) { Task { await load() } }
        #if !os(tvOS)
        .sheet(isPresented: $sharing) {
            if let playlist { PlaylistShareSheet(playlist: playlist) { Task { await load() } }.macSheetFrame() }
        }
        .sheet(isPresented: $editing) {
            if let playlist { PlaylistEditSheet(playlist: playlist, entries: entries) { Task { await load() } }.macSheetFrame() }
        }
        .sheet(isPresented: $combining) { CombinePlaylistsSheet(playlists: siblings).macSheetFrame() }
        #endif
        .alert(t("Remove “{title}”?", ["title": playlist?.title ?? ""]), isPresented: $confirmingRemove) {
            Button(t("Remove"), role: .destructive) { remove() }
            Button(t("Cancel"), role: .cancel) {}
        } message: {
            Text(isCollection
                 ? t("It goes from your collections. You'd need {name} to share it again to get it back.", ["name": playlist?.ownerName ?? t("the owner")])
                 : t("It goes from your playlists. You'd need {name} to share it again to get it back.", ["name": playlist?.ownerName ?? t("the owner")]))
        }
        .playlistPicture(isPresented: $changingPicture, playlist: playlist) { playlist = $0 }
        .alert(t("Rename Collection"), isPresented: $renaming) {
            TextField(t("Name"), text: $newTitle)
                .accessibilityIdentifier("collection.name")
            Button(t("Rename")) { rename() }
            Button(t("Cancel"), role: .cancel) {}
        }
        .alert(t("Delete “{title}”?", ["title": playlist?.title ?? ""]), isPresented: $confirmingDelete) {
            Button(t("Delete Collection"), role: .destructive) { delete() }
            Button(t("Cancel"), role: .cancel) {}
        } message: {
            Text(t("Only the collection goes: its titles stay in the library."))
        }
    }

    // MARK: A playlist

    private var tracks: some View {
        List {
            if let p = playlist {
                header(p)
                #if !os(tvOS)
                .listRowSeparator(.hidden)
                #endif
            }
            ForEach(Array(entries.enumerated()), id: \.element.entryId) { i, e in
                HStack(spacing: 4) {
                    Button { play(i) } label: {
                        // At iPhone width a song's time joins its subtitle, leaving the title room beside the row's buttons.
                        let time = formatTime(seconds: Double(e.item.durationMs ?? 0) / 1000)
                        let timeInline = sizeClass == .compact
                        HStack(spacing: 12) {
                            ArtworkView(item: e.item, shape: .square, width: 60).frame(width: 44)
                            VStack(alignment: .leading) {
                                Text(e.item.title).lineLimit(1)
                                Text(timeInline ? "\(time) · \(e.item.subtitle)" : e.item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if !timeInline {
                                Text(time).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    .lineLimit(1).fixedSize().layoutPriority(1)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu { ItemMenuItems(item: e.item) }
                    TrackRadioButton(track: e.item)
                    if FavoriteStore.canFavorite(e.item) { RowFavorite(item: e.item) }
                    RowRating(item: e.item, gap: isTV ? 8 : 4)
                }
                .macRowHover()
                .macKeyboardRow(id: Int64(i)) { play(i) }
            }
        }
        .listStyle(.plain)
        .macFocusList(entries.indices.map(Int64.init))
    }

    /// Takes a playlist or collection someone shared off this person's list; theirs stays as it is.
    private func remove() {
        ActionError.run {
            try await app.removePlaylistShare(id)
            #if !os(tvOS)
            downloads.unsyncPlaylist(id)
            #endif
            PlaylistChanges.shared.changed()
            dismiss()
        }
    }

    /// iPhone (any width, either orientation): cover, then the title, then the actions, each
    /// full width. iPad: the cover beside the title, but only while every action fits there
    /// with its words; otherwise stacked too.
    @ViewBuilder private func header(_ p: Playlist) -> some View {
        if compact {
            stacked(p)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .bottom, spacing: 16) {
                    PlaylistMosaic(playlist: p, size: coverSize)
                    VStack(alignment: .leading, spacing: 8) {
                        titles(p)
                        actions(p, labelledOnly: true)
                    }
                }
                .accessibilityIdentifier("playlistHeader")
                stacked(p)
            }
        }
    }

    private func stacked(_ p: Playlist) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            PlaylistMosaic(playlist: p, size: 160)
            titles(p)
            actions(p, labelledOnly: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("playlistHeader")
    }

    private func titles(_ p: Playlist) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(p.title).font(.title2.bold()).lineLimit(3)
            Text(p.isCollection ? p.countText : tn("{count} item · {duration}", "{count} items · {duration}", p.itemCount, ["duration": formatDuration(ms: p.durationMs)])).foregroundStyle(.secondary).lineLimit(1)
            if let shared = p.sharedBy ?? sharedWith(p) {
                Text(shared).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    .accessibilityIdentifier("playlist.sharedBy")
            }
        }
    }

    /// Who your own playlist is shared with, when it is.
    private func sharedWith(_ p: Playlist) -> String? {
        if p.sharedWithAll == true { return t("Shared with everyone") }
        guard let n = p.shareCount, n > 0 else { return nil }
        return tn("Shared with {count} person", "Shared with {count} people", n)
    }

    @ViewBuilder private func actions(_ p: Playlist, labelledOnly: Bool) -> some View {
        if p.isCollection { collectionActions(p, labelledOnly: labelledOnly) } else { playlistActions(labelledOnly: labelledOnly) }
    }

    /// Play and Shuffle first; Download and Pin to Home turn icon-only when there's no room.
    private func playlistActions(labelledOnly: Bool) -> some View {
        HeaderActions(labelledOnly: labelledOnly) {
            Button { play(0) } label: { Label(t("Play"), systemImage: "play.fill") }.buttonStyle(.borderedProminent)
            Button { play(0, shuffle: true) } label: { Label(t("Shuffle"), systemImage: "shuffle") }.buttonStyle(.bordered)
        } secondary: {
            #if !os(tvOS)
            PlaylistDownloadButton(id: id)
            if let p = playlist, p.readOnly != true, p.rules == nil, !entries.isEmpty { editButton }
            if playlist?.readOnly != true { shareButton }
            #endif
            if playlist?.readOnly != true { pictureButton }
            PinToHomeButton(rowID: AppSession.pinnedRowID(playlist: id))
            if let p = playlist { PlaylistFolderButton(playlist: p) }
            if playlist?.readOnly == true { removeButton }
        }
    }

    #if !os(tvOS)
    private var editButton: some View {
        Button { editing = true } label: { Label(t("Edit"), systemImage: "pencil") }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("playlist.edit")
    }

    private var shareButton: some View {
        Button { sharing = true } label: { Label(t("Share"), systemImage: "person.2") }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("playlist.share")
    }
    #endif

    /// Its owner's own picture for it (MUSIC-30).
    private var pictureButton: some View {
        Button { changingPicture = true } label: { Label(t("Change Picture"), systemImage: "photo") }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("playlist.picture")
    }

    private var removeButton: some View {
        Button { confirmingRemove = true } label: { Label(t("Remove"), systemImage: "minus.circle") }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("playlist.remove")
    }

    private var compact: Bool {
        #if !os(tvOS)
        // Every iPhone, at any width or orientation (a Pro Max in landscape is "regular").
        UIDevice.current.userInterfaceIdiom == .phone || sizeClass == .compact
        #else
        false
        #endif
    }

    #if os(tvOS)
    private let coverSize: CGFloat = 260
    private let posterWidth: CGFloat = 230
    private let posterGap: CGFloat = 50
    #else
    private let coverSize: CGFloat = 140
    private let posterWidth: CGFloat = 110
    private let posterGap: CGFloat = 14
    #endif

    private func load() async {
        do {
            // The one playlist, not every playlist to find it.
            async let p = app.playlist(id)
            async let e = app.playlistItems(id)
            async let filed: Void = PlaylistFolders.shared.load(app)
            (playlist, entries) = try await (p, e)
            await filed
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
        loaded = true
    }

    private func play(_ start: Int, shuffle: Bool = false) {
        let items = entries.map(\.item)
        guard !items.isEmpty else { return }
        music.play(items, start: start, shuffle: shuffle, source: playlist?.title)
    }

    // MARK: A collection

    /// The titles as posters, like a library's grid: each opens its own page. No Play, Shuffle
    /// or download, and no folders (those are for music playlists).
    private func collection(_ p: Playlist) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: isTV ? 40 : 16) {
                header(p)
                    #if os(tvOS)
                    .focusSection()
                    #endif
                LazyVGrid(columns: [GridItem(.adaptive(minimum: posterWidth, maximum: posterWidth * 1.4), spacing: posterGap, alignment: .top)], spacing: posterGap) {
                    ForEach(entries, id: \.entryId) { e in
                        PosterCard(item: e.item, width: posterWidth, onRemoveFromCollection: p.readOnly == true ? nil : { take(e) })
                    }
                }
                .accessibilityIdentifier("collectionGrid")
                if loaded, entries.isEmpty {
                    ContentUnavailableView(t("Nothing in this collection yet"), systemImage: "rectangle.stack",
                                           description: Text(p.readOnly == true ? "" : t("Use “Add to My Collection” on a title in this library.")))
                }
            }
            .padding(.horizontal, sidePadding)
            .padding(.vertical)
        }
    }

    /// The owner's: Edit (reorder and remove), Share, Rename, Pin to Home, Change Picture, Combine, Delete. One
    /// shared with this person can only be pinned or removed from theirs. The TV has no editor
    /// or sharing; a title is taken out from its tile's menu there.
    private func collectionActions(_ p: Playlist, labelledOnly: Bool) -> some View {
        HeaderActions(labelledOnly: labelledOnly) {
            if p.readOnly == true {
                removeButton
            } else {
                #if !os(tvOS)
                if !entries.isEmpty { editButton }
                shareButton
                #endif
                Button { newTitle = p.title; renaming = true } label: { Label(t("Rename"), systemImage: "character.cursor.ibeam") }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("collection.rename")
            }
        } secondary: {
            PinToHomeButton(rowID: AppSession.pinnedRowID(playlist: id))
            if p.readOnly != true {
                pictureButton
                #if !os(tvOS)
                Button { combine(p) } label: { Label(t("Combine"), systemImage: "arrow.triangle.merge") }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("collection.combine")
                #endif
                Button(role: .destructive) { confirmingDelete = true } label: { Label(t("Delete"), systemImage: "trash") }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("collection.delete")
            }
        }
    }

    private func rename() {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != playlist?.title else { return }
        ActionError.run {
            playlist = try await app.renamePlaylist(id, title: title)
            PlaylistChanges.shared.changed()
        }
    }

    private func delete() {
        ActionError.run {
            try await app.deletePlaylist(id)
            PlaylistChanges.shared.changed()
            dismiss()
        }
    }

    /// Takes one title out of the collection (its tile's menu).
    private func take(_ e: PlaylistEntry) {
        ActionError.run {
            try await app.removePlaylistItem(id, entryID: e.entryId)
            PlaylistChanges.shared.changed()
        }
    }

    #if !os(tvOS)
    /// Combine works within one library: its other collections are the choices.
    private func combine(_ p: Playlist) {
        ActionError.run {
            siblings = try await app.playlists(kind: .video, libraryId: p.libraryId)
            guard siblings.count >= 2 else { throw MarqueeError(t("There's no other collection in this library to combine it with.")) }
            combining = true
        }
    }
    #endif
}

#if !os(tvOS)
/// Choose who your playlist is shared with (MUSIC-24): people by name, whether each has accepted,
/// and everyone on the server for admins. Saved as each switch changes.
struct PlaylistShareSheet: View {
    @Environment(AppSession.self) private var app
    @Environment(\.dismiss) private var dismiss
    let playlist: Playlist
    /// Who it's shared with changed.
    let onChange: () -> Void
    @State private var targets: [PlaylistShareTarget] = []
    @State private var sharing: PlaylistSharing?
    @State private var saving = false
    @State private var error: String?

    private var everyone: Bool { sharing?.all ?? false }

    var body: some View {
        NavigationStack {
            Form {
                if let error { ErrorBanner(message: error) }
                if let sharing {
                    if app.me?.isAdmin == true {
                        Section {
                            Toggle(t("Everyone"), isOn: Binding(get: { sharing.all }, set: { save(all: $0) }))
                                .accessibilityIdentifier("share.everyone")
                        } footer: {
                            Text(t("Everyone on this server is offered it, including people added later."))
                        }
                    }
                    Section {
                        ForEach(targets, id: \.id) { person(sharing, $0) }
                        if targets.isEmpty { Text(t("There's nobody else on this server.")).foregroundStyle(.secondary) }
                    } header: {
                        Text(t("People"))
                    } footer: {
                        Text(playlist.isCollection ? t("They see it once they accept, and can browse it but not change it.")
                             : t("They see it once they accept, and can play it but not change it."))
                    }
                } else if error == nil {
                    ProgressView()
                }
            }
            .disabled(saving)
            .navigationTitle(t("Share “{title}”", ["title": playlist.title]))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(t("Done")) { dismiss() } } }
            .task { await load() }
        }
    }

    private func person(_ sharing: PlaylistSharing, _ target: PlaylistShareTarget) -> some View {
        let share = sharing.shares.first { $0.userId == target.id }
        let on = sharing.all || share != nil
        return Toggle(isOn: Binding(get: { on }, set: { save(person: target.id, $0) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(target.name)
                if on {
                    let accepted = share?.status == .accepted
                    Text(accepted ? t("Accepted") : t("Pending")).font(.caption).foregroundStyle(accepted ? Color.green : .secondary)
                        .accessibilityIdentifier("share.status.\(target.id)")
                }
            }
        }
        // Everyone has it anyway while it's shared with everyone.
        .disabled(sharing.all)
        .accessibilityIdentifier("share.person.\(target.id)")
    }

    private func load() async {
        do {
            async let people = app.playlistShareTargets()
            async let current = app.playlistSharing(playlist.id)
            (targets, sharing) = try await (people, current)
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save(person id: Int64, _ on: Bool) {
        var ids = (sharing?.shares ?? []).map(\.userId).filter { $0 != id }
        if on { ids.append(id) }
        save(ids: ids, all: everyone)
    }

    private func save(all: Bool) {
        save(ids: (sharing?.shares ?? []).map(\.userId), all: all)
    }

    /// What comes back says who it's now shared with, and shows; on failure, what was there stays.
    private func save(ids: [Int64], all: Bool) {
        saving = true
        Task {
            defer { saving = false }
            do {
                sharing = try await app.setPlaylistSharing(playlist.id, userIDs: ids, all: app.me?.isAdmin == true ? all : nil)
                error = nil
                onChange()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// Keep a playlist on the device, in sync with its changes (MUSIC-19).
struct PlaylistDownloadButton: View {
    @Environment(Downloads.self) private var downloads
    let id: Int64

    var body: some View {
        if downloads.isSynced(id) {
            let c = downloads.syncedCount(id)
            Menu {
                Text(c.done == c.total ? t("All {count} on this device; changes download automatically.", ["count": c.total]) : t("{done} of {total} downloaded", ["done": c.done, "total": c.total]))
                Button(t("Remove Download"), systemImage: "trash", role: .destructive) { downloads.unsyncPlaylist(id) }
            } label: {
                Label(c.done == c.total ? t("Downloaded") : "\(c.done)/\(c.total)", systemImage: c.done == c.total ? "arrow.down.circle.fill" : "arrow.down.circle.dotted")
            }
            .buttonStyle(.bordered)
        } else {
            Button { Task { await downloads.syncPlaylist(id) } } label: { Label(t("Download"), systemImage: "arrow.down.circle") }
                .buttonStyle(.bordered)
        }
    }
}
#endif

#if !os(tvOS)
// MARK: - Editing and combining playlists (MUSIC-29)

/// The playlist editor: select several to delete, drag to reorder, sort, take out duplicates,
/// then Save sends the new order in one go. Nothing changes until then; Cancel leaves it as it
/// was. For the person's own playlists (not smart ones, which fill themselves), and their
/// collections (USER-23), which have no music sorts and hold each title once.
struct PlaylistEditSheet: View {
    @Environment(AppSession.self) private var app
    @Environment(\.dismiss) private var dismiss
    let playlist: Playlist
    let saved: () -> Void
    @State private var entries: [PlaylistEntry]
    @State private var selection = Set<Int64>()
    @State private var saving = false
    @State private var error: String?
    private let original: [Int64]

    init(playlist: Playlist, entries: [PlaylistEntry], saved: @escaping () -> Void) {
        self.playlist = playlist
        self.saved = saved
        _entries = State(initialValue: entries)
        original = entries.map(\.entryId)
    }

    private var changed: Bool { entries.map(\.entryId) != original }

    /// Entries that repeat one earlier in the list.
    private var duplicateIDs: Set<Int64> {
        var seen = Set<Int64>(), out = Set<Int64>()
        for e in entries where !seen.insert(e.item.id).inserted { out.insert(e.entryId) }
        return out
    }

    var body: some View {
        NavigationStack {
            List(selection: $selection) {
                ForEach(entries, id: \.entryId) { e in
                    row(e).tag(e.entryId)
                }
                .onMove { entries.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { offsets in
                    // Out of the selection too: "Delete 2" went on counting a row that was gone.
                    selection.subtract(offsets.map { entries[$0].entryId })
                    entries.remove(atOffsets: offsets)
                }
            }
            #if os(iOS)
            .environment(\.editMode, .constant(.active))
            #endif
            .fittingNavigationTitle(playlist.isCollection ? t("Edit Collection") : t("Edit Playlist"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(t("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(t("Save")) { save() }
                        .disabled(!changed || saving)
                        .accessibilityIdentifier("playlistEdit.save")
                }
                #if os(iOS)
                ToolbarItemGroup(placement: .bottomBar) { tools }
                #else
                ToolbarItemGroup(placement: .primaryAction) { tools }
                #endif
            }
            .overlay { if saving { ProgressView().controlSize(.large) } }
            .alert(playlist.isCollection ? t("Couldn't save the collection") : t("Couldn't save the playlist"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button(t("OK"), role: .cancel) {}
            } message: {
                Text(error ?? "")
            }
        }
        .interactiveDismissDisabled(changed)
    }

    @ViewBuilder private var tools: some View {
        Button(role: .destructive) {
            entries.removeAll { selection.contains($0.entryId) }
            selection = []
        } label: {
            Label(selection.isEmpty ? t("Delete") : t("Delete {count}", ["count": selection.count]), systemImage: "trash")
                .labelStyle(.titleAndIcon)
        }
        .disabled(selection.isEmpty)
        .accessibilityIdentifier("playlistEdit.delete")
        Spacer()
        Button(selection.count == entries.count && !entries.isEmpty ? t("Select None") : t("Select All")) {
            selection = selection.count == entries.count ? [] : Set(entries.map(\.entryId))
        }
        Spacer()
        Menu {
            Section(t("Sort")) {
                Button(t("Title"), systemImage: "textformat") { sort { $0.item.title } }
                if !playlist.isCollection {
                    Button(t("Artist"), systemImage: "music.mic") { sort { $0.item.artistCredit ?? $0.item.grandparentTitle ?? "" } }
                    Button(t("Album"), systemImage: "square.stack") { sort { $0.item.parentTitle ?? "" } }
                }
                Button(t("Date Added, Oldest First"), systemImage: "calendar") { entries.sort { $0.entryId < $1.entryId } }
                Button(t("Date Added, Newest First"), systemImage: "calendar") { entries.sort { $0.entryId > $1.entryId } }
                Button(t("Reverse"), systemImage: "arrow.up.arrow.down") { entries.reverse() }
                if !playlist.isCollection { Button(t("Shuffle"), systemImage: "shuffle") { entries.shuffle() } }
            }
            if !playlist.isCollection {
                let dupes = duplicateIDs
                Button(tn("Remove {count} Duplicate", "Remove {count} Duplicates", dupes.count), systemImage: "square.on.square.dashed") {
                    entries.removeAll { dupes.contains($0.entryId) }
                    selection.subtract(dupes)
                }
                .disabled(dupes.isEmpty)
            }
        } label: {
            Label(t("Arrange"), systemImage: "arrow.up.arrow.down.circle")
        }
        .accessibilityIdentifier("playlistEdit.arrange")
    }

    private func row(_ e: PlaylistEntry) -> some View {
        HStack(spacing: 12) {
            ArtworkView(item: e.item, shape: .for(e.item), width: 64)
                .frame(width: PosterShape.for(e.item) == .wide ? 64 : 36)
            VStack(alignment: .leading) {
                Text(e.item.title).lineLimit(1)
                Text(e.item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    /// A stable sort by a text key, ignoring case and accents ("The" isn't skipped).
    private func sort(_ key: (PlaylistEntry) -> String) {
        let keyed = entries.enumerated().map { (key: key($0.element), at: $0.offset, entry: $0.element) }
        entries = keyed.sorted {
            let c = $0.key.compare($1.key, options: [.caseInsensitive, .diacriticInsensitive, .numeric])
            return c == .orderedSame ? $0.at < $1.at : c == .orderedAscending
        }.map(\.entry)
    }

    private func save() {
        saving = true
        let ids = entries.map(\.entryId)
        Task {
            defer { saving = false }
            do {
                try await app.setPlaylistItems(playlist.id, entryIDs: ids)
                PlaylistChanges.shared.changed()
                saved()
                dismiss()
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// Combines playlists (MUSIC-29), such as several Christmas ones into one: picked in order, into
/// a new playlist or the end of one of the person's own, with or without duplicates, and the
/// originals kept or deleted (only their own; shared ones stay). Also the collections of one
/// video library (USER-23), which never repeat a title.
struct CombinePlaylistsSheet: View {
    @Environment(AppSession.self) private var app
    @Environment(\.dismiss) private var dismiss
    let playlists: [Playlist]
    /// Picked, in the order they'll go in.
    @State private var picked: [Int64] = []
    /// One of the person's playlists to add them to; nil makes a new one.
    @State private var into: Int64?
    @State private var title = ""
    @State private var skipDuplicates = true
    @State private var deleteSources = false
    @State private var working = false
    @State private var error: String?

    /// Given one library's collections rather than music playlists.
    private var collections: Bool { playlists.first?.isCollection == true }

    /// The person's own, non-smart ones: where they can go.
    private var destinations: [Playlist] {
        playlists.filter { $0.readOnly != true && $0.rules == nil }
    }

    private var ready: Bool {
        let sources = picked.filter { $0 != into }
        return into == nil ? sources.count >= 2 && !title.trimmingCharacters(in: .whitespaces).isEmpty : !sources.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(playlists, id: \.id) { p in
                        let at = picked.firstIndex(of: p.id)
                        Button {
                            if let at { picked.remove(at: at) } else { picked.append(p.id) }
                            if title.isEmpty, picked.count == 1 { title = p.title }
                        } label: {
                            HStack {
                                Image(systemName: at == nil ? "circle" : "\(at! + 1).circle.fill")
                                    .foregroundStyle(at == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.marqueeGold))
                                    .font(.title3)
                                VStack(alignment: .leading) {
                                    Text(p.title).lineLimit(1)
                                    Text(p.readOnly == true ? t("{items} · shared by {name}", ["items": p.countText, "name": p.ownerName ?? t("someone")]) : p.countText)
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(at == nil ? [] : .isSelected)
                    }
                } header: {
                    Text(collections ? t("Collections to combine, in order") : t("Playlists to combine, in order"))
                }
                Section(t("Into")) {
                    Picker(t("Into"), selection: $into) {
                        Text(collections ? t("A new collection") : t("A new playlist")).tag(Int64?.none)
                        ForEach(destinations, id: \.id) { Text($0.title).tag(Optional($0.id)) }
                    }
                    if into == nil {
                        TextField(collections ? t("New collection's title") : t("New playlist's title"), text: $title)
                            .accessibilityIdentifier("combine.title")
                    }
                }
                Section {
                    if !collections { Toggle(t("Leave out duplicates"), isOn: $skipDuplicates) }
                    Toggle(t("Delete the originals"), isOn: $deleteSources)
                } footer: {
                    Text(collections ? t("Only your own collections are deleted: ones shared with you stay.")
                         : t("Only your own playlists are deleted: ones shared with you stay."))
                }
            }
            .fittingNavigationTitle(collections ? t("Combine Collections") : t("Combine Playlists"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(t("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(t("Combine")) { combine() }
                        .disabled(!ready || working)
                        .accessibilityIdentifier("combine.go")
                }
            }
            .overlay { if working { ProgressView().controlSize(.large) } }
            .alert(collections ? t("Couldn't combine the collections") : t("Couldn't combine the playlists"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button(t("OK"), role: .cancel) {}
            } message: {
                Text(error ?? "")
            }
        }
    }

    private func combine() {
        working = true
        let sources = picked.filter { $0 != into }
        let name = title.trimmingCharacters(in: .whitespaces)
        Task {
            defer { working = false }
            do {
                _ = try await app.mergePlaylists(sources, into: into, title: into == nil ? name : nil,
                                                 skipDuplicates: skipDuplicates, deleteSources: deleteSources)
                PlaylistChanges.shared.changed()
                dismiss()
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
#endif
