// Left out of App Store builds (scripts/archive-app-store.sh): no Live TV, VOD or Discover there.
#if !MARQUEE_APP_STORE

import MarqueeKit
import SwiftUI

// Suggestions from the films and series on demand (LIVE-6, USER-16): Home's Watch on VOD row,
// Also on VOD on a movie's or show's page, the VOD pages' Recommended for you and Muse's On VOD.
// Each tile opens the film's or show's page and says why it's suggested; its context menu has
// Not interested and Go to film / Go to show.

/// Titles this viewer said Not interested to in this session, so every row drops them at once.
@MainActor @Observable
final class VodSuggestionHides {
    static let shared = VodSuggestionHides()
    private(set) var keys: Set<String> = []

    static func key(_ s: VodSuggestion) -> String { "\(s.kind.rawValue):\(s.vodId ?? 0)" }

    func isHidden(_ s: VodSuggestion) -> Bool { keys.contains(Self.key(s)) }

    /// Gone from every row at once, back if the server says no; Home reloads afterwards.
    func hide(_ s: VodSuggestion, app: AppSession) {
        let key = Self.key(s)
        keys.insert(key)
        ActionError.run {
            do {
                try await app.hideVodSuggestion(s)
            } catch {
                self.keys.remove(key)
                throw error
            }
            HomeChanges.shared.version += 1
        }
    }

    func visible(_ list: [VodSuggestion]) -> [VodSuggestion] { list.filter { !isHidden($0) } }

    /// Another person signed in: Not interested was someone else's.
    func reset() { keys = [] }
}

/// A row of suggestions (nothing when empty, or once every title in it is hidden).
struct VodSuggestionRow: View {
    let title: String
    let list: [VodSuggestion]
    var identifier = "vod.suggestions"
    /// The full list: See all in the header (a tile at the row's end on the TV).
    var seeAll: Route?

    var body: some View {
        let shown = VodSuggestionHides.shared.visible(list)
        if !shown.isEmpty {
            ShelfRow(title: title, seeAll: seeAll,
                     seeAllSize: CGSize(width: VodSuggestionTile.defaultWidth, height: VodSuggestionTile.defaultWidth * 1.5)) {
                ForEach(shown, id: \.key) { VodSuggestionTile(suggestion: $0) }
            }
            .accessibilityIdentifier(identifier)
        }
    }
}

/// Recommended for you's See All (USER-16): rows of films or series on demand, each with its
/// own angle, from the viewer's own taste; Movies and Shows switch between the two.
struct VodRecommendedView: View {
    @Environment(AppSession.self) private var app
    @State private var series: Bool
    @State private var rows: [VodRecommendationRow]?
    @State private var error: String?

    init(series: Bool) {
        _series = State(initialValue: series)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: isTV ? 30 : 24) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker(t("Movies or shows"), selection: $series) {
                        Text(t("Movies")).tag(false)
                        Text(t("Shows")).tag(true)
                    }
                    .pickerStyle(.segmented)
                    .macLabelsHidden()
                    .frame(maxWidth: isTV ? 500 : 320)
                    .accessibilityIdentifier("vodRecommended.kind")
                    Text(t("Picked from your favourites, ratings and what you watch. Nothing here comes from what other people watch."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(.horizontal, sidePadding)
                if let error {
                    ErrorBanner(message: error).padding(.horizontal, sidePadding)
                } else if let rows {
                    if rows.allSatisfy({ VodSuggestionHides.shared.visible($0.entries).isEmpty }) {
                        Text(t("Nothing to recommend yet. Watch, rate or heart a few titles and come back."))
                            .foregroundStyle(.secondary).padding(.horizontal, sidePadding)
                            .accessibilityIdentifier("vodRecommended.empty")
                    }
                    ForEach(rows, id: \.id) { r in
                        VodSuggestionRow(title: r.title, list: r.entries, identifier: "vodRecommended.row")
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
            .padding(.vertical)
        }
        .fittingNavigationTitle(series ? t("Recommended Shows") : t("Recommended Movies"))
        #if !os(tvOS)
        .refreshable { await load() }
        #endif
        .task(id: series) {
            rows = nil
            await load()
        }
    }

    private func load() async {
        do {
            rows = try await app.vodRecommendations(series: series)
            error = nil
        } catch {
            self.error = (error as? MarqueeError)?.message ?? error.localizedDescription
        }
    }
}

/// One suggestion: the poster, the title and the reason; opens the film's or show's page.
struct VodSuggestionTile: View {
    @Environment(AppSession.self) private var app
    let suggestion: VodSuggestion
    var width: CGFloat = VodSuggestionTile.defaultWidth
    /// In a Home row beside library titles: a VOD badge on the poster, and one line under it.
    var mixed = false
    /// In Your Watchlist (USER-8): its menu takes it off the watchlist instead of Not interested.
    var watchlist = false

    #if os(tvOS)
    static let defaultWidth: CGFloat = 220
    #else
    static let defaultWidth: CGFloat = 120
    #endif

    private var route: Route? {
        if let m = suggestion.movie { return .vodMovie(m.id) }
        if let s = suggestion.series { return .vodSeries(s.id) }
        return nil
    }

    var body: some View {
        if let route {
            #if os(tvOS)
            VStack(alignment: .leading, spacing: 14) {
                NavigationLink(value: route) { poster }
                    .buttonStyle(.card)
                    .accessibilityLabel(label)
                    .accessibilityValue(subtitle)
                    .accessibilityIdentifier("vod.suggestion")
                    .contextMenu { menu(route) }
                titles
            }
            .frame(width: width)
            #else
            NavigationLink(value: route) {
                VStack(alignment: .leading, spacing: 6) {
                    poster
                    titles
                }
                .frame(width: width)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue(subtitle)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("vod.suggestion")
            .contextMenu { menu(route) }
            #endif
        }
    }

    @ViewBuilder private func menu(_ route: Route) -> some View {
        if watchlist {
            Button(role: .destructive) { removeFromWatchlist() } label: {
                Label(t("Remove from Watchlist"), systemImage: "bookmark.slash")
            }
            .accessibilityIdentifier("vod.removeFromWatchlist")
        } else {
            Button(role: .destructive) { VodSuggestionHides.shared.hide(suggestion, app: app) } label: {
                Label(t("Not interested"), systemImage: "eye.slash")
            }
            .accessibilityIdentifier("vod.notInterested")
        }
        NavigationLink(value: route) {
            Label(suggestion.movie != nil ? t("Go to film") : t("Go to show"), systemImage: suggestion.movie != nil ? "film" : "tv")
        }
    }

    private func removeFromWatchlist() {
        ActionError.run { [app, suggestion] in
            if let m = suggestion.movie { try await app.setVodWatchlisted(m.id, false) }
            if let s = suggestion.series { try await app.setVodSeriesWatchlisted(s.id, false) }
            HomeChanges.shared.version += 1 // Home and See all load the row again
        }
    }

    private var poster: some View {
        VodArt(title: suggestion.title, path: suggestion.posterUrl,
               watched: suggestion.movie?.watched ?? suggestion.series?.watched ?? false,
               progress: suggestion.movie?.progress ?? suggestion.series?.progress, width: width, vodBadge: mixed)
    }

    /// The title, said to be on demand where the poster's badge shows it.
    private var label: String { mixed ? "\(suggestion.title), VOD" : suggestion.title }

    /// Why it's suggested, else the year and length (or seasons).
    private var subtitle: String {
        if let r = suggestion.reason, !r.isEmpty { return r }
        let facts = suggestion.movie?.metaLine ?? suggestion.series?.metaLine ?? ""
        return facts.isEmpty ? "VOD" : facts
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: suggestion.movie != nil ? "film" : "tv").font(.caption2).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(suggestion.title).font(.subheadline.weight(.medium)).lineLimit(1)
            }
            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(isTV || mixed ? 1 : 2)
        }
    }
}

#endif
