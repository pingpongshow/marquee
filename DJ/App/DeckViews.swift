import DJEngine
import MarqueeKit
import SwiftUI

/// A deck: artwork, title and artist, BPM, key, pitch, time left, Sync, Cue, Play, eight hot-cue
/// pads and loop controls (plan 4.8). Controls sit in the same places at every size.
struct DeckPanel: View {
    @Bindable var deck: DeckModel
    var compact = false
    @Environment(AppModel.self) private var app

    var body: some View {
        let colour = Theme.deck(deck.index)
        VStack(alignment: .leading, spacing: 8) {
            header(colour)
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    transport(colour)
                    pads
                    loops
                }
                pitchFader(colour)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel()
        .overlay(alignment: .top) { Rectangle().fill(colour).frame(height: 2).opacity(deck.playing ? 1 : 0.4) }
        .dropDestination(for: String.self) { items, _ in app.dropTrack(items, on: deck) }
    }

    private func header(_ colour: Color) -> some View {
        HStack(spacing: 10) {
            Text(deck.name)
                .font(.system(size: 18, weight: .heavy))
                .foregroundStyle(colour)
                .frame(width: 22)
            if !compact {
                AsyncImage(url: app.session.imageURL(deck.track?.artworkId, width: 48)) { img in
                    img.resizable().scaledToFill()
                } placeholder: {
                    RoundedRectangle(cornerRadius: 4).fill(Theme.panel2).overlay(Image(systemName: "music.note").foregroundStyle(Theme.muted))
                }
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(deck.track?.title ?? "No track").font(.system(size: 14, weight: .semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(deck.track?.artist ?? "Drag a track here, or double-click one").foregroundStyle(Theme.muted).lineLimit(1)
                    if deck.cuesMayBeOff { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow).help("The file changed since your cues were set: they may be off") }
                    if deck.analysis.estimated && deck.hasTrack {
                        Text("Analysing").font(.caption2).padding(.horizontal, 4).background(Capsule().fill(Theme.panel2)).foregroundStyle(Theme.muted)
                            .help("The server is analysing this track; sync uses a rough tempo until then")
                    }
                }
                .font(.system(size: 12))
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 0) {
                TimeLeft(deck: deck)
                HStack(spacing: 6) {
                    LiveBPM(deck: deck).font(.system(size: 18, weight: .semibold).monospacedDigit())
                    Text("BPM").font(.system(size: 9)).foregroundStyle(Theme.muted)
                    KeyChip(code: deck.analysis.camelot ?? deck.track?.camelot, estimated: deck.analysis.estimated)
                }
            }
        }
    }

    private func transport(_ colour: Color) -> some View {
        HStack(spacing: 6) {
            Button { deck.cueButton() } label: {
                Text("CUE").font(.system(size: 12, weight: .bold)).frame(width: 52, height: 34)
            }
            .buttonStyle(DeckButton(on: false, colour: .orange))
            .help("Cue: set the cue point here (stopped), or go back to it (playing)")
            .midi(.cue(deck.index))
            Button { deck.togglePlay() } label: {
                Image(systemName: deck.playing ? "pause.fill" : "play.fill").font(.system(size: 16, weight: .bold)).frame(width: 52, height: 34)
            }
            .buttonStyle(DeckButton(on: deck.playing, colour: .green))
            .help(deck.playing ? "Pause" : "Play")
            .accessibilityLabel(deck.playing ? "Pause deck \(deck.name)" : "Play deck \(deck.name)")
            .midi(.play(deck.index))
            Button { deck.syncOn ? (deck.syncOn = false) : deck.sync() } label: {
                Text("SYNC").font(.system(size: 11, weight: .bold)).frame(width: 46, height: 34)
            }
            .buttonStyle(DeckButton(on: deck.syncOn, colour: colour))
            .help("Match tempo and phase to the other deck")
            .midi(.sync(deck.index))
            Button { deck.keyLock.toggle() } label: {
                Image(systemName: "lock.fill").font(.system(size: 11)).frame(width: 30, height: 34)
            }
            .buttonStyle(DeckButton(on: deck.keyLock, colour: .white))
            .help("Key lock: keep the pitch when the tempo changes")
            Spacer(minLength: 0)
            PhraseText(deck: deck)
            Menu {
                Section("Beat grid") {
                    Button("Move grid earlier (10 ms)") { deck.nudgeGrid(ms: -10) }
                    Button("Move grid later (10 ms)") { deck.nudgeGrid(ms: 10) }
                    Button("Reset grid") { deck.resetGrid() }
                }
                Section("Pitch range") {
                    ForEach([4.0, 8, 16, 50], id: \.self) { r in
                        Button("±\(Int(r)) %") { deck.pitchRange = r }
                    }
                }
                if let t = deck.track {
                    Button("Add to set") { app.setModel.add([t]) }
                    Button("Build a set from this track…") { app.buildSet(from: t) }
                    Button("Eject") { deck.eject() }.disabled(deck.playing)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .frame(width: 26)
            .help("Grid, pitch range, eject")
        }
    }

    private var pads: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 8), spacing: 4) {
            ForEach(1...8, id: \.self) { slot in
                let pad = deck.pads[slot]
                Button { deck.padPressed(slot) } label: {
                    VStack(spacing: 0) {
                        Text("\(slot)").font(.system(size: 11, weight: .bold))
                        if pad?.loopBeats != nil { Image(systemName: "repeat").font(.system(size: 7)) }
                    }
                    .frame(maxWidth: .infinity, minHeight: 26)
                }
                .buttonStyle(PadButton(colour: Theme.pads[slot - 1], set: pad != nil))
                .help(pad == nil ? "Set hot cue \(slot) here" : "Hot cue \(slot) at \(formatTime(pad!.seconds)) (right-click to delete)")
                .contextMenu {
                    if pad != nil { Button("Delete hot cue \(slot)") { deck.deletePad(slot) } }
                    Button("Learn MIDI for hot cue \(slot)") { app.midi.learn(.hotCue(deck.index, slot)) }
                }
            }
        }
    }

    private var loops: some View {
        HStack(spacing: 4) {
            Image(systemName: "repeat").foregroundStyle(Theme.muted).font(.system(size: 11))
            ForEach([1.0, 2, 4, 8, 16, 32], id: \.self) { b in
                Button { deck.loopBeats == b ? deck.loop(nil) : deck.loop(b) } label: {
                    Text(b < 1 ? "1/\(Int(1 / b))" : "\(Int(b))").font(.system(size: 11, weight: .semibold).monospacedDigit()).frame(minWidth: 22, minHeight: 20)
                }
                .buttonStyle(DeckButton(on: deck.loopBeats == b, colour: .green))
                .help("Loop \(Int(b)) beat\(b == 1 ? "" : "s")")
            }
            Button { deck.halveLoop() } label: { Image(systemName: "divide").frame(minWidth: 20, minHeight: 20) }
                .buttonStyle(DeckButton(on: false, colour: .green)).help("Halve the loop")
            Button { deck.doubleLoop() } label: { Image(systemName: "multiply").frame(minWidth: 20, minHeight: 20) }
                .buttonStyle(DeckButton(on: false, colour: .green)).help("Double the loop")
            Spacer(minLength: 0)
            Button { deck.jump(beats: -16) } label: { Image(systemName: "backward.end.fill").frame(minWidth: 20, minHeight: 20) }
                .buttonStyle(DeckButton(on: false, colour: .white)).help("Back 4 bars")
            Button { deck.jump(beats: 16) } label: { Image(systemName: "forward.end.fill").frame(minWidth: 20, minHeight: 20) }
                .buttonStyle(DeckButton(on: false, colour: .white)).help("On 4 bars")
        }
    }

    private func pitchFader(_ colour: Color) -> some View {
        VStack(spacing: 4) {
            Text(String(format: "%+.2f%%", deck.pitch)).font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundStyle(Theme.muted)
            Slider(value: Binding(get: { deck.pitch }, set: { deck.setPitch($0) }), in: -deck.pitchRange...deck.pitchRange)
                .controlSize(.mini)
                .rotationEffect(.degrees(-90))
                .frame(width: 90, height: 22)
                .frame(width: 22, height: 90)
                .help("Tempo ±\(Int(deck.pitchRange)) % (double-click Sync to match instead)")
                .midi(.pitch(deck.index))
            Button("0") { deck.setPitch(0) }.buttonStyle(.borderless).font(.system(size: 10)).help("Back to the track's own tempo")
        }
    }
}

struct DeckButton: ButtonStyle {
    var on: Bool
    var colour: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(on ? Color.black : colour)
            .background(RoundedRectangle(cornerRadius: 5).fill(on ? colour : Theme.panel2))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(colour.opacity(0.4), lineWidth: 1))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

struct PadButton: ButtonStyle {
    var colour: Color
    var set: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(set ? Color.black : colour.opacity(0.8))
            .background(RoundedRectangle(cornerRadius: 4).fill(set ? colour : Theme.panel2))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(colour.opacity(0.5), lineWidth: 1))
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// The mixer, as tall as the decks beside it: per channel trim, three-band EQ and filter in a
/// two-by-two grid, headphone cue and the fader (on the inside, near the crossfader); in the
/// middle the master level and meter, cue mix and headphones; the crossfader below.
struct MixerPanel: View {
    @Environment(AppModel.self) private var app
    var compact = false

    var body: some View {
        @Bindable var app = app
        VStack(spacing: 6) {
            HStack(alignment: .bottom, spacing: 10) {
                channel(app.decks[0], faderInside: .trailing)
                VStack(spacing: 6) {
                    Knob(label: "MASTER", value: $app.master, range: 0...1, reset: 0.85, colour: .white, size: 30)
                        .midi(.master)
                    MasterMeter().frame(width: 8, height: compact ? 36 : 52)
                    Knob(label: "CUE MIX", value: $app.cueMix, range: 0...1, reset: 0.3, colour: .white, size: 22)
                    Knob(label: "PHONES", value: $app.headphones, range: 0...1, reset: 0.8, colour: .white, size: 22)
                }
                channel(app.decks[1], faderInside: .leading)
            }
            HStack(spacing: 6) {
                Text("A").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.deckA)
                Slider(value: Binding(get: { app.crossfader }, set: { app.engine.takeOver(.crossfader); app.crossfader = $0 }), in: -1...1)
                    .controlSize(.small)
                    .midi(.crossfader)
                    .help("Crossfader (double-click to centre)")
                    .onTapGesture(count: 2) { app.crossfader = 0 }
                Text("B").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.deckB)
            }
        }
        .padding(10)
        .fixedSize()
        .panel()
    }

    private func channel(_ d: DeckModel, faderInside: HorizontalEdge) -> some View {
        @Bindable var d = d
        let i = d.index
        let colour = Theme.deck(i)
        let k: CGFloat = compact ? 26 : 30
        let controls = VStack(spacing: 4) {
            if !compact {
                Knob(label: "TRIM", value: $d.trim, range: -12...12, reset: 0, colour: .white, size: 22)
            }
            Grid(horizontalSpacing: 6, verticalSpacing: 4) {
                GridRow {
                    Knob(label: "HIGH", value: $d.high, colour: colour, size: k, onTouch: { d.touched(.high(i)) }).midi(.high(i))
                    Knob(label: "MID", value: $d.mid, colour: colour, size: k, onTouch: { d.touched(.mid(i)) }).midi(.mid(i))
                }
                GridRow {
                    Knob(label: "LOW", value: $d.low, colour: colour, size: k, onTouch: { d.touched(.low(i)) }).midi(.low(i))
                    Knob(label: "FILTER", value: $d.filter, colour: Theme.muted, size: k, onTouch: { d.touched(.filter(i)) }).midi(.filter(i))
                }
            }
            Button { d.cue.toggle() } label: { Image(systemName: "headphones").frame(width: 34, height: 20) }
                .buttonStyle(DeckButton(on: d.cue, colour: .orange))
                .help(app.engine.hasCueOutput ? "Hear deck \(d.name) in the headphones (outputs 3–4)" : "Headphone cue needs an output with four channels (an audio interface)")
                .midi(.headphoneCue(i))
        }
        let fader = Fader(label: d.name, value: $d.volume, colour: colour, level: { d.level }, height: compact ? 92 : 128, onTouch: { d.touched(.volume(i)) })
            .midi(.volume(i))
        return HStack(alignment: .bottom, spacing: 6) {
            if faderInside == .leading { fader }
            controls
            if faderInside == .trailing { fader }
        }
    }
}

// Readouts that change with the playhead, 30 times a second, are views of their own: reading
// the position in a panel's body would redraw the whole panel each time, and that steals
// frames from the waveforms.

struct TimeLeft: View {
    let deck: DeckModel
    var body: some View {
        Text(formatTime(deck.timeLeft, negative: true))
            .font(.system(size: 24, weight: .semibold).monospacedDigit())
            .foregroundStyle(deck.hasTrack && deck.timeLeft < 30 && deck.playing ? Theme.red : .white)
            .accessibilityLabel("Time left \(formatTime(deck.timeLeft))")
    }
}

/// The deck's tempo now ("—" without a track).
struct LiveBPM: View {
    let deck: DeckModel?
    var body: some View { Text(deck?.bpm.map { String(format: "%.1f", $0) } ?? "—") }
}

struct PhraseText: View {
    let deck: DeckModel
    var body: some View {
        if let phrase = deck.phraseText {
            Text(phrase).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(Theme.muted)
        }
    }
}

struct MasterMeter: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        Meter(level: app.masterLevel)
            .overlay(alignment: .top) { if app.clipping { Circle().fill(Theme.red).frame(width: 8, height: 8).offset(y: -10) } }
    }
}
