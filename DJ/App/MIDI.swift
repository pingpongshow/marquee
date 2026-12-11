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
    case jogTouch(Int), jogTurn(Int), loopIn(Int), loopOut(Int), reloop(Int), loopSize(Int), trim(Int)
    case cueMix, browse, loadSelected(Int)
    case jumpBack(Int), jumpForward(Int), roll(Int, Int), loopHalve(Int), loopDouble(Int)
    case crossfader, master, pauseMix
    case fxOn(Int), fxDepth(Int), fxSelect(Int), fxBeatsDown(Int), fxBeatsUp(Int)
    /// A stem (DJ-10, `Stem` raw value): mute it or bring it back, or its level.
    case stemMute(Int, Int), stemLevel(Int, Int), mashup(Int)
    /// The second effect slot, slip mode, stem loops and effects on one stem (DJ-10), the
    /// sampler's pads and level.
    case fx2On(Int), fx2Depth(Int), fx2Select(Int), fx2BeatsDown(Int), fx2BeatsUp(Int)
    case slip(Int), stemLoop(Int, Int), stemFX(Int, Int), samplerPad(Int), samplerLevel

    var isPitch: Bool { if case .pitch = self { true } else { false } }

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
        case let .jogTouch(i): return "\(d(i)) jog wheel touch"
        case let .jogTurn(i): return "\(d(i)) jog wheel (scratch when touched)"
        case let .loopIn(i): return "\(d(i)) loop in"
        case let .loopOut(i): return "\(d(i)) loop out"
        case let .reloop(i): return "\(d(i)) reloop"
        case let .loopSize(i): return "\(d(i)) loop size"
        case let .trim(i): return "\(d(i)) trim"
        case .cueMix: return "Headphone cue mix"
        case .browse: return "Browse tracks"
        case let .loadSelected(i): return i < 0 ? "Load the selected track" : "Load the selected track on \(d(i))"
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
        case let .fxOn(i): return "\(d(i)) effect on"
        case let .fxDepth(i): return "\(d(i)) effect depth"
        case let .fxSelect(i): return "\(d(i)) next effect"
        case let .fxBeatsDown(i): return "\(d(i)) effect shorter"
        case let .fxBeatsUp(i): return "\(d(i)) effect longer"
        case let .stemMute(i, s): return "\(d(i)) \(Stem(rawValue: s)?.name.lowercased() ?? "stem") on/off"
        case let .stemLevel(i, s): return "\(d(i)) \(Stem(rawValue: s)?.name.lowercased() ?? "stem") level"
        case let .mashup(i): return "\(d(i)) mashup"
        case let .fx2On(i): return "\(d(i)) effect 2 on"
        case let .fx2Depth(i): return "\(d(i)) effect 2 depth"
        case let .fx2Select(i): return "\(d(i)) next effect 2"
        case let .fx2BeatsDown(i): return "\(d(i)) effect 2 shorter"
        case let .fx2BeatsUp(i): return "\(d(i)) effect 2 longer"
        case let .slip(i): return "\(d(i)) slip"
        case let .stemLoop(i, s): return "\(d(i)) \(Stem(rawValue: s)?.name.lowercased() ?? "stem") loop"
        case let .stemFX(i, s): return "\(d(i)) effects on the \(Stem(rawValue: s)?.name.lowercased() ?? "stem")"
        case let .samplerPad(n): return "Sampler pad \(n + 1)"
        case .samplerLevel: return "Sampler level"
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
    @ObservationIgnored private var outPort = MIDIPortRef()
    /// The connected controller with a built-in mapping, and where its LEDs are.
    private(set) var preset: ControllerPreset?
    @ObservationIgnored private var destination: MIDIEndpointRef?
    @ObservationIgnored private var ledState: [String: UInt8] = [:]
    @ObservationIgnored private var high: [String: UInt8] = [:]
    @ObservationIgnored private var ticks = 0
    /// Use the built-in mapping of a known controller (on by default).
    var usePresets = UserDefaults.standard.object(forKey: "midiPresets") as? Bool ?? true {
        didSet { UserDefaults.standard.set(usePresets, forKey: "midiPresets"); ledState = [:]; if usePresets { greet() } }
    }
    /// Tempo faders the other way round (if a controller's reads backwards).
    var reversePitch = UserDefaults.standard.bool(forKey: "midiReversePitch") {
        didSet { UserDefaults.standard.set(reversePitch, forKey: "midiReversePitch") }
    }
    /// How far a jog wheel moves the record when scratching (1 = like a turntable).
    var jogSensitivity = UserDefaults.standard.object(forKey: "midiJogSensitivity") as? Double ?? 1 {
        didSet { UserDefaults.standard.set(jogSensitivity, forKey: "midiJogSensitivity") }
    }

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
        MIDIOutputPortCreate(client, "Output" as CFString, &outPort)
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
        // A controller with a built-in mapping, and its output for the LEDs.
        let found = ControllerPreset.all.first { p in names.contains { n in p.match.contains { n.localizedCaseInsensitiveContains($0) } } }
        destination = nil
        if let found {
            for i in 0..<MIDIGetNumberOfDestinations() {
                let dst = MIDIGetDestination(i)
                var name: Unmanaged<CFString>?
                if MIDIObjectGetStringProperty(dst, kMIDIPropertyDisplayName, &name) == noErr, let n = name?.takeRetainedValue() as String?,
                   found.match.contains(where: { n.localizedCaseInsensitiveContains($0) }) {
                    destination = dst
                    break
                }
            }
        }
        if found?.id != preset?.id {
            preset = found
            ledState = [:]
            if let found { app.message("\(found.name) connected: its controls are mapped (Settings → MIDI).") }
            greet()
        }
    }

    /// The controller's start-up messages (stop a demo light show, report its knobs).
    private func greet() {
        guard usePresets, let p = preset, let dst = destination else { return }
        for m in p.hello { send(m, to: dst) }
    }

    /// LEDs follow the decks, and some controllers need a message now and then to keep talking
    /// (30 times a second, from the app's clock).
    func tick() {
        guard usePresets, let p = preset, let dst = destination else { return }
        ticks += 1
        if let k = p.keepAlive, ticks % 6 == 0 { send(k, to: dst) }
        guard ticks % 2 == 0 else { return }
        func led(_ at: (UInt8, UInt8), _ on: Bool) {
            let key = "\(at.0):\(at.1)", v: UInt8 = on ? 0x7F : p.ledOff
            if ledState[key] != v { ledState[key] = v; send([at.0, at.1, v], to: dst) }
        }
        for (i, l) in p.leds where app.allDecks.indices.contains(i) {
            let d = app.allDecks[i]
            led(l.play, d.playing)
            led(l.cue, d.hasTrack && !d.playing)
            led(l.sync, d.syncOn)
            led(l.headphones, d.cue)
            for (k, pad) in l.pads.enumerated() { led(pad, d.pads[k + 1] != nil) }
        }
    }

    /// Sends a short message or a SysEx (F0 … F7) as universal MIDI packets.
    private func send(_ bytes: [UInt8], to dst: MIDIEndpointRef) {
        var messages: [[UInt32]] = []
        if bytes.first == 0xF0 {
            let data = Array(bytes.dropFirst().prefix { $0 != 0xF7 })
            let chunks = data.isEmpty ? [[]] : stride(from: 0, to: data.count, by: 6).map { Array(data[$0..<min($0 + 6, data.count)]) }
            for (k, c) in chunks.enumerated() {
                let status: UInt32 = chunks.count == 1 ? 0 : (k == 0 ? 1 : (k == chunks.count - 1 ? 3 : 2))
                let b = (c + [UInt8](repeating: 0, count: 6)).prefix(6).map(UInt32.init)
                messages.append([(0x3 << 28) | (status << 20) | (UInt32(c.count) << 16) | (b[0] << 8) | b[1], (b[2] << 24) | (b[3] << 16) | (b[4] << 8) | b[5]])
            }
        } else if bytes.count == 3 {
            messages.append([(0x2 << 28) | (UInt32(bytes[0]) << 16) | (UInt32(bytes[1]) << 8) | UInt32(bytes[2])])
        }
        let size = 1024
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: MIDIEventList.self, capacity: 1)
        var packet: UnsafeMutablePointer<MIDIEventPacket>? = MIDIEventListInit(list, ._1_0)
        for m in messages {
            guard let p = packet else { break }
            packet = m.withUnsafeBufferPointer { MIDIEventListAdd(list, size, p, 0, m.count, $0.baseAddress!) }
        }
        MIDISendEventList(outPort, dst, list)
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
        let pressed = kind == 0x90 && m.2 > 0
        if let action = mappings[key] {
            perform(action, pressed: pressed, value: Double(m.2) / 127, raw: m.2, isCC: kind == 0xB0, preset: nil)
            return
        }
        guard usePresets, let p = preset else { return }
        if kind == 0xB0, let hi = p.fine[key] {
            // The low byte of a 14-bit control: the full value, with the high byte sent before it.
            guard let action = mappings[hi] ?? p.mappings[hi], let h = high[hi] else { return }
            let v = Double(Int(h) << 7 | Int(m.2)) / 16383
            perform(action, pressed: false, value: v, raw: h, isCC: true, preset: mappings[hi] == nil ? p : nil)
            return
        }
        guard let action = p.mappings[key] else { return }
        if kind == 0xB0 { high[key] = m.2 }
        perform(action, pressed: pressed, value: Double(m.2) / 127, raw: m.2, isCC: kind == 0xB0, preset: p)
    }

    /// A jog wheel's or encoder's step: −63…63.
    private func steps(_ raw: UInt8, from64: Bool) -> Double { from64 ? Double(Int(raw) - 64) : (raw < 64 ? Double(raw) : Double(raw) - 128) }

    private func perform(_ a: MIDIAction, pressed: Bool, value: Double, raw: UInt8, isCC: Bool, preset p: ControllerPreset?) {
        let decks = app.decks
        let from64 = p?.jogFrom64 ?? false
        // A built-in mapping's jog sends many small steps a turn; a learned one, a few.
        let bend = p.map { 64 / $0.ticksPerTurn } ?? 1
        let value = a.isPitch && ((p?.invertPitch ?? false) != reversePitch) ? 1 - value : value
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
            deck(i)?.nudge(steps(raw, from64: from64) * bend)
        case let .jogTouch(i): deck(i)?.touchPlatter(pressed || (isCC && raw > 63))
        case let .jogTurn(i):
            guard let d = deck(i) else { return }
            let s = steps(raw, from64: from64)
            if d.deck.isScratching {
                // At 33⅓ rpm a turn is 1.8 s of the record.
                d.deck.scratchMove(s / (p?.ticksPerTurn ?? 128) * 1.8 * jogSensitivity)
            } else {
                d.nudge(s * bend)
            }
        case let .loopIn(i): if pressed || (isCC && raw > 63) { deck(i)?.loopIn() }
        case let .loopOut(i): if pressed || (isCC && raw > 63) { deck(i)?.loopOut() }
        case let .reloop(i): if pressed || (isCC && raw > 63) { deck(i)?.reloop() }
        case let .loopSize(i):
            let s = steps(raw, from64: false)
            if s > 0 { deck(i)?.doubleLoop() } else if s < 0 { deck(i)?.halveLoop() }
        case let .trim(i): deck(i)?.trim = (value * 2 - 1) * 12
        case .cueMix: app.cueMix = value
        case .browse: app.library.browse(by: Int(steps(raw, from64: false)))
        case let .loadSelected(i): if pressed || (isCC && raw > 63) { app.library.loadSelected(on: i) }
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
        case let .fxOn(i): if pressed || (isCC && raw > 63) { deck(i)?.fxOn.toggle() }
        case let .fxDepth(i): deck(i)?.fxDepth = value
        case let .fxSelect(i): if pressed || (isCC && raw > 63) { deck(i)?.fxNext() }
        case let .fxBeatsDown(i): if pressed || (isCC && raw > 63) { deck(i)?.fxBeatsStep(-1) }
        case let .fxBeatsUp(i): if pressed || (isCC && raw > 63) { deck(i)?.fxBeatsStep(1) }
        case let .stemMute(i, s): if pressed || (isCC && raw > 63), let st = Stem(rawValue: s) { deck(i)?.toggleStem(st) }
        case let .stemLevel(i, s): if let st = Stem(rawValue: s) { deck(i)?.setStem(st, value) }
        case let .mashup(i): if pressed || (isCC && raw > 63) { deck(i)?.mashup() }
        case let .fx2On(i): if pressed || (isCC && raw > 63) { deck(i)?.fx2On.toggle() }
        case let .fx2Depth(i): deck(i)?.fx2Depth = value
        case let .fx2Select(i):
            if pressed || (isCC && raw > 63), let d = deck(i) {
                let all = FXKind.allCases
                d.fx2Kind = all[((all.firstIndex(of: d.fx2Kind) ?? 0) + 1) % all.count]
            }
        case let .fx2BeatsDown(i): if pressed || (isCC && raw > 63) { deck(i)?.fx2BeatsStep(-1) }
        case let .fx2BeatsUp(i): if pressed || (isCC && raw > 63) { deck(i)?.fx2BeatsStep(1) }
        case let .slip(i): if pressed || (isCC && raw > 63) { deck(i)?.slip.toggle() }
        case let .stemLoop(i, s): if pressed || (isCC && raw > 63), let st = Stem(rawValue: s) { deck(i)?.toggleStemLoop(st) }
        case let .stemFX(i, s): if pressed || (isCC && raw > 63), let st = Stem(rawValue: s) { deck(i)?.stemFX(st) }
        case let .samplerPad(n): if pressed || (isCC && raw > 63) { app.sampler.play(n) }
        case .samplerLevel: app.sampler.level = value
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
