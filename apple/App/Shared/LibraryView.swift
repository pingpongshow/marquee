import MarqueeKit
import SwiftUI

/// A library: a music library's landing page, or a grid (a music library's artists or albums
/// when `type` says which).
struct LibraryView: View {
    @Environment(AppSession.self) private var app
    let libraryID: Int64
    var type: Schemas.ItemType? = nil
    var initialSort: ItemSort = .title
    @State private var library: Library?
    @State private var error: String?

    var body: some View {
        if let library {
            Group {
                if library._type == .music && type == nil {
                    MusicHomeView(library: library)
                } else {
                    LibraryGrid(library: library, type: type, sort: initialSort)
                }
            }
            #if os(tvOS)
            // A library's own page on the TV: the top bar's tab already names it, and tvOS
            // keeps the title faded over the grid while it scrolls.
            .toolbar(type == nil ? .hidden : .automatic, for: .navigationBar)
            #endif
        } else if let error {
            ErrorBanner(message: error).padding()
        } else {
            ProgressView().padding(.top, 80).task {
                do {
                    library = try await app.libraries().first { $0.id == libraryID }
                    if library == nil { error = t("This library is gone.") }
                } catch {
                    self.error = error.localizedDescription
                }
            }
        }
    }
}

/// A library's grid, loaded a page at a time as you scroll.
struct LibraryGrid: View {
    @Environment(AppSession.self) private var app
    let library: Library
    var type: Schemas.ItemType?
    @State var sort: ItemSort
    @State private var items: [Item] = []
    @State private var total = 0
    @State private var loading = false
    @State private var unwatchedOnly = false
    /// Only what this person rated 4 stars or more.
    @State private var ratedOnly = false
    /// Only this person's favourites (the heart, USER-12).
    @State private var favoritesOnly = false
    @State private var genre: String?
    @State private var decade: Int?
    /// This grid's genres and decades (asked for with its type: albums, artists…).
    @State private var facets: LibraryFilters?
    @State private var showCollections = false
    @State private var error: String?
    /// Each item's place in the grid (for paging) and the duplicate check.
    @State private var positions: [Int64: Int] = [:]
    /// How many the server has sent: the next page's offset. Items it sent twice (ties while
    /// the library changes) are dropped from `items`, so its count would ask for overlapping pages.
    @State private var fetched = 0
    /// Bumped by every reload, so a page that arrives for an older sort is dropped.
    @State private var generation = 0
    /// The Random sort's shuffle, new on each reload, so every page continues the same one.
    @State private var shuffleSeed: Int64 = 0
    /// The sort and filters the grid was last loaded for. Coming back from an item re-runs the
    /// task: the grid only reloads when they changed, so it keeps its place (and TV focus).
    @State private var loadedKey: String?

    private var libraryID: Int64 { library.id }
    private var isMusic: Bool { library._type == .music }
    /// People keep their own collections in this library (USER-23): Collections shows them first.
    private var personal: Bool { type == nil && library.takesPersonalCollections }
    /// What Collections' other choice is called: what the library holds.
    private var titlesName: String {
        switch library._type {
        case .movies: t("Movies")
        case .shows, .anime: t("Shows")
        default: t("Videos")
        }
    }
    private var title: String {
        switch type {
        case .artist: t("Artists")
        case .album: t("Albums")
        default: library.name
        }
    }

    private static let page = 120

    var body: some View {
        #if os(tvOS)
        // The TV hides the navigation bar as the grid scrolls: Muse and the sort and filter
        // menu stay pinned at the top right instead (Right from the grid's edge reaches them).
        grid
            .frame(maxWidth: .infinity)
            .safeAreaInset(edge: .trailing, alignment: .top, spacing: 0) {
                VStack(spacing: 30) {
                    museLink
                    sortMenu
                }
                .labelStyle(.iconOnly)
                .padding(.top, 30)
                .padding(.trailing, 50)
                // The full height, so Right from any row of the grid lands here.
                .frame(maxHeight: .infinity, alignment: .top)
                .focusSection()
            }
            .navigationTitle(title)
            .task(id: queryKey) { await reloadIfChanged() }
            .task { if facets == nil { facets = try? await app.filters(library: libraryID, type: type) } }
        #else
        grid
            .navigationTitle(title)
            .toolbar {
                ToolbarItem { museLink }
                ToolbarItem { sortMenu }
            }
            .task(id: queryKey) { await reloadIfChanged() }
            .task { if facets == nil { facets = try? await app.filters(library: libraryID, type: type) } }
        #endif
    }

    private var grid: some View {
        ScrollView {
            if let error { ErrorBanner(message: error).padding() }
            if showCollections, personal {
                MyCollections(library: library, width: minWidth, gap: gap, libraryHasCollections: !items.isEmpty)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: minWidth, maximum: minWidth * 1.4), spacing: gap, alignment: .top)], spacing: gap) {
                ForEach(items, id: \.id) { item in
                    PosterCard(item: item, width: minWidth)
                        .onAppear { if (positions[item.id] ?? 0) >= items.count - 30 { Task { await loadMore() } } }
                }
            }
            .padding(.horizontal, sidePadding)
            .padding(.vertical)
            .accessibilityIdentifier("libraryGrid")
            if loading { ProgressView().padding() }
            // Under the person's own collections there's New collection, never "Nothing here".
            if !loading, error == nil, items.isEmpty, generation > 0, !(showCollections && personal) {
                let favs = favoritesOnly && !showCollections
                ContentUnavailableView(favs ? t("No favourites here yet") : ratedOnly ? t("Nothing rated 4★ or more") : unwatchedOnly ? t("Nothing left to watch") : t("Nothing here yet"),
                                       systemImage: favs ? "heart" : ratedOnly ? "star" : "square.grid.2x2",
                                       description: Text(favs && !ratedOnly && !unwatchedOnly && genre == nil && decade == nil
                                                         ? t("Use the heart on an item's page to add it.")
                                                         : favs || ratedOnly || unwatchedOnly ? t("Try turning the filter off.") : t("This library is empty, or still being scanned.")))
            }
        }
    }

    @ViewBuilder private var museLink: some View {
        if app.museOn, [.movies, .shows, .anime, .videos].contains(library._type) {
            // Muse for this library (USER-15).
            NavigationLink(value: Route.museVideo(library: libraryID)) { Label("Muse", systemImage: "sparkles") }
        }
    }

    private var sortMenu: some View {
        Menu {
            // Also where the library has no collections of its own, for the person's.
            if library._type == .movies || personal {
                Picker(t("Show"), selection: $showCollections) {
                    Text(titlesName).tag(false)
                    Text(t("Collections")).tag(true)
                }
            }
            Picker(t("Sort"), selection: $sort) {
                Text(t("Title")).tag(ItemSort.title)
                Text(t("Recently added")).tag(ItemSort._hyphen_added)
                Text(t("Release date")).tag(ItemSort._hyphen_released)
                Text(t("Rating")).tag(ItemSort._hyphen_rating)
                if !showCollections {
                    Text(t("My rating")).tag(ItemSort._hyphen_myRating)
                    Text(t("Date favourited")).tag(ItemSort._hyphen_favorited)
                }
                Text(isMusic ? t("Recently played") : t("Last watched")).tag(ItemSort._hyphen_viewed)
                Text(t("Random")).tag(ItemSort.random)
            }
            Toggle(isMusic ? t("Unplayed only") : t("Unwatched only"), isOn: $unwatchedOnly)
            if !showCollections {
                Toggle(t("Favourites"), isOn: $favoritesOnly)
                Toggle(t("Rated 4★+"), isOn: $ratedOnly)
                FacetPickers(facets: facets, genre: $genre, decade: $decade)
            }
        } label: {
            Label(t("Sort and filter"), systemImage: "line.3.horizontal.decrease.circle")
        }
        .accessibilityIdentifier("sortMenu")
    }

    #if os(tvOS)
    private let minWidth: CGFloat = 230
    private let gap: CGFloat = 50
    #else
    private let minWidth: CGFloat = 110
    private let gap: CGFloat = 14
    #endif

    private var queryKey: String {
        "\(sort)-\(unwatchedOnly)-\(ratedOnly)-\(favoritesOnly)-\(showCollections)-\(genre ?? "")-\(decade ?? 0)"
    }

    private func reloadIfChanged() async {
        if loadedKey == queryKey {
            // Back from an item: carry on with a page that was cut short, if any.
            if fetched < total || items.isEmpty { await loadMore() }
            return
        }
        loadedKey = queryKey
        await reload()
    }

    private func reload() async {
        generation += 1
        shuffleSeed = Int64.random(in: 1...Int64(Int32.max))
        loading = false // a load for the old sort may still be running; it's dropped
        items = []
        positions = [:]
        fetched = 0
        total = 0
        await loadMore()
    }

    private func loadMore() async {
        guard !loading, items.isEmpty || fetched < total else { return }
        let gen = generation
        loading = true
        defer { if gen == generation { loading = false } }
        do {
            // Collections have no favourites or ratings of their own: their sorts fall back.
            let sort: ItemSort = showCollections && (self.sort == ._hyphen_favorited || self.sort == ._hyphen_myRating) ? .title : self.sort
            let page = try await app.items(library: libraryID, sort: sort, offset: fetched, limit: Self.page,
                                           watch: unwatchedOnly && !showCollections ? .unwatched : nil,
                                           genre: showCollections ? nil : genre, type: showCollections ? .collection : type,
                                           decade: showCollections ? nil : decade, minMyRating: ratedOnly && !showCollections ? 8 : nil,
                                           favorites: favoritesOnly && !showCollections, seed: sort == .random ? shuffleSeed : nil)
            guard gen == generation else { return }
            var fresh: [Item] = []
            for item in page.items where positions[item.id] == nil {
                positions[item.id] = items.count + fresh.count
                fresh.append(item)
            }
            items += fresh
            fetched += page.items.count
            total = page.total
            error = nil
            // A page of nothing new adds no tile to trigger the next one: ask for it now.
            if fresh.isEmpty, !page.items.isEmpty, fetched < total { Task { await loadMore() } }
        } catch {
            // Cancelled (the sort changed) or overtaken by a newer load: not an error.
            if gen == generation, !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
