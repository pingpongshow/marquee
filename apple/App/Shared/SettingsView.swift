import MarqueeKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppSession.self) private var app
    @Environment(MusicPlayer.self) private var music
    #if !os(tvOS)
    @Environment(SmartDownloads.self) private var smart
    @Environment(Downloads.self) private var downloads
    #endif
    @State private var local = QualityPreference.local
    @State private var remote = QualityPreference.remote
    @State private var switching = false
    @State private var linkCode = ""
    @State private var linkResult: String?
    @State private var trailersError: String?
    @State private var languageError: String?
    @State private var nightError: String?
    @State private var ratingError: String?

    var body: some View {
        Form {
            // Offline: only what works without the server.
            if !app.offlineUI {
                Section(t("Signed in")) {
                    HStack(spacing: 14) {
                        AvatarView(name: app.me?.displayName ?? "?", url: app.me?.avatarUrl, size: 48)
                        VStack(alignment: .leading) {
                            Text(app.me?.displayName ?? "").font(.headline)
                            Text("@\(app.me?.username ?? "")").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Picker(t("Language"), selection: Binding(get: { app.languagePreference }, set: { tag in
                        Task {
                            do { try await app.setLanguage(tag); languageError = nil } catch { languageError = error.localizedDescription }
                        }
                    })) {
                        Text(t("Device language ({language})", ["language": I18n.languages.first { $0.tag == I18n.deviceLanguage() }?.name ?? "English"])).tag("")
                        ForEach(I18n.languages) { Text($0.name).tag($0.tag) }
                    }
                    .accessibilityIdentifier("settings.language")
                    if let languageError { Text(languageError).font(.caption).foregroundStyle(.red) }
                    NavigationLink(t("Your Stats"), value: Route.settings(.stats))
                    #if os(macOS)
                    // On the Mac, administration is the server's web app.
                    if app.me?.isAdmin == true {
                        Button(t("Administration…")) { MacWindows.openAdministration() }
                            .accessibilityIdentifier("settings.administration")
                    }
                    #else
                    if app.me?.isAdmin == true {
                        #if !MARQUEE_APP_STORE
                        NavigationLink(t("Requests"), value: Route.settings(.requests))
                        #endif
                        NavigationLink(t("Users and Friends"), value: Route.settings(.users))
                        NavigationLink(t("Cinema Trailers"), value: Route.settings(.cinema))
                        #if os(iOS)
                        NavigationLink(t("Library Settings"), value: Route.settings(.librarySettings))
                        NavigationLink(t("Library Health"), value: Route.settings(.libraryHealth))
                        NavigationLink(t("Integrations"), value: Route.settings(.integrations))
                        #endif
                    }
                    #endif
                    NavigationLink(t("Edit Home"), value: Route.settings(.editHome))
                    NavigationLink(t("Subtitle Appearance"), value: Route.settings(.subtitleAppearance))
                    Button(t("Switch Profile")) { switching = true }
                    Button(t("Sign Out"), role: .destructive) { Task { await app.signOut() } }
                }
            }
            PendingSyncSection()
            Section {
                LabeledContent(t("Server"), value: app.server?.name ?? "")
                LabeledContent(t("Connected via"), value: app.offlineUI ? t("Offline") : app.isRemote ? t("Tailscale (away)") : t("Home network"))
                if let u = app.server?.lanURL { LabeledContent(t("Home address"), value: u.absoluteString) }
                if let u = app.server?.remoteURL { LabeledContent(t("Away address"), value: u.absoluteString) }
                LabeledContent(t("Server version"), value: app.info?.version ?? "")
                Button(app.isReconnecting ? t("Reconnecting…") : t("Reconnect")) { Task { await app.reconnect() } }
                    .disabled(app.isReconnecting)
            } header: {
                Text(t("Server"))
            }
            Section {
                Picker(t("At home"), selection: $local) {
                    ForEach(QualityPreference.options, id: \.kbps) { o in Text(o.kbps == 0 ? t("Original") : o.label).tag(o.kbps) }
                }
                .onChange(of: local) { QualityPreference.local = local }
                Picker(t("Away from home"), selection: $remote) {
                    ForEach(QualityPreference.options, id: \.kbps) { o in Text(o.kbps == 0 ? t("Automatic") : o.label).tag(o.kbps) }
                }
                .onChange(of: remote) { QualityPreference.remote = remote }
            } header: {
                Text(t("Video quality"))
            } footer: {
                Text(t("Original plays files untouched when this device supports them. Automatic picks the best quality your connection allows."))
            }
            if !app.offlineUI {
                Section {
                    Toggle(t("Play trailers before movies"), isOn: Binding(get: { app.cinemaTrailersPreference }, set: { on in
                        Task {
                            do { try await app.setCinemaTrailers(on); trailersError = nil } catch { trailersError = error.localizedDescription }
                        }
                    }))
                    if let trailersError { Text(trailersError).font(.caption).foregroundStyle(.red) }
                } footer: {
                    Text(t("When the server has cinema trailers on, they play before a movie you start from the beginning."))
                }
                Section {
                    Toggle(t("Night mode by default"), isOn: Binding(get: { app.nightModePreference }, set: { on in
                        Task {
                            do { try await app.setNightMode(on); nightError = nil } catch { nightError = error.localizedDescription }
                        }
                    }))
                    .accessibilityIdentifier("nightModePreference")
                    if let nightError { Text(nightError).font(.caption).foregroundStyle(.red) }
                } footer: {
                    Text(t("Quieter loud scenes, clearer dialogue. You can still switch it for one video in the player's audio options."))
                }
                // Rating requests when a movie or episode ends (USER-19): the server-wide switch
                // for admins, and everyone's own choice while the server has it on.
                if app.me?.isAdmin == true || app.serverAsksForRatings {
                    Section {
                        if app.me?.isAdmin == true {
                            Toggle(t("Ask people to rate movies and episodes when they finish them"), isOn: Binding(get: { app.serverAsksForRatings }, set: { on in
                                Task {
                                    do { try await app.saveRatingPromptSetting(on); ratingError = nil } catch { ratingError = error.localizedDescription }
                                }
                            }))
                            .accessibilityIdentifier("serverRatingPrompt")
                        }
                        if app.serverAsksForRatings {
                            Toggle(t("Ask me to rate after watching"), isOn: Binding(get: { app.ratingPromptPreference }, set: { on in
                                Task {
                                    do { try await app.setRatingPrompt(on); ratingError = nil } catch { ratingError = error.localizedDescription }
                                }
                            }))
                            .accessibilityIdentifier("ratingPromptPreference")
                        }
                        if let ratingError { Text(ratingError).font(.caption).foregroundStyle(.red) }
                    } footer: {
                        Text(app.me?.isAdmin == true ? t("When a movie or episode ends, a small card asks for stars. Each person can turn it off for themselves.") : t("When a movie or episode ends, a small card asks for stars."))
                    }
                }
            }
            Section {
                @Bindable var music = music
                Toggle(t("Show audio quality"), isOn: $music.showAudioQuality)
                    .accessibilityIdentifier("showAudioQuality")
                #if !os(tvOS)
                NavigationLink(value: Route.settings(.equalizer)) {
                    LabeledContent(t("Equalizer"), value: music.equalizer.enabled ? music.equalizer.preset : t("Off"))
                }
                .accessibilityIdentifier("settings.equalizer")
                #endif
            } header: {
                Text(t("Music"))
            } footer: {
                Text(t("Audio quality shows each track's format, such as FLAC · 24-bit/96 kHz, in Now Playing and track lists."))
            }
            #if os(macOS)
            if app.inTownOn {
                Section {
                    InTownLocationForm()
                } header: {
                    Text(t("In Town"))
                } footer: {
                    Text(t("Where you are, for concerts near you."))
                }
            }
            MacUpdateSection()
            #endif
            #if !os(tvOS)
            Section {
                NavigationLink(value: Route.downloads) {
                    LabeledContent(t("Downloaded"), value: tn("{count} item · {size}", "{count} items · {size}", downloads.doneCount, ["size": downloads.totalBytes.formatted(.byteCount(style: .file).locale(appLocale()))]))
                }
                .accessibilityIdentifier("settings.downloaded")
                NavigationLink(value: Route.settings(.downloadQuality(song: true))) {
                    LabeledContent(t("Song quality"), value: downloads.quality(.song).label(.song))
                }
                .accessibilityIdentifier("settings.songQuality")
                NavigationLink(value: Route.settings(.downloadQuality(song: false))) {
                    LabeledContent(t("Video quality"), value: downloads.quality(.video).label(.video))
                }
                .accessibilityIdentifier("settings.videoQuality")
                NavigationLink(value: Route.settings(.smartDownloads)) {
                    LabeledContent(t("Smart downloads"), value: smart.settings.showsEnabled || smart.settings.musicEnabled ? t("On") : t("Off"))
                }
                .accessibilityIdentifier("settings.smartDownloads")
            } header: {
                Text(t("Downloads"))
            } footer: {
                Text(t("Smart downloads keep the next episodes of the shows you're watching, and your favourite music, on this device."))
            }
            if !app.offlineUI {
                Section {
                    HStack {
                        TextField(t("Code shown on the TV"), text: $linkCode)
                            .textInputAutocapitalization(.characters).autocorrectionDisabled()
                            .font(.body.monospaced())
                        Button(t("Link")) {
                            Task {
                                do { let name = try await app.approveQuickConnect(code: linkCode); linkResult = t("{name} is signed in.", ["name": name]); linkCode = "" } catch { linkResult = error.localizedDescription }
                            }
                        }
                        .disabled(linkCode.replacingOccurrences(of: " ", with: "").count != 6)
                    }
                    if let linkResult { Text(linkResult).font(.caption).foregroundStyle(.secondary) }
                } header: {
                    Text(t("Link a TV"))
                } footer: {
                    Text(t("On your Apple TV, choose Quick Connect and enter its code here."))
                }
            }
            #endif
            Section {
                if !app.offlineUI {
                    Button(t("Use a Different Server"), role: .destructive) { app.forgetServer() }
                }
            } footer: {
                Text("Marquee \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
            }
        }
        .fittingNavigationTitle(t("Settings"))
        .sheet(isPresented: $switching) { ProfileSwitcher().macSheetFrame(720, 560) }
        .task { await app.refreshInfo() } // the rating request switch (USER-19)
    }
}

/// Switch to another profile on this device.
struct ProfileSwitcher: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ProfilesPage(onSwitched: { dismiss() })
                // Apple TV's narrow sheet has no room for it beside Cancel in longer languages,
                // and the page says "Who's watching?" (USER-24).
                .fittingNavigationTitle(isTV ? "" : t("Switch Profile"))
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(t("Cancel")) { dismiss() } } }
        }
    }
}
