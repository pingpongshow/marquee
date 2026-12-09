import Foundation

/// Ready-made mappings for popular controllers (DJ-7), used when one is plugged in: no MIDI
/// learn needed. The numbers come from the controllers' mappings in the open-source Mixxx
/// project (the makers don't publish MIDI lists for these models). Anything learned by hand
/// wins over them.
struct ControllerPreset: Identifiable {
    let id: String
    let name: String
    /// Matched (case-insensitively) inside the controller's MIDI port name.
    let match: [String]
    let mappings: [String: MIDIAction]
    /// 14-bit controls: the low-byte control's key → its high-byte key.
    let fine: [String: String]
    /// Jog wheels count from 64 (64 = still) rather than in two's complement.
    let jogFrom64: Bool
    /// Jog messages per turn (for scratching at record speed).
    let ticksPerTurn: Double
    /// The tempo fader reads the other way round.
    let invertPitch: Bool
    /// LEDs: per deck, the (status, note) of play, cue, sync and headphones, and of pads 1–8.
    let leds: [Int: DeckLEDs]
    let ledOff: UInt8
    /// Sent when the controller is found, and (for some) every 200 ms to keep it talking.
    let hello: [[UInt8]]
    let keepAlive: [UInt8]?

    struct DeckLEDs {
        var play, cue, sync, headphones: (UInt8, UInt8)
        var pads: [(UInt8, UInt8)]
    }
}

private func note(_ ch: Int, _ n: Int) -> String { "note:\(ch):\(n)" }
private func cc(_ ch: Int, _ n: Int) -> String { "cc:\(ch):\(n)" }

extension ControllerPreset {
    static let all: [ControllerPreset] = [pioneer("DDJ-FLX4", keepAlive: [0xF0, 0x00, 0x40, 0x05, 0x00, 0x00, 0x04, 0x05, 0x00, 0x50, 0x02, 0xF7]),
                                         pioneer("DDJ-400", hello: [[0xF0, 0x00, 0x40, 0x05, 0x00, 0x00, 0x02, 0x06, 0x00, 0x03, 0x01, 0xF7]]),
                                         numark("Mixtrack Platinum FX", decks: 4), numark("Mixtrack Pro FX", decks: 2),
                                         hercules("DJControl Inpulse 300", ticks: 248, fine: false),
                                         hercules("DJControl Inpulse 500", ticks: 720, fine: true)]

    /// Pioneer DDJ-FLX4 and DDJ-400: deck controls on channels 1 and 2, pads (hot cue mode) on
    /// 8 and 10, the mixer's filter, crossfader and browser on 7; most knobs and faders 14-bit.
    static func pioneer(_ model: String, hello: [[UInt8]] = [], keepAlive: [UInt8]? = nil) -> ControllerPreset {
        var m: [String: MIDIAction] = [:], fine: [String: String] = [:], leds: [Int: DeckLEDs] = [:]
        func fine14(_ ch: Int, _ msb: Int, _ a: MIDIAction) { m[cc(ch, msb)] = a; fine[cc(ch, msb + 0x20)] = cc(ch, msb) }
        for d in 0..<2 {
            m[note(d, 0x0B)] = .play(d); m[note(d, 0x0C)] = .cue(d); m[note(d, 0x58)] = .sync(d)
            m[note(d, 0x10)] = .loopIn(d); m[note(d, 0x11)] = .loopOut(d); m[note(d, 0x4D)] = .reloop(d)
            m[note(d, 0x51)] = .jumpBack(d); m[note(d, 0x53)] = .jumpForward(d)
            m[note(d, 0x54)] = .headphoneCue(d)
            m[note(d, 0x36)] = .jogTouch(d)
            m[cc(d, 0x22)] = .jogTurn(d); m[cc(d, 0x23)] = .jog(d); m[cc(d, 0x21)] = .jog(d)
            fine14(d, 0x00, .pitch(d)); fine14(d, 0x13, .volume(d))
            fine14(d, 0x07, .high(d)); fine14(d, 0x0B, .mid(d)); fine14(d, 0x0F, .low(d)); fine14(d, 0x04, .trim(d))
            fine14(6, 0x17 + d, .filter(d))
            let pads = 7 + 2 * d
            for p in 0..<8 { m[note(pads, p)] = .hotCue(d, p + 1) }
            m[note(6, 0x46 + d)] = .loadSelected(d)
            leds[d] = DeckLEDs(play: (UInt8(0x90 + d), 0x0B), cue: (UInt8(0x90 + d), 0x0C), sync: (UInt8(0x90 + d), 0x58),
                               headphones: (UInt8(0x90 + d), 0x54), pads: (0..<8).map { (UInt8(0x90 + pads), UInt8($0)) })
        }
        fine14(6, 0x1F, .crossfader)
        fine14(6, 0x0C, .cueMix)
        m[cc(6, 0x40)] = .browse
        m[note(6, 0x41)] = .loadSelected(-1)
        return ControllerPreset(id: model, name: "Pioneer \(model)", match: [model], mappings: m, fine: fine, jogFrom64: true, ticksPerTurn: 720,
                                invertPitch: true, leds: leds, ledOff: 0, hello: hello, keepAlive: keepAlive)
    }

    /// Numark Mixtrack FX: deck controls on the deck's channel (the Platinum's decks 3 and 4 on
    /// channels 3 and 4), pads on 5–8, the crossfader and browser on 16.
    static func numark(_ model: String, decks: Int) -> ControllerPreset {
        var m: [String: MIDIAction] = [:], leds: [Int: DeckLEDs] = [:]
        for d in 0..<decks {
            m[note(d, 0x00)] = .play(d); m[note(d, 0x01)] = .cue(d); m[note(d, 0x02)] = .sync(d)
            m[note(d, 0x06)] = .jogTouch(d); m[cc(d, 0x06)] = .jogTurn(d)
            m[note(d, 0x1B)] = .headphoneCue(d)
            m[cc(d, 0x09)] = .pitch(d)
            m[cc(d, 0x1C)] = .volume(d); m[cc(d, 0x17)] = .high(d); m[cc(d, 0x18)] = .mid(d); m[cc(d, 0x19)] = .low(d)
            m[cc(d, 0x1A)] = .filter(d); m[cc(d, 0x16)] = .trim(d)
            let pads = 4 + d
            for p in 0..<8 { m[note(pads, 0x14 + p)] = .hotCue(d, p + 1) }
            m[note(pads, 0x40)] = .loop(d); m[note(pads, 0x34)] = .loopHalve(d); m[note(pads, 0x35)] = .loopDouble(d)
            m[note(15, 0x02 + d)] = .loadSelected(d)
            leds[d] = DeckLEDs(play: (UInt8(0x90 + d), 0x00), cue: (UInt8(0x90 + d), 0x01), sync: (UInt8(0x90 + d), 0x02),
                               headphones: (UInt8(0x90 + d), 0x1B), pads: (0..<8).map { (UInt8(0x90 + pads), UInt8(0x14 + $0)) })
        }
        m[cc(15, 0x08)] = .crossfader
        m[cc(14, 0x23)] = .master
        m[cc(15, 0x00)] = .browse
        m[note(15, 0x06)] = .loadSelected(-1)
        var hello: [[UInt8]] = [[0xF0, 0x7E, 0x00, 0x06, 0x01, 0xF7], [0xF0, 0x00, 0x20, 0x7F, 0x03, 0x01, 0xF7]]
        if decks == 4 { hello += [[0x90, 0x08, 0x7F], [0x91, 0x08, 0x7F]] } // start on decks 1 and 2
        return ControllerPreset(id: model, name: "Numark \(model)", match: [model], mappings: m, fine: [:], jogFrom64: false, ticksPerTurn: 1024,
                                invertPitch: true, leds: leds, ledOff: 1, hello: hello, keepAlive: nil)
    }

    /// Hercules DJControl Inpulse: decks on channels 2 and 3 (shifted controls three higher),
    /// pads on 7 and 8, the crossfader and browser on 1.
    static func hercules(_ model: String, ticks: Double, fine wide: Bool) -> ControllerPreset {
        var m: [String: MIDIAction] = [:], fine: [String: String] = [:], leds: [Int: DeckLEDs] = [:]
        func knob(_ ch: Int, _ n: Int, _ a: MIDIAction) {
            m[cc(ch, n)] = a
            if wide { fine[cc(ch, n + 0x20)] = cc(ch, n) }
        }
        for d in 0..<2 {
            let ch = d + 1
            m[note(ch, 0x07)] = .play(d); m[note(ch, 0x06)] = .cue(d); m[note(ch, 0x05)] = .sync(d)
            m[note(ch, 0x09)] = .loopIn(d); m[note(ch, 0x0A)] = .loopOut(d)
            m[note(ch, 0x0C)] = .headphoneCue(d); m[note(ch, 0x0D)] = .loadSelected(d)
            m[note(ch, 0x08)] = .jogTouch(d); m[cc(ch, 0x0A)] = .jogTurn(d); m[cc(ch, 0x09)] = .jog(d)
            m[cc(ch, 0x08)] = .pitch(d); fine[cc(ch, 0x28)] = cc(ch, 0x08)
            knob(ch, 0x00, .volume(d)); knob(ch, 0x02, .low(d)); knob(ch, 0x03, .mid(d)); knob(ch, 0x04, .high(d)); knob(ch, 0x05, .trim(d))
            m[cc(ch, 0x01)] = .filter(d)
            if wide { m[cc(ch, 0x0E)] = .loopSize(d); m[note(ch, 0x2C)] = .loop(d) }
            let pads = 6 + d
            for p in 0..<8 { m[note(pads, p)] = .hotCue(d, p + 1) }
            // Roll pad mode: the top and bottom rows roll 1/8 to 1 beat.
            for p in 0..<8 { m[note(pads, 0x10 + p)] = .roll(d, p % 4) }
            leds[d] = DeckLEDs(play: (UInt8(0x90 + ch), 0x07), cue: (UInt8(0x90 + ch), 0x06), sync: (UInt8(0x90 + ch), 0x05),
                               headphones: (UInt8(0x90 + ch), 0x0C), pads: (0..<8).map { (UInt8(0x90 + pads), UInt8($0)) })
        }
        m[cc(0, 0x00)] = .crossfader
        m[cc(0, 0x01)] = .browse
        m[note(0, 0x00)] = .loadSelected(-1)
        return ControllerPreset(id: model, name: "Hercules \(model)", match: [model], mappings: m, fine: fine, jogFrom64: false, ticksPerTurn: ticks,
                                invertPitch: false, leds: leds, ledOff: 0, hello: [[0xB0, 0x7F, 0x7F]], keepAlive: nil)
    }
}
