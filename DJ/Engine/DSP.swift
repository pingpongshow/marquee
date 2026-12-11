import Accelerate
import Foundation

/// A stereo biquad (RBJ cookbook), coefficients set per audio block.
struct Biquad {
    var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
    var z1L: Float = 0, z2L: Float = 0, z1R: Float = 0, z2R: Float = 0
    var bypass = true

    enum Kind { case lowShelf, highShelf, peak, lowPass, highPass }

    mutating func set(_ kind: Kind, freq: Double, q: Double, gainDB: Double, sampleRate: Double) {
        let w = 2 * Double.pi * min(freq, sampleRate * 0.45) / sampleRate
        let cw = cos(w), sw = sin(w)
        let A = pow(10, gainDB / 40)
        let alpha = sw / (2 * q)
        var nb0 = 1.0, nb1 = 0.0, nb2 = 0.0, na0 = 1.0, na1 = 0.0, na2 = 0.0
        switch kind {
        case .lowPass:
            nb0 = (1 - cw) / 2; nb1 = 1 - cw; nb2 = (1 - cw) / 2
            na0 = 1 + alpha; na1 = -2 * cw; na2 = 1 - alpha
        case .highPass:
            nb0 = (1 + cw) / 2; nb1 = -(1 + cw); nb2 = (1 + cw) / 2
            na0 = 1 + alpha; na1 = -2 * cw; na2 = 1 - alpha
        case .peak:
            nb0 = 1 + alpha * A; nb1 = -2 * cw; nb2 = 1 - alpha * A
            na0 = 1 + alpha / A; na1 = -2 * cw; na2 = 1 - alpha / A
        case .lowShelf:
            let s = 2 * sqrt(A) * alpha
            nb0 = A * ((A + 1) - (A - 1) * cw + s); nb1 = 2 * A * ((A - 1) - (A + 1) * cw); nb2 = A * ((A + 1) - (A - 1) * cw - s)
            na0 = (A + 1) + (A - 1) * cw + s; na1 = -2 * ((A - 1) + (A + 1) * cw); na2 = (A + 1) + (A - 1) * cw - s
        case .highShelf:
            let s = 2 * sqrt(A) * alpha
            nb0 = A * ((A + 1) + (A - 1) * cw + s); nb1 = -2 * A * ((A - 1) + (A + 1) * cw); nb2 = A * ((A + 1) + (A - 1) * cw - s)
            na0 = (A + 1) - (A - 1) * cw + s; na1 = 2 * ((A - 1) - (A + 1) * cw); na2 = (A + 1) - (A - 1) * cw - s
        }
        b0 = Float(nb0 / na0); b1 = Float(nb1 / na0); b2 = Float(nb2 / na0); a1 = Float(na1 / na0); a2 = Float(na2 / na0)
        bypass = false
    }

    mutating func process(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int) {
        if bypass { return }
        for i in 0..<n {
            let xl = l[i]
            let yl = b0 * xl + z1L
            z1L = b1 * xl - a1 * yl + z2L
            z2L = b2 * xl - a2 * yl
            l[i] = yl
            let xr = r[i]
            let yr = b0 * xr + z1R
            z1R = b1 * xr - a1 * yr + z2R
            z2R = b2 * xr - a2 * yr
            r[i] = yr
        }
        // Keep denormals away.
        if abs(z1L) < 1e-20 { z1L = 0 }; if abs(z2L) < 1e-20 { z2L = 0 }
        if abs(z1R) < 1e-20 { z1R = 0 }; if abs(z2R) < 1e-20 { z2R = 0 }
    }

    mutating func reset() { z1L = 0; z2L = 0; z1R = 0; z2R = 0 }
}

/// A channel's tone: a three-band isolator EQ (each −∞…+6 dB, a knob at its minimum kills the
/// band) and one filter knob (left low-pass, right high-pass).
struct ChannelTone {
    var low = Biquad(), mid = Biquad(), high = Biquad(), filter = Biquad()
    var last: (Double, Double, Double, Double) = (.nan, .nan, .nan, .nan)
    var filterWasOn = false

    /// eq values are −1…1 (−1 = kill, 0 = flat, 1 = +6 dB); filter −1…1.
    mutating func update(low l: Double, mid m: Double, high h: Double, filter f: Double, sampleRate sr: Double) {
        if (l, m, h, f) == last { return }
        func db(_ v: Double) -> Double { v >= 0 ? v * 6 : (v <= -0.99 ? -60 : v * 26) }
        if l != last.0 { if abs(l) < 0.005 { low.bypass = true } else { low.set(.lowShelf, freq: 220, q: 0.7, gainDB: db(l), sampleRate: sr) } }
        if m != last.1 { if abs(m) < 0.005 { mid.bypass = true } else { mid.set(.peak, freq: 1000, q: 0.6, gainDB: db(m), sampleRate: sr) } }
        if h != last.2 { if abs(h) < 0.005 { high.bypass = true } else { high.set(.highShelf, freq: 3800, q: 0.7, gainDB: db(h), sampleRate: sr) } }
        if f != last.3 {
            if abs(f) < 0.02 {
                filter.bypass = true
                filter.reset()
            } else if f < 0 {
                filter.set(.lowPass, freq: 20000 * pow(150.0 / 20000, -f), q: 0.9, gainDB: 0, sampleRate: sr)
            } else {
                filter.set(.highPass, freq: 25 * pow(6000.0 / 25, f), q: 0.9, gainDB: 0, sampleRate: sr)
            }
        }
        last = (l, m, h, f)
    }

    mutating func process(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int) {
        low.process(l, r, n); mid.process(l, r, n); high.process(l, r, n); filter.process(l, r, n)
    }
}

/// A beat-synced echo (for echo-outs and drop swaps). Fed after the channel fader; its tail goes
/// to the master, so pulling the fader down leaves the echo ringing. What it's fed is high-passed
/// at 300 Hz first, so the echoed kicks and bass never thump against the next track's.
struct Echo {
    var bufL: UnsafeMutablePointer<Float>
    var bufR: UnsafeMutablePointer<Float>
    let size: Int
    var w = 0
    // The high-pass (a biquad): its coefficients, and each side's last two inputs and outputs.
    let b0: Float, b1: Float, b2: Float, a1: Float, a2: Float
    var hl = (x1: Float(0), x2: Float(0), y1: Float(0), y2: Float(0))
    var hr = (x1: Float(0), x2: Float(0), y1: Float(0), y2: Float(0))

    init(seconds: Double, sampleRate: Double) {
        size = Int(seconds * sampleRate)
        bufL = .allocate(capacity: size); bufL.initialize(repeating: 0, count: size)
        bufR = .allocate(capacity: size); bufR.initialize(repeating: 0, count: size)
        let w0 = 2 * Double.pi * 300 / sampleRate, alpha = sin(w0) / (2 * 0.7071), cw = cos(w0), a0 = 1 + alpha
        b0 = Float((1 + cw) / 2 / a0); b1 = Float(-(1 + cw) / a0); b2 = b0
        a1 = Float(-2 * cw / a0); a2 = Float((1 - alpha) / a0)
    }

    func free() { bufL.deallocate(); bufR.deallocate() }

    /// Adds the echo of (inL, inR) × send to (outL, outR).
    mutating func process(inL: UnsafePointer<Float>, inR: UnsafePointer<Float>, send: Float, delayFrames: Int, feedback: Float,
                          outL: UnsafeMutablePointer<Float>, outR: UnsafeMutablePointer<Float>, _ n: Int) {
        let d = max(1, min(size - 1, delayFrames))
        for i in 0..<n {
            var rd = w - d
            if rd < 0 { rd += size }
            let el = bufL[rd], er = bufR[rd]
            var xl: Float = 0, xr: Float = 0
            if send != 0 || hl.y1 != 0 || hr.y1 != 0 {
                let il = inL[i] * send, ir = inR[i] * send
                xl = b0 * il + b1 * hl.x1 + b2 * hl.x2 - a1 * hl.y1 - a2 * hl.y2
                xr = b0 * ir + b1 * hr.x1 + b2 * hr.x2 - a1 * hr.y1 - a2 * hr.y2
                if abs(xl) < 1e-15 { xl = 0 }
                if abs(xr) < 1e-15 { xr = 0 }
                hl = (il, hl.x1, xl, hl.y1)
                hr = (ir, hr.x1, xr, hr.y1)
            }
            // Ping-pong: each repeat swaps sides.
            bufL[w] = xl + er * feedback
            bufR[w] = xr + el * feedback
            outL[i] += el
            outR[i] += er
            w += 1
            if w == size { w = 0 }
        }
    }

    mutating func clear() {
        bufL.update(repeating: 0, count: size)
        bufR.update(repeating: 0, count: size)
        hl = (0, 0, 0, 0)
        hr = (0, 0, 0, 0)
    }
}

/// Changes tempo without changing pitch (key lock) by overlap-adding windows of the track at a
/// different spacing than they were taken (WSOLA): each window is shifted a little to line up
/// with the last, so the joins don't smear. Windows of about 46 ms overlapping by three
/// quarters keep the joins smooth (shorter ones, half overlapped, warble and sound "compressed"
/// on dense music); the alignment is found on a smoothed, halved copy of the sound.
final class Stretcher {
    let n: Int          // window length
    let hop: Int        // output hop (a quarter of a window)
    let search: Int     // how far a window may shift to line up
    private let window: UnsafeMutablePointer<Float>
    private var accL: UnsafeMutablePointer<Float>
    private var accR: UnsafeMutablePointer<Float>
    private var outL: UnsafeMutablePointer<Float>
    private var outR: UnsafeMutablePointer<Float>
    private var outCount = 0
    private var outIndex = 0
    /// Where the next window is taken from (source frames), and the previous window's start.
    private(set) var analysis: Double = 0
    private var prev: Int? = nil
    // Scratch for lining windows up (decimated by 2).
    private let scratchA: UnsafeMutablePointer<Float>
    private let scratchB: UnsafeMutablePointer<Float>
    private let corr: UnsafeMutablePointer<Float>

    init(sampleRate: Double) {
        n = sampleRate > 60000 ? 4096 : 2048
        hop = n / 4
        search = n / 4
        window = .allocate(capacity: n)
        // A Hann window; four overlapping ones add up to 2, hence the half.
        for i in 0..<n { window[i] = Float(0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(n))) * 0.5 }
        accL = .allocate(capacity: n); accL.initialize(repeating: 0, count: n)
        accR = .allocate(capacity: n); accR.initialize(repeating: 0, count: n)
        outL = .allocate(capacity: n); outL.initialize(repeating: 0, count: n)
        outR = .allocate(capacity: n); outR.initialize(repeating: 0, count: n)
        let half = (n - hop) / 2
        scratchA = .allocate(capacity: (2 * search + n) / 2 + 8)
        scratchB = .allocate(capacity: half + 8)
        corr = .allocate(capacity: search + 8)
    }

    deinit {
        for p in [window, accL, accR, outL, outR, scratchA, scratchB, corr] { p.deallocate() }
    }

    func reset(at position: Double) {
        analysis = position
        prev = nil
        outCount = 0
        outIndex = 0
        accL.update(repeating: 0, count: n)
        accR.update(repeating: 0, count: n)
    }

    /// Fills `count` frames, moving `analysis` on by `rate` per frame. Loops are applied by the deck
    /// through `wrap`, which maps a source position into the loop.
    func render(_ a: TrackAudio, mix: StemMix? = nil, rate: Double, l: UnsafeMutablePointer<Float>, r: UnsafeMutablePointer<Float>, count: Int,
                wrap: (Double) -> Double) {
        var i = 0
        while i < count {
            if outIndex >= outCount { synthesize(a, mix: mix, rate: rate, wrap: wrap) }
            let take = min(count - i, outCount - outIndex)
            (l + i).update(from: outL + outIndex, count: take)
            (r + i).update(from: outR + outIndex, count: take)
            outIndex += take
            i += take
        }
    }

    private func sample(_ buf: UnsafeMutableBufferPointer<Float>, _ i: Int) -> Float { i >= 0 && i < buf.count ? buf[i] : 0 }

    private func synthesize(_ a: TrackAudio, mix: StemMix?, rate: Double, wrap: (Double) -> Double) {
        analysis = wrap(analysis)
        let start = bestStart(a, around: Int(analysis.rounded()))
        if let mix, mix.on {
            for k in 0..<n {
                let w = window[k], i = start + k
                guard i >= 0 && i < a.frames else { continue }
                let (sl, sr) = mix.read(a, i)
                accL[k] += sl * w
                accR[k] += sr * w
            }
            mix.advance(hop)
        } else {
            for k in 0..<n {
                let w = window[k]
                accL[k] += sample(a.left, start + k) * w
                accR[k] += sample(a.right, start + k) * w
            }
        }
        outL.update(from: accL, count: hop)
        outR.update(from: accR, count: hop)
        // Shift the accumulator by a hop.
        accL.update(from: accL + hop, count: n - hop)
        accR.update(from: accR + hop, count: n - hop)
        (accL + (n - hop)).update(repeating: 0, count: hop)
        (accR + (n - hop)).update(repeating: 0, count: hop)
        outCount = hop
        outIndex = 0
        prev = start
        analysis += Double(hop) * rate
    }

    /// The start near `nominal` whose opening best continues the previous window.
    private func bestStart(_ a: TrackAudio, around nominal: Int) -> Int {
        guard let prev else { return nominal }
        let natural = prev + hop
        if abs(natural - nominal) <= 1 { return natural }
        let ovl = (n - hop) / 4      // compared length (half the overlap), decimated
        let lo = nominal - search
        let span = search           // candidates, decimated (2·search / 2)
        let regionLen = span + ovl
        // Halved with a pair average (a little smoothing, so the halving doesn't alias).
        for k in 0..<regionLen {
            let i = lo + 2 * k
            scratchA[k] = sample(a.left, i) + sample(a.right, i) + sample(a.left, i + 1) + sample(a.right, i + 1)
        }
        for k in 0..<ovl {
            let i = natural + 2 * k
            scratchB[k] = sample(a.left, i) + sample(a.right, i) + sample(a.left, i + 1) + sample(a.right, i + 1)
        }
        vDSP_conv(scratchA, 1, scratchB, 1, corr, 1, vDSP_Length(span), vDSP_Length(ovl))
        // Normalise by each candidate's energy (a running sum).
        var energy: Float = 0
        for k in 0..<ovl { energy += scratchA[k] * scratchA[k] }
        var best = 0
        var bestScore = -Float.infinity
        for c in 0..<span {
            let score = corr[c] / sqrt(energy + 1e-9)
            if score > bestScore { bestScore = score; best = c }
            let out = scratchA[c], inn = scratchA[c + ovl]
            energy += inn * inn - out * out
            if energy < 0 { energy = 0 }
        }
        return lo + 2 * best
    }
}

/// The master limiter: looks 1.5 ms ahead, so it turns down smoothly before a peak arrives
/// instead of clamping each sample (which distorts and pumps, and sounds "compressed" when two
/// loud tracks overlap), and comes back up over about 150 ms. Anything left over is clipped
/// at full scale as a last resort.
final class Limiter {
    let ceiling: Float = 0.97
    private let size: Int
    private let dl: UnsafeMutablePointer<Float>, dr: UnsafeMutablePointer<Float>, peaks: UnsafeMutablePointer<Float>
    private var index = 0
    private var windowMax: Float = 0
    private(set) var gain: Float = 1
    private let attack: Float, release: Float

    init(sampleRate: Double) {
        size = max(16, Int(sampleRate * 0.0015))
        dl = .allocate(capacity: size); dl.initialize(repeating: 0, count: size)
        dr = .allocate(capacity: size); dr.initialize(repeating: 0, count: size)
        peaks = .allocate(capacity: size); peaks.initialize(repeating: 0, count: size)
        attack = Float(1 - exp(-5 / Double(size)))           // most of the way within the look-ahead
        release = Float(1 - exp(-1 / (0.15 * sampleRate)))
    }

    deinit { for p in [dl, dr, peaks] { p.deallocate() } }

    /// Limits `n` frames in place (delayed by the look-ahead); returns the lowest gain used.
    @discardableResult
    func process(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int) -> Float {
        var lowest: Float = 1
        for k in 0..<n {
            let a = max(abs(l[k]), abs(r[k]))
            let old = peaks[index]
            peaks[index] = a
            if a >= windowMax {
                windowMax = a
            } else if old >= windowMax {
                windowMax = 0
                for j in 0..<size { windowMax = max(windowMax, peaks[j]) }
            }
            let target = windowMax > ceiling ? ceiling / windowMax : 1
            gain += (target - gain) * (target < gain ? attack : release)
            let outL = dl[index] * gain, outR = dr[index] * gain
            dl[index] = l[k]; dr[index] = r[k]
            l[k] = min(1, max(-1, outL)); r[k] = min(1, max(-1, outR))
            lowest = min(lowest, gain)
            index += 1
            if index == size { index = 0 }
        }
        return lowest
    }
}
