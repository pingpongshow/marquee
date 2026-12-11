import AppKit
import DJEngine
import MarqueeAPI
import MarqueeKit
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Group {
            switch app.phase {
            case .signIn: SignInView()
            case .connecting: ProgressView("Connecting…").frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .blocked(why): BlockedView(reason: why)
            case .ready: MainView()
            }
        }
        .background(Theme.background)
        .preferredColorScheme(.dark)
        .task(id: app.session.state) { app.watchStatus() }
    }
}

/// Find the server, then sign in with Quick Connect or a username and password — or use the
/// music on this Mac without one.
struct SignInView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// Shown from Settings, with the app already running on this Mac's music.
    var inSheet = false
    @State private var lan = ""
    @State private var remote = ""
    @State private var username = ""
    @State private var password = ""
    @State private var code = ""
    @State private var needsCode = false
    @State private var busy = false
    @State private var error: String?
    @State private var quick: Components.Schemas.QuickConnectStart?

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "dial.medium.fill").font(.system(size: 44)).foregroundStyle(Theme.gold)
            Text("Marquee DJ").font(.largeTitle.weight(.semibold))
            if app.session.state == .noServer { serverStep } else { signInStep }
            if let error { Text(error).foregroundStyle(Theme.red).multilineTextAlignment(.center) }
            if inSheet {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            } else {
                Divider().padding(.top, 6)
                VStack(spacing: 6) {
                    Text("No Marquee server?").font(.headline)
                    Text("Use the music in folders on this Mac. Marquee DJ analyses it here, and you can connect a server later in Settings.")
                        .font(.callout).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                    Button("Use Music on This Mac…") {
                        app.local.addFolders()
                        if app.localOn { app.workspace = .library; Task { await app.localReady() } }
                    }
                }
            }
        }
        .frame(maxWidth: 420)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: app.session.state) { _, s in if inSheet && s == .signedIn { dismiss() } }
    }

    private var serverStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose your Marquee server").font(.headline)
            if app.discovery.servers.isEmpty {
                Label("Looking on your network…", systemImage: "wifi").foregroundStyle(Theme.muted)
            }
            ForEach(app.discovery.servers) { s in
                Button {
                    run { try await app.session.addDiscovered(s) }
                } label: {
                    HStack {
                        Image(systemName: "server.rack")
                        VStack(alignment: .leading) {
                            Text(s.name)
                            Text(s.url.absoluteString).font(.caption).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.panel2))
                }
                .buttonStyle(.plain)
            }
            Divider()
            Text("Or enter its address").font(.subheadline).foregroundStyle(Theme.muted)
            TextField("Home address, e.g. http://192.168.1.20:32500", text: $lan).textFieldStyle(.roundedBorder)
            TextField("Away-from-home address (Tailscale, optional)", text: $remote).textFieldStyle(.roundedBorder)
            Button("Connect") { run { try await app.session.addServer(lan: lan, remote: remote) } }
                .keyboardShortcut(.defaultAction)
                .disabled(lan.isEmpty && remote.isEmpty || busy)
        }
    }

    private var signInStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sign in to \(app.session.server?.name ?? "Marquee")").font(.headline)
            if let q = quick {
                VStack(spacing: 6) {
                    Text("Approve this code in a Marquee app (Settings → Quick Connect):").foregroundStyle(Theme.muted)
                    Text(q.code).font(.system(size: 34, weight: .bold, design: .monospaced)).frame(maxWidth: .infinity)
                    Button("Cancel") { quick = nil }
                }
            } else {
                TextField("Username", text: $username).textFieldStyle(.roundedBorder)
                SecureField("Password", text: $password).textFieldStyle(.roundedBorder)
                if needsCode {
                    TextField("Code from your authenticator app", text: $code).textFieldStyle(.roundedBorder)
                }
                HStack {
                    Button("Sign In") {
                        run {
                            do {
                                try await app.session.signIn(username: username, password: password, totpCode: needsCode ? code : nil)
                            } catch is TwoFactorRequired {
                                needsCode = true
                            }
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(username.isEmpty || busy)
                    Button("Use Quick Connect") { startQuickConnect() }
                    Spacer()
                    Button("Other server") { app.session.forgetServer() }.buttonStyle(.borderless)
                }
            }
        }
    }

    private func startQuickConnect() {
        run {
            let q = try await app.session.startQuickConnect()
            quick = q
            while quick?.secret == q.secret {
                try await Task.sleep(for: .milliseconds(max(1000, q.pollIntervalMs)))
                if try await app.session.pollQuickConnect(secret: q.secret) { quick = nil; return }
                if Date() > q.expiresAt { quick = nil; error = "The code expired. Try again."; return }
            }
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await work() } catch { self.error = error.localizedDescription }
        }
    }
}

/// When the DJ app is off or the person may not use it: a single clear screen saying who can change it.
struct BlockedView: View {
    let reason: String
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "dial.medium").font(.system(size: 40)).foregroundStyle(Theme.muted)
            Text("The DJ app can't be used here yet").font(.title2.weight(.semibold))
            Text(reason).multilineTextAlignment(.center).foregroundStyle(Theme.muted).frame(maxWidth: 460)
            HStack {
                Button("Check again") { Task { await app.refreshStatus() } }
                Button("Sign out") { Task { await app.session.signOut() } }
            }
            Button("Use Music on This Mac Instead…") {
                app.local.addFolders()
                if app.localOn { app.workspace = .library; Task { await app.localReady() } }
            }
            .buttonStyle(.link)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The window once signed in: a toolbar, the workspace, the status bar.
struct MainView: View {
    @Environment(AppModel.self) private var app
    @State private var keyMonitor: Any?

    var body: some View {
        VStack(spacing: 0) {
            switch app.workspace {
            case .mix where app.performance: PerformanceView()
            case .mix: MixView()
            case .set: SetView()
            case .autopilot: AutopilotView()
            case .prep: PrepView()
            case .library: LibraryManagerView()
            }
            StatusBar()
        }
        .toolbar { MainToolbar() }
        .sheet(isPresented: Bindable(app).buildingSet) { BuildSetSheet() }
        .navigationTitle(app.setModel.fileURL == nil && app.setModel.isEmpty ? "Marquee DJ" : app.setModel.file.name)
        .onAppear {
            // Deck keys work wherever keyboard focus is, except while typing in a text field.
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in handleKey(e) ? nil : e }
        }
        .onDisappear { if let m = keyMonitor { NSEvent.removeMonitor(m) }; keyMonitor = nil }
        .overlay {
            if !app.shownTips && app.workspace == .mix && !app.decks.contains(where: \.playing) { TipsOverlay() }
        }
    }

    /// Space pauses or plays the whole mix. Deck shortcuts: A: Z play, X cue, C sync, 1–4 hot cues; B: M play, N cue, B sync, 7–0 hot
    /// cues; ← → nudge deck A (with ⇧ deck B); Tab, in Mix, makes the browser bigger.
    private func handleKey(_ e: NSEvent) -> Bool {
        guard case .ready = app.phase, e.window?.attachedSheet == nil, e.window?.isKeyWindow == true else { return false }
        if e.window?.firstResponder is NSText { return false }
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        guard mods.isEmpty else { return false }
        let shift = e.modifierFlags.contains(.shift)
        let a = app.decks[0], b = app.decks[1]
        switch e.keyCode {
        case 49:
            guard !shift, app.canPauseMix else { return false }
            app.toggleMixPause()
            return true
        case 123: (shift ? b : a).nudge(-1); return true
        case 124: (shift ? b : a).nudge(1); return true
        case 48:
            guard app.workspace == .mix, !shift else { return false }
            app.browserLarge.toggle()
            return true
        case 53:
            guard app.performance else { return false }
            app.performance = false
            return true
        default: break
        }
        switch e.charactersIgnoringModifiers?.lowercased() ?? "" {
        case "z": a.togglePlay()
        case "x": a.cueButton()
        case "c": a.syncOn ? (a.syncOn = false) : a.sync()
        case "1": a.padPressed(1)
        case "2": a.padPressed(2)
        case "3": a.padPressed(3)
        case "4": a.padPressed(4)
        case "m": b.togglePlay()
        case "n": b.cueButton()
        case "b": b.syncOn ? (b.syncOn = false) : b.sync()
        case "7": b.padPressed(1)
        case "8": b.padPressed(2)
        case "9": b.padPressed(3)
        case "0": b.padPressed(4)
        default: return false
        }
        return true
    }
}

struct MainToolbar: ToolbarContent {
    @Environment(AppModel.self) private var app

    var body: some ToolbarContent {
        @Bindable var app = app
        ToolbarItem(placement: .navigation) {
            Picker("Workspace", selection: $app.workspace) {
                ForEach(Workspace.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("Mix ⌘1 · Set ⌘2 · Autopilot ⌘3 · Prep ⌘5 · Library ⌘6")
        }
        ToolbarItem(placement: .navigation) {
            Button { app.performance.toggle() } label: {
                Label("Performance layout", systemImage: app.performance ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            .help(app.performance ? "Leave the performance layout (Esc)" : "Performance layout: full screen, big waveforms and decks (⇧⌘P)")
        }
        ToolbarItem(placement: .principal) {
            HStack(spacing: 6) {
                Button { app.toggleMixPause() } label: {
                    Label(app.mixPaused ? "Play" : "Pause", systemImage: app.mixPaused ? "play.fill" : "pause.fill")
                        .labelStyle(.iconOnly)
                        .frame(width: 18)
                }
                .disabled(!app.canPauseMix)
                .midi(.pauseMix)
                .help(app.mixPaused ? "Play the mix again (Space)" : "Pause the whole mix: both decks, a transition and Autopilot (Space)")
                if app.mixPaused {
                    Text("Paused").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.gold)
                        .padding(.trailing, 6)
                }
                LiveBPM(deck: app.liveDeck)
                    .font(.system(size: 15, weight: .semibold).monospacedDigit())
                Text("BPM").font(.caption2).foregroundStyle(Theme.muted)
            }
            .help("The tempo of the deck playing")
        }
        ToolbarItem(placement: .primaryAction) {
            Picker("AI", selection: $app.aiMode) {
                ForEach(AIMode.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            .tint(Theme.gold)
            .help("AI: off, suggestions and transitions on request (Assist), or the AI DJs (Autopilot)")
        }
        ToolbarItem(placement: .primaryAction) { SetsMenu() }
        ToolbarItem(placement: .primaryAction) {
            Button { app.toggleRecording() } label: {
                if let s = app.recordingStarted, let p = app.pausedSince {
                    Label(formatTime(max(0, p.timeIntervalSince(s))), systemImage: "pause.circle.fill").foregroundStyle(Theme.red)
                } else if let s = app.recordingStarted {
                    TimelineView(.periodic(from: .now, by: 1)) { tl in
                        Label(formatTime(tl.date.timeIntervalSince(s)), systemImage: "record.circle.fill").foregroundStyle(Theme.red)
                    }
                } else {
                    Label("Record", systemImage: "record.circle")
                }
            }
            .help("Record the mix (\(app.recordingFormat.rawValue.uppercased())) with a tracklist")
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button("The Mac's default output") { app.choose(output: nil) }
                Divider()
                ForEach(app.outputs) { d in
                    Button {
                        app.choose(output: d)
                    } label: {
                        Text(d.name + (d.hasCueOutputs ? " · headphone cue on 3–4" : "") + (d.isDelayed ? " · delayed" : ""))
                        if d.id == app.output?.id { Image(systemName: "checkmark") }
                    }
                }
            } label: {
                Label(app.output?.name ?? "Output", systemImage: app.output?.transport == .airPlay ? "airplayaudio" : "hifispeaker")
                    .foregroundStyle(app.output?.isDelayed == true ? .yellow : .primary)
            }
            .help(app.output.map { "\($0.name)\($0.isDelayed ? ": adds delay, fine for listening and Autopilot, not for mixing by ear" : "")" } ?? "Output")
        }
        ToolbarItem(placement: .primaryAction) {
            HStack(spacing: 4) {
                Circle().fill(app.cpu > 0.8 || app.dropouts > 0 ? Theme.red : (app.cpu > 0.5 ? .yellow : .green)).frame(width: 7, height: 7)
                Text("\(Int(app.cpu * 100))%").font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
            }
            .help("Audio load\(app.dropouts > 0 ? "; \(app.dropouts) dropouts" : "")")
        }
    }
}

/// Messages and progress, never over the decks.
struct StatusBar: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 10) {
            if let m = app.messages.last {
                Text(m).lineLimit(1).truncationMode(.tail)
                Button { app.dismissMessage() } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
            } else if app.aiMode == .autopilot, !app.autopilot.status.isEmpty {
                Label(app.autopilot.status, systemImage: "sparkles").foregroundStyle(Theme.gold).lineLimit(1)
            }
            Spacer()
            if app.localOn {
                let lib = app.local
                if lib.scanning {
                    Label(lib.scanFound == 0 ? "Looking for music on this Mac…" : "Reading \(lib.scanRead) of \(lib.scanFound) files", systemImage: "folder.badge.gearshape")
                } else if lib.pendingCount > 0 {
                    Label("This Mac: \(lib.analysedCount) of \(lib.analysedCount + lib.pendingCount) analysed\(lib.isPaused ? ", paused" : lib.analysing.isEmpty ? "" : ", analysing")",
                          systemImage: "waveform.badge.magnifyingglass")
                        .help("The DJ analysis of the music on this Mac (Library ⌘6)")
                }
            }
            if app.serverReady, let s = app.status, s.analyzed < s.total {
                Label("\(s.analyzed) of \(s.total) analysed\(s.running == true ? ", analysing" : "")", systemImage: "waveform.badge.magnifyingglass")
                    .help(s.soundprintAvailable ? "The server's DJ analysis" : "Soundprint isn't running: tracks wait to be analysed")
            }
            if app.serverReady, let u = app.status?.unsupported, u > 0 {
                Label("\(u) unsupported", systemImage: "nosign").help("Tracks in formats the app can't play (never converted)")
            }
            if let o = app.output, o.isDelayed {
                Label("\(o.name) delay", systemImage: "exclamationmark.triangle").foregroundStyle(.yellow)
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(Theme.muted)
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(Theme.panel)
    }
}

/// Mix: overview, parallel waveforms, decks and mixer, browser (plan 4.8).
struct MixView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        GeometryReader { geo in
            let small = geo.size.width < 1360 || geo.size.height < 820
            let four = app.decks.count > 2
            VStack(spacing: 6) {
                if !(small && app.browserLarge) {
                    VStack(spacing: 3) {
                        ForEach(app.decks, id: \.index) { d in OverviewWaveform(deck: d).frame(height: small ? 18 : 24) }
                    }
                }
                VStack(spacing: 2) {
                    ForEach(app.decks, id: \.index) { d in ZoomedWaveform(deck: d) }
                }
                .frame(height: (app.browserLarge ? (small ? 96 : 140) : (small ? 120 : 190)) * (four ? 1.4 : 1))
                if !app.browserLarge {
                    HStack(alignment: .top, spacing: 6) {
                        // Four decks: A over C on the left, B over D on the right.
                        VStack(spacing: 6) {
                            DeckPanel(deck: app.decks[0], compact: small || four)
                            if four { DeckPanel(deck: app.decks[2], compact: true) }
                        }
                        MixerPanel(compact: small || four)
                        VStack(spacing: 6) {
                            DeckPanel(deck: app.decks[1], compact: small || four)
                            if four { DeckPanel(deck: app.decks[3], compact: true) }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                BrowserView()
                    .frame(minHeight: 160)
            }
            .padding(6)
        }
    }
}

/// The performance layout (DJ-5): for playing out, full screen. The waveforms take the top half
/// in high contrast; the decks and mixer sit below at full size; the browser comes up from the
/// bottom while Tab holds it open. Esc (or ⇧⌘P) leaves it.
struct PerformanceView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        GeometryReader { geo in
            let four = app.decks.count > 2
            let browser = app.browserLarge
            VStack(spacing: 6) {
                VStack(spacing: 3) {
                    ForEach(app.decks, id: \.index) { d in OverviewWaveform(deck: d).frame(height: four ? 22 : 30) }
                }
                // The waveforms take whatever the decks leave (the browser gets the rest when it's up).
                VStack(spacing: 3) {
                    ForEach(app.decks, id: \.index) { d in ZoomedWaveform(deck: d, highContrast: true) }
                }
                .frame(minHeight: geo.size.height * (browser ? 0.26 : 0.36), maxHeight: browser ? geo.size.height * 0.26 : .infinity)
                if !browser {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(spacing: 6) {
                            DeckPanel(deck: app.decks[0], compact: four, large: !four)
                            if four { DeckPanel(deck: app.decks[2], compact: true) }
                        }
                        MixerPanel(compact: four)
                        VStack(spacing: 6) {
                            DeckPanel(deck: app.decks[1], compact: four, large: !four)
                            if four { DeckPanel(deck: app.decks[3], compact: true) }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 14) {
                        Label("Tab: browser", systemImage: "list.bullet")
                        Label("Space: pause the mix", systemImage: "pause")
                        Label("Esc: leave the performance layout", systemImage: "escape")
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted)
                } else {
                    BrowserView()
                }
            }
            .padding(8)
        }
        .background(Color.black)
    }
}

/// One short overlay on first launch.
struct TipsOverlay: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Welcome to Marquee DJ").font(.title3.weight(.semibold))
            Label("Drag a track from the browser onto a deck, or double-click it.", systemImage: "square.and.arrow.down")
            Label("The waveforms show beats, bars, sections and your cues; the playhead is in the middle.", systemImage: "waveform")
            Label("AI in the toolbar: Assist suggests tracks and plans transitions (in gold); Autopilot DJs for you.", systemImage: "sparkles")
            Label("Sets (⌘2) are your own files: build, save, reopen and play them.", systemImage: "square.stack")
            Label("Right-click any control to map it to a MIDI controller. Help lists the keyboard shortcuts.", systemImage: "pianokeys")
            HStack { Spacer(); Button("Got it") { app.shownTips = true }.keyboardShortcut(.defaultAction) }
        }
        .padding(20)
        .frame(maxWidth: 520)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.panel2).shadow(radius: 20))
    }
}
