import DJEngine
import MarqueeAPI
import MarqueeKit
import SwiftUI

extension DJTrack: @retroactive Identifiable {}

/// Sources on the left (library, history, Marquee playlists, crates); the track list with only
/// title, artist, BPM, key, energy, length and a flag column; suggestions on the right, in gold.
struct BrowserView: View {
    @Environment(AppModel.self) private var app
    var showSuggestions = true

    var body: some View {
        HStack(spacing: 0) {
            SourceList().frame(width: 190)
            Divider()
            TrackTable()
            if showSuggestions && app.aiMode != .off {
                Divider()
                SuggestionsPanel().frame(width: 290)
            }
        }
        .panel()
    }
}

struct SourceList: View {
    @Environment(AppModel.self) private var app
    @State private var newCrate = ""
    @State private var renaming: UUID?
    /// The smart crate being edited (a new one: a crate with no id in the list yet).
    @State private var editing: Crate?

    var body: some View {
        @Bindable var lib = app.library
        List(selection: Binding(get: { lib.source }, set: { if let s = $0 { lib.cameFromPerson = true; lib.source = s } })) {
            Section("Library") {
                if app.serverReady {
                    Label(app.localOn ? (app.session.server?.name ?? "Marquee") : "All music", systemImage: "server.rack").tag(LibrarySource.library)
                        .help("The music on your Marquee server")
                }
                if app.localOn {
                    Label("This Mac", systemImage: "desktopcomputer")
                        .help("The music in your folders on this Mac (Settings → Library)")
                        .badge(app.local.pendingCount > 0 && !app.local.isPaused ? Text("\(app.local.pendingCount)") : nil)
                        .tag(LibrarySource.mac)
                }
                Label("Played this session", systemImage: "clock").tag(LibrarySource.history)
            }
            if !lib.playlists.isEmpty {
                Section("Marquee playlists") {
                    ForEach(lib.playlists, id: \.id) { p in
                        Label(p.title, systemImage: "music.note.list").lineLimit(1).tag(LibrarySource.playlist(p.id, p.title))
                    }
                }
            }
            Section("Crates") {
                ForEach(lib.serverCrates) { c in
                    Label(c.name, systemImage: c.isSmart ? "gearshape.2" : "shippingbox").lineLimit(1).tag(LibrarySource.crate(c.id))
                        .help((c.rules?.summary ?? "") + (c.isSmart && app.localOn && app.serverReady ? (c.onMac == true ? " (this Mac)" : " (Marquee)") : ""))
                        .dropDestination(for: String.self) { items, _ in
                            guard !c.isSmart else { return false }
                            let ids = items.compactMap { $0.hasPrefix(AppModel.dragPrefix) ? Int64($0.dropFirst(AppModel.dragPrefix.count)) : nil }
                            lib.add(ids, to: c.id)
                            return !ids.isEmpty
                        }
                        .contextMenu {
                            if c.isSmart { Button("Edit rules…") { editing = c } }
                            Button("Delete crate") { lib.delete(c.id) }
                        }
                }
                HStack {
                    TextField("New crate", text: $newCrate).textFieldStyle(.plain).onSubmit(addCrate)
                    Button(action: addCrate) { Image(systemName: "plus") }.buttonStyle(.borderless).disabled(newCrate.isEmpty)
                        .help("A crate you fill by dragging tracks onto it")
                }
                Button { editing = Crate(name: "", trackIDs: [], rules: CrateRules()) } label: {
                    Label("New smart crate…", systemImage: "gearshape.2")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Theme.muted)
                .help("A crate that fills itself from rules: tempo, key, energy, genre, length")
            }
            if !app.setModel.recents.isEmpty {
                Section("Recent sets") {
                    ForEach(app.setModel.recents, id: \.self) { url in
                        Button { app.setModel.open(url); app.workspace = .set } label: {
                            Label(url.deletingPathExtension().lastPathComponent, systemImage: "square.stack").lineLimit(1)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .sheet(item: $editing) { c in SmartCrateEditor(crate: c) }
    }

    private func addCrate() {
        let c = app.library.newCrate(newCrate)
        newCrate = ""
        app.library.source = .crate(c.id)
    }
}

struct TrackTable: View {
    @Environment(AppModel.self) private var app
    @State private var editingSmart: Crate?

    var body: some View {
        @Bindable var lib = app.library
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
                TextField("Search title, artist or album", text: $lib.search).textFieldStyle(.plain)
                Toggle(isOn: $lib.compatibleOnly) { Text("Mixes with the playing track") }
                    .toggleStyle(.checkbox)
                    .help("Only tracks within 6 % tempo and in a compatible key")
                    .focusable(false)
                Picker("Sort", selection: $lib.sort) {
                    ForEach(TrackSort.allCases) { Text($0.name).tag($0) }
                }
                .labelsHidden()
                .frame(width: 100)
                Button { lib.descending.toggle() } label: { Image(systemName: lib.descending ? "arrow.down" : "arrow.up") }
                    .buttonStyle(.borderless)
                if lib.filling {
                    ProgressView().controlSize(.mini)
                    Text("\(lib.tracks.count) of \(lib.total)").foregroundStyle(Theme.muted).font(.caption.monospacedDigit())
                        .help("Loading the rest of the list")
                } else {
                    Text("\(lib.total)").foregroundStyle(Theme.muted).font(.caption.monospacedDigit())
                }
            }
            .padding(8)
            if let c = lib.smartCrate, let rules = c.rules {
                HStack(spacing: 6) {
                    Image(systemName: "gearshape.2").foregroundStyle(Theme.muted)
                    Text(rules.summary).foregroundStyle(Theme.muted).lineLimit(1)
                    Spacer()
                    Button("Edit rules…") { editingSmart = c }.buttonStyle(.borderless)
                }
                .font(.system(size: 11))
                .padding(.horizontal, 8)
                .padding(.bottom, 6)
            }
            Divider()
            if let e = lib.error {
                ContentUnavailableView("Couldn't load the music", systemImage: "exclamationmark.triangle", description: Text(e))
            } else {
                table
            }
        }
        .font(.system(size: app.largerText ? 14 : 12))
        .sheet(item: $editingSmart) { c in SmartCrateEditor(crate: c) }
    }

    private var table: some View {
        @Bindable var lib = app.library
        let visible = lib.visibleTracks
        let lastID = visible.last?.id
        return ScrollViewReader { scroller in
        Table(of: DJTrack.self, selection: $lib.selection) {
            TableColumn("") { t in flag(t) }.width(22)
            TableColumn("Title") { t in
                Text(t.title).lineLimit(1).foregroundStyle(t.playable ? Color.primary : Theme.muted)
                    .onAppear { if t.id == lastID { Task { await app.library.loadMore() } } }
            }
            TableColumn("Artist") { t in Text(t.artist).lineLimit(1).foregroundStyle(Theme.muted) }
            TableColumn("BPM") { t in
                Text(t.displayBPM).monospacedDigit().opacity(t.estimated == true ? 0.6 : 1)
            }.width(48)
            TableColumn("Key") { t in KeyChip(code: t.camelot, estimated: t.estimated == true) }.width(44)
            TableColumn("Energy") { t in energy(t) }.width(52)
            TableColumn("Time") { t in Text(formatTime(t.durationSeconds)).monospacedDigit().foregroundStyle(Theme.muted) }.width(44)
        } rows: {
            ForEach(visible) { t in
                TableRow(t).draggable(AppModel.dragPrefix + String(t.id))
            }
        }
        .contextMenu(forSelectionType: Int64.self) { ids in
            let tracks = ids.compactMap(app.knownTrack)
            if let t = tracks.first, tracks.count == 1 {
                ForEach(app.decks, id: \.index) { d in
                    Button("Load on deck \(d.name)") { app.load(t, preferring: d) }.disabled(!t.playable || d.playing)
                }
            }
            if let t = tracks.first, tracks.count == 1, t.playable {
                if app.autopilot.running { Button("Play next in Autopilot") { app.autopilot.playNext(t) } }
                Button("Build a set from this track…") { app.buildSet(from: t) }
            }
            Button("Add to set") { app.setModel.add(tracks) }
            if app.library.serverCrates.contains(where: { !$0.isSmart }) {
                Menu("Add to crate") {
                    ForEach(app.library.serverCrates.filter { !$0.isSmart }) { c in Button(c.name) { app.library.add(Array(ids), to: c.id) } }
                }
            }
            if case let .crate(id) = app.library.source, app.library.smartCrate == nil {
                Button("Remove from crate") { app.library.remove(Array(ids), from: id) }
            }
            Button("Never suggest") { for id in ids { app.history.ban(id) } }
        } primaryAction: { ids in
            if let id = ids.first, let t = app.knownTrack(id) { app.load(t) }
        }
        .onChange(of: lib.selection) { _, ids in if let id = ids.first, ids.count == 1 { scroller.scrollTo(id) } }
        }
    }

    @ViewBuilder private func flag(_ t: DJTrack) -> some View {
        if !t.playable {
            Image(systemName: "nosign").foregroundStyle(Theme.muted).help("Unsupported format (\(t.format)): never converted, can't be loaded")
        } else if TrackCache.shared.progress[t.id] != nil {
            ProgressView().controlSize(.mini).help("Downloading")
        } else if t.analysis == .pending {
            Image(systemName: "hourglass").foregroundStyle(Theme.muted).help("Not analysed yet: plays, but sync uses a rough tempo")
        } else if t.analysis == .failed {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.muted).help("The server couldn't analyse this file")
        } else if app.library.compatible(t) {
            Circle().fill(Theme.gold).frame(width: 7, height: 7).help("Mixes with the playing track")
        }
    }

    private func energy(_ t: DJTrack) -> some View {
        HStack(spacing: 1) {
            ForEach(0..<5, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(Double(i) < (t.energy ?? 0) * 5 ? Color.white.opacity(0.75) : Theme.panel2)
                    .frame(width: 6, height: 8)
            }
        }
        .opacity(t.estimated == true ? 0.6 : 1)
        .accessibilityLabel("Energy \(t.energyLevel ?? 0) of 10")
    }
}

/// "Suggested next", in gold: why each track fits, and one click to load it (DJ-9).
struct SuggestionsPanel: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Suggested next", systemImage: "sparkles").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.gold)
                Spacer()
                if app.suggesting { ProgressView().controlSize(.mini) }
                Button { app.refreshSuggestions() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless).help("Suggest again")
            }
            .padding(8)
            MusicButton(compact: true)
                .padding(.horizontal, 8)
                .padding(.bottom, 6)
            Picker("Energy", selection: $app.assistDirection) {
                Text("Lower").tag(DJGoal.DirectionPayload.down)
                Text("Keep").tag(DJGoal.DirectionPayload.steady)
                Text("Lift").tag(DJGoal.DirectionPayload.up)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 8)
            .padding(.bottom, 6)
            Divider()
            if app.suggestions.isEmpty && !app.suggesting {
                ContentUnavailableView("No suggestions yet", systemImage: "sparkles", description: Text("Load a track to see what mixes well after it."))
            }
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(app.suggestions, id: \.track.id) { s in row(s) }
                }
                .padding(8)
            }
        }
    }

    private func row(_ s: DJSuggestion) -> some View {
        let t = s.track
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(t.artist).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 2)
                Text(t.displayBPM).font(.system(size: 11).monospacedDigit())
                KeyChip(code: t.camelot, estimated: t.estimated == true)
                Button("Load") { app.load(t) }
                    .buttonStyle(DeckButton(on: false, colour: Theme.gold))
                    .font(.system(size: 11, weight: .semibold))
                    .disabled(app.idleDeck?.playing ?? true)
            }
            Text(s.reasons.joined(separator: " · "))
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.gold.opacity(0.85))
                .lineLimit(2)
            // Its vocals would sit over the playing track (DJ-10).
            if app.canMashup(t) {
                HStack(spacing: 6) {
                    Label("Its vocals fit over this track", systemImage: "waveform.badge.plus")
                        .font(.system(size: 10.5)).foregroundStyle(Theme.muted).lineLimit(1)
                    Spacer(minLength: 2)
                    Button("Mashup") { app.mashup(t) }
                        .buttonStyle(DeckButton(on: false, colour: Theme.gold))
                        .font(.system(size: 11, weight: .semibold))
                        .disabled(app.idleDeck?.playing ?? true)
                        .help("Load it on the free deck and bring in its vocals alone over the playing track, in time and in key, on the next phrase")
                }
            }
        }
        .padding(7)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.panel2))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.gold.opacity(0.25), lineWidth: 1))
        .draggable(AppModel.dragPrefix + String(t.id))
        .contextMenu {
            if app.autopilot.running { Button("Play next in Autopilot") { app.autopilot.playNext(t) } }
            Button("Build a set from this track…") { app.buildSet(from: t) }
            Button("Add to set") { app.setModel.add([t]) }
            Button("Never suggest") { app.history.ban(t.id); app.refreshSuggestions() }
        }
    }
}

/// A smart crate's rules (DJ-5): what the server matches, the length and session rules the app
/// applies, and how many tracks match as they change.
struct SmartCrateEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let crate: Crate
    @State private var name = ""
    @State private var rules = CrateRules()
    @State private var matches: Int?
    @State private var counting: Task<Void, Never>?

    private var isNew: Bool { !app.library.crates.contains { $0.id == crate.id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "New smart crate" : "Edit \(crate.name)").font(.title3.weight(.semibold))
            Form {
                TextField("Name", text: $name, prompt: Text("e.g. Peak time house"))
                TextField("Title, artist or album contains", text: $rules.text)
                LabeledContent("Tempo") {
                    HStack {
                        TextField("from", value: $rules.bpmMin, format: .number).frame(width: 60)
                        Text("to")
                        TextField("to", value: $rules.bpmMax, format: .number).frame(width: 60)
                        Text("BPM").foregroundStyle(Theme.muted)
                    }
                    .labelsHidden()
                }
                LabeledContent("Energy") {
                    HStack {
                        Stepper("\(rules.energyMin)", value: $rules.energyMin, in: 1...rules.energyMax)
                        Text("to")
                        Stepper("\(rules.energyMax)", value: $rules.energyMax, in: rules.energyMin...10)
                        Text("of 10").foregroundStyle(Theme.muted)
                    }
                }
                LabeledContent("Keys") { keys }
                Picker("Genre", selection: $rules.genre) {
                    Text("Any").tag("")
                    if !rules.genre.isEmpty && !(app.genres?.genres.contains { $0.name == rules.genre } ?? false) {
                        Text(rules.genre).tag(rules.genre)
                    }
                    ForEach(app.genres?.genres ?? [], id: \.name) { g in Text("\(g.name) (\(g.tracks))").tag(g.name) }
                }
                LabeledContent("Length") {
                    HStack {
                        Toggle("At most", isOn: Binding(get: { rules.maxMinutes != nil }, set: { rules.maxMinutes = $0 ? 8 : nil }))
                        if let m = rules.maxMinutes {
                            Stepper("\(Int(m)) minutes", value: Binding(get: { m }, set: { rules.maxMinutes = $0 }), in: 1...60)
                        }
                    }
                }
                Toggle("Only tracks with a full analysis (beat grid)", isOn: $rules.analysedOnly)
                Toggle("Leave out tracks played this session", isOn: $rules.skipPlayed)
            }
            .formStyle(.grouped)
            HStack {
                if let m = matches {
                    Text("\(m) track\(m == 1 ? "" : "s") match\(m == 1 ? "es" : "")\(rules.maxMinutes != nil || rules.skipPlayed ? " (before the length and session rules)" : "")")
                        .foregroundStyle(Theme.muted)
                } else {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Create" : "Save") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 640)
        .onAppear {
            name = crate.name
            rules = crate.rules ?? CrateRules()
            if app.genres == nil && !app.genresLoaded { Task { await app.loadGenres() } }
            recount()
        }
        .onChange(of: rules) { _, _ in recount() }
    }

    /// The 24 keys round the Camelot wheel: minor (A) above, major (B) below.
    private var keys: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(["A", "B"], id: \.self) { letter in
                HStack(spacing: 3) {
                    ForEach(1...12, id: \.self) { n in
                        let code = "\(n)\(letter)"
                        let on = rules.keys.contains(code)
                        Button {
                            if on { rules.keys.removeAll { $0 == code } } else { rules.keys.append(code) }
                        } label: {
                            Text(code).font(.system(size: 10, weight: .semibold).monospacedDigit()).frame(width: 24, height: 18)
                        }
                        .buttonStyle(DeckButton(on: on, colour: Theme.key(code)))
                    }
                }
            }
            Text(rules.keys.isEmpty ? "Any key" : "Click a key again to leave it out").font(.caption).foregroundStyle(Theme.muted)
        }
    }

    private func recount() {
        counting?.cancel()
        let r = rules
        counting = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            matches = nil
            let n = await app.library.count(r, onMac: isNew ? app.library.newCratesOnMac : crate.onMac == true)
            guard !Task.isCancelled else { return }
            matches = n
        }
    }

    private func save() {
        var r = rules
        if let a = r.bpmMin, let b = r.bpmMax, a > b { (r.bpmMin, r.bpmMax) = (b, a) }
        if isNew {
            app.library.newSmartCrate(name.trimmingCharacters(in: .whitespaces), rules: r)
        } else {
            app.library.update(crate.id, name: name.trimmingCharacters(in: .whitespaces), rules: r)
        }
        dismiss()
    }
}
