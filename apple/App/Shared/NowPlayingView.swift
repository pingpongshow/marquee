import AVKit
import MarqueeKit
import SwiftUI

/// The bar above the tab bar while music plays (iPhone/iPad; the TV's is TVNowPlayingBar).
struct MiniPlayerBar: View {
    @Environment(MusicPlayer.self) private var music
    @Environment(AppSession.self) private var app
    @Environment(\.openNowPlaying) private var openNowPlaying

    var body: some View {
        if let track = music.current?.item {
            // The title gives way: on an iPhone the buttons leave it only a little room.
            HStack(spacing: 2) {
                Button { openNowPlaying() } label: {
                    HStack(spacing: 10) {
                        ArtworkView(item: track, shape: .square, width: 44).frame(width: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(track.artistCredit ?? track.grandparentTitle ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("miniPlayer")
                .padding(.trailing, 6)
                if !app.offlineUI {
                    Button { PlaylistPicker.shared.item = track } label: { Image(systemName: "plus").font(.title3).frame(width: 36, height: 36).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(t("Add to Playlist"))
                        .accessibilityIdentifier("mini.addToPlaylist")
                }
                RowFavorite(item: track, size: 19, target: 36, identifier: "mini.favorite")
                // Its own identity per track, so a menu left open as the track changes can't rate the next one.
                RowRating(item: track, compact: true).id(track.id)
                Button { music.toggle() } label: {
                    Image(systemName: music.playing ? "pause.fill" : "play.fill").font(.title3).frame(width: 36, height: 36).contentShape(Rectangle())
                        .opacity(music.waiting ? 0.35 : 1)
                        .overlay { if music.waiting { ProgressView().controlSize(.small) } }
                }
                    .buttonStyle(.plain)
                    .accessibilityLabel(music.playing ? t("Pause") : t("Play"))
                Button { music.next() } label: { Image(systemName: "forward.fill").font(.title3).frame(width: 36, height: 36).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(t("Next track"))
                // Stops the music and puts the bar away until something is played again.
                Button { music.close() } label: { Image(systemName: "xmark").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).frame(width: 30, height: 36).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(t("Close player"))
                    .accessibilityIdentifier("mini.close")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            #if os(iOS)
            // Swiped down: closed, like the ✕.
            .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { g in
                if g.translation.height > 40, abs(g.translation.width) < g.translation.height { music.close() }
            })
            #endif
            .overlay(alignment: .bottom) { MiniPlayerProgress().padding(.horizontal, 10) }
            .padding(.horizontal, 10)
            .padding(.bottom, 4)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { MiniPlayerMetrics.shared.height = $0 }
        }
    }
}

#if os(tvOS)
/// The bar along the bottom while music plays (Apple TV): what's playing, whether it's playing or
/// paused, and how far through. Down from a page focuses it; selecting it opens Now Playing.
struct TVNowPlayingBar: View {
    @Environment(MusicPlayer.self) private var music
    @Environment(\.openNowPlaying) private var openNowPlaying

    var body: some View {
        if let track = music.current?.item {
            HStack(spacing: 24) {
                Button { openNowPlaying() } label: {
                    HStack(spacing: 24) {
                        ArtworkView(item: track, shape: .square, width: 72).frame(width: 72)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(track.title).font(.headline).lineLimit(1)
                            Text(track.artistCredit ?? track.grandparentTitle ?? "").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Label(music.playing ? t("Playing") : t("Paused"), systemImage: music.playing ? "waveform" : "pause.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 14)
                    .overlay(alignment: .bottom) { MiniPlayerProgress().padding(.horizontal, 20).padding(.bottom, 4) }
                }
                .buttonStyle(.card)
                .accessibilityLabel(t("Now Playing: {title}", ["title": track.title]))
                .accessibilityValue(music.playing ? t("Playing") : t("Paused"))
                .accessibilityIdentifier("nowPlayingBar")
                .frame(maxWidth: 1200)
                // Right from the bar: stops the music and puts the bar away.
                Button { music.close() } label: { Image(systemName: "xmark").font(.headline).padding(8) }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .accessibilityLabel(t("Close player"))
                    .accessibilityIdentifier("nowPlayingBar.close")
            }
            .focusSection()
            .padding(.bottom, 24)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { MiniPlayerMetrics.shared.height = $0 + 24 }
        }
    }
}
#endif

/// The mini player's height, measured, for the room screens keep under their content.
@MainActor @Observable
final class MiniPlayerMetrics {
    static let shared = MiniPlayerMetrics()
    var height: CGFloat = 64
}

/// Keeps the mini player's height clear at the bottom of a screen while music plays.
struct MiniPlayerSpace: ViewModifier {
    @Environment(MusicPlayer.self) private var music

    func body(content: Content) -> some View {
        #if os(macOS)
        // The Mac's bar sits below the page, not over it.
        content
        #else
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if music.current != nil {
                Color.clear.frame(height: MiniPlayerMetrics.shared.height).allowsHitTesting(false)
            }
        }
        #endif
    }
}

/// The mini player's progress line: its own view, so only it redraws as the time ticks.
private struct MiniPlayerProgress: View {
    @Environment(MusicPlayer.self) private var music

    var body: some View {
        GeometryReader { g in
            Rectangle().fill(Color.marqueeGold).frame(width: g.size.width * (music.duration > 0 ? min(1, music.time / music.duration) : 0), height: 2)
        }
        .frame(height: 2)
        .accessibilityHidden(true)
    }
}

/// Now Playing's position slider and times: its own view, so the time ticking redraws only
/// this, not the whole screen.
private struct MusicScrubber: View {
    @Environment(MusicPlayer.self) private var music
    /// Where the thumb is while it's dragged; nil otherwise (the player's time shows).
    @State private var scrub: Double?
    @State private var editing = false

    /// The slider's range: the track's length, or the time when it runs past it (a length
    /// from the library that's shorter than the stream).
    private var upper: Double { max(music.duration, music.time, 1) }

    /// The position shown: the drag, else the player's time, always within the range (a value
    /// outside it made the slider write it back, which looked like a drag that never ended,
    /// so the bar stayed put while the music played on, typically after a skip).
    private var shown: Double { min(max(0, scrub ?? music.time), upper) }

    var body: some View {
        VStack(spacing: 4) {
            #if os(tvOS)
            ProgressView(value: music.duration > 0 ? min(1, music.time / music.duration) : 0)
            #else
            bar
                // VoiceOver (and UI tests) see a standard slider; adjusting it moves directly.
                .accessibilityRepresentation {
                    Slider(value: Binding(get: { shown }, set: { v in
                        if abs(v - music.time) > 0.5 { music.seek(v) }
                    }), in: 0...upper)
                }
                .accessibilityLabel(t("Position"))
                .accessibilityValue(t("{elapsed} of {total}", ["elapsed": formatTime(seconds: shown), "total": formatTime(seconds: music.duration)]))
            #endif
            HStack {
                Text(formatTime(seconds: shown))
                Spacer()
                Text("-" + formatTime(seconds: max(0, music.duration - shown)))
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
        // A new track never keeps the last one's drag.
        .onChange(of: music.current?.id) { scrub = nil; editing = false }
    }

    #if !os(tvOS)
    /// The track and thumb. A tap anywhere on it jumps there; a drag moves the thumb and seeks
    /// where it's let go. The whole row's height takes touches, not only the thin line.
    private var bar: some View {
        GeometryReader { g in
            let width = max(1, g.size.width)
            let fraction = CGFloat(shown / upper)
            let thumb: CGFloat = editing ? 20 : 14
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.35)).frame(height: 4)
                Capsule().fill(Color.accentColor).frame(width: width * fraction, height: 4)
                Circle().fill(Color.white)
                    .shadow(color: .black.opacity(0.3), radius: 2)
                    .frame(width: thumb, height: thumb)
                    .offset(x: min(max(0, width * fraction - thumb / 2), width - thumb))
            }
            .frame(width: width, height: g.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        withAnimation(.easeOut(duration: 0.1)) { editing = true }
                        scrub = position(v.location.x, width)
                    }
                    .onEnded { v in
                        music.seek(position(v.location.x, width))
                        scrub = nil
                        withAnimation(.easeOut(duration: 0.1)) { editing = false }
                    }
            )
        }
        .frame(height: 30)
        .accessibilityIdentifier("np.scrubber")
    }

    /// The time at a point along the bar.
    private func position(_ x: CGFloat, _ width: CGFloat) -> Double {
        Double(min(max(0, x / width), 1)) * upper
    }
    #endif
}

/// Full-screen Now Playing with the queue.
struct NowPlayingView: View {
    @Environment(MusicPlayer.self) private var music
    @Environment(AppSession.self) private var app
    @State private var panel: Panel = .player
    @State private var saveRequest: SavePlaylistRequest?
    /// The playing track being added to a playlist. Its sheet is shown from here: this view is
    /// itself a sheet or cover of MainView, where the other Add to Playlist sheet lives.
    @State private var adding: Item?
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSize
    #endif

    enum Panel: String, CaseIterable {
        case player = "Now Playing", lyrics = "Lyrics", queue = "Up Next"

        var label: String {
            switch self {
            case .player: t("Now Playing")
            case .lyrics: t("Lyrics")
            case .queue: t("Up Next")
            }
        }
    }

    var body: some View {
        if let track = music.current?.item {
            // The backdrop sits behind the content and never sizes it: a scaled-to-fill image in
            // a ZStack made the whole screen wider than the window.
            Group {
                #if os(tvOS)
                HStack(spacing: 80) {
                    VStack(spacing: 30) {
                        sourceHeader
                        player(track)
                    }
                    .frame(maxWidth: 700)
                    VStack(alignment: .leading, spacing: 20) {
                        Text(panel == .lyrics ? t("Lyrics") : t("Up Next")).font(.title3.bold())
                        if panel == .lyrics { LyricsView(itemID: track.id).frame(maxHeight: .infinity) } else { queueList }
                    }
                    .frame(width: 700)
                    .frame(maxHeight: .infinity, alignment: .top)
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 30)
                .onAppear { if panel == .player { panel = .queue } }
                #else
                if isLandscape {
                    landscape(track)
                } else {
                    VStack(spacing: 16) {
                        Capsule().fill(.secondary).frame(width: 40, height: 5).padding(.top, 8)
                        sourceHeader
                        switch panel {
                        case .player: player(track)
                        case .lyrics: LyricsView(itemID: track.id).padding(.horizontal, 8)
                        case .queue: queueList
                        }
                        panelPicker.padding(.bottom)
                    }
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                #endif
            }
            .background { backdrop(track) }
            .savePlaylistFlow($saveRequest)
            .sheet(item: $adding) { AddToPlaylistSheet(item: $0).macSheetFrame(420, 440) }
            #if !os(tvOS)
            .offlineBanner()
            .onChange(of: app.isOffline) { if app.isOffline, panel == .lyrics { panel = .player } }
            #endif
        } else {
            ContentUnavailableView(t("Nothing playing"), systemImage: "music.note")
        }
    }

    @ViewBuilder private var sourceHeader: some View {
        #if !os(tvOS)
        // Where it plays, AirPlay (HomePod, Sonos…) and Chromecast, on the right; the same width
        // is kept free on the left, so the title has the middle to itself (truncated, never
        // under a button).
        HStack(alignment: .center, spacing: 8) {
            Color.clear.frame(width: Self.headerGroup, height: Self.headerButtonSize)
            sourceTitle.frame(maxWidth: .infinity)
            HStack(spacing: Self.headerSpacing) {
                Spacer(minLength: 0)
                #if os(iOS)
                AirPlayButton().headerButton()
                if !app.isOffline { CastButton(tint: .secondaryLabel).padding(5).headerButton() }
                #else
                MacOutputButton(scope: .music).headerButton()
                #endif
            }
            .frame(width: Self.headerGroup)
        }
        #else
        sourceTitle
        #endif
    }

    #if !os(tvOS)
    /// Header buttons: all the same size, two on the right.
    static let headerButtonSize: CGFloat = 36
    static let headerSpacing: CGFloat = 6
    static let headerGroup: CGFloat = headerButtonSize * 2 + headerSpacing
    #endif

    @ViewBuilder private var sourceTitle: some View {
        VStack(spacing: 2) {
            Text((music.source == nil ? t("Now Playing") : t("Playing from")).uppercased(with: appLocale())).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.6)
            if let s = music.source { Text(s.title).font(.footnote.weight(.semibold)).lineLimit(1).truncationMode(.tail) }
            #if os(iOS)
            if music.remote != nil, let d = CastController.shared.device {
                Text(t("Playing on {device}", ["device": d])).font(.caption.weight(.semibold)).foregroundStyle(Color.marqueeGold).lineLimit(1)
            }
            #elseif os(macOS)
            if let d = MacPlayback.shared.sonos.activeRoomName {
                Text(t("Playing on {device}", ["device": d])).font(.caption.weight(.semibold)).foregroundStyle(Color.marqueeGold).lineLimit(1)
            }
            #endif
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nowPlayingSource")
    }

    private func backdrop(_ t: Item) -> some View {
        Color.black
            .overlay {
                CachedImage(fill: app.imageURL(t.images?.poster, width: 64))
                    .blur(radius: 60).opacity(0.55)
            }
            .clipped()
            .ignoresSafeArea()
    }

    #if !os(tvOS)
    private var panelPicker: some View {
        Picker(t("Show"), selection: $panel.animation()) {
            // Lyrics come from the server.
            ForEach(Panel.allCases.filter { $0 != .lyrics || !app.isOffline }, id: \.self) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        .macLabelsHidden()
        .accessibilityIdentifier("nowPlayingPanel")
    }

    /// Landscape on iPhone: artwork (or lyrics / Up Next) on the left, the controls on the
    /// right, both within the safe area.
    private func landscape(_ t: Item) -> some View {
        HStack(spacing: 28) {
            Group {
                switch panel {
                case .player:
                    artwork(t).frame(maxWidth: .infinity, maxHeight: .infinity)
                case .lyrics: LyricsView(itemID: t.id)
                case .queue: queueList
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(spacing: 10) {
                sourceHeader
                Spacer(minLength: 0)
                info(t)
                scrubber
                transport
                actions(t)
                Spacer(minLength: 0)
                panelPicker
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
    #endif

    private func artwork(_ t: Item) -> some View {
        ArtworkView(item: t, shape: .square, width: 600)
            #if os(tvOS)
            .frame(width: artSize, height: artSize)
            .layoutPriority(1)
            #else
            .frame(maxWidth: artSize)
            #endif
            .shadow(color: .black.opacity(0.5), radius: 30, y: 10)
    }

    /// Title and artist, one line each and truncated, so long names never widen the screen.
    private func info(_ t: Item) -> some View {
        VStack(spacing: 4) {
            Text(t.title).font(.title2.bold()).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("nowPlayingTitle")
            Text([t.artistCredit ?? t.grandparentTitle, t.parentTitle].compactMap { $0 }.joined(separator: " · "))
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("nowPlayingSubtitle")
            if music.showAudioQuality, let f = t.audioFormat { qualityBadge(f) }
            if let error = music.error {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.red).lineLimit(2)
                    .accessibilityIdentifier("musicError")
            }
        }
    }

    /// "FLAC · 24-bit/96 kHz → AAC 256 kbps", one line, with a Hi-Res tag (MUSIC-23).
    private func qualityBadge(_ f: AudioFormat) -> some View {
        let text = [f.label, music.currentStreamed.map { "→ \($0.label)" }].compactMap { $0 }.joined(separator: " ")
        return HStack(spacing: 6) {
            if f.isHiRes {
                Text(t("Hi-Res")).font(.caption2.weight(.heavy))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.marqueeGold.opacity(0.25), in: RoundedRectangle(cornerRadius: 4))
                    .foregroundStyle(Color.marqueeGold)
                    .fixedSize()
            }
            Text(text).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("audioQuality")
    }

    private func player(_ t: Item) -> some View {
        VStack(spacing: stackSpacing) {
            Spacer(minLength: 0)
            artwork(t)
            info(t)
            scrubber
            transport
            actions(t)
            Spacer(minLength: 0)
        }
    }

    private var scrubber: some View { MusicScrubber() }

    /// Space between the transport buttons: fixed on the TV; on iPhone it shrinks to fit.
    @ViewBuilder private var gap: some View {
        #if os(tvOS)
        Color.clear.frame(width: 36, height: 1)
        #else
        Spacer(minLength: 6)
        #endif
    }

    private var transport: some View {
            HStack(spacing: 0) {
                Button { music.toggleShuffle() } label: { Image(systemName: "shuffle").foregroundStyle(music.queue.shuffled ? Color.marqueeGold : .secondary) }
                    .accessibilityLabel(t("Shuffle"))
                    .accessibilityValue(music.queue.shuffled ? t("On") : t("Off"))
                    .accessibilityAddTraits(music.queue.shuffled ? .isSelected : [])
                    .accessibilityIdentifier("np.shuffle")
                gap
                Button { music.previous() } label: { Image(systemName: "backward.fill").font(.title) }
                    .accessibilityLabel(t("Previous track"))
                    .accessibilityIdentifier("np.previous")
                gap
                Button { music.toggle() } label: {
                    Image(systemName: music.playing ? "pause.circle.fill" : "play.circle.fill").font(.system(size: playSize))
                        .opacity(music.waiting ? 0.35 : 1)
                        .overlay { if music.waiting { ProgressView() } }
                }
                    .accessibilityLabel(music.playing ? t("Pause") : t("Play"))
                    .accessibilityIdentifier("np.playPause")
                gap
                Button { music.next() } label: { Image(systemName: "forward.fill").font(.title) }
                    .accessibilityLabel(t("Next track"))
                    .accessibilityIdentifier("np.next")
                gap
                Button { music.cycleRepeat() } label: {
                    Image(systemName: music.queue.repeatMode == .one ? "repeat.1" : "repeat")
                        .foregroundStyle(music.queue.repeatMode == .off ? .secondary : Color.marqueeGold)
                }
                .accessibilityLabel(t("Repeat"))
                .accessibilityValue(music.queue.repeatMode == .one ? tc("repeat mode", "One") : music.queue.repeatMode == .off ? t("Off") : tc("repeat mode", "All"))
                .accessibilityIdentifier("np.repeat")
            }
            .buttonStyle(.plain)
            #if os(tvOS)
            .frame(maxWidth: .infinity) // full width, so up/down from any button reaches the row
            .focusSection()
            #else
            .frame(maxWidth: 330)
            .frame(maxWidth: .infinity)
            #endif
    }

    private func actions(_ track: Item) -> some View {
            #if !os(tvOS)
            // Stars and the menus on one row when they fit, otherwise on two.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) {
                    HStack(spacing: 10) { favorite(track); like(track); dislike(track); RatingStars(itemID: track.id, rating: track.userRating).id(track.id) }
                    Spacer(minLength: 8)
                    actionMenus(track)
                }
                VStack(spacing: 12) {
                    HStack(spacing: 10) { favorite(track); like(track); dislike(track); RatingStars(itemID: track.id, rating: track.userRating).id(track.id) }
                    actionMenus(track)
                }
            }
            .font(.title3)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            #else
            HStack(spacing: 24) {
                favorite(track)
                like(track)
                dislike(track)
                addToPlaylist(track)
                Button { panel = panel == .lyrics ? .queue : .lyrics } label: {
                    Label(panel == .lyrics ? t("Show Up Next") : t("Lyrics"), systemImage: panel == .lyrics ? "list.bullet" : "quote.bubble")
                        .labelStyle(.iconOnly)
                }
                .accessibilityLabel(panel == .lyrics ? t("Show Up Next") : t("Lyrics"))
                SleepMenu().labelStyle(.iconOnly)
                DJMenu()
                CrossfadeMenu()
                Button { saveRequest = music.queueAsPlaylist } label: {
                    Label(t("Save as Playlist"), systemImage: "text.badge.plus").labelStyle(.iconOnly)
                }
                .accessibilityLabel(t("Save as Playlist"))
            }
            .font(.title3)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity) // full width, so up/down from any button reaches the row
            .focusSection()
            #endif
    }

    /// The playing song's heart (USER-12).
    private func favorite(_ t: Item) -> some View {
        #if os(tvOS)
        RowFavorite(item: t, size: 30, identifier: "np.favorite")
        #else
        RowFavorite(item: t, size: 22, identifier: "np.favorite")
        #endif
    }

    /// The playing song's thumbs up (USER-21): liked, which steers radios and mixes, without
    /// making it a favourite. Identified by the song so a press lands on it.
    private func like(_ t: Item) -> some View {
        #if os(tvOS)
        RowLike(item: t, size: 30, identifier: "np.like").id(t.id)
        #else
        RowLike(item: t, size: 22, identifier: "np.like").id(t.id)
        #endif
    }

    /// The playing song's thumbs down (MUSIC-25), identified by the song so a press lands on it.
    private func dislike(_ t: Item) -> some View {
        #if os(tvOS)
        RowDislike(item: t, size: 30, identifier: "np.dislike").id(t.id)
        #else
        RowDislike(item: t, size: 22, identifier: "np.dislike").id(t.id)
        #endif
    }

    /// Adds the playing song to a playlist.
    private func addToPlaylist(_ track: Item) -> some View {
        Button { adding = track } label: {
            Label(t("Add to Playlist"), systemImage: "plus.circle").labelStyle(.iconOnly)
        }
        #if !os(tvOS)
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel(t("Add to Playlist"))
        .accessibilityIdentifier("np.addToPlaylist")
    }

    #if !os(tvOS)
    /// Offline, only what works without the server.
    private func actionMenus(_ track: Item) -> some View {
        HStack(spacing: 18) {
            if !app.isOffline { addToPlaylist(track) }
            SleepMenu().labelStyle(.iconOnly)
            if !app.isOffline { DJMenu() }
            CrossfadeMenu()
            if !app.isOffline {
                Menu {
                    Button(t("Save as Playlist…"), systemImage: "text.badge.plus") { saveRequest = music.queueAsPlaylist }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel(t("More"))
                .accessibilityIdentifier("np.more")
            }
        }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        #endif
        .fixedSize()
    }
    #endif

    #if os(tvOS)
    private let artSize: CGFloat = 360
    private let stackSpacing: CGFloat = 18
    private let playSize: CGFloat = 64
    #else
    private let artSize: CGFloat = 340
    private let stackSpacing: CGFloat = 22
    private var playSize: CGFloat { isLandscape ? 52 : 64 }
    #endif

    #if !os(tvOS)
    /// Side by side: iPhone in landscape, and always on the Mac (a wide sheet).
    private var isLandscape: Bool {
        #if os(macOS)
        true
        #else
        verticalSize == .compact
        #endif
    }
    #endif

    private var queueList: some View {
        List {
            if let cur = music.current {
                Section(t("Now playing")) { row(cur, current: true) }
            }
            if !app.offlineUI {
                Section {
                    Button { saveRequest = music.queueAsPlaylist } label: {
                        Label(t("Save Queue as Playlist"), systemImage: "text.badge.plus")
                    }
                    .accessibilityIdentifier("saveQueue")
                }
            }
            Section(t("Up next")) {
                ForEach(Array(music.queue.upcoming)) { e in row(e, current: false) }
                    #if !os(tvOS)
                    .onMove { from, to in
                        guard let f = from.first else { return }
                        let entries = Array(music.queue.upcoming)
                        let target = music.queue.index + 1 + (to > f ? to - 1 : to)
                        music.move(entries[f].id, to: target)
                    }
                    .onDelete { offsets in
                        let entries = Array(music.queue.upcoming)
                        for i in offsets { music.remove(entries[i].id) }
                    }
                    #endif
            }
        }
        #if os(iOS)
        .environment(\.editMode, .constant(.active))
        #endif
        #if !os(tvOS)
        .scrollContentBackground(.hidden)
        #endif
        .macFocusList(music.queue.entries.map { Int64($0.id) })
    }

    private func row(_ e: PlayQueue.Entry, current: Bool) -> some View {
        HStack(spacing: 4) {
            queueButton(e, current: current)
            if FavoriteStore.canFavorite(e.item) { RowFavorite(item: e.item) }
        }
        #if os(macOS)
        .macRowHover()
        .macKeyboardRow(id: Int64(e.id)) { if !current { music.jump(e.id) } }
        .contextMenu {
            if !current { Button(t("Play Now")) { music.jump(e.id) } }
            ItemMenuItems(item: e.item)
            if !current {
                Divider()
                Button(t("Remove from Queue"), role: .destructive) { music.remove(e.id) }
            }
        }
        #endif
    }

    private func queueButton(_ e: PlayQueue.Entry, current: Bool) -> some View {
        Button { if !current { music.jump(e.id) } } label: {
            HStack(spacing: 12) {
                ArtworkView(item: e.item, shape: .square, width: 44).frame(width: 44)
                VStack(alignment: .leading) {
                    HStack(spacing: 6) {
                        if e.dj != nil {
                            Text(t("DJ")).font(.caption2.bold()).padding(.horizontal, 4).background(Color.marqueeGold.opacity(0.25), in: RoundedRectangle(cornerRadius: 3))
                        }
                        Text(e.item.title).lineLimit(1).foregroundStyle(current ? Color.marqueeGold : .primary)
                    }
                    Text(e.item.artistCredit ?? e.item.grandparentTitle ?? "").font(.caption).foregroundStyle(Color.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

#if !os(tvOS)
private extension View {
    /// A Now Playing header button: a fixed square, the whole of it tappable.
    func headerButton() -> some View {
        frame(width: NowPlayingView.headerButtonSize, height: NowPlayingView.headerButtonSize)
            .contentShape(Rectangle())
    }
}

#endif

#if os(iOS)
/// The system AirPlay picker: AirPlay 2 speakers (HomePod, Sonos…), Apple TV and Bluetooth.
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .secondaryLabel
        v.activeTintColor = UIColor(Color.marqueeGold)
        v.prioritizesVideoDevices = false
        v.accessibilityLabel = "AirPlay"
        return v
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
#endif
