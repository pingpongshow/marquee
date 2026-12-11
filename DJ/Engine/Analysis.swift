import Accelerate
import AVFoundation
import Foundation

/// A track's DJ analysis worked out on this Mac (DJ-2), for music that isn't on a Marquee
/// server: the same as the server's (soundprint/dj.py, librosa) ported to Accelerate — the beat
/// grid from librosa's tempo estimate and beat tracker fitted to a steady grid, the key
/// (Krumhansl–Schmuckler), energy per bar, sections on phrase boundaries and mix points — plus
/// the track's loudness (EBU R128, for its gain) and a short description of its sound (31 numbers), for
/// "sounds alike". Vocals come from the track's stems, as for every track.
public struct AnalysisResult: Codable, Sendable, Hashable {
    public var duration: Double
    public var bpm: Double
    public var bpmConfidence: Double
    public var grid: BeatGrid
    public var key: String
    public var camelot: String
    public var keyConfidence: Double
    /// Raw energy (0–1, as the server measures it); placed among the library's for a level.
    public var energy: Double?
    public var energyCurve: [Float]
    public var sections: [Section]
    /// mix_in, intro_end, mix_out and drop (the first), in seconds.
    public var cuePoints: [String: Double]
    public var drops: [Double]
    /// Integrated loudness (LUFS), and the gain to −18 LUFS (dB).
    public var loudness: Double?
    public var gainDb: Double? { loudness.map { -18 - $0 } }
    /// Mean chroma like a constant-Q transform's: each semitone from C1 to B7 is the mean
    /// magnitude of the long FFT's bins within it (so every note counts alike, whatever its
    /// octave), each frame scaled to its largest pitch class. `tilt` weights by frequency^tilt.
    static func meanChromaCQ(_ y: [Float], nfft: Int = 16384, hop: Int = 4096, tilt: Double = 0, power: Bool = false) -> [Double] {
        let sr = DJAnalyzer.sr
        let bins = nfft / 2 + 1
        let res = sr / Double(nfft)
        // Each semitone's bins, and its weight.
        var bands: [(lo: Int, hi: Int, center: Double, w: Float)] = []
        for midi in 24...107 {
            let f = 440 * pow(2, Double(midi - 69) / 12)
            let lo = f * pow(2, -0.5 / 12), hi = f * pow(2, 0.5 / 12)
            bands.append((Int((lo / res).rounded(.up)), Int((hi / res).rounded(.down)), f / res, Float(pow(f / 440, tilt))))
        }
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: nfft, isHalfWindow: false)
        let setup = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(nfft), .FORWARD)!
        defer { vDSP_DFT_DestroySetup(setup) }
        var frame = [Float](repeating: 0, count: nfft)
        var ir = [Float](repeating: 0, count: nfft / 2), ii = ir, or = ir, oi = ir
        var mag = [Float](repeating: 0, count: bins)
        var sum = [Double](repeating: 0, count: 12)
        var at = 0
        while at + nfft <= y.count {
            for i in 0..<nfft { frame[i] = y[at + i] * window[i] }
            frame.withUnsafeBufferPointer { f in
                ir.withUnsafeMutableBufferPointer { irp in
                    ii.withUnsafeMutableBufferPointer { iip in
                        var split = DSPSplitComplex(realp: irp.baseAddress!, imagp: iip.baseAddress!)
                        f.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: nfft / 2) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(nfft / 2)) }
                    }
                }
            }
            vDSP_DFT_Execute(setup, ir, ii, &or, &oi)
            mag[0] = 0
            for k in 1..<(bins - 1) {
                let pw = or[k] * or[k] + oi[k] * oi[k]
                mag[k] = power ? pw : pw.squareRoot()
            }
            var c = [Float](repeating: 0, count: 12)
            for (i, b) in bands.enumerated() {
                var v: Float
                if b.hi >= b.lo {
                    v = 0
                    for k in b.lo...b.hi { v += mag[k] }
                    v /= Float(b.hi - b.lo + 1)
                } else {
                    // Narrower than a bin: the magnitude between the two nearest.
                    let k = Int(b.center), t = Float(b.center - Double(k))
                    v = mag[k] * (1 - t) + mag[min(bins - 1, k + 1)] * t
                }
                c[(i + 24) % 12] += v * b.w
            }
            let m = c.max() ?? 0
            if m > 1e-9 { for k in 0..<12 { sum[k] += Double(c[k] / m) } }
            at += hop
        }
        return sum
    }

    /// The track’s sound in 31 numbers (timbre, brightness, drive, bands), for "sounds alike".
    public var sound: [Float]
}

public enum DJAnalyzer {
    /// Changing this analyses every local track again.
    public static let version = "mac#1"
    static let sr = 22_050.0
    static let hop = 512
    static let nfft = 2048
    static let beatsPerBar = 4
    static let phraseBars = 8
    /// Longer tracks aren't analysed (as on the server).
    public static let maxMinutes = 15.0

    public enum Failure: LocalizedError {
        case tooLong, tooShort, noBeat, unreadable(String)
        public var errorDescription: String? {
            switch self {
            case .tooLong: "longer than 15 minutes, so not analysed for DJ"
            case .tooShort: "too short to analyse for DJ"
            case .noBeat: "no steady beat"
            case let .unreadable(s): s
            }
        }
    }

    /// Decodes a file and analyses it.
    public static func analyze(url: URL) throws -> AnalysisResult {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch { throw Failure.unreadable(error.localizedDescription) }
        let seconds = Double(file.length) / file.fileFormat.sampleRate
        if seconds > maxMinutes * 60 { throw Failure.tooLong }
        let a: TrackAudio
        do { a = try TrackAudio.decode(url: url, sampleRate: sr) } catch { throw Failure.unreadable(error.localizedDescription) }
        return try analyze(left: Array(a.left.prefix(a.frames)), right: Array(a.right.prefix(a.frames)))
    }

    /// Analyses a track's two channels at 22,050 Hz.
    public static func analyze(left: [Float], right: [Float]) throws -> AnalysisResult {
        var y = [Float](repeating: 0, count: left.count)
        vDSP.add(left, right, result: &y)
        vDSP.multiply(0.5, y, result: &y)
        var r = try analyze(mono: y)
        r.loudness = Loudness.integrated(left: left, right: right, sampleRate: sr)
        return r
    }

    /// Everything the DJ app needs about a track, from its whole audio (mono, 22,050 Hz).
    public static func analyze(mono y: [Float]) throws -> AnalysisResult {
        let duration = Double(y.count) / sr
        guard duration >= 5 else { throw Failure.tooShort }
        let f = Features(y)
        let oenv = f.onset
        let tempo = estimateTempo(oenv)
        let beatFrames = trackBeats(oenv, bpm: tempo)
        let beatTimes = beatFrames.map { Double($0 * hop) / sr }
        guard let fit = fitGrid(beatTimes) else { throw Failure.noBeat }
        let bpm = fit.bpm
        let period = 60 / bpm
        var offset = onTheBeat(f, offset: fit.offset, period: period, duration: duration)
        offset = max(0, offset)
        let first = offset
        let beats = Array(stride(from: first, to: duration, by: period))
        let omax = oenv.max() ?? 0
        let drumsFrom = Double((oenv.firstIndex { $0 > 0.2 * omax } ?? 0) * hop) / sr
        let k0 = Int(max(0, ((drumsFrom - first) / period).rounded(.down)))
        let phase = (k0 + downbeatPhase(f, beats: Array(beats.dropFirst(min(k0, beats.count))))) % beatsPerBar
        let firstDownbeat = beats.count > phase ? beats[phase] : first
        let barLen = period * Double(beatsPerBar)
        var bars = Array(stride(from: firstDownbeat, to: duration - barLen * 0.5, by: barLen))
        if bars.isEmpty { bars = [firstDownbeat] }
        let key = detectKey(y)
        let energy = barEnergy(f, bars: bars, duration: duration)
        let nov = novelty(barFeatures(f, bars: bars, duration: duration))
        let parts = sections(bars: bars, energy: energy, nov: nov, duration: duration)
        let segs = tempoSegments(beatTimes, bpm: bpm, first: first)
        let cues = cuePoints(parts, audible: audibleBar(f, bars: bars), barLen: barLen, duration: duration)
        var weighted = 0.0, weights = 0.0
        for e in energy { let w = max(Double(e), 1e-3); weighted += Double(e) * w; weights += w }
        return AnalysisResult(
            duration: duration, bpm: (bpm * 100).rounded() / 100, bpmConfidence: fit.within,
            grid: BeatGrid(firstBeat: first, firstDownbeat: firstDownbeat, beatsPerBar: beatsPerBar, segments: segs),
            key: key.name, camelot: key.camelot, keyConfidence: key.confidence,
            energy: energy.isEmpty ? nil : weighted / weights, energyCurve: energy, sections: parts,
            cuePoints: cues.points, drops: cues.drops, loudness: nil, sound: f.soundVector())
    }

    // MARK: Tempo and beats (librosa.feature.tempo and librosa.beat.beat_track)

    /// The tempo with the most periodic onsets, leaning to 120 BPM (librosa's log-normal prior).
    static func estimateTempo(_ oenv: [Float]) -> Double {
        let win = Int(8.0 * sr / Double(hop)) // 344 frames
        let n = oenv.count
        guard n > 8 else { return 120 }
        // Pad half a window either side (linear ramp to 0), frame, Hann, autocorrelate.
        let half = win / 2
        var padded = [Float](repeating: 0, count: n + 2 * half)
        for i in 0..<n { padded[half + i] = oenv[i] }
        if let firstV = oenv.first, let lastV = oenv.last {
            for i in 0..<half {
                padded[i] = firstV * Float(i) / Float(half)
                padded[half + n + i] = lastV * Float(half - i) / Float(half)
            }
        }
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: win, isHalfWindow: false)
        let fftN = 1024
        let log2n = vDSP_Length(10)
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return 120 }
        defer { vDSP_destroy_fftsetup(setup) }
        var mean = [Double](repeating: 0, count: win)
        var frame = [Float](repeating: 0, count: fftN)
        var re = [Float](repeating: 0, count: fftN / 2), im = re
        var counted = 0
        // Every other frame is plenty for an average.
        for t in stride(from: 0, to: n, by: 2) {
            for i in 0..<win { frame[i] = padded[t + i] * window[i] }
            for i in win..<fftN { frame[i] = 0 }
            // |FFT|² → inverse → autocorrelation.
            frame.withUnsafeBufferPointer { fp in
                re.withUnsafeMutableBufferPointer { rp in
                    im.withUnsafeMutableBufferPointer { ip in
                        var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                        fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: fftN / 2) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(fftN / 2)) }
                        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                        // Packed: realp[0] = DC, imagp[0] = Nyquist.
                        let dc = rp[0] * rp[0], ny = ip[0] * ip[0]
                        for k in 1..<(fftN / 2) { rp[k] = rp[k] * rp[k] + ip[k] * ip[k]; ip[k] = 0 }
                        rp[0] = dc; ip[0] = ny
                        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_INVERSE))
                        var out = [Float](repeating: 0, count: fftN)
                        out.withUnsafeMutableBufferPointer { op in
                            op.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: fftN / 2) { vDSP_ztoc(&split, 1, $0, 2, vDSP_Length(fftN / 2)) }
                        }
                        let peak = max(abs(out[0]), 1e-12)
                        for i in 0..<win { mean[i] += Double(out[i] / peak) }
                    }
                }
            }
            counted += 1
        }
        guard counted > 0 else { return 120 }
        var best = -Double.infinity, bestBPM = 120.0
        for i in 1..<win {
            let bpm = 60 * sr / (Double(hop) * Double(i))
            guard bpm < 320 else { continue }
            let prior = -0.5 * pow((log2(bpm) - log2(120)) / 1.0, 2)
            let s = log1p(1e6 * max(0, mean[i] / Double(counted))) + prior
            if s > best { best = s; bestBPM = bpm }
        }
        return bestBPM
    }

    /// Beat frames: dynamic programming over the onset strength for beats about a period apart
    /// (Ellis 2007, as in librosa), trimmed of weak beats at either end.
    static func trackBeats(_ oenv: [Float], bpm: Double, tightness: Double = 100) -> [Int] {
        let n = oenv.count
        guard n > 2, bpm > 0 else { return [] }
        let fpb = (sr / Double(hop) * 60 / bpm).rounded()
        // Normalise (÷ standard deviation), then smooth with a Gaussian a beat wide.
        let m = oenv.reduce(0, +) / Float(n)
        let sd = (oenv.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Float(max(1, n - 1))).squareRoot() + 1e-12
        let onset = oenv.map { Double($0 / sd) }
        let w = Int(fpb)
        let kernel = (-w...w).map { exp(-0.5 * pow(Double($0) * 32 / fpb, 2)) }
        var local = [Double](repeating: 0, count: n)
        for i in 0..<n {
            var s = 0.0
            for (k, kv) in kernel.enumerated() {
                let j = i + k - w
                if j >= 0 && j < n { s += onset[j] * kv }
            }
            local[i] = s
        }
        var cum = [Double](repeating: 0, count: n)
        var back = [Int](repeating: -1, count: n)
        let thresh = 0.01 * (local.max() ?? 0)
        cum[0] = local[0]
        var firstBeat = true
        let lo = Int((fpb * 2).rounded()), hi = Int((fpb / 2).rounded())
        let logFpb = log(fpb)
        for i in 1..<n {
            var best = -Double.infinity, loc = -1
            var j = max(0, i - lo)
            while j <= i - hi {
                let s = cum[j] - tightness * pow(log(Double(i - j)) - logFpb, 2)
                if s > best { best = s; loc = j }
                j += 1
            }
            cum[i] = loc >= 0 ? local[i] + best : local[i]
            if firstBeat && local[i] < thresh {
                back[i] = -1
            } else {
                back[i] = loc
                firstBeat = false
            }
        }
        // The last beat: the last local maximum above half the median of them.
        var maxima: [Double] = []
        var isMax = [Bool](repeating: false, count: n)
        for i in 0..<n {
            let prev = i > 0 ? cum[i - 1] : cum[i]
            let next = i + 1 < n ? cum[i + 1] : cum[i]
            if cum[i] > prev && cum[i] >= next { isMax[i] = true; maxima.append(cum[i]) }
        }
        guard !maxima.isEmpty else { return [] }
        let median = maxima.sorted()[maxima.count / 2]
        guard let tail = (0..<n).last(where: { isMax[$0] && cum[$0] > 0.5 * median }) else { return [] }
        var beats: [Int] = []
        var k = tail
        while k >= 0 { beats.append(k); k = back[k] }
        beats.reverse()
        // Trim weak beats at the ends.
        guard beats.count > 2 else { return beats }
        let hann: [Double] = [0, 0.5, 1, 0.5, 0] // np.hanning(5)
        let lb = beats.map { local[$0] }
        var smooth = [Double](repeating: 0, count: lb.count)
        for i in lb.indices {
            var s = 0.0
            for k in 0..<5 {
                let j = i + k - 2
                if j >= 0 && j < lb.count { s += lb[j] * hann[k] }
            }
            smooth[i] = s
        }
        let th = 0.5 * (smooth.reduce(0) { $0 + $1 * $1 } / Double(smooth.count)).squareRoot()
        var a = 0, b = beats.count
        while a < b && smooth[a] <= th { a += 1 }
        while b > a && smooth[b - 1] <= th { b -= 1 }
        // As librosa: up to the last strong beat, not including it.
        return Array(beats[a..<max(a, b - 1)])
    }

    /// The tempo, folded into 70–180 BPM where DJs count it.
    static func foldBPM(_ b: Double) -> Double {
        guard b > 0 else { return b }
        var v = b
        while v < 70 { v *= 2 }
        while v >= 180 { v /= 2 }
        return v
    }

    /// A steady grid fitted to the tracked beats (the server's fit_grid, made sturdier). The
    /// beats' period is found three ways — the server's (a line through the first beats, grown
    /// to all of them), a line through every beat with each gap counted on its own, and the
    /// period the beats' phases agree on best — and the one whose grid has the most beats within
    /// 30 ms of it wins. The tempo is folded into 70–180 BPM and snapped to a whole BPM when that
    /// close; the phase is the beats' circular mean.
    static func fitGrid(_ beats: [Double]) -> (bpm: Double, offset: Double, within: Double)? {
        guard beats.count >= 8 else { return nil }
        let diffs = zip(beats.dropFirst(), beats).map { $0 - $1 }.sorted()
        let base = diffs[diffs.count / 2]
        guard base > 0 else { return nil }
        var periods: [Double] = []
        // The server's: grown from the first 16 beats.
        do {
            var period = base, t0 = beats[0]
            var n = min(16, beats.count)
            while true {
                var xs: [Double] = [], ys: [Double] = []
                for s in beats[0..<n] {
                    let i = ((s - t0) / period).rounded()
                    if abs(s - (t0 + i * period)) < 0.25 * period { xs.append(i); ys.append(s) }
                }
                if xs.count >= 4 && Set(xs).count >= 4, let (slope, icpt) = linearFit(xs, ys), slope > 0 { period = slope; t0 = icpt }
                if n == beats.count { break }
                n = min(beats.count, n * 2)
            }
            periods.append(period)
        }
        // Every gap counted on its own, fitted again without strays.
        do {
            var idx = [0.0]
            for k in 1..<beats.count { idx.append(idx[k - 1] + max(1, ((beats[k] - beats[k - 1]) / base).rounded())) }
            if var (p, t0) = linearFit(idx, beats) {
                for _ in 0..<2 {
                    var xs: [Double] = [], ys: [Double] = []
                    for k in beats.indices where abs(beats[k] - (t0 + p * idx[k])) < 0.25 * p { xs.append(idx[k]); ys.append(beats[k]) }
                    guard xs.count >= 8, let f = linearFit(xs, ys) else { break }
                    (p, t0) = f
                }
                if p > 0 { periods.append(p) }
            }
        }
        // The period the phases agree on best.
        do {
            func agreement(_ p: Double) -> Double {
                var cs = 0.0, sn = 0.0
                let w = 2 * Double.pi / p
                for b in beats { cs += cos(b * w); sn += sin(b * w) }
                return cs * cs + sn * sn
            }
            var best = base, bestR = agreement(base)
            var p = base * 0.94
            while p <= base * 1.06 {
                let r = agreement(p)
                if r > bestR { bestR = r; best = p }
                p += base * 0.0002
            }
            let coarse = best
            p = coarse - base * 0.0002
            while p <= coarse + base * 0.0002 {
                let r = agreement(p)
                if r > bestR { bestR = r; best = p }
                p += base * 0.00001
            }
            periods.append(best)
        }
        var winner: (bpm: Double, offset: Double, within: Double)?
        for p in periods {
            var folded = foldBPM(60 / p)
            if abs(folded - folded.rounded()) < 0.06 { folded = folded.rounded() }
            let period = 60 / folded
            var cs = 0.0, sn = 0.0
            for b in beats {
                let ph = b.truncatingRemainder(dividingBy: period) / period * 2 * .pi
                cs += cos(ph); sn += sin(ph)
            }
            var mean = atan2(sn, cs)
            if mean < 0 { mean += 2 * .pi }
            let offset = mean / (2 * .pi) * period
            let within = beats.reduce(0.0) { acc, b in
                let g = offset + period * ((b - offset) / period).rounded()
                return acc + (abs(b - g) < 0.03 ? 1 : 0)
            } / Double(beats.count)
            if winner == nil || within > winner!.within + 1e-9 { winner = (folded, offset, within) }
        }
        return winner
    }

    static func linearFit(_ x: [Double], _ y: [Double]) -> (Double, Double)? {
        let n = Double(x.count)
        guard n >= 2 else { return nil }
        let mx = x.reduce(0, +) / n, my = y.reduce(0, +) / n
        var sxy = 0.0, sxx = 0.0
        for i in x.indices { sxy += (x[i] - mx) * (y[i] - my); sxx += (x[i] - mx) * (x[i] - mx) }
        guard sxx > 0 else { return nil }
        let slope = sxy / sxx
        return (slope, my - slope * mx)
    }

    /// Trackers sometimes lock onto the off-beats: the grid moves half a beat when the kick
    /// band is stronger there.
    static func onTheBeat(_ f: Features, offset: Double, period: Double, duration: Double) -> Double {
        let low = f.lowOnset
        func strength(_ start: Double) -> Double {
            var total = 0.0, count = 0
            var t = start
            while t < duration {
                let fr = Int((t * sr / Double(hop)).rounded(.down))
                if fr >= low.count { break }
                var m: Float = 0
                for j in max(0, fr - 2)...min(low.count - 1, fr + 2) { m = max(m, low[j]) }
                total += Double(m); count += 1
                t += period
            }
            return count > 0 ? total / Double(count) : 0
        }
        let shifted = (offset + period / 2).truncatingRemainder(dividingBy: period)
        return strength(shifted) > 1.15 * strength(offset) ? shifted : offset
    }

    /// Which of every four beats is the bar's first: the most low-end punch, helped by where
    /// the harmony changes.
    static func downbeatPhase(_ f: Features, beats: [Double]) -> Int {
        guard beats.count >= 8 else { return 0 }
        let frames = beats.map { min(f.frames - 1, max(0, Int(($0 * sr / Double(hop)).rounded(.down)))) }
        let punch = frames.map { Double(f.lowRMS[$0]) }
        var change = [0.0]
        for i in 1..<frames.count {
            var d: Float = 0
            for c in 0..<12 { let x = f.chroma[frames[i] * 12 + c] - f.chroma[frames[i - 1] * 12 + c]; d += x * x }
            change.append(Double(d.squareRoot()))
        }
        let pm = (punch.max() ?? 0) + 1e-9, cm = (change.max() ?? 0) + 1e-9
        let score = zip(punch, change).map { $0 / pm + 0.5 * $1 / cm }
        var best = 0, bestScore = -Double.infinity
        for p in 0..<beatsPerBar {
            let s = stride(from: p, to: score.count, by: beatsPerBar).map { score[$0] }
            let m = s.reduce(0, +) / Double(max(1, s.count))
            if m > bestScore { bestScore = m; best = p }
        }
        return best
    }

    static func tempoSegments(_ beats: [Double], bpm: Double, first: Double) -> [BeatGrid.Segment] {
        var segs = [BeatGrid.Segment(start: first, bpm: (bpm * 100).rounded() / 100)]
        let win = 32
        guard beats.count >= 3 * win else { return segs }
        var local: [(Double, Double?)] = []
        var i = 0
        while i < beats.count - win {
            let chunk = Array(beats[i..<(i + win)])
            let x = (0..<win).map(Double.init)
            if let (slope, icpt) = linearFit(x, chunk) {
                var r = 0.0
                for k in 0..<win { let d = chunk[k] - (icpt + slope * Double(k)); r += d * d }
                let steady = (r / Double(win)).squareRoot() < 0.015
                local.append((chunk[0], steady ? foldBPM(60 / slope) : nil))
            }
            i += win / 2
        }
        var current = bpm
        for (a, b) in zip(local, local.dropFirst()) {
            if let av = a.1, let bv = b.1, abs(av - bv) / av < 0.005, abs(av - current) / current > 0.01 {
                current = (av * 100).rounded() / 100
                segs.append(.init(start: a.0, bpm: current))
            }
        }
        return segs.count <= 16 ? segs : Array(segs.prefix(1))
    }

    // MARK: Key

    static let notes = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    static let major: [Double] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    static let minor: [Double] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
    static let camelotMajor = ["B": 1, "F#": 2, "C#": 3, "G#": 4, "D#": 5, "A#": 6, "F": 7, "C": 8, "G": 9, "D": 10, "A": 11, "E": 12]
    static let camelotMinor = ["G#": 1, "D#": 2, "A#": 3, "F": 4, "C": 5, "G": 6, "D": 7, "A": 8, "E": 9, "B": 10, "F#": 11, "C#": 12]

    /// The key over the whole track (chroma from a long FFT, for the low notes), its Camelot
    /// code and how clearly it beats the next best (0–1).
    static func detectKey(_ y: [Float]) -> (name: String, camelot: String, confidence: Double) {
        key(Features.meanChromaCQ(y))
    }

    static func key(_ chroma: [Double]) -> (name: String, camelot: String, confidence: Double) {
        var scores: [(Double, Int, Bool)] = []
        for i in 0..<12 {
            for isMajor in [true, false] {
                let prof = isMajor ? major : minor
                let rolled = (0..<12).map { prof[(($0 - i) % 12 + 12) % 12] }
                scores.append((correlation(chroma, rolled), i, isMajor))
            }
        }
        scores.sort { $0.0 > $1.0 }
        let best = scores[0], second = scores[1]
        let conf = min(1, max(0, (best.0 - second.0) * 5 + 0.3 * best.0))
        let tonic = notes[best.1]
        let cam = best.2 ? "\(camelotMajor[tonic]!)B" : "\(camelotMinor[tonic]!)A"
        return ("\(tonic) \(best.2 ? "major" : "minor")", cam, (conf * 1000).rounded() / 1000)
    }

    static func correlation(_ a: [Double], _ b: [Double]) -> Double {
        let n = Double(a.count)
        let ma = a.reduce(0, +) / n, mb = b.reduce(0, +) / n
        var s = 0.0, sa = 0.0, sb = 0.0
        for i in a.indices { s += (a[i] - ma) * (b[i] - mb); sa += (a[i] - ma) * (a[i] - ma); sb += (b[i] - mb) * (b[i] - mb) }
        return sa > 0 && sb > 0 ? s / (sa * sb).squareRoot() : 0
    }

    // MARK: Bars, sections and cues

    static func frameRange(_ a: Double, _ b: Double, _ frames: Int) -> Range<Int> {
        let fa = min(frames, max(0, Int((a * sr / Double(hop)).rounded(.down))))
        let fb = min(frames, max(fa + 1, Int((b * sr / Double(hop)).rounded(.down))))
        return fa..<max(fa, min(fb, frames))
    }

    /// Raw energy (0–1) per bar: loudness, rhythmic drive and brightness.
    static func barEnergy(_ f: Features, bars: [Double], duration: Double) -> [Float] {
        let edges = bars + [duration]
        return zip(edges, edges.dropFirst()).map { a, b in
            let r = frameRange(a, b, f.frames)
            guard !r.isEmpty else { return 0 }
            var ms = 0.0, on = 0.0, cent = 0.0
            for i in r { ms += Double(f.rms[i] * f.rms[i]); on += Double(f.onset[i]); cent += Double(f.centroid[i]) }
            let n = Double(r.count)
            let loud = min(1, max(0, (20 * log10((ms / n).squareRoot() + 1e-9) + 30) / 20))
            let drive = min(1, max(0, on / n / 1.8))
            let bright = min(1, max(0, (cent / n - 800) / 2700))
            return Float(0.35 * loud + 0.45 * drive + 0.2 * bright)
        }
    }

    /// How each bar sounds (timbre and harmony), to find where the track changes.
    static func barFeatures(_ f: Features, bars: [Double], duration: Double) -> [[Double]] {
        // MFCCs scaled by each coefficient's largest value, then chroma.
        var scale = [Float](repeating: 1e-9, count: 13)
        for t in 0..<f.frames { for c in 0..<13 { scale[c] = max(scale[c], abs(f.mfcc[t * 13 + c])) } }
        let edges = bars + [duration]
        return zip(edges, edges.dropFirst()).map { a, b in
            var r = frameRange(a, b, f.frames)
            if r.isEmpty { r = max(0, f.frames - 1)..<f.frames }
            var v = [Double](repeating: 0, count: 25)
            for t in r {
                for c in 0..<13 { v[c] += Double(f.mfcc[t * 13 + c] / scale[c]) }
                for c in 0..<12 { v[13 + c] += Double(f.chroma[t * 12 + c]) }
            }
            return v.map { $0 / Double(max(1, r.count)) }
        }
    }

    /// Foote novelty on the bars' self-similarity.
    static func novelty(_ feats: [[Double]], kernel: Int = 4) -> [Double] {
        let n = feats.count
        guard n >= 2 * kernel, let dim = feats.first?.count else { return [Double](repeating: 0, count: n) }
        var mean = [Double](repeating: 0, count: dim)
        for v in feats { for i in 0..<dim { mean[i] += v[i] / Double(n) } }
        let f = feats.map { v -> [Double] in
            let c = zip(v, mean).map { $0 - $1 }
            let norm = c.reduce(0) { $0 + $1 * $1 }.squareRoot() + 1e-9
            return c.map { $0 / norm }
        }
        func dot(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } }
        var out = [Double](repeating: 0, count: n)
        for i in kernel..<(n - kernel) {
            var s = 0.0
            for a in (i - kernel)..<(i + kernel) {
                for b in (i - kernel)..<(i + kernel) {
                    let sign: Double = (a < i) == (b < i) ? 1 : -1
                    s += dot(f[a], f[b]) * sign
                }
            }
            out[i] = max(0, s)
        }
        return out
    }

    /// A steady climb across a part (a build).
    static func rises(_ e: [Float], main: Double) -> Bool {
        guard e.count >= 4 else { return false }
        let x = (0..<e.count).map(Double.init), y = e.map(Double.init)
        let m = y.reduce(0, +) / Double(y.count)
        guard (y.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(y.count)).squareRoot() >= 1e-6,
              let (slope, _) = linearFit(x, y) else { return false }
        return slope * Double(e.count - 1) >= 0.25 * main && correlation(x, y) > 0.8
    }

    /// Splits the track on phrase boundaries where it changes most, then names each part.
    static func sections(bars: [Double], energy: [Float], nov: [Double], duration: Double) -> [Section] {
        let n = bars.count
        guard n > 0 else { return [] }
        let candidates = Array(stride(from: phraseBars, to: n, by: phraseBars))
        var picked = [0]
        if !candidates.isEmpty {
            let nmax = (nov.max() ?? 0) + 1e-9
            let nv = nov.map { $0 / nmax }
            func mean(_ s: ArraySlice<Float>) -> Double { s.isEmpty ? 0 : Double(s.reduce(0, +)) / Double(s.count) }
            var jump = candidates.map { c in abs(mean(energy[c..<min(n, c + 4)]) - mean(energy[max(c - 4, 0)..<c])) }
            let jmax = jump.max() ?? 0
            jump = jmax > 0.02 ? jump.map { $0 / (jmax + 1e-9) } : jump.map { _ in 0 }
            let scores = candidates.enumerated().map { i, c in (nv[max(c - 1, 0)..<min(n, c + 2)].max() ?? 0) + jump[i] }
            let sm = scores.reduce(0, +) / Double(scores.count)
            let ssd = (scores.reduce(0) { $0 + ($1 - sm) * ($1 - sm) } / Double(scores.count)).squareRoot()
            let line = sm + 0.25 * ssd
            for (c, s) in zip(candidates, scores).sorted(by: { $0.1 > $1.1 }) where s >= line && picked.allSatisfy({ abs(c - $0) >= phraseBars }) {
                picked.append(c)
            }
        }
        picked.sort()
        var filled: [Int] = []
        for (a, b) in zip(picked, picked.dropFirst() + [n]) {
            filled.append(a)
            var k = a + 32
            while k < b - 8 { filled.append(k); k += 32 }
        }
        picked = filled
        let sortedE = energy.map(Double.init).sorted()
        var main = sortedE.isEmpty ? 1e-6 : percentile(sortedE, 80)
        if main == 0 { main = 1e-6 }
        var out: [Section] = []
        let ends = Array(picked.dropFirst()) + [n]
        for (j, (a, b)) in zip(picked, ends).enumerated() {
            let e = Double(energy[a..<b].reduce(0, +)) / Double(max(1, b - a))
            let start = bars[a]
            let end = b < n ? bars[b] : duration
            let prev = out.last?.kind
            let kind: Section.Kind
            if j == 0 && e < 0.85 * main { kind = .intro }
            else if b == n && j > 0 && e < 0.85 * main { kind = .outro }
            else if e < 0.7 * main { kind = .breakdown }
            else if e >= 0.92 * main && (prev == .breakdown || prev == .build) { kind = .drop }
            else { kind = .body }
            out.append(Section(start: ms(start), end: ms(end), kind: kind, bars: b - a))
        }
        for j in 1..<max(1, out.count) where out[j].kind == .drop && (out[j - 1].kind == .body || out[j - 1].kind == .breakdown) {
            let a = picked[j - 1], b = picked[j]
            if b - a >= 4 && rises(Array(energy[a..<b]), main: main) { out[j - 1].kind = .build }
        }
        var merged: [Section] = []
        for s in out {
            if let last = merged.last, last.kind == s.kind {
                merged[merged.count - 1].end = s.end
                merged[merged.count - 1].bars += s.bars
            } else {
                merged.append(s)
            }
        }
        return merged
    }

    /// Times kept to the millisecond, as the server stores them.
    static func ms(_ t: Double) -> Double { (t * 1000).rounded() / 1000 }

    static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        let pos = p / 100 * Double(sorted.count - 1)
        let lo = Int(pos.rounded(.down)), hi = min(sorted.count - 1, lo + 1)
        return sorted[lo] + (sorted[hi] - sorted[lo]) * (pos - Double(lo))
    }

    /// Where to mix in and out, and the drops.
    static func cuePoints(_ parts: [Section], audible: Double, barLen: Double, duration: Double) -> (points: [String: Double], drops: [Double]) {
        var p: [String: Double] = ["mix_in": ms(audible)]
        if let first = parts.first, first.kind == .intro, parts.count > 1 { p["intro_end"] = parts[1].start }
        if let outro = parts.last(where: { $0.kind == .outro }) {
            p["mix_out"] = outro.start
        } else {
            p["mix_out"] = ms(max(audible, duration - 32 * barLen))
        }
        let drops = parts.filter { $0.kind == .drop }.map(\.start)
        if let d = drops.first { p["drop"] = d }
        return (p, drops)
    }

    /// The first bar with sound (above −40 dB of the loudest stretch).
    static func audibleBar(_ f: Features, bars: [Double]) -> Double {
        let db = f.rms.map { 20 * log10($0 + 1e-9) }
        let top = db.max() ?? 0
        let i = db.firstIndex { $0 > top - 40 } ?? 0
        let t = Double(i * hop) / sr
        return bars.last { $0 <= t + 0.05 } ?? bars[0]
    }
}

/// Per-frame features of a track (librosa's, at 22,050 Hz, 2048-point frames 512 apart): the
/// onset strength (mel flux), the kick band's, RMS, spectral centroid, chroma and MFCCs.
struct Features {
    let frames: Int
    var onset: [Float]
    var lowOnset: [Float]
    var rms: [Float]
    var lowRMS: [Float]
    var centroid: [Float]
    /// frames × 12 and frames × 13.
    var chroma: [Float]
    var mfcc: [Float]
    /// Mean share of power below 250 Hz, 250 Hz–4 kHz and above, and rolloff.
    var bands: [Float]

    static let nMels = 128

    init(_ y: [Float]) {
        let sr = DJAnalyzer.sr, hop = DJAnalyzer.hop, nfft = DJAnalyzer.nfft
        let bins = nfft / 2 + 1
        let n = y.count / hop + 1
        frames = n
        // Centred frames: zero padding of nfft/2 either side.
        let pad = nfft / 2
        var padded = [Float](repeating: 0, count: y.count + 2 * pad)
        padded.withUnsafeMutableBufferPointer { p in y.withUnsafeBufferPointer { s in (p.baseAddress! + pad).update(from: s.baseAddress!, count: y.count) } }
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: nfft, isHalfWindow: false)
        let melW = Features.melFilters(nfft: nfft)            // nMels × bins
        let chromaW = Features.chromaFilters(nfft: nfft)      // 12 × bins
        let lowCut = Int(150 / (sr / Double(nfft)))          // bins up to 150 Hz
        var melDB = [Float](repeating: 0, count: n * Features.nMels)
        var lowMelDB = [Float](repeating: 0, count: n * Features.nMels)
        var rms = [Float](repeating: 0, count: n), lowRMS = rms, centroid = rms
        var chroma = [Float](repeating: 0, count: n * 12)
        var bandSum = [Double](repeating: 0, count: 4)
        let setup = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(nfft), .FORWARD)!
        defer { vDSP_DFT_DestroySetup(setup) }
        var frame = [Float](repeating: 0, count: nfft)
        var ir = [Float](repeating: 0, count: nfft / 2), ii = ir, or = ir, oi = ir
        var power = [Float](repeating: 0, count: bins), lowPower = power
        var mags = power
        let freqs = (0..<bins).map { Float(Double($0) * sr / Double(nfft)) }
        let b250 = Int(250 / (sr / Double(nfft))), b4k = Int(4000 / (sr / Double(nfft)))
        for t in 0..<n {
            let at = t * hop
            var ms: Float = 0
            for i in 0..<nfft {
                let v = padded[at + i]
                ms += v * v
                frame[i] = v * window[i]
            }
            rms[t] = (ms / Float(nfft)).squareRoot()
            frame.withUnsafeBufferPointer { f in
                ir.withUnsafeMutableBufferPointer { irp in
                    ii.withUnsafeMutableBufferPointer { iip in
                        var split = DSPSplitComplex(realp: irp.baseAddress!, imagp: iip.baseAddress!)
                        f.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: nfft / 2) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(nfft / 2)) }
                    }
                }
            }
            vDSP_DFT_Execute(setup, ir, ii, &or, &oi)
            // vDSP's real DFT is twice the true one.
            power[0] = (or[0] / 2) * (or[0] / 2)
            power[bins - 1] = (oi[0] / 2) * (oi[0] / 2)
            for k in 1..<(bins - 1) { power[k] = (or[k] * or[k] + oi[k] * oi[k]) / 4 }
            var cn: Float = 0, cd: Float = 0, lp: Float = 0
            var total: Double = 0, lowB: Double = 0, midB: Double = 0
            for k in 0..<bins {
                let m = power[k].squareRoot()
                mags[k] = m
                cn += freqs[k] * m; cd += m
                lowPower[k] = k <= lowCut ? power[k] : 0
                if k <= lowCut { lp += power[k] }
                total += Double(power[k])
                if k < b250 { lowB += Double(power[k]) } else if k < b4k { midB += Double(power[k]) }
            }
            centroid[t] = cd > 0 ? cn / cd : 0
            lowRMS[t] = lp.squareRoot()
            if total > 1e-12 {
                bandSum[0] += lowB / total; bandSum[1] += midB / total; bandSum[2] += (total - lowB - midB) / total
                // Rolloff (85 % of the power), as a share of the band.
                var acc = 0.0, k = 0
                while k < bins - 1 && acc < 0.85 * total { acc += Double(power[k]); k += 1 }
                bandSum[3] += Double(k) / Double(bins)
            }
            // Mel (power), both bands.
            melW.withUnsafeBufferPointer { w in
                power.withUnsafeBufferPointer { p in
                    melDB.withUnsafeMutableBufferPointer { out in
                        vDSP_mmul(w.baseAddress!, 1, p.baseAddress!, 1, out.baseAddress! + t * Features.nMels, 1, vDSP_Length(Features.nMels), 1, vDSP_Length(bins))
                    }
                }
                lowPower.withUnsafeBufferPointer { p in
                    lowMelDB.withUnsafeMutableBufferPointer { out in
                        vDSP_mmul(w.baseAddress!, 1, p.baseAddress!, 1, out.baseAddress! + t * Features.nMels, 1, vDSP_Length(Features.nMels), 1, vDSP_Length(bins))
                    }
                }
            }
            // Chroma (power), each frame scaled to its largest class.
            var c = [Float](repeating: 0, count: 12)
            chromaW.withUnsafeBufferPointer { w in
                power.withUnsafeBufferPointer { p in
                    vDSP_mmul(w.baseAddress!, 1, p.baseAddress!, 1, &c, 1, 12, 1, vDSP_Length(bins))
                }
            }
            let cm = max(c.max() ?? 0, 1e-12)
            for k in 0..<12 { chroma[t * 12 + k] = c[k] / cm }
        }
        Features.toDB(&melDB)
        Features.toDB(&lowMelDB)
        self.rms = rms
        self.lowRMS = lowRMS
        self.centroid = centroid
        self.chroma = chroma
        self.onset = Features.flux(melDB, frames: n)
        self.lowOnset = Features.flux(lowMelDB, frames: n)
        self.mfcc = Features.dct(melDB, frames: n)
        self.bands = bandSum.map { Float($0 / Double(max(1, n))) }
    }

    /// power_to_db with a floor 80 dB under the loudest value.
    static func toDB(_ s: inout [Float]) {
        var top: Float = -.infinity
        for i in s.indices {
            let v = 10 * log10(max(s[i], 1e-10))
            s[i] = v
            top = max(top, v)
        }
        let floor = top - 80
        for i in s.indices where s[i] < floor { s[i] = floor }
    }

    /// Onset strength: the mean rise across mel bands from one frame to the next, three frames
    /// later (librosa's lag and centring).
    static func flux(_ db: [Float], frames n: Int) -> [Float] {
        var out = [Float](repeating: 0, count: n)
        let m = nMels
        for j in 0..<(n - 1) {
            var s: Float = 0
            for b in 0..<m { s += max(0, db[(j + 1) * m + b] - db[j * m + b]) }
            let t = j + 3
            if t < n { out[t] = s / Float(m) }
        }
        return out
    }

    /// The first 13 MFCCs (orthonormal DCT-II of the mel dB spectrum).
    static func dct(_ db: [Float], frames n: Int) -> [Float] {
        let m = nMels
        var basis = [Float](repeating: 0, count: 13 * m)
        for k in 0..<13 {
            let scale = Float(k == 0 ? (1 / Double(m)).squareRoot() : (2 / Double(m)).squareRoot())
            for i in 0..<m { basis[k * m + i] = scale * Float(cos(Double.pi * Double(k) * (Double(i) + 0.5) / Double(m))) }
        }
        var out = [Float](repeating: 0, count: n * 13)
        // out (n × 13) = db (n × m) · basisᵀ (m × 13)
        var bt = [Float](repeating: 0, count: m * 13)
        vDSP_mtrans(basis, 1, &bt, 1, vDSP_Length(m), 13)
        vDSP_mmul(db, 1, bt, 1, &out, 1, vDSP_Length(n), 13, vDSP_Length(m))
        return out
    }

    /// Slaney-style mel filters (librosa.filters.mel, norm "slaney"), nMels × bins.
    static func melFilters(nfft: Int) -> [Float] {
        let sr = DJAnalyzer.sr
        let bins = nfft / 2 + 1
        func hzToMel(_ f: Double) -> Double {
            let fsp = 200.0 / 3, minLog = 1000.0, minLogMel = minLog / fsp, step = log(6.4) / 27
            return f < minLog ? f / fsp : minLogMel + log(f / minLog) / step
        }
        func melToHz(_ m: Double) -> Double {
            let fsp = 200.0 / 3, minLog = 1000.0, minLogMel = minLog / fsp, step = log(6.4) / 27
            return m < minLogMel ? m * fsp : minLog * exp(step * (m - minLogMel))
        }
        let lo = hzToMel(0), hi = hzToMel(sr / 2)
        let melF = (0..<(nMels + 2)).map { melToHz(lo + (hi - lo) * Double($0) / Double(nMels + 1)) }
        let fft = (0..<bins).map { Double($0) * sr / Double(nfft) }
        var w = [Float](repeating: 0, count: nMels * bins)
        for i in 0..<nMels {
            let d0 = melF[i + 1] - melF[i], d1 = melF[i + 2] - melF[i + 1]
            let enorm = 2 / (melF[i + 2] - melF[i])
            for k in 0..<bins {
                let lower = (fft[k] - melF[i]) / d0
                let upper = (melF[i + 2] - fft[k]) / d1
                w[i * bins + k] = Float(max(0, min(lower, upper)) * enorm)
            }
        }
        return w
    }

    /// librosa.filters.chroma: Gaussian bumps per pitch class over an octave-weighted range,
    /// C first, 12 × bins.
    static func chromaFilters(nfft: Int) -> [Float] {
        let sr = DJAnalyzer.sr
        let bins = nfft / 2 + 1
        let n = 12.0
        var frq = [Double](repeating: 0, count: nfft)
        for k in 1..<nfft { frq[k] = n * log2(Double(k) * sr / Double(nfft) / (440.0 / 16)) }
        frq[0] = frq[1] - 1.5 * n
        var width = [Double](repeating: 1, count: nfft)
        for k in 0..<(nfft - 1) { width[k] = max(frq[k + 1] - frq[k], 1) }
        var w = [Double](repeating: 0, count: 12 * nfft)
        for k in 0..<nfft {
            var norm = 0.0
            for c in 0..<12 {
                var d = frq[k] - Double(c)
                d = (d + 6 + 10 * n).truncatingRemainder(dividingBy: n) - 6
                let v = exp(-0.5 * pow(2 * d / width[k], 2))
                w[c * nfft + k] = v
                norm += v * v
            }
            norm = norm.squareRoot()
            let oct = exp(-0.5 * pow((frq[k] / n - 5) / 2, 2))
            for c in 0..<12 { w[c * nfft + k] = norm > 0 ? w[c * nfft + k] / norm * oct : 0 }
        }
        // Rolled so C comes first (the bumps start at A), kept to the real bins.
        var out = [Float](repeating: 0, count: 12 * bins)
        for c in 0..<12 {
            let src = (c + 3) % 12
            for k in 0..<bins { out[c * bins + k] = Float(w[src * nfft + k]) }
        }
        return out
    }

    /// The mean chroma over a whole track from long frames (for the key).
    static func meanChroma(_ y: [Float], nfft: Int, hop: Int) -> [Double] {
        let bins = nfft / 2 + 1
        let w = chromaFilters(nfft: nfft)
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: nfft, isHalfWindow: false)
        let setup = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(nfft), .FORWARD)!
        defer { vDSP_DFT_DestroySetup(setup) }
        var frame = [Float](repeating: 0, count: nfft)
        var ir = [Float](repeating: 0, count: nfft / 2), ii = ir, or = ir, oi = ir
        var power = [Float](repeating: 0, count: bins)
        var sum = [Double](repeating: 0, count: 12)
        var at = 0
        while at + nfft <= y.count {
            for i in 0..<nfft { frame[i] = y[at + i] * window[i] }
            frame.withUnsafeBufferPointer { f in
                ir.withUnsafeMutableBufferPointer { irp in
                    ii.withUnsafeMutableBufferPointer { iip in
                        var split = DSPSplitComplex(realp: irp.baseAddress!, imagp: iip.baseAddress!)
                        f.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: nfft / 2) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(nfft / 2)) }
                    }
                }
            }
            vDSP_DFT_Execute(setup, ir, ii, &or, &oi)
            power[0] = or[0] * or[0] / 4
            power[bins - 1] = oi[0] * oi[0] / 4
            for k in 1..<(bins - 1) { power[k] = (or[k] * or[k] + oi[k] * oi[k]) / 4 }
            var c = [Float](repeating: 0, count: 12)
            vDSP_mmul(w, 1, power, 1, &c, 1, 12, 1, vDSP_Length(bins))
            let m = c.max() ?? 0
            if m > 1e-9 { for k in 0..<12 { sum[k] += Double(c[k] / m) } }
            at += hop
        }
        return sum
    }

    /// Mean chroma like a constant-Q transform's: each semitone from C1 to B7 is the mean
    /// magnitude of the long FFT's bins within it (so every note counts alike, whatever its
    /// octave), each frame scaled to its largest pitch class. `tilt` weights by frequency^tilt.
    static func meanChromaCQ(_ y: [Float], nfft: Int = 16384, hop: Int = 4096, tilt: Double = 0, power: Bool = false) -> [Double] {
        let sr = DJAnalyzer.sr
        let bins = nfft / 2 + 1
        let res = sr / Double(nfft)
        // Each semitone's bins, and its weight.
        var bands: [(lo: Int, hi: Int, center: Double, w: Float)] = []
        for midi in 24...107 {
            let f = 440 * pow(2, Double(midi - 69) / 12)
            let lo = f * pow(2, -0.5 / 12), hi = f * pow(2, 0.5 / 12)
            bands.append((Int((lo / res).rounded(.up)), Int((hi / res).rounded(.down)), f / res, Float(pow(f / 440, tilt))))
        }
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: nfft, isHalfWindow: false)
        let setup = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(nfft), .FORWARD)!
        defer { vDSP_DFT_DestroySetup(setup) }
        var frame = [Float](repeating: 0, count: nfft)
        var ir = [Float](repeating: 0, count: nfft / 2), ii = ir, or = ir, oi = ir
        var mag = [Float](repeating: 0, count: bins)
        var sum = [Double](repeating: 0, count: 12)
        var at = 0
        while at + nfft <= y.count {
            for i in 0..<nfft { frame[i] = y[at + i] * window[i] }
            frame.withUnsafeBufferPointer { f in
                ir.withUnsafeMutableBufferPointer { irp in
                    ii.withUnsafeMutableBufferPointer { iip in
                        var split = DSPSplitComplex(realp: irp.baseAddress!, imagp: iip.baseAddress!)
                        f.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: nfft / 2) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(nfft / 2)) }
                    }
                }
            }
            vDSP_DFT_Execute(setup, ir, ii, &or, &oi)
            mag[0] = 0
            for k in 1..<(bins - 1) {
                let pw = or[k] * or[k] + oi[k] * oi[k]
                mag[k] = power ? pw : pw.squareRoot()
            }
            var c = [Float](repeating: 0, count: 12)
            for (i, b) in bands.enumerated() {
                var v: Float
                if b.hi >= b.lo {
                    v = 0
                    for k in b.lo...b.hi { v += mag[k] }
                    v /= Float(b.hi - b.lo + 1)
                } else {
                    // Narrower than a bin: the magnitude between the two nearest.
                    let k = Int(b.center), t = Float(b.center - Double(k))
                    v = mag[k] * (1 - t) + mag[min(bins - 1, k + 1)] * t
                }
                c[(i + 24) % 12] += v * b.w
            }
            let m = c.max() ?? 0
            if m > 1e-9 { for k in 0..<12 { sum[k] += Double(c[k] / m) } }
            at += hop
        }
        return sum
    }

    /// The track’s sound in 31 numbers: MFCC 1–12 means and spreads, brightness, drive,
    /// loudness, the bands and rolloff.
    func soundVector() -> [Float] {
        var v: [Float] = []
        for c in 1..<13 {
            var m: Float = 0
            for t in 0..<frames { m += mfcc[t * 13 + c] }
            m /= Float(max(1, frames))
            var s: Float = 0
            for t in 0..<frames { let d = mfcc[t * 13 + c] - m; s += d * d }
            v.append(m / 100)
            v.append((s / Float(max(1, frames))).squareRoot() / 100)
        }
        v.append((centroid.reduce(0, +) / Float(max(1, frames))) / 3000)
        v.append((onset.reduce(0, +) / Float(max(1, frames))) / 1.8)
        let ms = rms.reduce(0) { $0 + $1 * $1 } / Float(max(1, frames))
        v.append((20 * log10(ms.squareRoot() + 1e-9) + 30) / 20)
        v += bands
        return v
    }
}

/// Integrated loudness (ITU-R BS.1770-4 / EBU R128): K-weighted, 400 ms blocks overlapping by
/// three quarters, gated at −70 LUFS and 10 LU under the ungated level.
public enum Loudness {
    public static func integrated(left: [Float], right: [Float], sampleRate sr: Double) -> Double? {
        let n = min(left.count, right.count)
        guard n > Int(0.4 * sr) else { return nil }
        func kWeight(_ x: [Float]) -> [Double] {
            // Stage 1: high shelf (+4 dB at 1.5 kHz); stage 2: high pass (38 Hz).
            func shelf() -> ([Double], [Double]) {
                let g = 4.0, fc = 1500.0, q = 1 / 2.0.squareRoot()
                let a = pow(10, g / 40), w0 = 2 * Double.pi * fc / sr, al = sin(w0) / (2 * q), c = cos(w0)
                let b0 = a * ((a + 1) + (a - 1) * c + 2 * a.squareRoot() * al)
                let b1 = -2 * a * ((a - 1) + (a + 1) * c)
                let b2 = a * ((a + 1) + (a - 1) * c - 2 * a.squareRoot() * al)
                let a0 = (a + 1) - (a - 1) * c + 2 * a.squareRoot() * al
                let a1 = 2 * ((a - 1) - (a + 1) * c)
                let a2 = (a + 1) - (a - 1) * c - 2 * a.squareRoot() * al
                return ([b0 / a0, b1 / a0, b2 / a0], [a1 / a0, a2 / a0])
            }
            func highPass() -> ([Double], [Double]) {
                let fc = 38.0, q = 0.5
                let w0 = 2 * Double.pi * fc / sr, al = sin(w0) / (2 * q), c = cos(w0)
                let a0 = 1 + al
                return ([(1 + c) / 2 / a0, -(1 + c) / a0, (1 + c) / 2 / a0], [-2 * c / a0, (1 - al) / a0])
            }
            var y = x.map(Double.init)
            for (b, a) in [shelf(), highPass()] {
                var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
                for i in 0..<y.count {
                    let x0 = y[i]
                    let v = b[0] * x0 + b[1] * x1 + b[2] * x2 - a[0] * y1 - a[1] * y2
                    x2 = x1; x1 = x0; y2 = y1; y1 = v
                    y[i] = v
                }
            }
            return y
        }
        let l = kWeight(Array(left.prefix(n))), r = kWeight(Array(right.prefix(n)))
        let block = Int(0.4 * sr), step = block / 4
        // Running sums of squares for fast block means.
        var cl = [Double](repeating: 0, count: n + 1), cr = cl
        for i in 0..<n { cl[i + 1] = cl[i] + l[i] * l[i]; cr[i + 1] = cr[i] + r[i] * r[i] }
        var z: [Double] = []
        var at = 0
        while at + block <= n {
            z.append((cl[at + block] - cl[at]) / Double(block) + (cr[at + block] - cr[at]) / Double(block))
            at += step
        }
        func lufs(_ p: Double) -> Double { -0.691 + 10 * log10(max(p, 1e-12)) }
        let abs = z.filter { lufs($0) > -70 }
        guard !abs.isEmpty else { return nil }
        let rel = lufs(abs.reduce(0, +) / Double(abs.count)) - 10
        let gated = abs.filter { lufs($0) > rel }
        guard !gated.isEmpty else { return nil }
        return (lufs(gated.reduce(0, +) / Double(gated.count)) * 100).rounded() / 100
    }
}
