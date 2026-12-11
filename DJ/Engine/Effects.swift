import Foundation

/// The beat effects (DJ-5): each channel has two slots, each playing one, locked to the track's
/// beat grid.
public enum FXKind: Int, CaseIterable, Identifiable, Sendable {
    case echo, reverb, flanger, phaser, gate, crush, noise

    public var id: Int { rawValue }

    public var name: String {
        switch self {
        case .echo: "Echo"
        case .reverb: "Reverb"
        case .flanger: "Flanger"
        case .phaser: "Phaser"
        case .gate: "Gate"
        case .crush: "Crush"
        case .noise: "Noise"
        }
    }

    /// The lengths it offers, in beats: the echo's delay, the sweep of the flanger and phaser,
    /// the gate's chop. Reverb and crush have none.
    public var beatChoices: [Double] {
        switch self {
        case .echo: [0.125, 0.25, 0.5, 0.75, 1, 2, 4]
        case .flanger, .phaser: [1, 2, 4, 8, 16, 32]
        case .gate: [0.0625, 0.125, 0.25, 0.5, 1]
        case .noise: [4, 8, 16, 32, 64]
        case .reverb, .crush: []
        }
    }

    public var defaultBeats: Double {
        switch self {
        case .echo: 0.5
        case .flanger, .phaser: 8
        case .gate: 0.25
        case .noise: 16
        case .reverb, .crush: 1
        }
    }

    /// Echo and reverb are sends: turned off, or with the fader down, their tail rings out.
    public var hasTail: Bool { self == .echo || self == .reverb }

    /// What the depth knob does.
    public var depthName: String {
        switch self {
        case .echo, .reverb: "How loud the echo or reverb is, and (for the echo) how long it repeats"
        case .flanger, .phaser: "How much of the sweep you hear"
        case .gate: "How far the gate closes"
        case .crush: "How rough it gets"
        case .noise: "How loud the noise gets"
        }
    }

    /// What its length in beats is, for its help.
    public var beatsName: String {
        switch self {
        case .echo: "The echo's delay, in beats"
        case .gate: "How often the gate chops, in beats"
        case .noise: "How long the noise takes to rise, in beats"
        default: "How long one sweep takes, in beats"
        }
    }
}

/// One channel's effect, run on the audio thread after the channel fader (DJ-5). Its buffers are
/// allocated once, so nothing is allocated while rendering.
final class BeatFX {
    private let sr: Double
    fileprivate var sampleRateValue: Double { sr }
    // Echo: a ping-pong delay up to 8 seconds.
    private let echoSize: Int
    private let echoL: UnsafeMutablePointer<Float>, echoR: UnsafeMutablePointer<Float>
    private var echoW = 0
    private var echoDelay: Double = 0   // frames, eased towards the beat length
    // Flanger: a short modulated delay.
    private let flSize: Int
    private let flL: UnsafeMutablePointer<Float>, flR: UnsafeMutablePointer<Float>
    private var flW = 0
    // Phaser: four first-order all-passes a side, and the feedback.
    private var phZL = [Float](repeating: 0, count: 4), phZR = [Float](repeating: 0, count: 4)
    private var phFbL: Float = 0, phFbR: Float = 0
    // Reverb: Schroeder–Moorer (eight combs and four all-passes a side, as in Freeverb).
    private var combs: [Comb] = []
    private var allpasses: [AllPass] = []
    // Crush: the held sample.
    private var holdL: Float = 0, holdR: Float = 0, holdCount = 0
    // Gate: the smoothed gain.
    private var gateGain: Float = 1
    // Noise: how far it has risen (frames since it was turned on), a band-pass's state and the
    // noise generator's.
    fileprivate var risen: Double = 0
    fileprivate var nz1L: Float = 0, nz2L: Float = 0, nz1R: Float = 0, nz2R: Float = 0
    fileprivate var seed: UInt32 = 22222

    /// The kind playing now; a change clears the new one's state.
    private var kind: FXKind = .echo
    /// How much of the effect is heard (eased: insert effects fade in and out with no click).
    fileprivate var mix: Float = 0
    /// The send into echo and reverb (eased).
    private var send: Float = 0
    /// The beat phase (beats) when the deck isn't moving, carried on freely.
    private var freePhase: Double = 0
    /// How loud the tail still is (echo and reverb ring on after they're turned off).
    fileprivate(set) var tail: Float = 0

    init(sampleRate: Double) {
        sr = sampleRate
        echoSize = Int(8 * sampleRate)
        echoL = .allocate(capacity: echoSize); echoL.initialize(repeating: 0, count: echoSize)
        echoR = .allocate(capacity: echoSize); echoR.initialize(repeating: 0, count: echoSize)
        flSize = Int(0.02 * sampleRate) + 4
        flL = .allocate(capacity: flSize); flL.initialize(repeating: 0, count: flSize)
        flR = .allocate(capacity: flSize); flR.initialize(repeating: 0, count: flSize)
        let scale = sampleRate / 44100
        let combLengths = [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617]
        let apLengths = [556, 441, 341, 225]
        // The right side is spread by 23 samples, for width.
        for side in 0..<2 {
            for n in combLengths { combs.append(Comb(Int(Double(n + side * 23) * scale))) }
            for n in apLengths { allpasses.append(AllPass(Int(Double(n + side * 23) * scale))) }
        }
    }

    deinit {
        echoL.deallocate(); echoR.deallocate(); flL.deallocate(); flR.deallocate()
        for c in combs { c.free() }
        for a in allpasses { a.free() }
    }

    /// Whether there's anything to render (on, or a tail still ringing).
    var active: Bool { mix > 0.0001 || send > 0.0001 || tail > 0.00001 }

    /// Runs the effect over a block in place.
    /// - Parameters:
    ///   - beat: seconds per beat as heard (the track's beat over its playback rate).
    ///   - phase: beats since a bar line at the block's start, from the grid (nil: carry on freely).
    func process(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int,
                 kind newKind: FXKind, on: Bool, depth: Double, beats: Double, beat: Double, phase: Double?) {
        if newKind != kind {
            // Changing the effect: the old one stops at once (a short dip is fine while choosing).
            clear(newKind)
            kind = newKind
            mix = 0
            send = 0
            tail = 0
        }
        let target: Float = on ? Float(depth.clamped(0, 1)) : 0
        guard on || active else { return }
        let beat = beat > 0.05 && beat < 3 ? beat : 0.5
        let beatsPerFrame = 1 / (beat * sr)
        let startPhase = phase ?? freePhase
        freePhase = startPhase + Double(n) * beatsPerFrame
        // About 10 ms to fade in or out.
        let ease = Float(1 - exp(-1 / (0.01 * sr)))
        switch kind {
        case .echo:
            echo(l, r, n, on: on, depth: Float(depth.clamped(0, 1)), delay: max(1, beats * beat * sr), ease: ease)
        case .reverb:
            reverb(l, r, n, on: on, depth: Float(depth.clamped(0, 1)), ease: ease)
        case .flanger:
            flanger(l, r, n, target: target, ease: ease, phase: startPhase / max(0.25, beats), perFrame: beatsPerFrame / max(0.25, beats))
        case .phaser:
            phaser(l, r, n, target: target, ease: ease, phase: startPhase / max(0.25, beats), perFrame: beatsPerFrame / max(0.25, beats))
        case .gate:
            gate(l, r, n, target: target, ease: ease, phase: startPhase / max(0.03, beats), perFrame: beatsPerFrame / max(0.03, beats))
        case .crush:
            crush(l, r, n, target: target, ease: ease)
        case .noise:
            noise(l, r, n, target: target, ease: ease, riseFrames: max(1, beats * beat * sr))
        }
    }

    private func clear(_ k: FXKind) {
        switch k {
        case .echo:
            echoL.update(repeating: 0, count: echoSize); echoR.update(repeating: 0, count: echoSize)
            echoDelay = 0
        case .reverb:
            for c in combs { c.clear() }
            for a in allpasses { a.clear() }
        case .flanger:
            flL.update(repeating: 0, count: flSize); flR.update(repeating: 0, count: flSize)
        case .phaser:
            for i in 0..<4 { phZL[i] = 0; phZR[i] = 0 }
            phFbL = 0; phFbR = 0
        case .gate: gateGain = 1
        case .crush: holdCount = 0
        case .noise: risen = 0; nz1L = 0; nz2L = 0; nz1R = 0; nz2R = 0
        }
    }

    // MARK: The effects

    private func echo(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int, on: Bool, depth: Float, delay: Double, ease: Float) {
        let want = min(Double(echoSize - 2), delay)
        if echoDelay == 0 { echoDelay = want }
        // The delay time glides to a new length (like tape) rather than jumping, so changing the
        // beats or the tempo bends the repeats instead of clicking.
        let glide = 1 - exp(-1 / (0.08 * sr))
        let feedback = 0.35 + 0.4 * depth
        let level: Float = 0.35 + 0.65 * depth
        var peak: Float = 0
        for i in 0..<n {
            send += ((on ? 1 : 0) - send) * ease
            echoDelay += (want - echoDelay) * glide
            var rd = Double(echoW) - echoDelay
            if rd < 0 { rd += Double(echoSize) }
            let k = Int(rd), f = Float(rd - Double(k))
            let k1 = k + 1 == echoSize ? 0 : k + 1
            let el = echoL[k] + (echoL[k1] - echoL[k]) * f
            let er = echoR[k] + (echoR[k1] - echoR[k]) * f
            // Ping-pong: each repeat swaps sides, and loses a little top.
            echoL[echoW] = l[i] * send + er * feedback
            echoR[echoW] = r[i] * send + el * feedback
            l[i] += el * level
            r[i] += er * level
            peak = max(peak, abs(el), abs(er))
            echoW += 1
            if echoW == echoSize { echoW = 0 }
        }
        tail = peak
        if !on && peak < 0.00001 { send = 0 }
    }

    private func reverb(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int, on: Bool, depth: Float, ease: Float) {
        let level: Float = 0.25 + 0.75 * depth
        let room: Float = 0.8 + 0.16 * depth
        var peak: Float = 0
        for i in 0..<n {
            send += ((on ? 1 : 0) - send) * ease
            let input = (l[i] + r[i]) * 0.015 * send
            var outL: Float = 0, outR: Float = 0
            for c in 0..<8 { outL += combs[c].process(input, feedback: room, damp: 0.25) }
            for c in 8..<16 { outR += combs[c].process(input, feedback: room, damp: 0.25) }
            for a in 0..<4 { outL = allpasses[a].process(outL) }
            for a in 4..<8 { outR = allpasses[a].process(outR) }
            l[i] += outL * level
            r[i] += outR * level
            peak = max(peak, abs(outL), abs(outR))
        }
        tail = peak
        if !on && peak < 0.00001 { send = 0 }
    }

    private func flanger(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int, target: Float, ease: Float,
                         phase: Double, perFrame: Double) {
        let minD = 0.0008 * sr, maxD = 0.008 * sr
        var p = phase
        for i in 0..<n {
            mix += (target - mix) * ease
            // One sweep down and back each period, from the bar line.
            let lfo = 0.5 - 0.5 * cos(2 * Double.pi * p)
            p += perFrame
            let d = minD + (maxD - minD) * lfo
            var rd = Double(flW) - d
            if rd < 0 { rd += Double(flSize) }
            let k = Int(rd), f = Float(rd - Double(k))
            let k1 = k + 1 == flSize ? 0 : k + 1
            let dl = flL[k] + (flL[k1] - flL[k]) * f
            let dr = flR[k] + (flR[k1] - flR[k]) * f
            flL[flW] = l[i] + dl * 0.6
            flR[flW] = r[i] + dr * 0.6
            flW += 1
            if flW == flSize { flW = 0 }
            l[i] = l[i] * (1 - 0.5 * mix) + dl * 0.5 * mix
            r[i] = r[i] * (1 - 0.5 * mix) + dr * 0.5 * mix
        }
        tail = 0
    }

    private func phaser(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int, target: Float, ease: Float,
                        phase: Double, perFrame: Double) {
        var p = phase
        for i in 0..<n {
            mix += (target - mix) * ease
            let lfo = 0.5 - 0.5 * cos(2 * Double.pi * p)
            p += perFrame
            // The all-passes' corner sweeps 200 Hz … 3 kHz.
            let fc = 200 * pow(15, lfo)
            let t = tan(Double.pi * fc / sr)
            let a = Float((t - 1) / (t + 1))
            var xl = l[i] + phFbL * 0.5, xr = r[i] + phFbR * 0.5
            for s in 0..<4 {
                let yl = a * xl + phZL[s]
                phZL[s] = xl - a * yl
                xl = yl
                let yr = a * xr + phZR[s]
                phZR[s] = xr - a * yr
                xr = yr
            }
            phFbL = xl; phFbR = xr
            l[i] = l[i] * (1 - 0.5 * mix) + xl * 0.5 * mix
            r[i] = r[i] * (1 - 0.5 * mix) + xr * 0.5 * mix
        }
        for s in 0..<4 { if abs(phZL[s]) < 1e-20 { phZL[s] = 0 }; if abs(phZR[s]) < 1e-20 { phZR[s] = 0 } }
        tail = 0
    }

    private func gate(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int, target: Float, ease: Float,
                      phase: Double, perFrame: Double) {
        // Open for the first half of each step, closed for the second, with 2 ms edges.
        let edge = Float(1 - exp(-1 / (0.002 * sr)))
        var p = phase
        for i in 0..<n {
            mix += (target - mix) * ease
            let frac = p - p.rounded(.down)
            p += perFrame
            let want: Float = frac < 0.5 ? 1 : 1 - mix
            gateGain += (want - gateGain) * edge
            l[i] *= gateGain
            r[i] *= gateGain
        }
        tail = 0
    }

    private func crush(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int, target: Float, ease: Float) {
        for i in 0..<n {
            mix += (target - mix) * ease
            // Up to 16× fewer samples and down to 4 bits.
            let hold = 1 + Int(mix * 15)
            let steps = pow(2, 15 - 11 * mix)
            if holdCount <= 0 {
                holdL = (l[i] * steps).rounded() / steps
                holdR = (r[i] * steps).rounded() / steps
                holdCount = hold
            }
            holdCount -= 1
            l[i] += (holdL - l[i]) * min(1, mix * 1.5)
            r[i] += (holdR - r[i]) * min(1, mix * 1.5)
        }
        tail = 0
    }
}

extension BeatFX {
    /// A noise riser: white noise through a band-pass that sweeps from 200 Hz to 8 kHz (and
    /// gets louder) over the length, from when it's turned on; then it holds at the top.
    fileprivate func noise(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int, target: Float, ease: Float,
                           riseFrames: Double) {
        if target > 0 && mix < 0.001 { risen = 0; nz1L = 0; nz2L = 0; nz1R = 0; nz2R = 0 }
        let sr = sampleRateValue
        let k: Float = 1.2
        var g: Float = 0, a1: Float = 0, progress: Float = 0
        for i in 0..<n {
            mix += (target - mix) * ease
            if i & 31 == 0 {
                // The band-pass (a state-variable filter) at its corner, every 32 frames.
                progress = Float(min(1, risen / riseFrames))
                let fc = 200 * pow(40, Double(progress))
                g = Float(tan(Double.pi * min(fc, sr * 0.45) / sr))
                a1 = 1 / (1 + g * (g + k))
            }
            if target > 0 { risen += 1 }
            seed = seed &* 1664525 &+ 1013904223
            let wl = Float(Int32(bitPattern: seed)) / Float(Int32.max)
            seed = seed &* 1664525 &+ 1013904223
            let wr = Float(Int32(bitPattern: seed)) / Float(Int32.max)
            let v1l = a1 * (nz1L + g * (wl - nz2L)), v2l = nz2L + g * v1l
            nz1L = 2 * v1l - nz1L; nz2L = 2 * v2l - nz2L
            let v1r = a1 * (nz1R + g * (wr - nz2R)), v2r = nz2R + g * v1r
            nz1R = 2 * v1r - nz1R; nz2R = 2 * v2r - nz2R
            let gain = mix * (0.08 + 0.32 * progress * progress)
            l[i] += v1l * gain
            r[i] += v1r * gain
        }
        if abs(nz1L) < 1e-20 { nz1L = 0 }; if abs(nz2L) < 1e-20 { nz2L = 0 }
        if abs(nz1R) < 1e-20 { nz1R = 0 }; if abs(nz2R) < 1e-20 { nz2R = 0 }
        tail = 0
    }
}

/// A damped feedback comb (the reverb's body).
private final class Comb {
    let buf: UnsafeMutablePointer<Float>
    let size: Int
    var i = 0
    var store: Float = 0

    init(_ n: Int) {
        size = max(1, n)
        buf = .allocate(capacity: size)
        buf.initialize(repeating: 0, count: size)
    }

    func free() { buf.deallocate() }
    func clear() { buf.update(repeating: 0, count: size); store = 0 }

    @inline(__always) func process(_ x: Float, feedback: Float, damp: Float) -> Float {
        let y = buf[i]
        store = y * (1 - damp) + store * damp
        if abs(store) < 1e-20 { store = 0 }
        buf[i] = x + store * feedback
        i += 1
        if i == size { i = 0 }
        return y
    }
}

/// An all-pass (the reverb's diffusion).
private final class AllPass {
    let buf: UnsafeMutablePointer<Float>
    let size: Int
    var i = 0

    init(_ n: Int) {
        size = max(1, n)
        buf = .allocate(capacity: size)
        buf.initialize(repeating: 0, count: size)
    }

    func free() { buf.deallocate() }
    func clear() { buf.update(repeating: 0, count: size) }

    @inline(__always) func process(_ x: Float) -> Float {
        let b = buf[i]
        let y = -x + b
        buf[i] = x + b * 0.5
        i += 1
        if i == size { i = 0 }
        return y
    }
}
