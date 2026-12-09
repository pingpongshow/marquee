import CoreMIDI
import DJEngine
import Foundation
import Observation
import SwiftUI

/// What a MIDI control can do (DJ-7).
enum MIDIAction: Codable, Hashable {
    case play(Int), cue(Int), sync(Int), hotCue(Int, Int), loop(Int), pitch(Int), jog(Int)
    case volume(Int), low(Int), mid(Int), high(Int), filter(Int), headphoneCue(Int)
    case keyUp(Int), keyDown(Int), keyMatch(Int)
    case jumpBack(Int), jumpForward(Int), roll(Int, Int), loopHalve(Int), loopDouble(Int)
    case crossfader, master, pauseMix

    var name: String {
        func d(_ i: Int) -> String { "Deck \(Theme.deckName(i))" }
        switch self {
        case let .play(i): return "\(d(i)) play"
        case let .cue(i): return "\(d(i)) cue"
        case let .sync(i): return "\(d(i)) sync"
        case let .hotCue(i, n): return "\(d(i)) hot cue \(n)"
        case let .loop(i): return "\(d(i)) loop"
        case let .pitch(i): return "\(d(i)) pitch"
        case let .jog(i): return "\(d(i)) jog wheel"
        case let .volume(i): return "\(d(i)) fader"
        case let .low(i): return "\(d(i)) low"
        case let .mid(i): return "\(d(i)) mid"
        case let .high(i): return "\(d(i)) high"
        case let .filter(i): return "\(d(i)) filter"
        case let .headphoneCue(i): return "\(d(i)) headphones"
        case let .keyUp(i): return "\(d(i)) key up"
        case let .keyDown(i): return "\(d(i)) key down"
        case let .keyMatch(i): return "\(d(i)) match key"
        case let .jumpBack(i): return "\(d(i)) beat jump back"
        case let .jumpForward(i): return "\(d(i)) beat jump on"
        case let .roll(i, n): return "\(d(i)) loop roll \(["1/8", "1/4", "1/2", "1"][min(max(n, 0), 3)])"
        case let .loopHalve(i): return "\(d(i)) halve loop"
        case let .loopDouble(i): return "\(d(i)) double loop"
        case .crossfader: return "Crossfader"
        case .master: return "Master level"
        case .pauseMix: return "Pause mix"
        }
    }
}

/// CoreMIDI input with MIDI-learn: right-click a control, choose Learn MIDI, move the control
/// on the controller. Mappings are saved on this Mac.
@MainActor @Observable
final class MIDIController {
    @ObservationIgnored unowned let app: AppModel
    private(set) var learning: MIDIAction?
    private(set) var mappings: [String: MIDIAction] = [:]
    private(set) var sources: [String] = []
    private(set) var lastMessage: String?
    @ObservationIgnored private var client = MIDIClientRef()
    @ObservationIgnored private var port = MIDIPortRef()

    init(app: AppModel) {
        self.app = app
        if let data = UserDefaults.standard.data(forKey: "midiMappings"), let m = try? JSONDecoder().decode([String: MIDIAction].self, from: data) {
            mappings = m
        }
        setUp()
    }

    private func setUp() {
        let status = MIDIClientCreateWithBlock("Marquee DJ" as CFString, &client) { [weak self] _ in
            Task { @MainActor in self?.connectAll() }
        }
        guard status == noErr else { return }
        MIDIInputPortCreateWithProtocol(client, "Input" as CFString, ._1_0, &port) { [weak self] list, _ in
            let words = Self.messages(list)
            Task { @MainActor in for w in words { self?.received(w) } }
        }
        connectAll()
    }

    private func connectAll() {
        var names: [String] = []
        for i in 0..<MIDIGetNumberOfSources() {
            let src = MIDIGetSource(i)
            MIDIPortConnectSource(port, src, nil)
            var name: Unmanaged<CFString>?
            if MIDIObjectGetStringProperty(src, kMIDIPropertyDisplayName, &name) == noErr, let n = name?.takeRetainedValue() {
                names.append(n as String)
            }
        }
        sources = names
    }

    /// MIDI 1.0 channel voice messages from a universal packet list: (status, data1, data2).
    nonisolated private static func messages(_ list: UnsafePointer<MIDIEventList>) -> [(UInt8, UInt8, UInt8)] {
        var out: [(UInt8, UInt8, UInt8)] = []
        for packet in list.unsafeSequence() {
            let words = MIDIEventPacket.WordCollection(packet)
            for w in words {
                let type = (w >> 28) & 0xF
                guard type == 0x2 else { continue } // MIDI 1.0 channel voice
                out.append((UInt8((w >> 16) & 0xFF), UInt8((w >> 8) & 0x7F), UInt8(w & 0x7F)))
            }
        }
        return out
    }

    func learn(_ a: MIDIAction) {
        learning = a
        app.message("Move the control on your controller for “\(a.name)”…")
    }

    func cancelLearning() { learning = nil }

    func forget(_ a: MIDIAction) {
        mappings = mappings.filter { $0.value != a }
        save()
    }

    func mapping(for a: MIDIAction) -> String? { mappings.first { $0.value == a }?.key }

    private func save() {
        if let data = try? JSONEncoder().encode(mappings) { UserDefaults.standard.set(data, forKey: "midiMappings") }
    }

    private func received(_ m: (UInt8, UInt8, UInt8)) {
        let kind = m.0 & 0xF0
        let channel = m.0 & 0x0F
        guard kind == 0x90 || kind == 0x80 || kind == 0xB0 else { return }
        let key = "\(kind == 0xB0 ? "cc" : "note"):\(channel):\(m.1)"
        lastMessage = key
        if let a = learning {
            if kind == 0x80 || (kind == 0x90 && m.2 == 0) { return }
            mappings = mappings.filter { $0.value != a }
            mappings[key] = a
            learning = nil
            save()
            app.message("“\(a.name)” is on \(key).")
            return
        }
        guard let action = mappings[key] else { return }
        let pressed = kind == 0x90 && m.2 > 0
        let value = Double(m.2) / 127
        perform(action, pressed: pressed, value: value, raw: m.2, isCC: kind == 0xB0)
    }

    private func perform(_ a: MIDIAction, pressed: Bool, value: Double, raw: UInt8, isCC: Bool) {
        let decks = app.decks
        func deck(_ i: Int) -> DeckModel? { decks.indices.contains(i) ? decks[i] : nil }
        switch a {
        case let .play(i): if pressed || (isCC && raw > 63) { deck(i)?.togglePlay() }
        case let .cue(i): if pressed || (isCC && raw > 63) { deck(i)?.cueButton() }
        case let .sync(i): if pressed || (isCC && raw > 63) { deck(i)?.sync() }
        case let .hotCue(i, n): if pressed || (isCC && raw > 63) { deck(i)?.padPressed(n) }
        case let .loop(i):
            if pressed || (isCC && raw > 63) {
                if deck(i)?.loopBeats != nil { deck(i)?.loop(nil) } else { deck(i)?.loop(4) }
            }
        case let .pitch(i): if let d = deck(i) { d.setPitch((value * 2 - 1) * d.pitchRange) }
        case let .jog(i):
            // Relative: 1…63 forwards, 65…127 backwards.
            let delta = raw < 64 ? Double(raw) : Double(raw) - 128
            deck(i)?.nudge(delta)
        case let .volume(i): deck(i)?.touched(.volume(i)); deck(i)?.volume = value
        case let .low(i): deck(i)?.touched(.low(i)); deck(i)?.low = value * 2 - 1
        case let .mid(i): deck(i)?.touched(.mid(i)); deck(i)?.mid = value * 2 - 1
        case let .high(i): deck(i)?.touched(.high(i)); deck(i)?.high = value * 2 - 1
        case let .filter(i): deck(i)?.touched(.filter(i)); deck(i)?.filter = value * 2 - 1
        case let .headphoneCue(i): if pressed || (isCC && raw > 63) { deck(i)?.cue.toggle() }
        case let .keyUp(i): if pressed || (isCC && raw > 63) { deck(i)?.keyShift += 1 }
        case let .keyDown(i): if pressed || (isCC && raw > 63) { deck(i)?.keyShift -= 1 }
        case let .keyMatch(i): if pressed || (isCC && raw > 63), let d = deck(i) { d.keyShift == 0 ? d.matchKey() : (d.keyShift = 0) }
        case let .jumpBack(i): if pressed || (isCC && raw > 63) { deck(i)?.beatJump(forward: false) }
        case let .jumpForward(i): if pressed || (isCC && raw > 63) { deck(i)?.beatJump(forward: true) }
        case let .roll(i, n):
            let b = DeckModel.rollSizes[min(max(n, 0), DeckModel.rollSizes.count - 1)]
            if pressed || (isCC && raw > 63) { deck(i)?.rollStart(b) } else { deck(i)?.rollEnd(b) }
        case let .loopHalve(i): if pressed || (isCC && raw > 63) { deck(i)?.halveLoop() }
        case let .loopDouble(i): if pressed || (isCC && raw > 63) { deck(i)?.doubleLoop() }
        case .crossfader: app.engine.takeOver(.crossfader); app.crossfader = value * 2 - 1
        case .master: app.master = value
        case .pauseMix: if (pressed || (isCC && raw > 63)) && app.canPauseMix { app.toggleMixPause() }
        }
    }
}

/// Right-click → Learn MIDI on any control.
struct MIDILearnable: ViewModifier {
    let action: MIDIAction
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content
            .overlay {
                if app.midi.learning == action {
                    RoundedRectangle(cornerRadius: 6).stroke(Theme.gold, lineWidth: 2).allowsHitTesting(false)
                }
            }
            .contextMenu {
                Button("Learn MIDI for \(action.name)") { app.midi.learn(action) }
                if let m = app.midi.mapping(for: action) {
                    Button("Forget \(m)") { app.midi.forget(action) }
                }
            }
    }
}

extension View {
    func midi(_ a: MIDIAction) -> some View { modifier(MIDILearnable(action: a)) }
}
