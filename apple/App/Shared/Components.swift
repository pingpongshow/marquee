import MarqueeKit
import SwiftUI

extension Color {
    static let marqueeGold = Color(red: 0.96, green: 0.74, blue: 0.27)
}

enum PosterShape {
    case poster, square, wide
    var aspect: CGFloat { self == .poster ? 2.0 / 3.0 : self == .square ? 1 : 16.0 / 9.0 }
    static func `for`(_ item: Item) -> PosterShape {
        switch item._type {
        case .album, .artist, .track: .square
        case .episode, .video: .wide
        default: .poster
        }
    }
}

/// Artwork with a titled placeholder, plus watch badges.
struct ArtworkView: View {
    @Environment(AppSession.self) private var app
    let item: Item
    var shape: PosterShape = .poster
    var width: CGFloat = 160

    private var artID: Int64? {
        shape == .wide ? (item.images?.thumb ?? item.images?.backdrop ?? item.images?.poster) : item.images?.poster
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            placeholder
            CachedImage(url: artworkURL) { phase in
                if let image = phase.image { image.resizable().scaledToFill().accessibilityIdentifier("artwork.loaded") }
            }
        }
        .aspectRatio(shape.aspect, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: round ? width : 8, style: .continuous))
        .overlay(alignment: .topTrailing) { badge }
        .overlay(alignment: .bottom) {
            if let p = WatchStore.shared.progress(item) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(.black.opacity(0.6))
                        Rectangle().fill(Color.marqueeGold).frame(width: g.size.width * p)
                    }
                }
                .frame(height: 4)
            }
        }
        .opacity(item.available ? 1 : 0.4)
    }

    /// The server's picture; offline, the one kept with a download.
    private var artworkURL: URL? {
        #if !os(tvOS)
        if app.isOffline { return Downloads.posterFile(item.id) }
        #endif
        return app.imageURL(artID, width: Int(width))
    }

    /// Artists are round (the corner radius makes a circle).
    private var round: Bool { shape == .square && item._type == .artist }

    private var placeholder: some View {
        // A stable hash (String.hashValue changes every launch), so a title keeps its colour.
        let hash = item.title.unicodeScalars.reduce(UInt32(5381)) { ($0 &<< 5) &+ $0 &+ $1.value }
        let hue = Double(hash % 360) / 360
        // In a circle the name sits in the middle: the bottom corner is clipped away.
        return LinearGradient(colors: [Color(hue: hue, saturation: 0.35, brightness: 0.3), Color(hue: hue, saturation: 0.3, brightness: 0.12)],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(alignment: round || width < 72 ? .center : .bottomLeading) {
                // Too small for the title (song rows, the mini player): its first letter, not "Fl…".
                if width < 72 {
                    Text(item.title.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? "")
                        .font(.headline).foregroundStyle(.white.opacity(0.7))
                } else {
                    Text(item.title).font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.85)).lineLimit(3)
                        .multilineTextAlignment(round ? .center : .leading)
                        .padding(round ? width * 0.16 : 8)
                }
            }
    }

    @ViewBuilder private var badge: some View {
        let store = WatchStore.shared
        if store.unwatchedCount(item) > 0 {
            Text("\(store.unwatchedCount(item))").font(.caption2.bold()).padding(.horizontal, 5).padding(.vertical, 2)
                .background(Color.marqueeGold, in: RoundedRectangle(cornerRadius: 4)).foregroundStyle(.black).padding(6)
        } else if item.isPlayableVideo, store.watched(item), store.progress(item) == nil {
            Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.black, Color.marqueeGold).padding(6)
        }
    }
}

/// Decoded artwork kept in memory, so scrolling back to a poster shows it at once instead of
/// decoding it again (and flashing the placeholder). Keyed by the image's path and width, so
/// the same artwork is found again after switching address (LAN or Tailscale) or from the
/// token to the image key.
@MainActor
enum ImageMemory {
    static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        // The TV draws posters at twice the size (a 250-point poster at 2x is 1.5 MB): Home alone
        // holds about a hundred.
        c.totalCostLimit = (isTV ? 256 : 96) << 20
        return c
    }()

    static func cost(_ image: UIImage) -> Int {
        Int(image.size.width * image.scale * image.size.height * image.scale * 4)
    }

    /// The cache key: the path and its parameters (the width), without the host or the
    /// credentials (token or image key).
    static func key(_ url: URL) -> NSString {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false), c.path.hasPrefix("/api/") else {
            return url.absoluteString as NSString // not the server's (TMDB posters): the whole URL
        }
        let params = (c.queryItems ?? []).filter { $0.name != "token" && $0.name != "key" }
            .map { "\($0.name)=\($0.value ?? "")" }.sorted().joined(separator: "&")
        return (params.isEmpty ? c.path : "\(c.path)?\(params)") as NSString
    }

    static func image(_ url: URL) -> UIImage? { cache.object(forKey: key(url)) }
}

/// AsyncImage with the in-memory cache above. Loading stops when the view goes away or the
/// URL changes.
struct CachedImage<Content: View>: View {
    let url: URL?
    @ViewBuilder let content: (AsyncImagePhase) -> Content
    @State private var loaded: UIImage?
    @State private var loadedKey: NSString?
    @State private var failedKey: NSString?

    init(url: URL?, @ViewBuilder content: @escaping (AsyncImagePhase) -> Content) {
        self.url = url
        self.content = content
    }

    var body: some View {
        // The task hangs off a view that is always there: while nothing has loaded, the content
        // is empty, and SwiftUI never starts tasks on empty views (the image never loaded).
        Color.clear
            .overlay { content(phase) }
            .task(id: url.map(ImageMemory.key)) { await load() }
    }

    private var phase: AsyncImagePhase {
        guard let url else { return .empty }
        let key = ImageMemory.key(url)
        if let image = ImageMemory.cache.object(forKey: key) { return .success(Image(uiImage: image)) }
        if loadedKey == key, let loaded { return .success(Image(uiImage: loaded)) }
        if failedKey == key { return .failure(URLError(.cannotDecodeContentData)) }
        return .empty
    }

    private func load() async {
        guard let url else { return }
        let key = ImageMemory.key(url)
        guard ImageMemory.cache.object(forKey: key) == nil else { return }
        let request = URLRequest(url: url)
        // A URL carrying the bearer token (before the image key is known) never stays in URLCache.
        let carriesToken = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "token" } == true
        defer { if carriesToken { URLCache.shared.removeCachedResponse(for: request) } }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            try Task.checkCancellation()
            guard (response as? HTTPURLResponse)?.statusCode ?? 200 == 200 else { throw URLError(.badServerResponse) }
            // Decoded off the main thread, ready to draw.
            guard let image = await Task.detached(priority: .userInitiated, operation: { UIImage(data: data)?.preparingForDisplay() }).value else {
                #if DEBUG
                // Which artwork can't be decoded (Xcode's console shows "-17102 decompressing
                // image" without saying which). The query (sign-in key) is left out.
                let type = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? "?"
                let head = data.prefix(8).map { String(format: "%02x", $0) }.joined()
                print("Marquee: couldn't decode image \(url.path()) (\(type), \(data.count) bytes, starts \(head))")
                #endif
                throw URLError(.cannotDecodeContentData)
            }
            try Task.checkCancellation()
            ImageMemory.cache.setObject(image, forKey: key, cost: ImageMemory.cost(image))
            loaded = image
            loadedKey = key
        } catch {
            if !Task.isCancelled { failedKey = key }
        }
    }
}

extension CachedImage where Content == AnyView {
    /// An image filling its frame, or nothing until it loads.
    init(fill url: URL?) {
        self.init(url: url) { phase in AnyView(phase.image?.resizable().scaledToFill()) }
    }
}

extension AppSession {
    /// Whether to show the offline app: iPhone and iPad only, the Apple TV has no downloads.
    var offlineUI: Bool {
        #if !os(tvOS)
        isOffline
        #else
        false
        #endif
    }
}

/// Ratings changed in this session, so every row and page showing an item agrees before
/// its list is fetched again.
@MainActor @Observable
final class RatingStore {
    static let shared = RatingStore()
    /// 0 = cleared.
    private var overrides: [Int64: Double] = [:]
    /// Bumped per item each time a rating reaches the server (community averages reload then).
    private(set) var saves: [Int64: Int] = [:]

    /// The rating to show: this session's change, one waiting to sync (USER-18), or the one
    /// the server sent.
    func rating(_ id: Int64, _ fallback: Double?) -> Double? {
        if let o = overrides[id] { return o > 0 ? o : nil }
        if let pending = OfflineSync.shared.pendingRating(id) { return pending }
        return fallback
    }

    func set(_ id: Int64, _ rating: Double?) { overrides[id] = rating ?? 0 }

    /// The server changed a rating by itself (a thumbs down clears a high one): averages reload.
    func noteSaved(_ id: Int64) { saves[id, default: 0] += 1 }

    /// Another person signed in: their own ratings show, not these.
    func reset() {
        overrides = [:]
        saves = [:]
    }

    /// Rates (0–10, half stars; nil clears) at once, and puts the old value back if the server
    /// refuses. Offline, the rating stays and syncs later (USER-18). A rating of 3.5 stars or more
    /// takes back a thumbs down (MUSIC-25), as it does on the server.
    func rate(_ id: Int64, _ rating: Double?, was old: Double?, app: AppSession) {
        let oldDislike = DislikeStore.shared.override(id)
        set(id, rating)
        if (rating ?? 0) >= DislikeStore.highRating { DislikeStore.shared.note(id, false) }
        Task {
            do {
                if try await app.rate(id, rating) { saves[id, default: 0] += 1 }
            } catch {
                set(id, old)
                DislikeStore.shared.note(id, oldDislike)
                ActionError.shared.message = t("Couldn't save the rating: {error}", ["error": error.localizedDescription])
            }
        }
    }
}

/// Watched marks made in this session, so the item page, its menus, every poster's badge and
/// progress bar agree at once, before their lists are fetched again. A show or season mark
/// covers its seasons and episodes (the server marks them all).
@MainActor @Observable
final class WatchStore {
    static let shared = WatchStore()
    private struct Mark {
        var watched: Bool
        var at: Date
        var container: Bool
    }
    private var marks: [Int64: Mark] = [:]
    /// Bumped each time a mark reaches the server (pages showing the item reload then).
    private(set) var saves = 0

    /// The newest mark on the item, or on the season or show above it.
    private func mark(_ item: Item) -> Mark? {
        let ids: [Int64?] = switch item._type {
        case .episode: [item.id, item.parentId, item.grandparentId]
        case .season: [item.id, item.parentId]
        default: [item.id]
        }
        return ids.compactMap { $0.flatMap { marks[$0] } }.max { $0.at < $1.at }
    }

    /// This session's mark, one waiting to sync (USER-18), or what the server sent.
    func watched(_ item: Item) -> Bool {
        mark(item)?.watched ?? OfflineSync.shared.pendingWatched(item.id) ?? item.watched
    }

    /// Unwatched episodes under a show or season (its badge).
    func unwatchedCount(_ item: Item) -> Int {
        guard item._type == .show || item._type == .season else { return 0 }
        if let w = mark(item)?.watched ?? OfflineSync.shared.pendingWatched(item.id) { return w ? 0 : item.leafCount }
        return item.unwatchedCount
    }

    /// Watched with nothing part-way through (Mark Watched is offered otherwise).
    func fullyWatched(_ item: Item) -> Bool {
        if let w = mark(item)?.watched ?? OfflineSync.shared.pendingWatched(item.id) { return w }
        return item.isFullyWatched
    }

    /// Played or part-way through, or a show or season with an episode played (Mark Unwatched
    /// is offered then, Continue Watching's titles included).
    func hasWatchState(_ item: Item) -> Bool {
        if let w = mark(item)?.watched ?? OfflineSync.shared.pendingWatched(item.id) { return w }
        return item.hasWatchState
    }

    /// The resume position's share; marking either way clears it on the server.
    func progress(_ item: Item) -> Double? { canResume(item) ? item.progress : nil }

    /// Whether the item has a resume position (not since marked watched or unwatched).
    func canResume(_ item: Item) -> Bool {
        (item.viewOffsetMs ?? 0) > 0 && mark(item) == nil && OfflineSync.shared.pendingWatched(item.id) == nil
    }

    /// Marks watched or unwatched at once, and puts the old state back if the server refuses.
    /// Offline, the mark stays and syncs later (USER-18). Home's rows reload once it's saved.
    func mark(_ item: Item, watched: Bool, app: AppSession) {
        let id = item.id, old = marks[id]
        marks[id] = Mark(watched: watched, at: Date(), container: item._type == .show || item._type == .season)
        ActionError.run { [self] in
            do {
                try await app.setWatched(id, watched)
            } catch {
                marks[id] = old
                throw error
            }
            saves += 1
            HomeChanges.shared.version += 1
        }
    }

    /// A video was played: its watched state is the server's again (as is every show's and
    /// season's, which the next episodes may have changed).
    func played(_ id: Int64) {
        // Untouched when there's nothing to forget: every poster on screen reads the marks.
        guard marks[id] != nil || marks.values.contains(where: \.container) else { return }
        marks[id] = nil
        marks = marks.filter { !$0.value.container }
    }

    /// Another person signed in: their own watched state shows, not these marks.
    func reset() { marks = [:] }

    /// Back in the app after a while: what's watched may have changed on another device, so
    /// the server's state shows again (these marks have all been saved or put back), and pages
    /// showing an item load it again.
    func serverMayHaveChanged() {
        if !marks.isEmpty { marks = [:] }
        saves += 1
    }
}

/// A row's own rating that can be changed in place: small stars when rated, a faint outline
/// star when not, a thumbs down in their place when given; tapping opens a menu of ratings (half
/// stars), No rating and, for a song, the thumbs down.
struct RowRating: View {
    @Environment(AppSession.self) private var app
    let item: Item
    /// The space kept before the stars (in a row: between them and the duration).
    var gap: CGFloat = isTV ? 16 : 10
    /// One star instead of five, for the mini player: filled when it's rated.
    var compact = false

    var body: some View {
        let current = RatingStore.shared.rating(item.id, item.userRating)
        let disliked = DislikeStore.shared.isDisliked(item)
        Menu {
            // First: at the mini player the menu opens upwards in reverse order, and as the last
            // entry this scrolled out of sight behind the ratings.
            if DislikeStore.canDislike(item) {
                ThumbsDownMenuItem(item: item)
                Divider()
            }
            Picker(t("Rating"), selection: Binding(get: { current ?? 0 }, set: { choose($0, current) })) {
                ForEach((1...10).reversed(), id: \.self) { v in Text(Self.label(Double(v))).tag(Double(v)) }
                Text(t("No rating")).tag(0.0)
            }
        } label: {
            if compact {
                Group {
                    if disliked {
                        Image(systemName: "hand.thumbsdown.fill").foregroundStyle(Color.marqueeGold)
                    } else {
                        Image(systemName: (current ?? 0) > 0 ? "star.fill" : "star")
                            .foregroundStyle((current ?? 0) > 0 ? AnyShapeStyle(Color.marqueeGold) : AnyShapeStyle(.secondary))
                    }
                }
                .font(.title3)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
            } else {
                Group {
                    if disliked {
                        DislikeGlyph(size: isTV ? 18 : 11)
                    } else if let r = current, r > 0 {
                        RatingGlyphs(rating: r)
                    } else {
                        Image(systemName: "star").font(.system(size: isTV ? 18 : 11, weight: .regular)).foregroundStyle(.tertiary)
                    }
                }
                // One width rated or not, so durations beside it line up down a list; wide enough
                // for five stars (and never narrower than them), with a fixed gap before it so the
                // duration beside it never touches the stars.
                .frame(minWidth: isTV ? 110 : 56, alignment: isTV && (disliked || (current ?? 0) <= 0) ? .center : .trailing)
                .padding(.leading, gap)
                .frame(minHeight: isTV ? 50 : 30)
                .contentShape(Rectangle())
            }
        }
        .menuIndicator(.hidden)
        #if !os(tvOS)
        .buttonStyle(.plain)
        #endif
        .fixedSize()
        .accessibilityLabel(t("Rating"))
        .accessibilityValue(disliked ? t("Thumbs down") : current.map { Self.label($0) } ?? t("Not rated"))
        .accessibilityIdentifier("rowRating.\(item.id)")
    }

    private func choose(_ v: Double, _ old: Double?) {
        let next: Double? = v > 0 ? v : nil
        guard next != old else { return }
        RatingStore.shared.rate(item.id, next, was: old, app: app)
    }

    /// "4½ stars", "1 star", "½ star".
    static func label(_ r: Double) -> String {
        let full = Int(r) / 2, half = Int(r) % 2 == 1
        guard half else { return tn("{count} star", "{count} stars", full) }
        let n = full == 0 ? "½" : "\(full.formatted(.number.locale(appLocale())))½"
        return t("{stars} stars", ["stars": n])
    }
}

/// Everyone's average as "★ 4.2 (7)", or nothing when nobody has rated it.
struct CommunityBadge: View {
    let rating: CommunityRating?

    var body: some View {
        if let r = rating, r.count > 0 {
            Text(verbatim: "★ \((r.average / 2).formatted(.number.precision(.fractionLength(1)).locale(appLocale()))) (\(r.count.formatted(.number.locale(appLocale()))))")
                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                .accessibilityLabel(tn("Community rating {rating} stars from {count} rating", "Community rating {rating} stars from {count} ratings", r.count, ["rating": (r.average / 2).formatted(.number.precision(.fractionLength(1)).locale(appLocale()))]))
                .accessibilityIdentifier("communityBadge")
        }
    }
}

/// Five small stars for a rating (0–10, half stars).
struct RatingGlyphs: View {
    let rating: Double

    var body: some View {
        HStack(spacing: 1) {
            ForEach(1...5, id: \.self) { star in
                Image(systemName: rating >= Double(star * 2) ? "star.fill" : rating >= Double(star * 2 - 1) ? "star.leadinghalf.filled" : "star")
            }
        }
        .font(.system(size: isTV ? 16 : 8, weight: .semibold))
        .foregroundStyle(Color.marqueeGold)
        .fixedSize()
    }
}

/// A thumbs down where a song's stars would be (MUSIC-25).
struct DislikeGlyph: View {
    var size: CGFloat = isTV ? 16 : 8

    var body: some View {
        Image(systemName: "hand.thumbsdown.fill")
            .font(.system(size: size, weight: .regular))
            .foregroundStyle(Color.marqueeGold)
            .fixedSize()
    }
}

/// A person's own rating (0–10, half stars) as five small stars, read-only: shown on rows
/// when the track or title is rated. A song's thumbs down shows in their place.
struct RatingBadge: View {
    let itemID: Int64
    let rating: Double?
    var disliked: Bool?

    var body: some View {
        if DislikeStore.shared.isDisliked(itemID, disliked) {
            DislikeGlyph()
                .accessibilityLabel(t("Thumbs down"))
                .accessibilityIdentifier("dislikeBadge")
        } else if let r = RatingStore.shared.rating(itemID, rating), r > 0 {
            RatingGlyphs(rating: r)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(t("Rated {rating}", ["rating": RowRating.label(r)]))
                .accessibilityIdentifier("ratingBadge")
        }
    }
}

/// A poster with its title and subtitle underneath; opens the item.
struct PosterCard: View {
    let item: Item
    var width: CGFloat = PosterCard.defaultWidth
    var shape: PosterShape?
    /// In the Continue Watching row: takes it off the row (its context menu).
    var onRemoveFromContinue: (() -> Void)?
    /// On a Home suggestion row (USER-16): its menu offers Not interested.
    var suggestion = false
    /// In one of the person's own collections (USER-23): its menu takes it out.
    var onRemoveFromCollection: (() -> Void)?

    #if os(tvOS)
    static let defaultWidth: CGFloat = 250
    #else
    static let defaultWidth: CGFloat = 130
    #endif

    var body: some View {
        #if os(tvOS)
        // TV: the artwork is a focusable card (lift and shine); titles sit underneath.
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink(value: Route.item(item.id)) {
                ArtworkView(item: item, shape: shape ?? .for(item), width: width)
            }
            .buttonStyle(.card)
            .contextMenu { menu }
            .accessibilityLabel(item.title)
            titles
            trackRating
        }
        .frame(width: width)
        #else
        VStack(alignment: .leading, spacing: 0) {
            NavigationLink(value: Route.item(item.id)) {
                VStack(alignment: .leading, spacing: 6) {
                    ArtworkView(item: item, shape: shape ?? .for(item), width: width)
                        .macPosterHover()
                    titles
                }
                .frame(width: width)
            }
            .buttonStyle(.plain)
            .contextMenu { menu }
            #if os(macOS)
            .macKeyboardRow { MacNavigation.shared.push(.item(item.id)) }
            #endif
            trackRating
        }
        #endif
    }

    @ViewBuilder private var menu: some View {
        if let onRemoveFromContinue { RemoveFromContinueButton(action: onRemoveFromContinue) }
        if suggestion && (item._type == .movie || item._type == .show) { NotInterestedButton(item: item) }
        if let onRemoveFromCollection {
            Button(role: .destructive, action: onRemoveFromCollection) { Label(t("Remove from Collection"), systemImage: "minus.circle") }
                .accessibilityIdentifier("removeFromCollection")
        }
        ItemMenuItems(item: item)
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item._type == .episode ? (item.grandparentTitle ?? item.title) : item.title).font(.subheadline.weight(.medium)).lineLimit(1)
            Text(item._type == .episode ? item.subtitle + " · " + item.title : item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            // Why a Home suggestion row picked it ("Because you loved Heat").
            if let reason = item.reason, !reason.isEmpty {
                Text(reason).font(.caption2).foregroundStyle(Color.marqueeGold).lineLimit(1)
            }
        }
    }

    /// A track's Track Radio and rating under its titles: the rating is changeable on iPhone and
    /// iPad, and shown on the TV.
    @ViewBuilder private var trackRating: some View {
        if item._type == .track {
            #if os(tvOS)
            HStack(spacing: 12) {
                TrackRadioButton(track: item)
                RatingBadge(itemID: item.id, rating: item.userRating, disliked: item.disliked)
            }
            #else
            HStack(spacing: 0) {
                TrackRadioButton(track: item)
                RowRating(item: item, gap: 0)
            }
            .padding(.top, -6)
            #endif
        }
    }
}

/// Round profile picture or initial.
struct AvatarView: View {
    @Environment(AppSession.self) private var app
    let name: String
    let url: String?
    var size: CGFloat = 64

    var body: some View {
        ZStack {
            Circle().fill(Color.gray.opacity(0.35))
            Text(name.prefix(1).uppercased()).font(.system(size: size * 0.42, weight: .bold))
            if let u = app.absolute(url) {
                CachedImage(url: u) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

/// Four-digit PIN entry: compact, each key counts the moment it's touched, the fourth digit
/// sends it, and a refused PIN shakes the dots, clears them and says why underneath. Digits
/// typed on a keyboard work too (iPad, Mac); on the TV the keypad starts on 5, the shortest
/// way to any key with the remote.
struct PinPad: View {
    var disabled = false
    /// Why the last PIN was refused, shown under the dots.
    var error: String? = nil
    /// Bumped by each refused PIN: the dots shake and clear for the next try.
    var failures = 0
    let onComplete: (String) -> Void
    @State private var digits = ""
    @State private var shake: CGFloat = 0
    #if !os(tvOS)
    @FocusState private var typing: Bool
    #else
    @FocusState private var focusedKey: String?
    #endif

    var body: some View {
        pad
            .onChange(of: failures) {
                digits = ""
                withAnimation(.linear(duration: 0.4)) { shake += 1 }
            }
            #if !os(tvOS)
            // A keyboard's number keys (iPad, Mac).
            .focusable()
            .focusEffectDisabled()
            .focused($typing)
            .onAppear { typing = true }
            .onKeyPress(characters: .decimalDigits, phases: .down) { key in
                guard !disabled else { return .ignored }
                press(key.characters)
                return .handled
            }
            .onKeyPress(.delete) { press("⌫"); return .handled }
            #endif
    }

    private var pad: some View {
        VStack(spacing: isTV ? 28 : 18) {
            VStack(spacing: 8) {
                HStack(spacing: isTV ? 22 : 16) {
                    ForEach(0..<4, id: \.self) { i in
                        Circle()
                            .fill(i < digits.count ? Color.marqueeGold : Color.clear)
                            .overlay(Circle().strokeBorder(i < digits.count ? Color.marqueeGold : Color.secondary.opacity(0.6), lineWidth: 1.5))
                            .frame(width: dotSize, height: dotSize)
                    }
                }
                .modifier(Shake(amount: shake))
                .overlay(alignment: .trailing) {
                    if disabled { ProgressView().controlSize(.small).offset(x: isTV ? 50 : 34) }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(t("{count} of 4 digits entered", ["count": digits.count]))
                Text(error ?? " ")
                    .font(isTV ? .callout : .footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .frame(minHeight: isTV ? 34 : 18)
                    .accessibilityIdentifier("pin.error")
            }
            Grid(horizontalSpacing: keySpacing, verticalSpacing: keySpacing) {
                ForEach([["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["", "0", "⌫"]], id: \.self) { row in
                    GridRow {
                        ForEach(row, id: \.self) { k in
                            if k.isEmpty { Color.clear.frame(width: keySize, height: keySize) } else { key(k) }
                        }
                    }
                }
            }
        }
        #if os(tvOS)
        .focusSection()
        .defaultFocus($focusedKey, "5")
        #endif
    }

    @ViewBuilder private func key(_ k: String) -> some View {
        let label = Group {
            if k == "⌫" {
                Image(systemName: "delete.left").font(isTV ? .title3 : .title3)
            } else {
                Text(k).font(isTV ? .title2.weight(.medium) : .title2.weight(.regular)).monospacedDigit()
            }
        }
        #if os(tvOS)
        Button { press(k) } label: {
            label.frame(width: keySize, height: keySize)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .focused($focusedKey, equals: k)
        .disabled(disabled)
        .accessibilityLabel(k == "⌫" ? t("Delete") : k)
        #else
        Button { press(k) } label: { label.frame(width: keySize, height: keySize) }
            .buttonStyle(PinKeyStyle(isDelete: k == "⌫"))
            .disabled(disabled || (k == "⌫" && digits.isEmpty))
            .accessibilityLabel(k == "⌫" ? t("Delete") : k)
            .accessibilityIdentifier("pin.\(k == "⌫" ? "delete" : k)")
        #endif
    }

    #if os(tvOS)
    private let keySize: CGFloat = 84
    private let keySpacing: CGFloat = 22
    private let dotSize: CGFloat = 18
    #else
    private let keySize: CGFloat = 58
    private let keySpacing: CGFloat = 14
    private let dotSize: CGFloat = 13
    #endif

    private func press(_ k: String) {
        guard !disabled else { return }
        if k == "⌫" { if !digits.isEmpty { digits.removeLast() }; return }
        guard digits.count < 4 else { return }
        digits += k
        // The fourth digit sends it at once; the dots stay filled while it's checked.
        if digits.count == 4 { onComplete(digits) }
    }
}

#if !os(tvOS)
/// A PIN key: acts on the touch itself, not the lift, so quick taps all count (a plain button in
/// a scroll view or sheet waited, and taps in a row were lost), with a quick highlight.
private struct PinKeyStyle: PrimitiveButtonStyle {
    var isDelete = false
    @State private var down = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary)
            .background(Circle().fill(isDelete ? Color.clear : Color.secondary.opacity(down ? 0.45 : 0.16)))
            .contentShape(Circle())
            .scaleEffect(down ? 0.94 : 1)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if !down {
                        down = true
                        configuration.trigger()
                    }
                }
                .onEnded { _ in down = false })
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { configuration.trigger() }
    }
}
#endif

/// A side-to-side shake (a refused PIN).
private struct Shake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 10 * sin(amount * .pi * 6), y: 0))
    }
}

struct ErrorBanner: View {
    let message: String
    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.callout).foregroundStyle(.red).padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// Horizontal row of cards (Home hubs, cast, related).
struct ShelfRow<Content: View>: View {
    let title: String
    var destination: Route?
    /// A See all link at the header's right (iPhone/iPad; the TV puts a tile at the row's end,
    /// as headers can't take focus there).
    var seeAll: Route?
    /// The TV's See all tile: the size of the row's artwork.
    var seeAllSize = SeeAllTile.posterSize
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let seeAll, !isTV {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.title3.bold())
                    Spacer()
                    NavigationLink(value: seeAll) {
                        HStack(spacing: 3) {
                            Text(t("See all"))
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        }
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.marqueeGold)
                    .accessibilityLabel(t("See all {title}", ["title": title]))
                    .accessibilityIdentifier("shelf.seeAll")
                }
                .buttonStyle(.plain)
                .padding(.horizontal, sidePadding)
            } else if let destination, !isTV {
                NavigationLink(value: destination) {
                    HStack(spacing: 4) { Text(title).font(.title3.bold()); Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.secondary) }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, sidePadding)
            } else {
                Text(title).font(.title3.bold()).padding(.horizontal, sidePadding)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: spacing) {
                    content()
                    #if os(tvOS)
                    if let seeAll { SeeAllTile(route: seeAll, title: title, size: seeAllSize) }
                    #endif
                }
                    .padding(.horizontal, sidePadding)
                    #if os(tvOS)
                    .padding(.vertical, 30)
                    #endif
            }
            #if os(tvOS)
            .scrollClipDisabled()
            // Down from far along one row reaches a shorter row below (a few tiles at its left)
            // instead of skipping it or not moving.
            .focusSection()
            #endif
        }
    }

    #if os(tvOS)
    private let spacing: CGFloat = 40
    #else
    private let spacing: CGFloat = 12
    #endif
}

/// The TV's See all: a tile the size of the row's artwork, at the row's end.
struct SeeAllTile: View {
    let route: Route
    /// The row's title, for VoiceOver.
    let title: String
    var size = SeeAllTile.posterSize

    static var posterSize: CGSize { CGSize(width: PosterCard.defaultWidth, height: PosterCard.defaultWidth * 1.5) }

    /// The size of `shape` artwork at PosterCard's width.
    static func size(_ shape: PosterShape) -> CGSize {
        CGSize(width: PosterCard.defaultWidth, height: PosterCard.defaultWidth / shape.aspect)
    }

    var body: some View {
        NavigationLink(value: route) {
            VStack(spacing: 10) {
                Image(systemName: "square.grid.2x2").font(.title2)
                Text(t("See all")).font(.headline)
            }
            .frame(width: size.width, height: size.height)
            .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        #if os(tvOS)
        .buttonStyle(.card)
        #else
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(t("See all {title}", ["title": title]))
        .accessibilityIdentifier("shelf.seeAll")
    }
}

#if os(tvOS)
let sidePadding: CGFloat = 80
#else
let sidePadding: CGFloat = 16
#endif

extension View {
    /// The Mac: a song or list row lights up under the pointer. Nothing elsewhere.
    @ViewBuilder func macRowHover() -> some View {
        #if os(macOS)
        modifier(MacRowHover())
        #else
        self
        #endif
    }

    /// The Mac: the row takes keyboard focus; the arrow keys move along the list and Return does
    /// what a click on it does. Nothing elsewhere.
    @ViewBuilder func macKeyboardRow(id: Int64? = nil, activate: @escaping () -> Void) -> some View {
        #if os(macOS)
        modifier(MacKeyboardRow(id: id, activate: activate))
        #else
        self
        #endif
    }

    /// The Mac: a list of rows the arrow keys move along, by the ids they gave macKeyboardRow, in
    /// order. Nothing elsewhere.
    @ViewBuilder func macFocusList(_ ids: @autoclosure () -> [Int64]) -> some View {
        #if os(macOS)
        modifier(MacFocusList(ids: ids()))
        #else
        self
        #endif
    }

    /// The Mac: no label beside a segmented control (elsewhere it never shows one).
    @ViewBuilder func macLabelsHidden() -> some View {
        #if os(macOS)
        labelsHidden()
        #else
        self
        #endif
    }

    /// The Mac: a sheet's size (it would otherwise fit its content, and a list has next to no
    /// size of its own). Nothing elsewhere.
    @ViewBuilder func macSheetFrame(_ width: CGFloat = 520, _ height: CGFloat = 560) -> some View {
        #if os(macOS)
        frame(minWidth: width, idealWidth: width, minHeight: height, idealHeight: height)
        #else
        self
        #endif
    }

    /// The Mac: a poster lifts under the pointer. Nothing elsewhere.
    @ViewBuilder func macPosterHover() -> some View {
        #if os(macOS)
        modifier(MacPosterHover())
        #else
        self
        #endif
    }
}

#if os(tvOS)
let isTV = true
#else
let isTV = false
#endif

extension View {
    /// A page's navigation title, large when it fits the width and inline when a large one
    /// would be cut off, as longer languages' titles can be (USER-24). For titles that stay the
    /// same while the page is open: the other is a different view.
    @ViewBuilder func fittingNavigationTitle(_ title: String) -> some View {
        #if os(iOS)
        if LargeTitle.fits(title) {
            navigationTitle(title)
        } else {
            navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        }
        #else
        navigationTitle(title)
        #endif
    }
}

#if os(iOS)
/// Whether a title fits as a large title: the bar's large title font, in the window's width
/// less its margins.
enum LargeTitle {
    @MainActor static func fits(_ title: String) -> Bool {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard let width = scene?.windows.first?.bounds.width ?? scene?.screen.bounds.width else { return true }
        let base = UIFont.preferredFont(forTextStyle: .largeTitle)
        let font = UIFont(descriptor: base.fontDescriptor.withSymbolicTraits(.traitBold) ?? base.fontDescriptor, size: base.pointSize)
        return (title as NSString).size(withAttributes: [.font: font]).width <= width - 40
    }
}
#endif

/// The navigation title of a page that shows its own title in its content (an item, a person,
/// a playlist). In a bar it would stay at the top while the page, with the same title, scrolls
/// under it, so the iPhone, iPad and Apple TV show none; the Mac keeps it as the window's title.
func ownTitle(_ title: String?) -> String {
    #if os(macOS)
    return title ?? ""
    #else
    return ""
    #endif
}

/// A label with its title, or only its icon (the title stays its accessibility label). An
/// icon alone is as tall as a line of text, so icon-only buttons match labelled ones.
struct AdaptiveLabelStyle: LabelStyle {
    var iconOnly: Bool
    func makeBody(configuration: Configuration) -> some View {
        if iconOnly {
            Label {
                configuration.title
            } icon: {
                LineHeight { configuration.icon }
            }
            .labelStyle(.iconOnly)
        } else {
            // The same line height as icon-only: a labelled button beside an icon-only one was
            // 2 points shorter (a line of text is under 22 points).
            LineHeight { Label(configuration).labelStyle(.titleAndIcon) }
        }
    }
}

/// Content at least as tall as a line of body text (it scales with the text size).
private struct LineHeight<Content: View>: View {
    @ScaledMetric(relativeTo: .body) private var line: CGFloat = 22
    @ViewBuilder var content: Content
    var body: some View { content.frame(minHeight: line) }
}

/// A header's action buttons on one line (item, playlist and collection pages). Every label
/// stays on one line: when the labelled row doesn't fit, the secondary actions become
/// icon-only, then they move to a second line, then everything is icon-only (one line, then two), and only then
/// does the row scroll. The buttons are built once and only their label style and layout
/// change, so their state (a pin, a download, an open alert) survives the change.
struct HeaderActions<Primary: View, Secondary: View>: View {
    /// Only the all-labelled row, never a fallback: for layouts that try something else
    /// (stacking) when it doesn't fit.
    var labelledOnly = false
    @ViewBuilder var primary: () -> Primary
    @ViewBuilder var secondary: () -> Secondary

    /// 0 everything labelled, 1 secondary icon-only, 2 secondary on a second line,
    /// 3 everything icon-only, 4 icon-only on two lines, 5 icon-only and scrolling.
    @State private var mode = 0
    /// The width each mode needed when it was last shown.
    @State private var needed: [Int: CGFloat] = [:]
    @State private var available: CGFloat = 0

    var body: some View {
        if labelledOnly {
            content(mode: 0)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                content(mode: mode)
                    .padding(.vertical, 2)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
                        needed[mode] = w
                        settle()
                    }
            }
            .scrollDisabled(mode < 5)
            .scrollClipDisabled()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
                available = w
                settle()
            }
        }
    }

    /// Moves to the roomiest mode that fits: one step on when the current one overflows, or
    /// back to an earlier one whose last measured width fits (after a rotation, or a passing
    /// narrow layout during a push).
    private func settle() {
        guard available > 0 else { return }
        if let n = needed[mode], n > available + 0.5 {
            if mode < 5 { mode += 1 }
            return
        }
        if let best = (0..<mode).first(where: { (needed[$0] ?? .infinity) <= available + 0.5 }) { mode = best }
    }

    private func content(mode: Int) -> some View {
        let layout = mode == 2 || mode == 4 ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing)) : AnyLayout(HStackLayout(spacing: spacing))
        return layout {
            HStack(spacing: spacing) { primary() }
                .labelStyle(AdaptiveLabelStyle(iconOnly: mode >= 3))
            HStack(spacing: spacing) { secondary() }
                .labelStyle(AdaptiveLabelStyle(iconOnly: mode >= 1))
        }
        .lineLimit(1)
        .fixedSize()
    }

    #if os(tvOS)
    private let spacing: CGFloat = 24
    #else
    private let spacing: CGFloat = 10
    #endif
}

/// Not interested in a Home suggestion's context menu (USER-16): the title stops being
/// suggested, and Home reloads without it.
struct NotInterestedButton: View {
    @Environment(AppSession.self) private var app
    let item: Item

    var body: some View {
        Button {
            Task {
                try? await app.setNotInterested(item.id, true)
                HomeChanges.shared.version += 1
            }
        } label: {
            Label(t("Not Interested"), systemImage: "hand.thumbsdown")
        }
    }
}

/// Home rows that suggest titles (USER-16), as opposed to Continue Watching, the watchlist,
/// favourites, Recently Added and pinned rows: their titles offer Not interested.
func isSuggestionRow(_ id: String) -> Bool {
    if ["continue-watching", "watchlist", "favorites", "watch-again"].contains(id) { return false }
    return !["recent-", "played-", "collection-", "playlist-", "library-"].contains { id.hasPrefix($0) }
}
