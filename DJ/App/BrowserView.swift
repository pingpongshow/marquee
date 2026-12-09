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

    var body: some View {
        @Bindable var lib = app.library
        List(selection: Binding(get: { lib.source }, set: { if let s = $0 { lib.source = s } })) {
            Section("Library") {
                Label("All music", systemImage: "music.note.list").tag(LibrarySource.library)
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
                    Label(c.name, systemImage: "shippingbox").lineLimit(1).tag(LibrarySource.crate(c.id))
                        .dropDestination(for: String.self) { items, _ in
                            let ids = items.compactMap { $0.hasPrefix(AppModel.dragPrefix) ? Int64($0.dropFirst(AppModel.dragPrefix.count)) : nil }
                            lib.add(ids, to: c.id)
                            return !ids.isEmpty
                        }
                        .contextMenu {
                            Button("Delete crate") { lib.delete(c.id) }
                        }
                }
                HStack {
                    TextField("New crate", text: $newCrate).textFieldStyle(.plain).onSubmit(addCrate)
                    Button(action: addCrate) { Image(systemName: "plus") }.buttonStyle(.borderless).disabled(newCrate.isEmpty)
                }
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
    }

    private func addCrate() {
        let c = app.library.newCrate(newCrate)
        newCrate = ""
        app.library.source = .crate(c.id)
    }
}

struct TrackTable: View {
    @Environment(AppModel.self) private var app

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
                Text("\(lib.total)").foregroundStyle(Theme.muted).font(.caption.monospacedDigit())
            }
            .padding(8)
            Divider()
            if let e = lib.error {
                ContentUnavailableView("Couldn't load the music", systemImage: "exclamationmark.triangle", description: Text(e))
            } else {
                table
            }
        }
        .font(.system(size: app.largerText ? 14 : 12))
    }

    private var table: some View {
        @Bindable var lib = app.library
        return ScrollViewReader { scroller in
        Table(of: DJTrack.self, selection: $lib.selection) {
            TableColumn("") { t in flag(t) }.width(22)
            TableColumn("Title") { t in
                Text(t.title).lineLimit(1).foregroundStyle(t.playable ? Color.primary : Theme.muted)
                    .onAppear { if t.id == app.library.tracks.last?.id { Task { await app.library.loadMore() } } }
            }
            TableColumn("Artist") { t in Text(t.artist).lineLimit(1).foregroundStyle(Theme.muted) }
            TableColumn("BPM") { t in
                Text(t.displayBPM).monospacedDigit().opacity(t.estimated == true ? 0.6 : 1)
            }.width(48)
            TableColumn("Key") { t in KeyChip(code: t.camelot, estimated: t.estimated == true) }.width(44)
            TableColumn("Energy") { t in energy(t) }.width(52)
            TableColumn("Time") { t in Text(formatTime(t.durationSeconds)).monospacedDigit().foregroundStyle(Theme.muted) }.width(44)
        } rows: {
            ForEach(app.library.visibleTracks) { t in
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
            if !app.library.serverCrates.isEmpty {
                Menu("Add to crate") {
                    ForEach(app.library.serverCrates) { c in Button(c.name) { app.library.add(Array(ids), to: c.id) } }
                }
            }
            if case let .crate(id) = app.library.source {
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
