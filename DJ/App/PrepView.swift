import DJEngine
import MarqueeKit
import SwiftUI

/// Track prep (DJ-6): one deck's track large, to put its beat grid right and set its cues
/// before a set. Tempo (typed, tapped, halved, doubled or nudged), where the downbeat falls,
/// the grid's fine position, a metronome to check it by ear, and the hot cues with names. Saved
/// on the server for you, like your cues, so every Mac has them.
struct PrepView: View {
    @Environment(AppModel.self) private var app
    @State private var zoom = 6.0

    var body: some View {
        @Bindable var app = app
        let deck = app.decks[min(app.prepDeck, app.decks.count - 1)]
        VStack(spacing: 8) {
            header(deck)
            OverviewWaveform(deck: deck).frame(height: 34)
            ZoomedWaveform(deck: deck, highContrast: true, zoom: zoom)
                .frame(minHeight: 200, maxHeight: 280)
                .overlay(alignment: .bottomTrailing) {
                    HStack(spacing: 6) {
                        Image(systemName: "minus.magnifyingglass")
                        Slider(value: $zoom, in: 1.5...30).frame(width: 140)
                        Image(systemName: "plus.magnifyingglass")
                    }
                    .foregroundStyle(Theme.muted)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.6)))
                    .padding(6)
                }
            HStack(alignment: .top, spacing: 8) {
                VStack(spacing: 8) {
                    PrepTransport(deck: deck)
                    PrepGrid(deck: deck)
                }
                .frame(width: 520)
                PrepCues(deck: deck)
            }
            .fixedSize(horizontal: false, vertical: true)
            BrowserView(showSuggestions: false).frame(minHeight: 150)
        }
        .padding(6)
        .onChange(of: app.prepDeck) { old, _ in app.decks[safe: old]?.channel.metronome.value = 0 }
        .onDisappear { for d in app.decks { d.channel.metronome.value = 0 } }
    }

    private func header(_ deck: DeckModel) -> some View {
        @Bindable var app = app
        return HStack(spacing: 12) {
            Picker("Deck", selection: $app.prepDeck) {
                ForEach(app.decks, id: \.index) { d in Text("Deck \(d.name)").tag(d.index) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: CGFloat(app.decks.count) * 72)
            .help("The deck to prepare a track on. Double-click a track below to load it here.")
            VStack(alignment: .leading, spacing: 1) {
                Text(deck.track?.title ?? "No track on deck \(deck.name)").font(.system(size: 16, weight: .semibold)).lineLimit(1)
                Text(deck.track?.artist ?? "Double-click a track below to prepare it").foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer()
            if deck.playing && deck.volume > 0.05 && !deck.cue {
                Label("Deck \(deck.name) is playing out: changes are heard", systemImage: "speaker.wave.2.fill")
                    .foregroundStyle(.yellow).font(.system(size: 11))
            }
            KeyChip(code: deck.key, estimated: deck.analysis.estimated, shift: deck.keyShift)
            TimeLeft(deck: deck)
        }
        .padding(10)
        .panel()
    }
}

/// Play, cue and moving by beats and bars, for finding the beats to set the grid by.
struct PrepTransport: View {
    @Bindable var deck: DeckModel

    var body: some View {
        HStack(spacing: 6) {
            Button { deck.cueButton() } label: { Text("CUE").font(.system(size: 12, weight: .bold)).frame(width: 52, height: 30) }
                .buttonStyle(DeckButton(on: false, colour: .orange))
            Button { deck.togglePlay() } label: {
                Image(systemName: deck.playing ? "pause.fill" : "play.fill").font(.system(size: 14, weight: .bold)).frame(width: 52, height: 30)
            }
            .buttonStyle(DeckButton(on: deck.playing, colour: .green))
            Divider().frame(height: 24)
            ForEach([(-4.0, "−1 bar"), (-1, "−1 beat"), (1, "+1 beat"), (4, "+1 bar")], id: \.0) { beats, label in
                Button { deck.jump(beats: beats) } label: { PrepLabel(text: label, width: 58, height: 30) }
                    .buttonStyle(DeckButton(on: false, colour: .white))
            }
            Spacer(minLength: 0)
            Button { deck.seek(deck.analysis.cuePoints["mix_in"] ?? 0) } label: { Text("Mix-in").font(.system(size: 11)) }
                .buttonStyle(.borderless)
                .help("Go to where the sound starts")
        }
        .disabled(!deck.isReady)
        .padding(10)
        .panel()
    }
}

/// The beat grid: its tempo and where its bars start, nudged, tapped or reset; and a metronome.
struct PrepGrid: View {
    @Bindable var deck: DeckModel
    @State private var typed = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Beat grid").font(.system(size: 13, weight: .semibold))
                Text(deck.gridIsCorrected ? "yours" : (deck.analysis.grid == nil ? "none yet" : "from the analysis"))
                    .font(.caption).padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(Theme.panel2)).foregroundStyle(Theme.muted)
                Spacer()
                Button("Back to the analysis") { deck.resetGridToAnalysis() }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
                    .disabled(!deck.gridIsCorrected)
                    .help("Forget your tempo, downbeat and nudges for this track")
                Toggle("Metronome", isOn: Binding(get: { deck.channel.metronome.value != 0 }, set: { deck.channel.metronome.value = $0 ? 1 : 0; metronome = $0 }))
                    .toggleStyle(.checkbox)
                    .help("A click on every beat of the grid (higher on the bar): if it sits on the kicks, the grid is right")
            }
            HStack(spacing: 6) {
                Text(deck.trackBPM.map { String(format: "%.2f", $0) } ?? "—")
                    .font(.system(size: 26, weight: .semibold).monospacedDigit())
                    .frame(width: 104, alignment: .leading)
                Text("BPM").font(.caption).foregroundStyle(Theme.muted)
                Spacer()
                TextField("Type a tempo", text: $typed).frame(width: 96).onSubmit(applyTyped)
                Button("Set", action: applyTyped).disabled(Double(typed.replacingOccurrences(of: ",", with: ".")) == nil)
            }
            HStack(spacing: 4) {
                tempo("÷2", "Half the tempo (the analysis heard double time)") { $0 / 2 }
                tempo("×2", "Double the tempo (the analysis heard half time)") { $0 * 2 }
                Divider().frame(height: 20)
                tempo("−0.1", "") { $0 - 0.1 }
                tempo("−0.01", "") { $0 - 0.01 }
                tempo("+0.01", "") { $0 + 0.01 }
                tempo("+0.1", "") { $0 + 0.1 }
                Spacer(minLength: 0)
                Button { deck.tap() } label: {
                    Text(deck.tapCount > 0 && deck.tapCount < 4 ? "TAP \(deck.tapCount)" : "TAP").font(.system(size: 11, weight: .bold)).frame(minWidth: 52, minHeight: 24)
                }
                .buttonStyle(DeckButton(on: false, colour: Theme.gold))
                .help("Tap along with the beat: four taps or more set the tempo")
            }
            HStack(spacing: 4) {
                Button { deck.setDownbeat(at: deck.position) } label: {
                    Label("Downbeat here", systemImage: "1.circle").font(.system(size: 11, weight: .semibold))
                        .lineLimit(1).fixedSize()
                        .padding(.horizontal, 8).frame(minHeight: 26)
                }
                .buttonStyle(DeckButton(on: false, colour: Theme.deck(deck.index)))
                .help("Bar 1 starts at the playhead: put it on the first kick of a bar. With your own tempo the grid runs exactly through it.")
                Divider().frame(height: 20)
                Text("Move").font(.caption).foregroundStyle(Theme.muted)
                ForEach([-10.0, -1, 1, 10], id: \.self) { ms in
                    Button { deck.nudgeGrid(ms: ms) } label: {
                        PrepLabel(text: ms < 0 ? "◀ \(Int(-ms)) ms" : "\(Int(ms)) ms ▶", width: 56)
                    }
                    .buttonStyle(DeckButton(on: false, colour: .white))
                }
                Spacer(minLength: 0)
            }
        }
        .disabled(!deck.isReady)
        .padding(10)
        .panel()
        .onAppear { metronome = deck.channel.metronome.value != 0 }
    }

    /// Mirrors the engine's metronome switch, so the checkbox redraws.
    @State private var metronome = false

    private func tempo(_ label: String, _ help: String, _ change: @escaping (Double) -> Double) -> some View {
        Button { if let b = deck.trackBPM { deck.setGridTempo(change(b)) } } label: { PrepLabel(text: label, width: 44) }
            .buttonStyle(DeckButton(on: false, colour: .white))
            .help(help.isEmpty ? "Nudge the tempo" : help)
    }

    private func applyTyped() {
        guard let b = Double(typed.replacingOccurrences(of: ",", with: ".")), b >= 20, b <= 300 else { return }
        deck.setGridTempo(b)
        typed = ""
    }
}

/// The hot cues as a list: where each is, its name, and set, move, go to or delete it.
struct PrepCues: View {
    @Bindable var deck: DeckModel
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Hot cues").font(.system(size: 13, weight: .semibold))
            ForEach(1...8, id: \.self) { slot in row(slot) }
        }
        .disabled(!deck.isReady)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel()
    }

    private func row(_ slot: Int) -> some View {
        let pad = deck.pads[slot]
        return HStack(spacing: 6) {
            Button { deck.padPressed(slot) } label: { Text("\(slot)").font(.system(size: 11, weight: .bold)).frame(width: 24, height: 20) }
                .buttonStyle(PadButton(colour: Theme.pads[slot - 1], set: pad != nil))
                .help(pad == nil ? "Set hot cue \(slot) at the playhead" : "Go to hot cue \(slot)")
            if let pad {
                Text(formatTime(pad.seconds) + (pad.loopBeats.map { " · loop \($0 < 1 ? "1/\(Int(1 / $0))" : "\(Int($0))")" } ?? ""))
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.muted).frame(width: 92, alignment: .leading)
                CueName(name: pad.name ?? "") { deck.renamePad(slot, $0) }
                Button("Move here") { deck.movePad(slot) }.buttonStyle(.borderless).font(.system(size: 11))
                    .help("Move hot cue \(slot) to the playhead")
                Button { deck.deletePad(slot) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                    .help("Delete hot cue \(slot)")
            } else {
                Text("Empty: click the pad to set it at the playhead").font(.system(size: 11)).foregroundStyle(Theme.muted)
                Spacer()
            }
        }
    }
}

/// A cue's name, saved when you press Return or leave the field.
private struct CueName: View {
    let name: String
    let save: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name (e.g. Drop, Vocal in)", text: $text)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 11))
            .focused($focused)
            .onAppear { text = name }
            .onChange(of: name) { _, n in if !focused { text = n } }
            .onSubmit { save(text) }
            .onChange(of: focused) { _, f in if !f && text != name { save(text) } }
    }
}

/// A small button's label in track prep, big enough to hit.
private struct PrepLabel: View {
    let text: String
    var width: CGFloat = 44
    var height: CGFloat = 26

    var body: some View {
        Text(text).font(.system(size: 11, weight: .semibold).monospacedDigit())
            .lineLimit(1)
            .frame(minWidth: width, minHeight: height)
            .padding(.horizontal, 2)
            .contentShape(Rectangle())
    }
}
