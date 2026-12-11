import DJEngine
import MarqueeKit
import SwiftUI

/// Settings: audio, decks, waveforms, AI, recording, storage, MIDI, account.
struct SettingsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        TabView {
            AudioSettings().tabItem { Label("Audio", systemImage: "hifispeaker") }
            DeckSettings().tabItem { Label("Decks", systemImage: "dial.medium") }
            StorageSettings().tabItem { Label("Storage", systemImage: "internaldrive") }
            StemSettings().tabItem { Label("Stems", systemImage: "square.3.layers.3d") }
            MIDISettings().tabItem { Label("MIDI", systemImage: "pianokeys") }
            LibrarySettings().tabItem { Label("Library", systemImage: "desktopcomputer") }
            AccountSettings().tabItem { Label("Marquee", systemImage: "server.rack") }
        }
        .frame(width: 520, height: 400)
        .preferredColorScheme(.dark)
    }
}

private struct AudioSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        Form {
            Picker("Output", selection: Binding(get: { app.output?.uid ?? "" }, set: { uid in app.choose(output: app.outputs.first { $0.uid == uid }) })) {
                ForEach(app.outputs) { d in Text(d.name).tag(d.uid) }
            }
            if let o = app.output {
                LabeledContent("Channels", value: "\(o.channels)")
                LabeledContent("Headphone cue", value: o.hasCueOutputs ? "On outputs 3–4" : "Needs an output with four channels")
                if o.isDelayed {
                    Text("\(o.name) adds delay. That's fine for Autopilot and listening; for mixing by ear use a wired output or an audio interface.")
                        .font(.caption).foregroundStyle(.yellow)
                }
            }
            Toggle("Sharp crossfader (for cuts and scratching)", isOn: $app.crossfaderSharp)
            Picker("Recording format", selection: $app.recordingFormat) {
                Text("WAV (lossless)").tag(MixEngine.RecordingFormat.wav)
                Text("FLAC (lossless, smaller)").tag(MixEngine.RecordingFormat.flac)
                Text("AAC 256 kbps").tag(MixEngine.RecordingFormat.aac)
            }
            Text("Recordings are saved beside the open set, or in Music → Marquee DJ Recordings, with a tracklist.")
                .font(.caption).foregroundStyle(Theme.muted)
        }
        .formStyle(.grouped)
    }
}

private struct DeckSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        Form {
            Picker("Decks", selection: $app.deckCount) {
                Text("Two").tag(2)
                Text("Four").tag(4)
            }
            .pickerStyle(.segmented)
            Text("With four, decks C and D sit under A and B, on neither side of the crossfader until you put them on one. Autopilot mixes on A and B; C and D stay yours, to play over the top.")
                .font(.caption).foregroundStyle(Theme.muted)
            Picker("Autopilot mix style", selection: $app.mixStyle) {
                ForEach(MixStyle.allCases) { Text($0.name).tag($0) }
            }
            Text(app.mixStyle.explanation).font(.caption).foregroundStyle(Theme.muted)
            Toggle("Autopilot can shift a track's key a semitone to mix in key", isOn: $app.keyShifting)
            Text("Many more tracks then mix in key. The tempo stays the same; the track sounds a semitone higher or lower.")
                .font(.caption).foregroundStyle(Theme.muted)
            Toggle("Quantise: play, cues and loops land on the beat", isOn: $app.quantize)
            Toggle("Synced starts wait for the next bar (not just the beat)", isOn: $app.quantizeBars)
            Picker("Waveform colours", selection: $app.waveformStyle) {
                ForEach(WaveformStyle.allCases, id: \.self) { Text($0.name).tag($0) }
            }
            LabeledContent("Waveform zoom") {
                Slider(value: $app.waveformZoom, in: 4...30) { Text("Zoom") } minimumValueLabel: { Text("Close") } maximumValueLabel: { Text("Wide") }
            }
            Toggle("Larger text in the browser", isOn: $app.largerText)
            Button("Show the welcome tips again") { app.shownTips = false }
        }
        .formStyle(.grouped)
    }
}

private struct StorageSettings: View {
    @State private var used = 0
    @State private var limit = TrackCache.shared.limitGB

    var body: some View {
        Form {
            LabeledContent("Downloaded tracks", value: ByteCountFormatter.string(fromByteCount: Int64(used), countStyle: .file))
            Picker("Keep up to", selection: $limit) {
                ForEach([5.0, 10, 20, 50, 100], id: \.self) { Text("\(Int($0)) GB").tag($0) }
            }
            .onChange(of: limit) { _, v in TrackCache.shared.limitGB = v; TrackCache.shared.trim(); used = TrackCache.shared.usedBytes }
            Text("Tracks are downloaded byte for byte from your server and kept here so they load instantly; the oldest go first. Your library is never changed.")
                .font(.caption).foregroundStyle(Theme.muted)
            Button("Remove all downloaded tracks") { TrackCache.shared.clear(); used = TrackCache.shared.usedBytes }
        }
        .formStyle(.grouped)
        .onAppear { used = TrackCache.shared.usedBytes }
    }
}

/// Stems (DJ-10): separated on this Mac for what's about to play, and how long they're kept.
private struct StemSettings: View {
    @Environment(AppModel.self) private var app
    @State private var used = 0

    var body: some View {
        @Bindable var stems = app.stems
        Form {
            Toggle("Separate stems on this Mac", isOn: $stems.enabled).disabled(!stems.available)
            if !stems.available {
                Text("This copy of the app was built without the stems model.").font(.caption).foregroundStyle(.yellow)
            }
            Text("Each track on a deck, and those Autopilot lines up, is split into vocals, melody, bass and drums on this Mac's graphics chip, about 30 times faster than it plays. Nothing is sent to the server or added to your library.")
                .font(.caption).foregroundStyle(Theme.muted)
            Picker("Keep stems", selection: $stems.keep) {
                ForEach(StemsModel.Keep.allCases) { Text($0.name).tag($0) }
            }
            if stems.keep == .folder {
                LabeledContent("Folder") {
                    HStack {
                        Text(stems.folder?.path ?? "None chosen").lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.muted)
                        Button("Choose…") { choose() }
                    }
                }
                Picker("Use up to", selection: $stems.folderLimitGB) {
                    ForEach([5.0, 10, 20, 50, 100, 200], id: \.self) { Text("\(Int($0)) GB").tag($0) }
                }
            }
            Text(caption).font(.caption).foregroundStyle(Theme.muted)
            if stems.keep != .memory {
                LabeledContent("Stems on disk", value: ByteCountFormatter.string(fromByteCount: Int64(used), countStyle: .file))
            }
            if let s = stems.lastSpeed {
                LabeledContent("Last track separated", value: String(format: "%.0f× faster than it plays", s))
            }
        }
        .formStyle(.grouped)
        .onAppear { used = stems.diskUse() }
        .onChange(of: stems.keep) { _, _ in used = stems.diskUse() }
    }

    private var caption: String {
        switch app.stems.keep {
        case .memory: "Stems are held in memory only while a track is on a deck or lined up next, and made again if it comes back."
        case .untilQuit: "Stems are kept on this Mac (about 70 MB a track, as FLAC) so a track that comes back loads them at once, and removed when Marquee DJ quits."
        case .folder: "Stems are kept in this folder as FLAC (about 70 MB a track), one folder per track, so a set you play again has them at once. The longest unused go first when it's full."
        }
    }

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Keep Stems Here"
        if p.runModal() == .OK, let u = p.url { app.stems.folder = u; used = app.stems.diskUse() }
    }
}

private struct MIDISettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var midi = app.midi
        Form {
            Section("Controllers") {
                if app.midi.sources.isEmpty {
                    Text("No MIDI controllers connected.").foregroundStyle(Theme.muted)
                }
                ForEach(app.midi.sources, id: \.self) { Text($0) }
                if let m = app.midi.lastMessage { LabeledContent("Last control moved", value: m) }
            }
            Section("Built-in mapping") {
                if let p = app.midi.preset {
                    Toggle("Use the built-in mapping for the \(p.name)", isOn: $midi.usePresets)
                    Text("Transport, hot cues, loops, beat jump, jog wheels (touch the top to scratch), tempo, mixer, browse and load, with the button lights. Anything you map yourself below wins.")
                        .font(.caption).foregroundStyle(Theme.muted)
                } else {
                    Text("Built in: " + ControllerPreset.all.map(\.name).joined(separator: ", ") + ". Plug one in and it's mapped; any other controller can be mapped below.")
                        .font(.caption).foregroundStyle(Theme.muted)
                }
                Toggle("Reverse tempo faders", isOn: $midi.reversePitch)
                    .help("If moving a tempo fader on the controller changes the tempo the wrong way")
                LabeledContent("Scratch sensitivity") {
                    Slider(value: $midi.jogSensitivity, in: 0.25...3) { Text("Scratch") } minimumValueLabel: { Text("Less") } maximumValueLabel: { Text("More") }
                }
            }
            Section("Mappings") {
                if app.midi.mappings.isEmpty {
                    Text("Right-click any control in the window and choose Learn MIDI, then move the control on your controller.")
                        .foregroundStyle(Theme.muted)
                }
                ForEach(app.midi.mappings.sorted { $0.value.name < $1.value.name }, id: \.key) { key, action in
                    HStack {
                        Text(action.name)
                        Spacer()
                        Text(key).foregroundStyle(Theme.muted).monospaced()
                        Button { app.midi.forget(action) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// The music on this Mac: its folders and analysis (the Library workspace has the rest).
private struct LibrarySettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var lib = app.local
        Form {
            Toggle("Use music on this Mac", isOn: Binding(get: { lib.enabled }, set: { on in
                if on { app.useLocalLibrary() } else if app.serverReady { lib.enabled = false; if app.library.source == .mac { app.library.source = .library } }
            }))
            .disabled(lib.enabled && !app.serverReady)
            .help(lib.enabled && !app.serverReady ? "Without a Marquee server the app needs this library" : "")
            if lib.enabled {
                Section("Folders") {
                    ForEach(lib.folders, id: \.self) { f in
                        HStack {
                            Text(f).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button { lib.remove(folder: f) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                        }
                    }
                    HStack {
                        Button("Add Folder…") { lib.addFolders() }
                        Button("Scan Again") { lib.rescan() }.disabled(lib.scanning)
                    }
                }
                Section("Analysis") {
                    LabeledContent("Analysed", value: "\(lib.analysedCount) of \(lib.tracks.filter(\.canPlay).count) tracks")
                    Toggle("Analyse every track", isOn: $lib.analyseAll)
                    Stepper("\(lib.workers) at a time", value: $lib.workers, in: 1...4)
                }
                Button("Open the Library…") { app.workspace = .library }
            }
        }
        .formStyle(.grouped)
    }
}

/// The Marquee server: signed in to one, or connecting to one (the app works without).
private struct AccountSettings: View {
    @Environment(AppModel.self) private var app
    @State private var connecting = false

    var body: some View {
        Form {
            if app.session.state == .signedIn {
                LabeledContent("Server", value: app.session.server?.name ?? "—")
                LabeledContent("Signed in as", value: app.session.me?.username ?? "—")
                if let why = app.serverBlockedReason {
                    Text(why).foregroundStyle(.yellow)
                } else if let s = app.status {
                    LabeledContent("DJ analysis", value: "\(s.analyzed) of \(s.total) tracks")
                    if let u = s.unsupported, u > 0 { LabeledContent("Unsupported formats", value: "\(u) (flagged, never converted)") }
                    LabeledContent("AI requests", value: s.aiAvailable ? "Available" : "Off on the server")
                } else if let e = app.statusError {
                    Text(e).foregroundStyle(.yellow)
                }
                HStack {
                    Button("Sign out") { Task { await app.session.signOut() } }
                    Button("Other server") { app.session.forgetServer() }
                }
            } else {
                Text("Not connected to a Marquee server. The app plays the music on this Mac; with a server, its library, playlists, analysis and AI join in.")
                    .foregroundStyle(Theme.muted)
                Button(app.session.server == nil ? "Connect to a Marquee Server…" : "Sign In to \(app.session.server?.name ?? "Marquee")…") { connecting = true }
            }
            LabeledContent("Requests in words", value: app.aiAvailable ? (app.serverReady && app.status?.aiAvailable == true ? "The server's AI" : "Apple Intelligence on this Mac") : "Not available")
        }
        .formStyle(.grouped)
        .sheet(isPresented: $connecting) { SignInView(inSheet: true).frame(width: 480, height: 560) }
    }
}

/// Keyboard shortcuts, from Help.
struct ShortcutsView: View {
    @Environment(\.dismiss) private var dismiss
    private let rows: [(String, String)] = [
        ("Pause / play the whole mix", "Space"),
        ("Deck A play / cue / sync", "Z  X  C"),
        ("Deck B play / cue / sync", "M  N  B"),
        ("Deck A hot cues 1–4", "1 2 3 4"),
        ("Deck B hot cues 1–4", "7 8 9 0"),
        ("Nudge deck A (deck B with ⇧)", "← →"),
        ("Bigger browser (in the performance layout: show it)", "Tab"),
        ("Mix / Set / Autopilot", "⌘1  ⌘2  ⌘3"),
        ("Track prep", "⌘5"),
        ("Two or four decks", "⌘4"),
        ("Performance layout (Esc leaves it)", "⇧⌘P"),
        ("New, open, save set", "⌘N  ⌘O  ⌘S"),
        ("Record", "⌘R"),
        ("AI off / Assist / Autopilot", "⌥⌘0  ⌥⌘1  ⌥⌘2"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Keyboard shortcuts").font(.title2.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                ForEach(rows, id: \.0) { r in
                    GridRow {
                        Text(r.0)
                        Text(r.1).monospaced().foregroundStyle(Theme.gold)
                    }
                }
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(22)
        .frame(width: 440)
    }
}
