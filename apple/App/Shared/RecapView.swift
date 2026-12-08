import MarqueeKit
import SwiftUI

/// "Your Year in Music" (MUSIC-22): one compact row that opens the recap, with a small year
/// menu folded in when there's more than one year. Hidden when there's no music history.
struct RecapCard: View {
    @Environment(AppSession.self) private var app
    @State private var years: [Int] = []
    @State private var year: Int?
    @State private var showing: Int?

    var body: some View {
        if let year {
            HStack(spacing: 10) {
                Button { showing = year } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "sparkles").font(iconFont).foregroundStyle(accent)
                        Text(t("Your {year} in Music", ["year": String(year)])).font(titleFont).lineLimit(1).minimumScaleFactor(0.85)
                        Spacer(minLength: 4)
                        #if os(tvOS)
                        Text(t("View")).font(.callout).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.callout.bold()).foregroundStyle(.secondary)
                        #endif
                    }
                    .contentShape(Rectangle())
                }
                #if os(tvOS)
                .buttonStyle(.bordered)
                #else
                .buttonStyle(.plain)
                #endif
                .accessibilityLabel(t("Your {year} in Music", ["year": String(year)]))
                .accessibilityIdentifier("recapCard")
                if years.count > 1 {
                    Menu {
                        Picker(t("Year"), selection: Binding(get: { year }, set: { self.year = $0 })) {
                            ForEach(years, id: \.self) { Text(String($0)).tag($0) }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(String(year)).monospacedDigit()
                            Image(systemName: "chevron.up.chevron.down").font(.caption2)
                        }
                        .font(.footnote.weight(.medium))
                        .lineLimit(1)
                        .fixedSize()
                    }
                    .accessibilityLabel(t("Choose the year, {year}", ["year": String(year)]))
                    .accessibilityIdentifier("recapYear")
                }
                #if !os(tvOS)
                Button { showing = year } label: {
                    HStack(spacing: 2) {
                        Text(t("View"))
                        Image(systemName: "chevron.right").font(.caption.bold())
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(t("View your {year} in Music", ["year": String(year)]))
                #endif
            }
            #if !os(tvOS)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .leading) {
                // A thin accent down the leading edge.
                UnevenRoundedRectangle(topLeadingRadius: 12, bottomLeadingRadius: 12).fill(accent).frame(width: 3)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("recapRow")
            #endif
            .padding(.horizontal, sidePadding)
            #if os(tvOS)
            .focusSection()
            #endif
            .fullScreenCover(item: Binding(get: { showing.map(RecapYear.init) }, set: { showing = $0?.id })) { y in
                RecapView(year: y.id)
            }
        } else {
            Color.clear.frame(height: 0).task {
                years = (try? await app.recapYears()) ?? []
                year = years.first
            }
        }
    }

    private var accent: Color { Color(red: 0.85, green: 0.35, blue: 0.75) }

    #if os(tvOS)
    private let iconFont = Font.title3
    private let titleFont = Font.headline
    #else
    private let iconFont = Font.subheadline
    private let titleFont = Font.subheadline.weight(.semibold)
    #endif
}

struct RecapYear: Identifiable { let id: Int }

/// The recap as a story: full-screen pages, swiped or tapped through (on the TV, left/right).
struct RecapView: View {
    @Environment(AppSession.self) private var app
    @Environment(MusicPlayer.self) private var music
    @Environment(\.dismiss) private var dismiss
    let year: Int
    @State private var recap: ListeningRecap?
    @State private var error: String?
    @State private var page = 0
    @State private var saving = false
    @State private var saved: Playlist?
    @State private var openPlaylist: Playlist?

    enum Page: String, Hashable {
        case minutes, topArtist, topArtists, topSongs, topAlbums, genres, when, days, discovered, summary
    }

    private var pages: [Page] {
        guard let r = recap else { return [] }
        var out: [Page] = [.minutes]
        if !r.topArtists.isEmpty { out += [.topArtist, .topArtists] }
        if !r.topTracks.isEmpty { out.append(.topSongs) }
        if !r.topAlbums.isEmpty { out.append(.topAlbums) }
        if !r.topGenres.isEmpty { out.append(.genres) }
        out += [.when, .days, .discovered, .summary]
        return out
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let r = recap {
                story(r)
            } else if let error {
                VStack(spacing: 16) {
                    ErrorBanner(message: error)
                    Button(t("Close")) { dismiss() }
                }
                .padding()
            } else {
                ProgressView()
            }
        }
        .preferredColorScheme(.dark)
        .task {
            do { recap = try await app.recap(year: year) } catch { self.error = error.localizedDescription }
        }
        #if os(iOS)
        .statusBarHidden()
        #endif
        #if !os(tvOS)
        .sheet(item: $openPlaylist) { p in
            NavigationStack {
                PlaylistView(id: p.id)
                    .marqueeDestinations()
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(t("Close")) { openPlaylist = nil } } }
            }
            .macSheetFrame(640, 640)
        }
        #endif
    }

    // MARK: - The story

    #if os(macOS)
    /// The Mac: one page at a time, with Previous and Next and the left and right arrow keys.
    @ViewBuilder private func story(_ r: ListeningRecap) -> some View {
        let all = pages
        pageView(all[min(page, all.count - 1)], r, index: page, count: all.count)
            .id(page)
            .transition(.opacity)
            .overlay(alignment: .top) { topBar(count: all.count) }
            .overlay(alignment: .bottom) {
                VStack(spacing: 10) {
                    savedBanner
                    HStack(spacing: 16) {
                        Button { go(-1) } label: { Label(t("Previous"), systemImage: "chevron.left") }
                            .keyboardShortcut(.leftArrow, modifiers: [])
                            .disabled(page == 0)
                        Text(t("{page} of {count}", ["page": page + 1, "count": all.count])).font(.callout).foregroundStyle(.white.opacity(0.7))
                        Button { go(1) } label: { Label(t("Next"), systemImage: "chevron.right") }
                            .keyboardShortcut(.rightArrow, modifiers: [])
                            .disabled(page >= all.count - 1)
                    }
                    .padding(.bottom, 12)
                }
            }
    }

    private func go(_ d: Int) {
        withAnimation(.easeInOut(duration: 0.3)) { page = max(0, min(pages.count - 1, page + d)) }
    }
    #elseif os(iOS)
    @ViewBuilder private func story(_ r: ListeningRecap) -> some View {
        let all = pages
        TabView(selection: $page) {
            ForEach(Array(all.enumerated()), id: \.element) { i, p in
                pageView(p, r, index: i, count: all.count)
                    .tag(i)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .ignoresSafeArea()
        .overlay(alignment: .top) { topBar(count: all.count) }
        .overlay(alignment: .bottom) { savedBanner }
    }
    #else
    /// The TV: one page at a time, with Previous and Next (and left/right on the remote).
    @ViewBuilder private func story(_ r: ListeningRecap) -> some View {
        let all = pages
        ZStack(alignment: .bottom) {
            pageView(all[min(page, all.count - 1)], r, index: page, count: all.count)
                .id(page)
                .transition(.opacity)
            HStack(spacing: 30) {
                Button { go(-1) } label: { Label(t("Previous"), systemImage: "chevron.left") }.disabled(page == 0)
                Text(t("{page} of {count}", ["page": page + 1, "count": all.count])).font(.callout).foregroundStyle(.white.opacity(0.7))
                Button { go(1) } label: { Label(t("Next"), systemImage: "chevron.right") }.disabled(page >= all.count - 1)
                Button(t("Close")) { dismiss() }
            }
            .padding(.bottom, 50)
            .focusSection()
            savedBanner.padding(.bottom, 140)
        }
        .onMoveCommand { dir in
            if dir == .left { go(-1) } else if dir == .right { go(1) }
        }
        .onExitCommand { dismiss() }
    }

    private func go(_ d: Int) {
        withAnimation(.easeInOut(duration: 0.4)) { page = max(0, min(pages.count - 1, page + d)) }
    }
    #endif

    private func topBar(count: Int) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(0..<count, id: \.self) { i in
                    Capsule().fill(.white.opacity(i <= page ? 0.95 : 0.3)).frame(height: 3)
                }
            }
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.headline).foregroundStyle(.white).padding(10).background(.black.opacity(0.25), in: Circle())
            }
            .accessibilityLabel(t("Close recap"))
        }
        .padding(.horizontal)
        .padding(.top, 8)
    }

    @ViewBuilder private var savedBanner: some View {
        if let saved {
            HStack {
                Label(t("Saved “{title}”", ["title": saved.title]), systemImage: "checkmark.circle.fill").lineLimit(1)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(t("Saved “{title}”", ["title": saved.title]))
                    .accessibilityIdentifier("recapSaved")
                Spacer()
                #if !os(tvOS)
                Button(t("Open")) { openPlaylist = saved }.bold()
                #endif
            }
            .foregroundStyle(.white)
            .padding()
            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
            .padding()
            .frame(maxWidth: 700)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// A full-screen page with its colours, and taps on its background that move on (right
    /// two thirds) or back (left third), like a story.
    private func pageView(_ p: Page, _ r: ListeningRecap, index: Int, count: Int) -> some View {
        let colors = palette(index)
        return ZStack {
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea()
            #if !os(tvOS)
            GeometryReader { g in
                Color.clear.contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { loc in
                        withAnimation { page = loc.x < g.size.width / 3 ? max(0, page - 1) : min(count - 1, page + 1) }
                    }
            }
            #endif
            content(p, r)
                .padding(.horizontal, isTV ? 160 : 28)
                .padding(.top, isTV ? 60 : 70)
                .padding(.bottom, isTV ? 170 : 40)
                .frame(maxWidth: isTV ? 1500 : 640)
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recap-\(p.rawValue)")
    }

    private func palette(_ i: Int) -> [Color] {
        let all: [[Color]] = [
            [Color(red: 0.98, green: 0.33, blue: 0.42), Color(red: 0.47, green: 0.16, blue: 0.75)],
            [Color(red: 0.12, green: 0.75, blue: 0.55), Color(red: 0.05, green: 0.3, blue: 0.45)],
            [Color(red: 1.0, green: 0.7, blue: 0.15), Color(red: 0.9, green: 0.3, blue: 0.2)],
            [Color(red: 0.25, green: 0.4, blue: 1.0), Color(red: 0.1, green: 0.1, blue: 0.35)],
            [Color(red: 0.85, green: 0.25, blue: 0.75), Color(red: 0.25, green: 0.1, blue: 0.4)],
            [Color(red: 0.2, green: 0.8, blue: 0.95), Color(red: 0.15, green: 0.25, blue: 0.6)],
            [Color(red: 0.96, green: 0.74, blue: 0.27), Color(red: 0.55, green: 0.3, blue: 0.1)],
        ]
        return all[i % all.count]
    }

    // MARK: - Pages

    @ViewBuilder private func content(_ p: Page, _ r: ListeningRecap) -> some View {
        switch p {
        case .minutes:
            VStack(alignment: .leading, spacing: 18) {
                Spacer()
                kicker(t("In {year} you listened for", ["year": String(r.year)]))
                Text(r.minutes.formatted(.number.locale(appLocale()))).font(.system(size: isTV ? 200 : 96, weight: .black)).minimumScaleFactor(0.4).lineLimit(1)
                Text(tn("minute", "minutes", r.minutes)).font(isTV ? .largeTitle.bold() : .title.bold())
                Text([tn("{count} play", "{count} plays", r.plays), tn("{count} song", "{count} songs", r.tracks), tn("{count} artist", "{count} artists", r.artists)].joined(separator: " · "))
                    .font(isTV ? .title3 : .headline).opacity(0.85)
                Spacer()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .topArtist:
            if let top = r.topArtists.first {
                VStack(spacing: 20) {
                    Spacer()
                    kicker(t("Your top artist"))
                    ArtworkView(item: top.item, shape: .square, width: isTV ? 420 : 240)
                        .frame(width: isTV ? 420 : 240)
                        .shadow(color: .black.opacity(0.4), radius: 20, y: 10)
                    Text(top.item.title).font(.system(size: isTV ? 76 : 40, weight: .black)).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.5)
                    Text([tn("{count} play", "{count} plays", top.plays), tn("{count} minute", "{count} minutes", top.minutes)].joined(separator: " · ")).font(isTV ? .title3 : .headline).opacity(0.85)
                    Spacer()
                }
            }
        case .topArtists:
            ranked(t("Your top artists"), Array(r.topArtists.prefix(5)), square: true)
        case .topSongs:
            VStack(alignment: .leading, spacing: isTV ? 14 : 10) {
                Spacer(minLength: 0)
                kicker(t("Your top songs"))
                ForEach(Array(r.topTracks.prefix(isTV ? 5 : 8).enumerated()), id: \.offset) { i, e in
                    HStack(spacing: 4) {
                        Button { music.play(r.topTracks.map(\.item), start: i, source: t("Your Top Songs {year}", ["year": String(r.year)])) } label: {
                            HStack(spacing: 14) {
                                Text("\(i + 1)").font(.title3.weight(.black).monospacedDigit()).frame(width: 34, alignment: .trailing)
                                ArtworkView(item: e.item, shape: .square, width: isTV ? 80 : 48).frame(width: isTV ? 80 : 48)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(e.item.title).font(.headline).lineLimit(1)
                                    Text(e.item.artistCredit ?? e.item.grandparentTitle ?? "").font(.caption).opacity(0.8).lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "play.circle.fill").font(.title2)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(t("Play {title}", ["title": e.item.title]))
                        TrackRadioButton(track: e.item)
                    }
                }
                playTopSongs(r).padding(.top, 8)
                Spacer(minLength: 0)
            }
        case .topAlbums:
            VStack(alignment: .leading, spacing: 16) {
                Spacer(minLength: 0)
                kicker(t("Your top albums"))
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: isTV ? 5 : 2), spacing: 14) {
                    ForEach(Array(r.topAlbums.prefix(isTV ? 5 : 4).enumerated()), id: \.offset) { i, e in
                        VStack(alignment: .leading, spacing: 6) {
                            ArtworkView(item: e.item, shape: .square, width: isTV ? 240 : 150)
                            Text("\(i + 1). \(e.item.title)").font(.subheadline.bold()).lineLimit(1)
                            Text(e.item.artistCredit ?? e.item.parentTitle ?? "").font(.caption).opacity(0.8).lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        case .genres:
            let top = Array(r.topGenres.prefix(6))
            let most = Double(top.map(\.plays).max() ?? 1)
            VStack(alignment: .leading, spacing: 14) {
                Spacer()
                kicker(t("Your genres"))
                ForEach(Array(top.enumerated()), id: \.offset) { i, g in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(g.name).font(i == 0 ? .title.weight(.black) : .headline)
                        GeometryReader { geo in
                            Capsule().fill(.white.opacity(i == 0 ? 0.95 : 0.6)).frame(width: max(8, geo.size.width * Double(g.plays) / most))
                        }
                        .frame(height: i == 0 ? 14 : 8)
                    }
                }
                Spacer()
            }
        case .when:
            VStack(alignment: .leading, spacing: 20) {
                Spacer()
                kicker(t("When you listen"))
                if let peak = r.byHour.indices.max(by: { r.byHour[$0] < r.byHour[$1] }), r.byHour[peak] > 0 {
                    Text(t("Mostly around {time}", ["time": hourLabel(peak)])).font(.system(size: isTV ? 60 : 32, weight: .black))
                }
                bars(r.byHour.map(Double.init), labels: [tc("hour of day", "12a"), tc("hour of day", "6a"), tc("hour of day", "12p"), tc("hour of day", "6p")], height: isTV ? 200 : 120)
                Text(t("By month")).font(.headline).padding(.top, 8)
                bars(r.byMonth.map(Double.init), labels: [t("Jan"), t("Apr"), t("Jul"), t("Oct")], height: isTV ? 160 : 90)
                Spacer()
            }
        case .days:
            VStack(alignment: .leading, spacing: 26) {
                Spacer()
                kicker(t("Your biggest day"))
                if let d = r.topDay {
                    Text(dayLabel(d.date)).font(.system(size: isTV ? 70 : 38, weight: .black)).minimumScaleFactor(0.5)
                    Text(tn("{count} minute of music", "{count} minutes of music", d.minutes)).font(.title3.bold()).opacity(0.9)
                } else {
                    Text(t("Every day counts")).font(.title.bold())
                }
                kicker(t("Longest streak")).padding(.top, 20)
                Text(tn("{count} day in a row", "{count} days in a row", r.longestStreakDays))
                    .font(.system(size: isTV ? 70 : 38, weight: .black)).minimumScaleFactor(0.5)
                Spacer()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .discovered:
            VStack(alignment: .leading, spacing: 18) {
                Spacer()
                kicker(t("New discoveries"))
                Text(r.newArtists.formatted(.number.locale(appLocale()))).font(.system(size: isTV ? 200 : 96, weight: .black))
                Text(tn("new artist found its way to you", "new artists found their way to you", r.newArtists)).font(.title2.bold())
                if let first = r.firstTrack {
                    HStack(spacing: 12) {
                        ArtworkView(item: first, shape: .square, width: 56).frame(width: 56)
                        VStack(alignment: .leading) {
                            Text(t("Your first song of the year")).font(.caption).opacity(0.8)
                            Text(first.title).font(.headline)
                            Text(first.artistCredit ?? first.grandparentTitle ?? "").font(.caption).opacity(0.8)
                        }
                    }
                    .padding(.top, 20)
                }
                Spacer()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .summary:
            summary(r)
        }
    }

    private func summary(_ r: ListeningRecap) -> some View {
        VStack(spacing: 18) {
            Spacer(minLength: 0)
            Text(t("Your {year} in Music", ["year": String(r.year)])).font(.system(size: isTV ? 64 : 34, weight: .black)).multilineTextAlignment(.center)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 16) {
                stat(t("Minutes"), r.minutes.formatted(.number.locale(appLocale())))
                stat(t("Plays"), r.plays.formatted(.number.locale(appLocale())))
                stat(t("Top artist"), r.topArtists.first?.item.title ?? "–")
                stat(t("Top song"), r.topTracks.first?.item.title ?? "–")
                stat(t("Top genre"), r.topGenres.first?.name ?? "–")
                stat(t("Longest streak"), t("{count} d", ["count": r.longestStreakDays]))
            }
            .padding()
            .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 18))
            if !r.topTracks.isEmpty {
                VStack(spacing: 12) {
                    playTopSongs(r)
                    Button { save(r) } label: {
                        HStack {
                            if saving { ProgressView() }
                            Label(t("Save as Playlist"), systemImage: "text.badge.plus")
                        }
                        .frame(maxWidth: isTV ? nil : .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.black.opacity(0.35))
                    .foregroundStyle(.white)
                    .disabled(saving)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func playTopSongs(_ r: ListeningRecap) -> some View {
        Button {
            music.play(r.topTracks.map(\.item), source: t("Your Top Songs {year}", ["year": String(r.year)]))
        } label: {
            Label(t("Play Your Top Songs"), systemImage: "play.fill").frame(maxWidth: isTV ? nil : .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(.white)
        .foregroundStyle(.black)
    }

    private func save(_ r: ListeningRecap) {
        saving = true
        Task {
            defer { saving = false }
            do {
                let p = try await app.saveRecapPlaylist(year: r.year)
                withAnimation { saved = p }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func kicker(_ s: String) -> some View {
        Text(s.uppercased()).font((isTV ? Font.title3 : .subheadline).weight(.heavy)).tracking(1.5).opacity(0.85)
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased()).font(.caption2.weight(.heavy)).opacity(0.75)
            Text(value).font(.title3.weight(.black)).lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func ranked(_ title: String, _ entries: [RecapEntry], square: Bool) -> some View {
        VStack(alignment: .leading, spacing: isTV ? 18 : 14) {
            Spacer(minLength: 0)
            kicker(title)
            ForEach(Array(entries.enumerated()), id: \.offset) { i, e in
                HStack(spacing: 16) {
                    Text("\(i + 1)").font(.system(size: isTV ? 50 : 30, weight: .black).monospacedDigit()).frame(width: isTV ? 60 : 36, alignment: .trailing)
                    ArtworkView(item: e.item, shape: .square, width: isTV ? 100 : 56).frame(width: isTV ? 100 : 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.item.title).font(i == 0 ? .title2.weight(.black) : .headline).lineLimit(1)
                        Text(tn("{count} play", "{count} plays", e.plays)).font(.caption).opacity(0.8)
                    }
                    Spacer()
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func bars(_ values: [Double], labels: [String], height: CGFloat) -> some View {
        let most = max(values.max() ?? 1, 1)
        return VStack(spacing: 4) {
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(Array(values.enumerated()), id: \.offset) { _, v in
                    RoundedRectangle(cornerRadius: 2).fill(.white.opacity(v == most ? 1 : 0.6))
                        .frame(height: max(3, height * v / most))
                }
            }
            .frame(height: height, alignment: .bottom)
            HStack {
                ForEach(labels, id: \.self) { l in Text(l).font(.caption2).opacity(0.75).frame(maxWidth: .infinity, alignment: .leading) }
            }
        }
        .accessibilityHidden(true)
    }

    private func hourLabel(_ h: Int) -> String {
        var c = DateComponents()
        c.hour = h
        guard let d = Calendar.current.date(from: c) else { return "\(h):00" }
        return d.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(appLocale()))
    }

    private func dayLabel(_ iso: String) -> String {
        guard let d = try? Date(iso, strategy: .iso8601.year().month().day()) else { return iso }
        return d.formatted(.dateTime.weekday(.wide).month(.wide).day().locale(appLocale()))
    }
}

