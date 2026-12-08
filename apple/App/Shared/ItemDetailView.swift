import MarqueeKit
import SwiftUI

/// Detail page for any item: header, play buttons, contents, cast and related titles.
struct ItemDetailView: View {
    @Environment(AppSession.self) private var app
    @Environment(VideoPresenter.self) private var video
    @Environment(MusicPlayer.self) private var music
    #if !os(tvOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    let id: Int64
    @State private var detail: ItemDetail?
    @State private var children: [Item] = []
    /// An artist's top songs (MUSIC-24), the first of them, and how many there are in all.
    @State private var topSongs: [Item] = []
    @State private var topSongsTotal = 0
    @State private var related: [Item] = []
    /// Also on VOD: films or series on demand like this movie or show (LIVE-6).
    #if !MARQUEE_APP_STORE
    @State private var vodSimilar: [VodSuggestion] = []
    #endif
    @State private var soundsLike: [Item] = []
    @State private var series: [(collection: Item, members: [Item])] = []
    @State private var watchlisted = false
    @State private var error: String?
    @State private var audioID: Int64?
    @State private var subtitleID: Int64?
    @State private var fileID: Int64?
    @State private var findingSubs = false
    /// A Play, Shuffle or Radio that failed, shown as an alert.
    @State private var actionError: String?
    /// The id this page last loaded (it loads once, not on every appear).
    @State private var loadedID: Int64?
    /// The video playing (to refresh this page when it was this item, or one of its episodes).
    @State private var playingID: Int64?
    /// Continue on a show or season started an episode from this page.
    @State private var startedHere = false
    /// The movie's or show's trailer (PLAY-22); the button shows once it's known to exist.
    @State private var trailer: ItemTrailer?
    #if os(macOS)
    /// An artist's upcoming shows, for the banner (MUSIC-27); nil until they've arrived.
    @State private var shows: ItemShows?
    #endif
    #if os(iOS)
    @Environment(\.dismiss) private var dismiss
    /// Admin music fixes (META-3): the artist or album being matched, the track being moved.
    @State private var matching: Item?
    @State private var moving: Item?
    #endif
    private var isAdmin: Bool { app.me?.isAdmin == true }

    var body: some View {
        ScrollView {
            if let d = detail {
                VStack(alignment: .leading, spacing: 28) {
                    header(d)
                    #if os(macOS)
                    if d.type == .artist, app.inTownOn, let shows { ArtistShowsBanner(artist: d, shows: shows) }
                    #endif
                    contents(d)
                    if let extras = d.info.extras, !extras.isEmpty {
                        ShelfRow(title: t("Extras")) {
                            ForEach(extras, id: \.id) { x in ExtraCard(extra: x) { video.play(x.id) } }
                        }
                    }
                    cast(d)
                    ForEach(series, id: \.collection.id) { s in
                        ShelfRow(title: s.collection.title, destination: .item(s.collection.id)) {
                            ForEach(s.members, id: \.id) { PosterCard(item: $0) }
                        }
                    }
                    if !soundsLike.isEmpty {
                        ShelfRow(title: t("Sounds like this")) {
                            ForEach(soundsLike, id: \.id) { PosterCard(item: $0) }
                        }
                    }
                    if !related.isEmpty {
                        ShelfRow(title: d.type == .artist || d.type == .album ? t("Similar in your library") : t("More like this")) {
                            ForEach(related, id: \.id) { PosterCard(item: $0) }
                        }
                    }
                    #if !MARQUEE_APP_STORE
                    VodSuggestionRow(title: t("Also on VOD"), list: vodSimilar, identifier: "item.alsoOnVod")
                    #endif
                }
                .padding(.bottom, 40)
            } else if let error {
                ErrorBanner(message: error).padding()
            } else {
                ProgressView().padding(.top, 80)
            }
        }
        .background(alignment: .top) { backdrop }
        #if !os(tvOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if os(iOS)
        .sheet(item: $matching) { MusicMatchSheet(item: $0) { afterMusicFix() } }
        .sheet(item: $moving) { MoveTrackSheet(track: $0) { afterMusicFix() } }
        #endif
        .navigationTitle(ownTitle(detail?.title))
        .task(id: id) {
            guard loadedID != id else { return }
            await load()
        }
        #if os(macOS)
        // Apart from the page's own load: it never waits for this.
        .task(id: "\(id)|\(detail?.type == .artist)|\(app.inTownOn)") {
            guard detail?.type == .artist, app.inTownOn else { return }
            let found = try? await app.itemShows(id)
            if !Task.isCancelled { shows = found }
        }
        #endif
        .alert(t("Couldn't play"), isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button(t("OK"), role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
        // A rating saved (here or in the comments): the community average changes.
        .onChange(of: RatingStore.shared.saves[id]) { Task { await refresh() } }
        // Marked watched or unwatched (here, an episode's menu, anywhere): the item and its
        // episodes again.
        .onChange(of: WatchStore.shared.saves) { Task { await refresh() } }
        // Changes made offline reached the server: show its truth (USER-18).
        .onChange(of: OfflineSync.shared.generation) { Task { await refresh() } }
        .onChange(of: video.request) {
            if let r = video.request {
                playingID = r.itemID
                return
            }
            // Closing the player refreshes only the page whose progress changed.
            let played = playingID
            playingID = nil
            let mine = played == id || children.contains { $0.id == played } || startedHere
            startedHere = false
            if mine { Task { await refresh() } }
        }
    }

    private func load() async {
        do {
            let d = try await app.item(id)
            detail = d
            error = nil
            watchlisted = OfflineSync.shared.pendingWatchlist(id) ?? d.base.watchlisted ?? false
            let wantsRelated = [.movie, .show, .artist, .album].contains(d.type)
            // Everything else in parallel.
            async let kids: [Item] = d.base.childCount > 0 ? app.children(id) : []
            async let rel: [Item]? = wantsRelated ? try? app.related(id) : []
            async let top: ItemPage? = d.type == .artist ? try? app.topSongs(id, limit: Self.topSongsShown) : nil
            async let sounds: [Item]? = d.type == .artist || d.type == .album ? try? app.soundsLike(id, limit: 15) : []
            async let found = collectionMembers(d.info.collections ?? [])
            async let trail: ItemTrailer? = d.type == .movie || d.type == .show ? try? app.trailer(id) : nil
            #if !MARQUEE_APP_STORE
            async let onVod: [VodSuggestion]? = d.type == .movie || d.type == .show ? try? app.itemVodSimilar(id) : []
            #endif
            children = try await kids
            related = await rel ?? []
            let songs = await top
            topSongs = songs?.items ?? []
            topSongsTotal = songs?.total ?? 0
            soundsLike = await sounds ?? []
            series = await found
            trailer = await trail
            #if !MARQUEE_APP_STORE
            vodSimilar = await onVod ?? []
            #endif
            // Only once it all arrived: a page left while loading (a cast member opened before
            // the shelves came) loads them again on return instead of keeping them empty.
            if !Task.isCancelled { loadedID = id }
        } catch is CancellationError {
        } catch {
            if detail == nil { self.error = error.localizedDescription }
        }
    }

    #if os(iOS)
    /// After a music fix the page loads again; tracks may have moved, and an album or artist
    /// left empty is gone (back to the page before).
    private func afterMusicFix() {
        Task {
            do {
                guard try await app.itemIfPresent(id) != nil else {
                    dismiss()
                    return
                }
            } catch {}
            await load()
        }
    }
    #endif

    /// The item and its children again (progress, watched state), without the shelves.
    private func refresh() async {
        guard let d = try? await app.item(id) else { return }
        detail = d
        watchlisted = OfflineSync.shared.pendingWatchlist(id) ?? d.base.watchlisted ?? false
        if d.base.childCount > 0, let kids = try? await app.children(id) { children = kids }
    }

    /// The other members of each collection this item is in, fetched together.
    private func collectionMembers(_ collections: [Item]) async -> [(collection: Item, members: [Item])] {
        let me = id
        let app = app
        return await withTaskGroup(of: (Int, Item, [Item]).self) { group in
            for (i, c) in collections.enumerated() {
                group.addTask { @MainActor in (i, c, ((try? await app.children(c.id)) ?? []).filter { $0.id != me }) }
            }
            var out: [(Int, Item, [Item])] = []
            for await r in group where !r.2.isEmpty { out.append(r) }
            return out.sorted { $0.0 < $1.0 }.map { ($0.1, $0.2) }
        }
    }

    // MARK: - Header

    @ViewBuilder private var backdrop: some View {
        if let art = detail?.base.images?.backdrop {
            CachedImage(url: backdropURL(art)) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                        .frame(height: backdropHeight).clipped()
                        .overlay(LinearGradient(colors: [.clear, Color(white: 0.04)], startPoint: .center, endPoint: .bottom))
                        .opacity(0.45)
                }
            }
            .frame(height: backdropHeight)
            .ignoresSafeArea()
        }
    }

    /// The backdrop: about the screen's width on a phone. On the TV 1920 pixels, not points
    /// times a 4K screen's scale: faded as it is, it looks the same and decodes to a quarter of
    /// the memory (8 MB, not 33), which would otherwise push some 20 posters out of the cache.
    private func backdropURL(_ art: Int64) -> URL? {
        #if os(tvOS)
        app.imageURL(art, pixels: 1920)
        #else
        app.imageURL(art, width: compact ? 800 : 1280)
        #endif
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
    private let backdropHeight: CGFloat = 700
    private let posterWidth: CGFloat = 340
    #else
    private let backdropHeight: CGFloat = 360
    private let posterWidth: CGFloat = 150
    #endif

    private func header(_ d: ItemDetail) -> some View {
        let shape: PosterShape = d.type == .episode ? .wide : (d.type == .album || d.type == .artist || d.type == .track) ? .square : .poster
        // iPhone (any type, either orientation): the art stacks above the title, so the title
        // is never squeezed into a narrow column and broken mid-word.
        let stacked = compact
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14)) : AnyLayout(HStackLayout(alignment: .bottom, spacing: 20))
        // A stacked episode still is smaller than full width.
        let artWidth = shape == .wide ? (stacked ? posterWidth * 1.4 : posterWidth * 1.6) : posterWidth
        return VStack(alignment: .leading, spacing: 16) {
            layout {
                ArtworkView(item: d.base, shape: shape, width: artWidth)
                    .frame(width: artWidth)
                    .shadow(radius: 10)
                VStack(alignment: .leading, spacing: 6) {
                    if d.type == .episode, let show = d.base.grandparentTitle, let showID = d.base.grandparentId {
                        NavigationLink(value: Route.item(showID)) { Text(show).font(.headline).foregroundStyle(.secondary) }.buttonStyle(.plain)
                    }
                    Text(d.title).font(.largeTitle.bold()).lineLimit(3).minimumScaleFactor(0.7)
                        .accessibilityIdentifier("itemTitle")
                    if d.info.smartRules != nil {
                        // Members follow rules set on the web (META-7).
                        Label(t("Smart collection"), systemImage: "sparkles").font(.caption.weight(.semibold)).foregroundStyle(Color.marqueeGold)
                            .accessibilityIdentifier("smartCollection")
                    }
                    if let artist = d.base.artistCredit, d.type != .artist { Text(artist).font(.title3).foregroundStyle(.secondary) }
                    Text(metaLine(d)).font(.subheadline).foregroundStyle(.secondary)
                    if d.type == .album, music.showAudioQuality, let f = sharedAudioFormat {
                        // Every track has the same format: say it once (MUSIC-23).
                        Text(f.label).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                            .accessibilityIdentifier("albumQuality")
                    }
                    if !d.info.genres.isEmpty { Text(d.info.genres.joined(separator: ", ")).font(.caption).foregroundStyle(.tertiary) }
                    ratings(d)
                    if [.album, .artist, .track, .movie, .show, .episode].contains(d.type) {
                        // Your rating (tap a star or half; MUSIC-11) and everyone's, which opens
                        // the ratings and comments.
                        ItemRatingsHeader(item: d.base) { await refresh() }
                            .padding(.top, 4)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(stacked ? "itemHeader.stacked" : "itemHeader.beside")
            // Labels stay on one line; when they don't fit, the secondary actions go icon-only.
            HeaderActions { primaryButtons(d) } secondary: { secondaryButtons(d) }
                .accessibilityIdentifier("itemActions")
            if let tagline = d.info.tagline, !tagline.isEmpty { Text(tagline).italic().foregroundStyle(.secondary) }
            if let summary = d.info.summary, !summary.isEmpty {
                Text(summary).font(.body).foregroundStyle(.primary.opacity(0.9)).frame(maxWidth: 900, alignment: .leading)
            }
            if d.base.isPlayableVideo { trackPickers(d) }
            if let tracks = TrackSummary(versions: d.info.versions) { trackList(tracks) }
            fileProblems(d)
        }
        .padding(.horizontal, sidePadding)
        .padding(.top, 24)
    }

    /// The audio tracks and subtitles the title has (every version's, each once).
    private func trackList(_ summary: TrackSummary) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
            GridRow {
                Text(t("Audio")).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    if summary.audio.isEmpty { Text(t("None")).foregroundStyle(.secondary) }
                    ForEach(summary.audio, id: \.self) { Text($0) }
                }
            }
            GridRow {
                Text(t("Subtitles")).foregroundStyle(.secondary)
                Text(summary.subtitles.isEmpty ? t("None") : summary.subtitles.joined(separator: ", "))
                    .foregroundStyle(summary.subtitles.isEmpty ? .secondary : .primary)
            }
        }
        .font(.callout)
        .frame(maxWidth: 900, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("trackList")
    }

    /// What Library Health found wrong with this title's files (admins only: the server sends
    /// problems to them alone), with the way to fix it.
    @ViewBuilder private func fileProblems(_ d: ItemDetail) -> some View {
        let problems = d.info.versions.flatMap { $0.files.flatMap { $0.problems ?? [] } }
        if !problems.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(problems.enumerated()), id: \.offset) { _, p in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(p.check == .frameTiming
                                 ? t("Its frames are timed out of order, so it stutters unless converted: Marquee converts it while playing until it's repaired.")
                                 : t("The file is damaged and may not play properly."))
                            Text(p.detail).font(.caption).foregroundStyle(.secondary)
                            #if !os(tvOS)
                            NavigationLink(value: Route.settings(.libraryHealth)) {
                                Text(p.check == .frameTiming ? t("Repair in Library Health") : t("Open Library Health")).font(.caption.weight(.semibold))
                            }
                            #else
                            Text(p.check == .frameTiming ? t("Repair it from Library Health in the web app or on iPhone or iPad.") : t("See Library Health in the web app or on iPhone or iPad."))
                                .font(.caption).foregroundStyle(.secondary)
                            #endif
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: 900, alignment: .leading)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("fileProblems")
        }
    }

    /// The album's format when all its tracks share it.
    private var sharedAudioFormat: AudioFormat? {
        let formats = children.filter { $0._type == .track }.map(\.audioFormat)
        guard let first = formats.first ?? nil, formats.allSatisfy({ $0?.shortLabel == first.shortLabel }) else { return nil }
        return first
    }

    private func metaLine(_ d: ItemDetail) -> String {
        var parts: [String] = []
        if d.type == .episode, let season = d.base.parentTitle { parts.append("\(season) · " + t("Episode {number}", ["number": Int(d.base.index ?? 0)])) }
        if let y = d.base.year { parts.append(String(y)) }
        if let r = d.info.contentRating, !r.isEmpty { parts.append(r) }
        let dur = formatDuration(ms: d.base.durationMs)
        if !dur.isEmpty, d.type != .show, d.type != .artist { parts.append(dur) }
        if d.type == .show || d.type == .artist || d.type == .season { parts.append(d.base.subtitle) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func ratings(_ d: ItemDetail) -> some View {
        if let r = d.info.ratings, r.imdb != nil || r.rottenTomatoes != nil || r.metacritic != nil || r.anilist != nil {
            // Each chip stays on one line ("61%", never "61" over "%"); when the row is too narrow
            // for all of them, they stack.
            let chips = Group {
                if let imdb = r.imdb { Label(imdb.formatted(.number.precision(.fractionLength(1)).locale(appLocale())), systemImage: "star.fill").foregroundStyle(.yellow) }
                if let rt = r.rottenTomatoes {
                    Label("\(rt)%", systemImage: "leaf.fill").foregroundStyle(rt >= 60 ? .red : .green).accessibilityIdentifier("rating.rottenTomatoes")
                }
                if let mc = r.metacritic { Text("MC \(mc)").foregroundStyle(.secondary) }
                if let al = r.anilist { Text("AniList \(al)%").foregroundStyle(.secondary) } // anime (META-2)
            }
            .lineLimit(1)
            .fixedSize()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { chips }
                VStack(alignment: .leading, spacing: 4) { chips }
            }
            .font(.caption.bold())
        }
    }

    @ViewBuilder private func primaryButtons(_ d: ItemDetail) -> some View {
        switch d.type {
        case .movie, .episode, .video:
            let resume = WatchStore.shared.canResume(d.base)
            Button { playHere(d) } label: {
                Label(resume ? t("Resume") : t("Play"), systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)
        case .show, .season:
            Button {
                run {
                    guard let ep = try await app.leaves(d.id, unwatched: true).first else { throw MarqueeError(t("There are no unwatched episodes.")) }
                    startedHere = true
                    video.play(ep.id)
                }
            } label: {
                Label((d.base.watchedLeafCount ?? 0) > 0 ? t("Continue") : t("Play"), systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)
        case .album, .artist:
            Button { run { music.play(try await app.leaves(d.id), source: d.title) } } label: { Label(t("Play"), systemImage: "play.fill") }
                .buttonStyle(.borderedProminent)
            Button { run { music.play(try await app.leaves(d.id), shuffle: true, source: d.title) } } label: { Label(t("Shuffle"), systemImage: "shuffle") }
                .buttonStyle(.bordered)
            if d.type == .artist { radioButton(d) }
        case .track:
            Button { music.play([d.base]) } label: { Label(t("Play"), systemImage: "play.fill") }.buttonStyle(.borderedProminent)
        case .collection:
            PinToHomeButton(rowID: AppSession.pinnedRowID(collection: d.id))
        }
    }

    @ViewBuilder private func secondaryButtons(_ d: ItemDetail) -> some View {
        if [.movie, .episode, .video].contains(d.type), WatchStore.shared.canResume(d.base) {
            Button { playHere(d, startMs: 0) } label: { Label(t("From start"), systemImage: "arrow.counterclockwise") }.buttonStyle(.bordered)
        }
        if let trailer, d.type == .movie || d.type == .show { TrailerButton(trailer: trailer, title: d.title) }
        if [.album, .track].contains(d.type) { radioButton(d) }
        #if !os(tvOS)
        if [.movie, .episode, .video, .season, .show, .album, .artist, .track].contains(d.type) {
            DownloadButton(item: d.base)
        }
        #endif
        if [.movie, .show, .episode, .video].contains(d.type) {
            Button {
                watchlisted.toggle()
                let on = watchlisted
                WatchlistStore.shared.note(d.id, on)
                Task {
                    do { try await app.setWatchlist(d.id, on) } catch {
                        watchlisted = !on
                        WatchlistStore.shared.note(d.id, nil)
                    }
                }
            } label: {
                Label(watchlisted ? t("On Watchlist") : t("Watchlist"), systemImage: watchlisted ? "bookmark.fill" : "bookmark")
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("watchlistToggle")
        }
        if FavoriteStore.canFavorite(d.base) {
            // The heart (USER-12): shows at once, reverts if the server refuses it.
            FavoriteButton(item: d.base)
        }
        if d.base.isPlayableVideo || d.type == .show || d.type == .season {
            // Shows as made at once, as does a change waiting to sync (USER-18); the page reloads
            // once the server has it (a show's or season's episodes too).
            let watched = WatchStore.shared.watched(d.base)
            Button { WatchStore.shared.mark(d.base, watched: !watched, app: app) } label: {
                Label(watched ? t("Watched") : t("Mark watched"), systemImage: watched ? "checkmark.circle.fill" : "checkmark.circle")
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("markWatched")
        }
        // Watchlist, Watched and the heart are buttons above (always current), so the menu leaves them
        // out, except the other watched mark (Mark Unwatched for something part-way through).
        Menu {
            ItemMenuItems(item: d.base, showsLibraryState: false)
            #if os(iOS)
            if isAdmin, d.type == .artist || d.type == .album {
                Button { matching = d.base } label: { Label(t("Fix Match…"), systemImage: "wand.and.stars") }
            }
            if isAdmin, d.type == .track {
                Button { moving = d.base } label: { Label(t("Move to Album…"), systemImage: "square.stack") }
            }
            #endif
        } label: { Label(t("More"), systemImage: "ellipsis") }
            .buttonStyle(.bordered)
            .accessibilityLabel(t("More"))
            .accessibilityIdentifier("itemMore")
    }

    private func radioButton(_ d: ItemDetail) -> some View {
        Button {
            let req = RadioRequest(seed: .item, itemId: d.id, limit: 50)
            run {
                let st = try await app.radio(req)
                guard !st.items.isEmpty else { throw MarqueeError(t("Couldn't find anything to play for this station.")) }
                music.playStation(st, radio: req)
            }
        } label: {
            Label(d.type == .artist ? t("Artist Radio") : t("Radio"), systemImage: "dot.radiowaves.left.and.right")
        }
        .buttonStyle(.bordered)
    }

    /// Plays this video with the version and tracks picked on the page. The player takes the
    /// choice when it starts, so it's given again each time (a second play had lost it while
    /// the chips still showed it).
    private func playHere(_ d: ItemDetail, startMs: Int64? = nil) {
        if audioID != nil || subtitleID != nil || fileID != nil {
            PendingTracks.shared.set(item: d.id, audio: audioID, subtitle: subtitleID, file: fileID)
        }
        video.play(d.id, startMs: startMs)
    }

    /// Runs a play action, showing what went wrong instead of doing nothing.
    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await work() } catch is CancellationError {} catch { actionError = error.localizedDescription }
        }
    }

    /// Audio and subtitle choices for videos (the player's own menu also switches text
    /// subtitles while playing).
    @ViewBuilder private func trackPickers(_ d: ItemDetail) -> some View {
        let versions = d.info.versions
        let chosen = versions.first { $0.files.first?.id == fileID } ?? versions.first
        let streams = chosen?.files.first?.streams ?? []
        let audio = streams.filter { $0.kind == .audio }
        let subs = streams.filter { $0.kind == .subtitle }
        if audio.count > 1 || !subs.isEmpty || versions.count > 1 || d.type == .movie || d.type == .episode {
            // Uniform one-line chips; when the row is too narrow, each shows its icon and a
            // short value; never a word broken over two lines.
            ViewThatFits(in: .horizontal) {
                chipRow(d, versions: versions, chosen: chosen, audio: audio, subs: subs, short: false)
                chipRow(d, versions: versions, chosen: chosen, audio: audio, subs: subs, short: true)
                ScrollView(.horizontal, showsIndicators: false) {
                    chipRow(d, versions: versions, chosen: chosen, audio: audio, subs: subs, short: true)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("trackChips")
            #if os(tvOS)
            // Full screen on the TV (a sheet is a narrow card); the remote's Back closes it.
            .fullScreenCover(isPresented: $findingSubs) {
                findSubtitles(d).background(Color.black.ignoresSafeArea())
            }
            #else
            .sheet(isPresented: $findingSubs) { findSubtitles(d).macSheetFrame(560, 600) }
            #endif
            .onChange(of: fileID) {
                audioID = nil
                subtitleID = nil
                PendingTracks.shared.set(item: d.id, audio: nil, subtitle: nil, file: fileID)
            }
            .onChange(of: audioID) { PendingTracks.shared.set(item: d.id, audio: audioID, subtitle: subtitleID, file: fileID) }
            .onChange(of: subtitleID) { PendingTracks.shared.set(item: d.id, audio: audioID, subtitle: subtitleID, file: fileID) }
        }
    }

    private func findSubtitles(_ d: ItemDetail) -> some View {
        SubtitleSearchSheet(itemID: d.id, onAdded: { stream in
            subtitleID = stream
            Task { await refresh() }
        }, onBazarr: { Task { await refresh() } })
    }

    private func chipRow(_ d: ItemDetail, versions: [Schemas.MediaVersion], chosen: Schemas.MediaVersion?,
                         audio: [Schemas.MediaStream], subs: [Schemas.MediaStream], short: Bool) -> some View {
        HStack(spacing: 8) {
            if versions.count > 1 {
                // 4K and 1080p, or a director's cut (LIB-7); streams differ per file.
                Menu {
                    Picker(t("Version"), selection: $fileID) {
                        Text(t("Best version")).tag(Int64?.none)
                        ForEach(versions, id: \.id) { v in Text(versionLabel(v)).tag(v.files.first.map { Int64?.some($0.id) } ?? nil) }
                    }
                } label: {
                    trackChip(t("Version"), "square.stack.3d.up", fileID == nil ? (short ? t("Best") : t("Best version")) : (chosen.map(versionLabel) ?? t("Version")), short: short)
                }
                .accessibilityIdentifier("trackChip.version")
            }
            if audio.count > 1 {
                Menu {
                    Picker(t("Audio"), selection: $audioID) {
                        Text(t("Automatic")).tag(Int64?.none)
                        ForEach(audio, id: \.id) { s in Text(streamLabel(s)).tag(Int64?.some(s.id)) }
                    }
                } label: {
                    trackChip(t("Audio"), "speaker.wave.2", audio.first { $0.id == audioID }.map { languageName($0.language) } ?? (short ? t("Auto") : t("Automatic")), short: short)
                }
                .accessibilityIdentifier("trackChip.audio")
            }
            if !subs.isEmpty {
                Menu {
                    Picker(t("Subtitles"), selection: $subtitleID) {
                        Text(t("Automatic")).tag(Int64?.none)
                        Text(t("Off")).tag(Int64?.some(-1))
                        ForEach(subs, id: \.id) { s in Text(streamLabel(s)).tag(Int64?.some(s.id)) }
                    }
                } label: {
                    trackChip(t("Subtitles"), "captions.bubble",
                              subtitleID == -1 ? t("Off") : subs.first { $0.id == subtitleID }.map { languageName($0.language) } ?? (short ? t("Auto") : t("Automatic")),
                              short: short)
                }
                .accessibilityIdentifier("trackChip.subtitles")
            }
            if d.type == .movie || d.type == .episode {
                Button { findingSubs = true } label: {
                    trackChip(nil, "magnifyingglass", short ? t("Find") : t("Find subtitles"), short: short)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(t("Find subtitles"))
                .accessibilityIdentifier("trackChip.find")
            }
        }
        .fixedSize()
    }

    /// A one-line chip: icon, then "Name: value" (or just the value when short).
    private func trackChip(_ name: String?, _ icon: String, _ value: String, short: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).imageScale(.small)
            if let name, !short {
                Text(t("{label}:", ["label": name])).foregroundStyle(.secondary)
            }
            Text(value).truncationMode(.tail)
        }
        .font(.footnote.weight(.medium))
        .lineLimit(1)
        .frame(maxWidth: short ? chipShortWidth : chipWidth)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(minHeight: chipHeight)
        .background(Color.secondary.opacity(0.16), in: Capsule())
        .contentShape(Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(name.map { t("{label}: {value}", ["label": $0, "value": value]) } ?? value)
    }

    #if os(tvOS)
    private let chipHeight: CGFloat = 50
    // TV text is about twice the size: "Subtitles: Automatic" needs the room.
    private let chipWidth: CGFloat = 480
    private let chipShortWidth: CGFloat = 260
    #else
    private let chipHeight: CGFloat = 32
    private let chipWidth: CGFloat = 240
    private let chipShortWidth: CGFloat = 140
    #endif

    private func versionLabel(_ v: Schemas.MediaVersion) -> String {
        let f = v.files.first
        var tech: [String] = []
        if let h = f?.height {
            tech.append((f?.width ?? 0) >= 3200 || h >= 2000 ? "4K" : h >= 1000 ? "1080p" : h >= 700 ? "720p" : "SD")
        }
        if let hdr = f?.hdrFormat { tech.append(hdr == .dolbyVision ? "Dolby Vision" : hdr.rawValue.uppercased()) }
        if let c = f?.videoCodec { tech.append(["hevc": "HEVC", "h264": "H.264", "av1": "AV1"][c] ?? c.uppercased()) }
        let techs = tech.joined(separator: " · ")
        return v.label.isEmpty ? (techs.isEmpty ? t("Version") : techs) : (techs.isEmpty ? v.label : "\(v.label) (\(techs))")
    }

    private func streamLabel(_ s: Schemas.MediaStream) -> String {
        var parts = [s.title ?? languageName(s.language)]
        if s.kind == .audio, let ch = s.channels { parts.append(ch >= 6 ? "\(ch - 1).1" : ch == 2 ? t("Stereo") : t("{count} ch", ["count": Int(ch)])) }
        parts.append(s.codec.uppercased())
        if s.forced { parts.append(t("Forced")) }
        if s.hearingImpaired { parts.append("SDH") }
        return parts.joined(separator: " · ")
    }

    // MARK: - Contents

    @ViewBuilder private func contents(_ d: ItemDetail) -> some View {
        if !children.isEmpty {
            switch d.type {
            case .artist:
                if !topSongs.isEmpty { topSongsSection(d) }
                // Sections by release type (MusicBrainz, META-3).
                ForEach(releaseSections(children), id: \.title) { section in
                    ShelfRow(title: section.title) {
                        ForEach(section.items, id: \.id) { PosterCard(item: $0) }
                    }
                }
            case .show, .collection:
                ShelfRow(title: d.type == .show ? t("Seasons") : t("In this collection")) {
                    ForEach(children, id: \.id) { PosterCard(item: $0) }
                }
            case .season:
                // Lazy: a long season (anime, a daily show) builds and fetches only the rows on screen.
                LazyVStack(alignment: .leading, spacing: 4) {
                    Text(t("Episodes")).font(.title3.bold()).padding(.horizontal, sidePadding)
                    ForEach(children, id: \.id) { ep in EpisodeRow(episode: ep) }
                }
            case .album:
                LazyVStack(alignment: .leading, spacing: 0) {
                    Text(t("Tracks")).font(.title3.bold()).padding(.horizontal, sidePadding).padding(.bottom, 6)
                    ForEach(children, id: \.id) { t in
                        TrackRow(track: t, album: d.base, onMove: moveAction) {
                            // From this track's place among the tracks (not among all children).
                            let tracks = children.filter { $0._type == .track }
                            music.play(tracks, start: tracks.firstIndex { $0.id == t.id } ?? 0, source: d.title)
                        }
                    }
                }
                .macFocusList(children.map(\.id))
            default:
                EmptyView()
            }
        }
    }

    /// "Move to Album…" in track menus, for admins on iPhone and iPad (META-3).
    private var moveAction: ((Item) -> Void)? {
        #if os(iOS)
        isAdmin ? { moving = $0 } : nil
        #else
        nil
        #endif
    }

    /// How many top songs the artist page shows; More has the rest.
    private static let topSongsShown = 15

    /// The artist's top songs for this person, best first (MUSIC-24).
    private func topSongsSection(_ d: ItemDetail) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(t("Top Songs")).font(.title3.bold()).padding(.horizontal, sidePadding).padding(.bottom, 6)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(topSongs.enumerated()), id: \.element.id) { i, song in
                TrackRow(track: song, onMove: moveAction, rank: i + 1) {
                    music.play(topSongs, start: i, source: t("{title} – Top Songs", ["title": d.title]))
                }
            }
            if topSongsTotal > Self.topSongsShown {
                NavigationLink(t("More"), value: Route.topSongs(artist: d.id, name: d.title))
                    .font(.callout).padding(.horizontal, sidePadding).padding(.top, 4)
                    .accessibilityIdentifier("topSongs.more")
            }
        }
        .macFocusList(topSongs.map(\.id))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("topSongs")
    }

    @ViewBuilder private func cast(_ d: ItemDetail) -> some View {
        let actors = d.info.credits.filter { $0.role == .actor }.prefix(20)
        if !actors.isEmpty {
            ShelfRow(title: t("Cast")) {
                ForEach(Array(actors), id: \.personId) { c in
                    NavigationLink(value: Route.person(c.personId)) {
                        VStack(spacing: 6) {
                            ZStack {
                                Circle().fill(Color.gray.opacity(0.3))
                                Image(systemName: "person.fill").foregroundStyle(.secondary)
                                if c.hasPhoto == true {
                                    CachedImage(fill: app.personPhotoURL(c.personId, width: Int(castSize)))
                                }
                            }
                            .frame(width: castSize, height: castSize).clipShape(Circle())
                            Text(c.name).font(.caption.weight(.medium)).lineLimit(1)
                            if let ch = c.character { Text(ch).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                        }
                        .frame(width: castSize + 10)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    #if os(tvOS)
    private let castSize: CGFloat = 150
    #else
    private let castSize: CGFloat = 80
    #endif
}

/// Track choices made on the detail page, used when that item is played next.
@MainActor final class PendingTracks {
    static let shared = PendingTracks()
    private var choices: [Int64: (audio: Int64?, subtitle: Int64?, file: Int64?)] = [:]
    func set(item: Int64, audio: Int64?, subtitle: Int64?, file: Int64? = nil) { choices[item] = (audio, subtitle, file) }
    func take(_ item: Int64) -> (audio: Int64?, subtitle: Int64?, file: Int64?) { choices.removeValue(forKey: item) ?? (nil, nil, nil) }
}

struct EpisodeRow: View {
    @Environment(VideoPresenter.self) private var video
    let episode: Item
    #if os(tvOS)
    private let thumb: CGFloat = 320
    #else
    private let thumb: CGFloat = 140
    #endif

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Button { video.play(episode.id) } label: {
                ArtworkView(item: episode, shape: .wide, width: thumb)
                    .frame(width: thumb)
                    .overlay { Image(systemName: "play.circle.fill").font(.title).foregroundStyle(.white.opacity(0.85)) }
            }
            .buttonStyle(.plain)
            NavigationLink(value: Route.item(episode.id)) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(episode.index ?? 0). \(episode.title)").font(.headline).lineLimit(2)
                    Text(formatDuration(ms: episode.durationMs)).font(.caption).foregroundStyle(.secondary)
                    if WatchStore.shared.watched(episode) { Label(t("Watched"), systemImage: "checkmark").font(.caption2).foregroundStyle(Color.marqueeGold) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            RowFavorite(item: episode)
        }
        .padding(.horizontal, sidePadding)
        .padding(.vertical, 6)
        .contextMenu { ItemMenuItems(item: episode) }
    }
}

struct TrackRow: View {
    @Environment(MusicPlayer.self) private var music
    let track: Item
    var album: Item?
    /// Admins: "Move to Album…" in the track's menu.
    var onMove: ((Item) -> Void)?
    /// Its place among an artist's top songs, shown instead of its track number; with it the
    /// album is named, as there's no album page around it.
    var rank: Int?
    let play: () -> Void

    var body: some View {
        // The rating sits beside the play button, not inside it, so it can be tapped alone.
        HStack(spacing: 4) {
            Button(action: play) {
                HStack(spacing: 14) {
                    // Wider only for what doesn't fit (a top song past 99), never over two lines.
                    Text((rank ?? track.index).map(String.init) ?? "").font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                        .frame(minWidth: isTV ? 44 : 28, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).lineLimit(1).foregroundStyle(music.current?.item.id == track.id ? Color.marqueeGold : .primary)
                        if rank != nil, let name = track.parentTitle {
                            Text(name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        } else if rank == nil, let credit = track.artistCredit, credit != album?.artistCredit {
                            Text(credit).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer()
                    if music.showAudioQuality, let f = track.audioFormat {
                        Text(f.shortLabel).font(.caption2).foregroundStyle(.tertiary).lineLimit(1).fixedSize()
                            .accessibilityIdentifier("trackQuality")
                    }
                    Text(formatTime(seconds: Double(track.durationMs ?? 0) / 1000)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        .lineLimit(1).fixedSize().layoutPriority(1)
                }
                .padding(.leading, sidePadding)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                ItemMenuItems(item: track)
                if let onMove {
                    Button { onMove(track) } label: { Label(t("Move to Album…"), systemImage: "square.stack") }
                }
            }
            TrackRadioButton(track: track)
            RowFavorite(item: track)
            RowRating(item: track, gap: isTV ? 8 : 4)
        }
        .padding(.trailing, sidePadding - 6)
        .macRowHover()
        .macKeyboardRow(id: track.id, activate: play)
    }
}

/// All of an artist's top songs (MUSIC-24), loaded a page at a time as the list scrolls.
struct TopSongsView: View {
    @Environment(AppSession.self) private var app
    @Environment(MusicPlayer.self) private var music
    let artistID: Int64
    let artistName: String
    @State private var songs: [Item] = []
    @State private var total = 0
    @State private var loaded = false
    @State private var loading = false
    @State private var error: String?

    private static let page = 100

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let error, songs.isEmpty { ErrorBanner(message: error).padding(sidePadding) }
                ForEach(Array(songs.enumerated()), id: \.element.id) { i, song in
                    TrackRow(track: song, rank: i + 1) {
                        music.play(songs, start: i, source: t("{title} – Top Songs", ["title": artistName]))
                    }
                    .onAppear { if i >= songs.count - 20 { Task { await loadMore() } } }
                }
                if loading { ProgressView().frame(maxWidth: .infinity).padding() }
            }
            .padding(.vertical, 8)
            .macFocusList(songs.map(\.id))
        }
        .fittingNavigationTitle(t("Top Songs"))
        .task { if !loaded { await loadMore() } }
    }

    private func loadMore() async {
        guard !loading, !loaded || songs.count < total else { return }
        loading = true
        defer { loading = false }
        do {
            let p = try await app.topSongs(artistID, offset: songs.count, limit: Self.page)
            songs += p.items
            total = p.items.isEmpty ? songs.count : p.total // nothing more came: no asking again
            loaded = true
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// A trailer, featurette or other extra (LIB-8): plays when chosen.
struct ExtraCard: View {
    let extra: Item
    let play: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: play) {
                ArtworkView(item: extra, shape: .wide, width: width)
                    .overlay { Image(systemName: "play.circle.fill").font(.title).foregroundStyle(.white.opacity(0.85)) }
            }
            #if os(tvOS)
            .buttonStyle(.card)
            #else
            .buttonStyle(.plain)
            #endif
            .accessibilityLabel(t("Play {title}", ["title": extra.title]))
            Text(extra.title).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text(kind).font(.caption).foregroundStyle(.secondary)
        }
        .frame(width: width)
    }

    private var kind: String {
        switch extra.extraType {
        case .trailer: t("Trailer")
        case .featurette: t("Featurette")
        case .behindTheScenes: t("Behind the scenes")
        case .deletedScene: t("Deleted scene")
        case .interview: t("Interview")
        case .scene: t("Scene")
        case .short: t("Short")
        default: t("Extra")
        }
    }

    #if os(tvOS)
    private let width: CGFloat = 380
    #else
    private let width: CGFloat = 220
    #endif
}
