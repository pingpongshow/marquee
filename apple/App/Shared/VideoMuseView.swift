import MarqueeKit
import SwiftUI

/// Muse for movies and shows (USER-15): what was asked, how Muse read it, and the matches.
@MainActor @Observable
final class VideoMuse {
    var prompt = ""
    private(set) var result: MuseVideoResult?
    private(set) var asked: String?
    private(set) var busy = false
    private(set) var error: String?
    private(set) var saved: String?

    /// Also ask for films and series on demand (the page's Include VOD, when the viewer may watch on demand).
    var includeVod = false

    func run(_ app: AppSession, library: Int64?) {
        let p = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard p.count >= 2, !busy else { return }
        busy = true
        error = nil
        saved = nil
        Task {
            defer { busy = false }
            do {
                result = try await app.museVideo(p, library: library, includeVod: includeVod && library == nil)
                asked = p
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// The results as one of the person's collections in the library asked about, named after
    /// the prompt (USER-23: a collection belongs to one library).
    func save(_ app: AppSession, library: Int64) {
        guard let r = result, let asked, !r.items.isEmpty else { return }
        Task {
            do {
                let ids = r.items.map(\.id)
                let p = try await app.createPlaylist(title: t("Muse: {prompt}", ["prompt": asked]), kind: .video, libraryId: library, items: ids)
                saved = t("Saved “{title}”", ["title": p.title])
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// The Muse page: a prompt with example chips, then the results.
struct VideoMuseView: View {
    @Environment(AppSession.self) private var app
    var libraryID: Int64?
    @State private var muse = VideoMuse()
    /// Include VOD, remembered on this device.
    @AppStorage("marquee.muse.includeVod") private var includeVod = false
    /// Whether films and series on demand can be offered (on, allowed for this profile, and not
    /// Muse within one library).
    @State private var canVod = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                promptField
                VideoMuseChips(muse: muse, libraryID: libraryID)
                #if !MARQUEE_APP_STORE
                if canVod {
                    Toggle(isOn: $includeVod) { Label(t("Include VOD"), systemImage: "play.tv") }
                        #if !os(tvOS)
                        .toggleStyle(.switch)
                        .tint(Color.marqueeGold)
                        .fixedSize()
                        #endif
                        .padding(.horizontal, sidePadding)
                        .accessibilityIdentifier("muse.includeVod")
                }
                #endif
                VideoMuseResults(muse: muse, libraryID: libraryID)
            }
            .padding(.vertical)
        }
        .navigationTitle("Muse")
        #if !MARQUEE_APP_STORE
        .task {
            guard libraryID == nil else { return }
            canVod = (try? await app.vodStatus())?.enabled == true
            muse.includeVod = canVod && includeVod
        }
        .onChange(of: includeVod) { muse.includeVod = canVod && includeVod }
        #endif
    }

    private var promptField: some View {
        @Bindable var muse = muse
        return HStack {
            TextField(t("Describe what you want to watch"), text: $muse.prompt)
                .onSubmit { muse.run(app, library: libraryID) }
                #if !os(tvOS)
                .textFieldStyle(.roundedBorder)
                .submitLabel(.search)
                #endif
                .accessibilityIdentifier("musePrompt")
            Button { muse.run(app, library: libraryID) } label: {
                if muse.busy { ProgressView() } else { Label(t("Ask Muse"), systemImage: "sparkles") }
            }
            .buttonStyle(.borderedProminent)
            .disabled(muse.busy || muse.prompt.trimmingCharacters(in: .whitespaces).count < 2)
        }
        .padding(.horizontal, sidePadding)
    }
}

/// Example prompts; choosing one asks Muse straight away.
struct VideoMuseChips: View {
    @Environment(AppSession.self) private var app
    let muse: VideoMuse
    var libraryID: Int64?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: isTV ? 24 : 8) {
                ForEach(videoMuseSuggestions, id: \.self) { s in
                    Button(t(s)) {
                        muse.prompt = t(s)
                        muse.run(app, library: libraryID)
                    }
                    .buttonStyle(.bordered)
                    .font(.footnote)
                }
            }
            .padding(.horizontal, sidePadding)
            #if os(tvOS)
            .padding(.vertical, 20)
            #endif
        }
        #if os(tvOS)
        .scrollClipDisabled()
        #endif
    }
}

/// How Muse read the prompt, a note while it's still learning the library, and the matches.
struct VideoMuseResults: View {
    @Environment(AppSession.self) private var app
    let muse: VideoMuse
    /// The library Muse was asked about: its results can be kept as a collection there.
    var libraryID: Int64? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let e = muse.error { ErrorBanner(message: e).padding(.horizontal, sidePadding) }
            if let r = muse.result {
                VStack(alignment: .leading, spacing: 6) {
                    Label(r.understood, systemImage: "sparkles").font(.callout.weight(.semibold)).foregroundStyle(Color.marqueeGold)
                        .accessibilityIdentifier("museUnderstood")
                    if let a = r.analysed, a < 1 {
                        Text(t("Muse is still learning your library ({percent}%)", ["percent": Int((a * 100).rounded())])).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, sidePadding)
                #if !MARQUEE_APP_STORE
                let onVod = VodSuggestionHides.shared.visible(r.vod ?? [])
                #else
                let onVod: [Never] = []
                #endif
                if r.items.isEmpty {
                    ContentUnavailableView(t("Nothing matched"), systemImage: "sparkles",
                                           description: Text(onVod.isEmpty ? t("Try describing it another way.") : t("Nothing in your libraries matches that.")))
                } else {
                    HStack {
                        Text(tn("{count} match", "{count} matches", r.items.count)).font(.headline)
                        Spacer()
                        if let s = muse.saved {
                            Label(s, systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green).lineLimit(1)
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier("museSaved")
                        } else if let libraryID, CollectionLibraries.shared.ids.contains(libraryID) {
                            // Muse across every library has no one library to keep a collection in.
                            Button { muse.save(app, library: libraryID) } label: { Label(t("Save as Collection"), systemImage: "rectangle.stack.badge.plus") }
                                .buttonStyle(.bordered)
                        }
                    }
                    .padding(.horizontal, sidePadding)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: width, maximum: width * 1.4), spacing: gap, alignment: .top)], spacing: gap) {
                        ForEach(r.items, id: \.id) { PosterCard(item: $0, width: width) }
                    }
                    .padding(.horizontal, sidePadding)
                }
                #if !MARQUEE_APP_STORE
                if !onVod.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(t("On VOD")).font(.headline).padding(.horizontal, sidePadding)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: width, maximum: width * 1.4), spacing: gap, alignment: .top)], spacing: gap) {
                            ForEach(onVod, id: \.key) { VodSuggestionTile(suggestion: $0, width: width) }
                        }
                        .padding(.horizontal, sidePadding)
                    }
                    .accessibilityIdentifier("muse.onVod")
                }
                #endif
            }
        }
    }

    #if os(tvOS)
    private let width: CGFloat = 230
    private let gap: CGFloat = 50
    #else
    private let width: CGFloat = 110
    private let gap: CGFloat = 14
    #endif
}
