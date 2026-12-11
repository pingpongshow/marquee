import AppKit
import DJEngine
import SwiftUI

/// The music on this Mac (DJ-5): its folders, scanning and analysis, and every track with what
/// was found in it — what a Marquee server does for its library, done here.
struct LibraryManagerView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if app.localOn {
            HSplitView {
                LibrarySidePanel().frame(minWidth: 260, idealWidth: 290, maxWidth: 360)
                LocalTrackTable().frame(minWidth: 500)
            }
        } else {
            LocalLibraryIntro()
        }
    }
}

/// Before any folder is added: what the library on this Mac is.
struct LocalLibraryIntro: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "desktopcomputer").font(.system(size: 42)).foregroundStyle(Theme.gold)
            Text("Music on this Mac").font(.title2.weight(.semibold))
            Text("Add folders with your music and Marquee DJ finds every track in them, reads their tags and artwork, and analyses each one here — tempo and beat grid, key, energy, sections, mix points and loudness — so suggestions, sets and Autopilot work with or without a Marquee server. New files are picked up as they arrive.")
                .multilineTextAlignment(.center).foregroundStyle(Theme.muted).frame(maxWidth: 520)
            Button("Add a Folder…") { app.local.addFolders(); if app.localOn { Task { await app.localReady() } } }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
            Text("MP3, AAC, ALAC, FLAC, WAV and AIFF. Files stay where they are; nothing is uploaded.").font(.caption).foregroundStyle(Theme.muted)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct LibrarySidePanel: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var lib = app.local
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                section("Folders") {
                    if lib.folders.isEmpty {
                        Text("No folders yet.").foregroundStyle(Theme.muted)
                    }
                    ForEach(lib.folders, id: \.self) { f in
                        HStack(alignment: .top) {
                            Image(systemName: FileManager.default.fileExists(atPath: f) ? "folder" : "exclamationmark.triangle")
                                .foregroundStyle(FileManager.default.fileExists(atPath: f) ? Theme.muted : .yellow)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(URL(fileURLWithPath: f).lastPathComponent).lineLimit(1)
                                Text(f).font(.caption).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f)]) } label: { Image(systemName: "magnifyingglass") }
                                .buttonStyle(.borderless).help("Show in Finder")
                            Button { lib.remove(folder: f) } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless).help("Take this folder out of the library (the files stay)")
                        }
                        .help(f)
                    }
                    HStack {
                        Button("Add Folder…") { lib.addFolders() }
                        Button("Scan Again") { lib.rescan() }.disabled(lib.scanning || lib.folders.isEmpty)
                    }
                    if lib.scanning {
                        ProgressView(value: Double(lib.scanRead), total: Double(max(1, lib.scanFound))) {
                            Text(lib.scanFound == 0 ? "Looking for music…" : "Reading \(lib.scanRead) of \(lib.scanFound) files").font(.caption)
                        }
                    } else if let d = lib.lastScan {
                        Text("Scanned \(d.formatted(date: .omitted, time: .shortened)); new files are picked up as they arrive.")
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                }
                section("Analysis") {
                    let total = lib.tracks.filter(\.canPlay).count
                    let done = lib.analysedCount
                    ProgressView(value: Double(done), total: Double(max(1, total))) {
                        Text("\(done) of \(total) tracks analysed").font(.caption)
                    }
                    if !lib.analysing.isEmpty {
                        let names = lib.analysing.compactMap { lib.track($0)?.title }.sorted()
                        Text("Analysing \(names.joined(separator: ", "))").font(.caption).foregroundStyle(Theme.muted).lineLimit(2)
                    }
                    HStack {
                        if lib.pendingCount > 0 {
                            Button(lib.isPaused ? "Resume" : "Pause") { lib.isPaused ? lib.resume() : lib.pause() }
                        }
                        if lib.failedCount > 0 {
                            Button("Try Failed Again") { lib.reanalyse(lib.tracks.filter { $0.status == .failed && $0.playable }.map(\.id)) }
                        }
                    }
                    Toggle("Analyse every track", isOn: $lib.analyseAll)
                        .help("Off: only tracks loaded on a deck, added to a set or lined up by Autopilot are analysed")
                    Stepper("\(lib.workers) at a time", value: $lib.workers, in: 1...4)
                        .help("More is quicker, and leaves less of the Mac for everything else")
                    Text("Each track is analysed once, here, in a second or two: its tempo and beat grid, key, energy, sections, mix points, loudness and sound.")
                        .font(.caption).foregroundStyle(Theme.muted)
                }
                if !lib.missing.isEmpty {
                    section("Missing files") {
                        Text("\(lib.missing.count) tracks' files are gone (moved out of the library's folders, renamed elsewhere or deleted). Their cues are kept in case they come back.")
                            .font(.caption).foregroundStyle(Theme.muted)
                        Button("Remove Missing Tracks") { lib.forgetMissing() }
                    }
                }
                section("Library") {
                    LabeledContent("Tracks", value: "\(lib.tracks.count)")
                    if lib.failedCount > 0 { LabeledContent("Couldn't analyse", value: "\(lib.failedCount)") }
                    let unplayable = lib.tracks.filter { !$0.playable }.count
                    if unplayable > 0 { LabeledContent("Formats the app can't play", value: "\(unplayable)") }
                    if !lib.excluded.isEmpty {
                        Button("Include \(lib.excluded.count) Removed Files Again") { lib.includeExcluded() }
                    }
                    Button("Stop Using Music on This Mac…") { confirmStop() }
                        .disabled(!app.serverReady)
                        .help(app.serverReady ? "The library is kept; turn it on again in Settings → Library" : "Without a Marquee server the app needs this library")
                }
            }
            .padding(14)
        }
        .background(Theme.panel)
    }

    private func confirmStop() {
        let a = NSAlert()
        a.messageText = "Stop using the music on this Mac?"
        a.informativeText = "The library, its analysis and your cues are kept, so turning it on again later (Settings → Library) needs no new scan. Decks playing tracks from this Mac keep playing."
        a.addButton(withTitle: "Stop Using")
        a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn {
            app.local.enabled = false
            if app.library.source == .mac { app.library.source = .library }
            Task { await app.loadGenres() }
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
            content()
        }
    }
}

private enum TrackFilter: String, CaseIterable, Identifiable {
    case all, waiting, failed, missing, unplayable
    var id: String { rawValue }
    var name: String {
        switch self {
        case .all: "All tracks"
        case .waiting: "Not analysed yet"
        case .failed: "Couldn't analyse"
        case .missing: "Missing files"
        case .unplayable: "Can't play"
        }
    }
}

/// Every track on this Mac, with its analysis.
private struct LocalTrackTable: View {
    @Environment(AppModel.self) private var app
    @State private var filter: TrackFilter = .all
    @State private var search = ""
    @State private var selection = Set<Int64>()
    @State private var order = [KeyPathComparator(\Row.added, order: .reverse)]

    struct Row: Identifiable {
        let t: LocalTrack
        let level: Int?
        let analysing: Bool
        var id: Int64 { t.id }
        var title: String { t.title }
        var artist: String { t.artist }
        var album: String { t.album }
        var genre: String { t.genres.joined(separator: ", ") }
        var bpm: Double { t.bpm ?? 0 }
        var key: String { t.camelot ?? "" }
        var energy: Int { level ?? 0 }
        var gain: Double { t.gainDb ?? -99 }
        var format: String { t.format }
        var added: Date { t.added }
        var duration: Int64 { t.durationMs }
        var state: String {
            if t.missing { return "Missing" }
            if !t.playable { return "Can't play \(t.format)" }
            if analysing { return "Analysing…" }
            switch t.status {
            case .ready: return t.version == DJAnalyzer.version ? "Analysed" : "Waiting (new analysis)"
            case .pending: return "Waiting"
            case .failed: return "Failed: \(t.error ?? "")"
            }
        }
    }

    private var rows: [Row] {
        let lib = app.local
        _ = lib.revision
        let text = search.trimmingCharacters(in: .whitespaces)
        return lib.tracks.filter { t in
            switch filter {
            case .all: break
            case .waiting: if !(t.canPlay && (t.status == .pending || t.version != DJAnalyzer.version) && t.status != .failed) { return false }
            case .failed: if t.status != .failed || !t.playable { return false }
            case .missing: if !t.missing { return false }
            case .unplayable: if t.playable { return false }
            }
            return text.isEmpty || [t.title, t.artist, t.album, t.path].contains { $0.localizedCaseInsensitiveContains(text) }
        }
        .map { t in Row(t: t, level: t.rawEnergy.map { max(1, min(10, Int((lib.level($0) * 10).rounded(.up)))) }, analysing: lib.analysing.contains(t.id)) }
        .sorted(using: order)
    }

    var body: some View {
        let rows = rows
        VStack(spacing: 0) {
            HStack {
                Picker("Show", selection: $filter) { ForEach(TrackFilter.allCases) { Text($0.name).tag($0) } }
                    .labelsHidden().frame(width: 170)
                TextField("Search title, artist, album or path", text: $search).textFieldStyle(.roundedBorder)
                Text("\(rows.count) tracks").foregroundStyle(Theme.muted).font(.caption).monospacedDigit()
            }
            .padding(8)
            Table(rows, selection: $selection, sortOrder: $order) {
                Group {
                    TableColumn("Title", value: \Row.title) { r in Text(r.title).lineLimit(1).foregroundStyle(r.t.canPlay ? .primary : Theme.muted) }
                    TableColumn("Artist", value: \Row.artist) { r in Text(r.artist).lineLimit(1) }
                    TableColumn("Album", value: \Row.album) { r in Text(r.album).lineLimit(1) }
                    TableColumn("Genre", value: \Row.genre) { r in Text(r.genre).lineLimit(1) }
                }
                TableColumn("BPM", value: \Row.bpm) { r in Text(r.t.bpm.map { String(format: "%.1f", $0) } ?? "—").monospacedDigit() }.width(50)
                TableColumn("Key", value: \Row.key) { r in
                    Text(r.key.isEmpty ? "—" : r.key).foregroundStyle(r.key.isEmpty ? Theme.muted : Theme.key(r.key)).monospacedDigit()
                }.width(36)
                TableColumn("Energy", value: \Row.energy) { r in Text(r.level.map(String.init) ?? "—").monospacedDigit() }.width(46)
                TableColumn("Gain", value: \Row.gain) { r in Text(r.t.gainDb.map { String(format: "%+.1f dB", $0) } ?? "—").monospacedDigit() }.width(62)
                TableColumn("Length", value: \Row.duration) { r in Text(formatTime(Double(r.duration) / 1000)).monospacedDigit() }.width(48)
                TableColumn("Format", value: \Row.format) { r in Text(r.format) }.width(48)
                TableColumn("Status", value: \Row.state) { r in
                    Text(r.state).lineLimit(1).foregroundStyle(r.t.status == .failed || r.t.missing ? .yellow : r.analysing ? Theme.gold : Theme.muted)
                        .help(r.t.error ?? r.t.path)
                }
                TableColumn("Added", value: \Row.added) { r in Text(r.added.formatted(date: .abbreviated, time: .omitted)) }.width(90)
            }
            .contextMenu(forSelectionType: Int64.self) { ids in
                menu(Array(ids))
            } primaryAction: { ids in
                if let id = ids.first, let t = app.local.track(id), t.canPlay { app.load(app.local.djTrack(t)) }
            }
        }
    }

    @ViewBuilder
    private func menu(_ ids: [Int64]) -> some View {
        let tracks = ids.compactMap { app.local.track($0) }
        if tracks.count == 1, let t = tracks.first, t.canPlay {
            ForEach(app.decks, id: \.index) { d in
                Button("Load on Deck \(d.name)") { app.load(app.local.djTrack(t), preferring: d) }
            }
            Divider()
        }
        if tracks.contains(where: \.canPlay) {
            Button("Add to Set") { app.setModel.add(tracks.filter(\.canPlay).map(app.local.djTrack)) }
            Button(tracks.count == 1 ? "Analyse Again" : "Analyse These Again") { app.local.reanalyse(tracks.filter(\.canPlay).map(\.id)) }
        }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(tracks.map(\.url)) }
        Divider()
        Button(tracks.count == 1 ? "Remove from Library" : "Remove \(tracks.count) Tracks from Library") { app.local.forget(tracks.map(\.id), exclude: true) }
            .help("The files stay where they are, and later scans leave them out")
    }
}
