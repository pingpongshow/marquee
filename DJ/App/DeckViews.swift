import DJEngine
import MarqueeKit
import SwiftUI

/// A deck: artwork, title and artist, BPM, key, pitch, time left, Sync, Cue, Play, eight hot-cue
/// pads and loop controls (plan 4.8). Controls sit in the same places at every size.
struct DeckPanel: View {
    @Bindable var deck: DeckModel
    var compact = false
    /// The performance layout: bigger readouts, buttons and pads.
    var large = false
    @Environment(AppModel.self) private var app

    var body: some View {
        let colour = Theme.deck(deck.index)
        VStack(alignment: .leading, spacing: 8) {
            header(colour)
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    transport(colour)
                    if app.stems.isOn { stems(colour) }
                    pads
                    loops
                    rollsAndJumps
                    effect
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
                Text(deck.track?.title ?? "No track").font(.system(size: large ? 20 : 14, weight: .semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(deck.track?.artist ?? "Drag a track here, or double-click one").foregroundStyle(Theme.muted).lineLimit(1)
                    if deck.cuesMayBeOff { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow).help("The file changed since your cues were set: they may be off") }
                    if deck.analysis.estimated && deck.hasTrack {
                        Text("Analysing").font(.caption2).padding(.horizontal, 4).background(Capsule().fill(Theme.panel2)).foregroundStyle(Theme.muted)
                            .help("The server is analysing this track; sync uses a rough tempo until then")
                    }
                }
                .font(.system(size: large ? 14 : 12))
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 0) {
                TimeLeft(deck: deck, size: large ? 40 : 24)
                HStack(spacing: 6) {
                    LiveBPM(deck: deck).font(.system(size: large ? 28 : 18, weight: .semibold).monospacedDigit())
                    Text("BPM").font(.system(size: 9)).foregroundStyle(Theme.muted)
                    KeyChip(code: deck.key, estimated: deck.analysis.estimated, shift: deck.keyShift)
                }
            }
        }
    }

    /// The transport buttons' height.
    private var tall: CGFloat { large ? 46 : 34 }

    private func transport(_ colour: Color) -> some View {
        HStack(spacing: 6) {
            Button { deck.cueButton() } label: {
                Text("CUE").font(.system(size: 12, weight: .bold)).frame(width: 52, height: tall)
            }
            .buttonStyle(DeckButton(on: false, colour: .orange))
            .help("Cue: set the cue point here (stopped), or go back to it (playing)")
            .midi(.cue(deck.index))
            Button { deck.togglePlay() } label: {
                Image(systemName: deck.playing ? "pause.fill" : "play.fill").font(.system(size: 16, weight: .bold)).frame(width: 52, height: tall)
            }
            .buttonStyle(DeckButton(on: deck.playing, colour: .green))
            .help(deck.playing ? "Pause" : "Play")
            .accessibilityLabel(deck.playing ? "Pause deck \(deck.name)" : "Play deck \(deck.name)")
            .midi(.play(deck.index))
            Button { deck.syncOn ? (deck.syncOn = false) : deck.sync() } label: {
                Text("SYNC").font(.system(size: 11, weight: .bold)).frame(width: 46, height: tall)
            }
            .buttonStyle(DeckButton(on: deck.syncOn, colour: colour))
            .help("Match tempo and phase to the other deck")
            .midi(.sync(deck.index))
            Button { deck.keyLock.toggle() } label: {
                Image(systemName: "lock.fill").font(.system(size: 11)).frame(width: 30, height: tall)
            }
            .buttonStyle(DeckButton(on: deck.keyLock, colour: .white))
            .help("Key lock: keep the pitch when the tempo changes")
            keyShift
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

    /// Stems (DJ-10): each on or off (⌥-click: only that one); greyed until they're ready.
    private func stems(_ colour: Color) -> some View {
        let state = app.stems.state(deck.track?.id)
        let ready = deck.hasStems
        return HStack(spacing: 4) {
            Text("STEMS").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.muted).frame(width: 38, alignment: .leading)
            ForEach(Stem.shown) { s in
                let on = deck.stemLevel(s) > 0.5
                Button {
                    NSEvent.modifierFlags.contains(.option) ? deck.soloStem(s) : deck.toggleStem(s)
                } label: {
                    Text(s.name.uppercased()).font(.system(size: 10, weight: .bold))
                        .frame(maxWidth: .infinity, minHeight: large ? 30 : 22)
                        .overlay(alignment: .bottom) {
                            // A partial level (automation, a MIDI knob) shows as a bar.
                            let v = deck.stemLevel(s)
                            if v > 0.02 && v < 0.98 { GeometryReader { g in Rectangle().fill(colour).frame(width: g.size.width * v, height: 2) }.frame(height: 2) }
                        }
                }
                .buttonStyle(DeckButton(on: ready && on, colour: Theme.stem(s)))
                .opacity(ready ? 1 : 0.45)
                .help(ready ? "\(s.name): click to mute or bring back, ⌥-click to hear only this. \(deck.track.map(app.stems.source) ?? "")"
                            : "\(s.name): when the stems are ready")
                .midi(.stemMute(deck.index, s.rawValue))
            }
            let mashing = deck.mashupOver != nil || deck.mashupWhenReady
            Button { deck.mashup() } label: {
                Text("MASHUP").font(.system(size: 10, weight: .bold)).frame(width: 58).frame(minHeight: large ? 30 : 22)
            }
            .buttonStyle(DeckButton(on: mashing, colour: Theme.gold))
            .opacity(ready || mashing ? 1 : 0.45)
            .help(mashing ? "Mashup on: click to bring every stem back on both decks"
                          : "Mashup: this track's vocals alone over the other deck's music (its vocals out), in time and in key, coming in on its next phrase")
            .midi(.mashup(deck.index))
            Group {
                switch state {
                case let .separating(p)?: Text("\(Int(p * 100))%")
                case .waiting?: Image(systemName: "hourglass")
                case .loading?: ProgressView().controlSize(.mini)
                case let .failed(m)?: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow).help(m)
                default: EmptyView()
                }
            }
            .font(.system(size: 10).monospacedDigit())
            .foregroundStyle(Theme.muted)
            .frame(width: 30)
            .help(state == .waiting ? "Stems: waiting their turn" : "Stems: separating on this Mac")
        }
        .disabled(deck.track == nil)
    }

    /// Key shift: a semitone down or up, and Match (the smallest shift that mixes with the other deck).
    private var keyShift: some View {
        HStack(spacing: 2) {
            Button { deck.keyShift -= 1 } label: { Image(systemName: "minus").font(.system(size: 9, weight: .bold)).frame(width: 18, height: tall) }
                .buttonStyle(DeckButton(on: false, colour: .white))
                .help("Key down a semitone (the tempo stays)")
                .midi(.keyDown(deck.index))
            Button { deck.keyShift == 0 ? deck.matchKey() : (deck.keyShift = 0) } label: {
                VStack(spacing: 0) {
                    Text("KEY").font(.system(size: 8, weight: .bold))
                    Text(deck.keyShift == 0 ? "±0" : String(format: "%+d", deck.keyShift)).font(.system(size: 11, weight: .bold).monospacedDigit())
                }
                .frame(width: 32, height: tall)
            }
            .buttonStyle(DeckButton(on: deck.keyShift != 0, colour: .purple))
            .help(deck.keyShift == 0 ? "Match key: shift this track so its key mixes with the other deck's" : "Back to the track's own key")
            .midi(.keyMatch(deck.index))
            Button { deck.keyShift += 1 } label: { Image(systemName: "plus").font(.system(size: 9, weight: .bold)).frame(width: 18, height: tall) }
                .buttonStyle(DeckButton(on: false, colour: .white))
                .help("Key up a semitone (the tempo stays)")
                .midi(.keyUp(deck.index))
        }
        .disabled(!deck.isReady)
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
                    .frame(maxWidth: .infinity, minHeight: large ? 38 : 26)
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
                .buttonStyle(DeckButton(on: false, colour: .green)).help("Halve the loop").midi(.loopHalve(deck.index))
            Button { deck.doubleLoop() } label: { Image(systemName: "multiply").frame(minWidth: 20, minHeight: 20) }
                .buttonStyle(DeckButton(on: false, colour: .green)).help("Double the loop").midi(.loopDouble(deck.index))
            Spacer(minLength: 0)
        }
    }

    /// Loop rolls (hold) and beat jump with its size.
    private var rollsAndJumps: some View {
        HStack(spacing: 4) {
            Text("ROLL").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.muted)
            ForEach(DeckModel.rollSizes, id: \.self) { b in
                HoldButton(onPress: { deck.rollStart(b) }, onRelease: { deck.rollEnd(b) }) {
                    Text(beatsLabel(b)).font(.system(size: 11, weight: .semibold).monospacedDigit()).frame(minWidth: 26, minHeight: 20)
                }
                .buttonStyle(DeckButton(on: deck.rollBeats == b, colour: .cyan))
                .help("Hold to roll a \(beatsLabel(b))-beat loop; let go and the track carries on where it would have been")
                .midi(.roll(deck.index, DeckModel.rollSizes.firstIndex(of: b) ?? 0))
            }
            Spacer(minLength: 0)
            Button { deck.beatJump(forward: false) } label: { Image(systemName: "backward.end.fill").frame(minWidth: 20, minHeight: 20) }
                .buttonStyle(DeckButton(on: false, colour: .white)).help("Beat jump back \(beatsLabel(deck.jumpBeats)) beats (a loop moves too)")
                .midi(.jumpBack(deck.index))
            Menu {
                ForEach([1.0, 2, 4, 8, 16, 32, 64], id: \.self) { b in
                    Button { deck.jumpBeats = b } label: {
                        Text(b >= 4 ? "\(Int(b)) beats (\(Int(b / 4)) bar\(b == 4 ? "" : "s"))" : "\(Int(b)) beat\(b == 1 ? "" : "s")")
                        if deck.jumpBeats == b { Image(systemName: "checkmark") }
                    }
                }
            } label: {
                Text(beatsLabel(deck.jumpBeats)).font(.system(size: 11, weight: .semibold).monospacedDigit())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Beat jump size")
            Button { deck.beatJump(forward: true) } label: { Image(systemName: "forward.end.fill").frame(minWidth: 20, minHeight: 20) }
                .buttonStyle(DeckButton(on: false, colour: .white)).help("Beat jump on \(beatsLabel(deck.jumpBeats)) beats (a loop moves too)")
                .midi(.jumpForward(deck.index))
        }
    }

    private func beatsLabel(_ b: Double) -> String {
        if b == 0.75 { return "3/4" }
        return b < 1 ? "1/\(Int((1 / b).rounded()))" : "\(Int(b))"
    }

    /// The beat effect: which, its length in beats, how much, and on (DJ-5).
    private var effect: some View {
        HStack(spacing: 4) {
            Text("FX").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.muted)
            Menu {
                ForEach(FXKind.allCases) { k in
                    Button { deck.fxKind = k } label: {
                        Text(k.name)
                        if deck.fxKind == k { Image(systemName: "checkmark") }
                    }
                }
            } label: {
                Text(deck.fxKind.name).font(.system(size: 11, weight: .semibold))
            }
            .menuStyle(.borderlessButton)
            .frame(width: 74)
            .help("Choose the effect")
            .midi(.fxSelect(deck.index))
            if !deck.fxKind.beatChoices.isEmpty {
                Button { deck.fxBeatsStep(-1) } label: { Image(systemName: "chevron.left").font(.system(size: 9, weight: .bold)).frame(minWidth: 16, minHeight: 20) }
                    .buttonStyle(DeckButton(on: false, colour: .white)).help("Shorter").midi(.fxBeatsDown(deck.index))
                Text(beatsLabel(deck.fxBeats)).font(.system(size: 11, weight: .semibold).monospacedDigit()).frame(minWidth: 30)
                    .help(deck.fxKind == .echo ? "The echo's delay, in beats" : deck.fxKind == .gate ? "How often the gate chops, in beats" : "How long one sweep takes, in beats")
                Button { deck.fxBeatsStep(1) } label: { Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).frame(minWidth: 16, minHeight: 20) }
                    .buttonStyle(DeckButton(on: false, colour: .white)).help("Longer").midi(.fxBeatsUp(deck.index))
            }
            Spacer(minLength: 0)
            Slider(value: $deck.fxDepth, in: 0...1)
                .controlSize(.mini)
                .frame(width: compact ? 60 : 90)
                .help("Depth: \(deck.fxKind.depthName.lowercased())")
                .midi(.fxDepth(deck.index))
            Button { deck.fxOn.toggle() } label: {
                Text("ON").font(.system(size: 10, weight: .bold)).frame(minWidth: 30, minHeight: 20)
            }
            .buttonStyle(DeckButton(on: deck.fxOn, colour: .mint))
            .help(deck.fxOn ? "Turn the \(deck.fxKind.name.lowercased()) off\(deck.fxKind.hasTail ? " (its tail rings out)" : "")" : "Turn the \(deck.fxKind.name.lowercased()) on, locked to the beat")
            .midi(.fxOn(deck.index))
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

/// A button that acts while held: pressed, then released (loop rolls).
struct HoldButton<Label: View>: View {
    let onPress: () -> Void
    let onRelease: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var down = false

    var body: some View {
        Button {} label: { label() }
            .simultaneousGesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in if !down { down = true; onPress() } }
                .onEnded { _ in down = false; onRelease() })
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
                // Four decks: C A | master | B D, as on a four-channel mixer.
                if app.decks.count > 2 { channel(app.decks[2], faderInside: .trailing) }
                channel(app.decks[0], faderInside: .trailing)
                VStack(spacing: 6) {
                    Knob(label: "MASTER", value: $app.master, range: 0...1, reset: 0.85, colour: .white, size: 30)
                        .midi(.master)
                    MasterMeter().frame(width: 8, height: compact ? 36 : 52)
                    Knob(label: "CUE MIX", value: $app.cueMix, range: 0...1, reset: 0.3, colour: .white, size: 22)
                    Knob(label: "PHONES", value: $app.headphones, range: 0...1, reset: 0.8, colour: .white, size: 22)
                }
                channel(app.decks[1], faderInside: .leading)
                if app.decks.count > 3 { channel(app.decks[3], faderInside: .leading) }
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
            if app.decks.count > 2 { CrossfaderSide(deck: d) }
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

/// Which side of the crossfader a channel is on: A, thru (not on it) or B.
struct CrossfaderSide: View {
    let deck: DeckModel
    @Environment(AppModel.self) private var app

    var body: some View {
        let side = deck.crossfaderSide
        HStack(spacing: 1) {
            ForEach([(0, "A"), (2, "·"), (1, "B")], id: \.0) { v, label in
                Button { deck.crossfaderSide = v } label: {
                    Text(label).font(.system(size: 9, weight: .bold)).frame(width: 14, height: 14)
                }
                .buttonStyle(DeckButton(on: side == v, colour: v == 0 ? Theme.deckA : v == 1 ? Theme.deckB : .white))
            }
        }
        .help("Crossfader: deck \(deck.name) on side A, on neither (thru), or on side B")
    }
}

// Readouts that change with the playhead, 30 times a second, are views of their own: reading
// the position in a panel's body would redraw the whole panel each time, and that steals
// frames from the waveforms.

struct TimeLeft: View {
    let deck: DeckModel
    var size: CGFloat = 24
    var body: some View {
        Text(formatTime(deck.timeLeft, negative: true))
            .font(.system(size: size, weight: .semibold).monospacedDigit())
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
