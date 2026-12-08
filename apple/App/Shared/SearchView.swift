import MarqueeKit
import SwiftUI

/// The search text.
@MainActor @Observable
final class SearchText {
    static let shared = SearchText()
    var query = ""
}

struct SearchView: View {
    @Environment(AppSession.self) private var app
    @Bindable private var search = SearchText.shared
    private var query: String {
        get { search.query }
        nonmutating set { search.query = newValue }
    }
    @State private var results: SearchResults?
    @State private var error: String?
    /// Search the library, or describe what you want to watch (Muse, USER-15).
    @State private var mode: Mode = .library
    @State private var muse = VideoMuse()
    #if os(macOS)
    @FocusState private var searchFieldFocused: Bool
    #endif

    enum Mode: String, CaseIterable {
        case library = "Library", muse = "Muse"

        var label: String { self == .library ? t("Library") : "Muse" }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                #if os(tvOS)
                // Our own field on the TV: the system search bar sits under the sidebar's
                // collapsed button at the top left and can't be moved aside.
                HStack(spacing: 16) {
                    Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(.secondary)
                    TextField(mode == .muse ? t("Describe what you want to watch") : t("Movies, shows, music"), text: $search.query)
                        .onSubmit {
                            guard mode == .muse else { return }
                            muse.prompt = query
                            muse.run(app, library: nil)
                        }
                        .accessibilityIdentifier("search.field")
                }
                .padding(.leading, 150)
                .padding(.trailing, sidePadding)
                #endif
                if app.museOn {
                    Picker(t("Search mode"), selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .macLabelsHidden()
                    .padding(.horizontal, sidePadding)
                }
                if mode == .muse {
                    if muse.result == nil && !muse.busy {
                        Text(t("Describe what you want to watch, or try one of these:")).font(.callout).foregroundStyle(.secondary)
                            .padding(.horizontal, sidePadding)
                    }
                    VideoMuseChips(muse: muse)
                    if muse.busy { ProgressView().frame(maxWidth: .infinity) }
                    VideoMuseResults(muse: muse)
                } else {
                    libraryResults
                }
            }
            .padding(.vertical)
        }
        #if !os(tvOS)
        // On the TV no title: it sat under the keyboard, and the sidebar names the page.
        .fittingNavigationTitle(t("Search"))
        #endif
        #if !os(tvOS)
        .searchable(text: $search.query, prompt: mode == .muse ? t("Describe what you want to watch") : t("Movies, shows, music"))
        #if os(macOS)
        .searchFocused($searchFieldFocused)
        .onChange(of: MacNavigation.shared.searchFocused, initial: true) {
            if MacNavigation.shared.searchFocused {
                searchFieldFocused = true
                MacNavigation.shared.searchFocused = false
            }
        }
        #endif
        #endif
        .onSubmit(of: .search) {
            guard mode == .muse else { return }
            muse.prompt = query
            muse.run(app, library: nil)
        }
        .onChange(of: muse.prompt) { if mode == .muse, query != muse.prompt { query = muse.prompt } }
        .onChange(of: app.museOn) { if !app.museOn { mode = .library } }
        .task(id: "\(mode)|\(query)") {
            guard mode == .library else { return }
            let q = query.trimmingCharacters(in: .whitespaces)
            guard !q.isEmpty else { results = nil; error = nil; return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            do {
                let r = try await app.search(q)
                guard !Task.isCancelled else { return }
                results = r
                error = nil
            } catch {
                // A search overtaken by the next keystroke keeps the results on screen.
                if !Task.isCancelled, !(error is CancellationError) { self.error = error.localizedDescription }
            }
        }
    }

    @ViewBuilder private var libraryResults: some View {
        if let error {
            ErrorBanner(message: error).padding(.horizontal, sidePadding).accessibilityIdentifier("searchError")
        }
        ForEach(results?.groups ?? [], id: \._type) { g in
            ShelfRow(title: title(g._type)) {
                ForEach(g.items, id: \.id) { PosterCard(item: $0) }
            }
        }
        if let r = results, r.groups.isEmpty, !query.isEmpty {
            ContentUnavailableView.search(text: query)
        }
    }

    private func title(_ type: Schemas.ItemType) -> String {
        switch type {
        case .movie: t("Movies")
        case .show: t("Shows")
        case .season: t("Seasons")
        case .episode: t("Episodes")
        case .artist: t("Artists")
        case .album: t("Albums")
        case .track: t("Tracks")
        case .video: t("Videos")
        case .collection: t("Collections")
        }
    }
}
