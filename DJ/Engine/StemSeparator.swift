import Accelerate
import AVFoundation
import CoreML
import Foundation

/// Separates a track into stems on this Mac (DJ-10) with Demucs htdemucs (MIT) as Core ML,
/// on the GPU: about 30 times faster than the track plays on an M2 Max. Nothing leaves the Mac.
///
/// The model is htdemucs's network only (DJ/scripts/make-stems-model.py); this does the rest
/// exactly as Demucs 4 does: the whole track normalised, 7.8 s segments overlapping by a
/// quarter and cross-faded with a triangle, each segment's STFT (4096 points, hop 1024, the
/// spectrogram's real and imaginary parts as channels) in, and its inverse out.
public final class StemSeparator: @unchecked Sendable {
    public static let sampleRate = 44100.0
    static let segment = 343_980          // int(7.8 × 44100)
    static let nfft = 4096, hop = 1024, bins = 2048
    static let steps = 336                // ceil(segment / hop)
    static let pad = 1536                 // hop / 2 × 3

    public enum Failure: LocalizedError {
        case model(String), cancelled
        public var errorDescription: String? {
            switch self {
            case let .model(s): "The stems model failed (\(s))."
            case .cancelled: "Cancelled."
            }
        }
    }

    private let model: MLModel
    private let fft: Spectral

    /// `url`: the compiled model (HTDemucs.mlmodelc). `gpu` false runs it on the CPU only.
    public init(modelURL url: URL, gpu: Bool = true) throws {
        let config = MLModelConfiguration()
        config.computeUnits = gpu ? .cpuAndGPU : .cpuOnly
        model = try MLModel(contentsOf: url, configuration: config)
        fft = Spectral()
    }

    /// Separates `a` into stems at its own sample rate and length. `progress` gets 0…1;
    /// `cancelled` is asked between segments.
    private static let gate = NSLock()
    nonisolated(unsafe) private static var closing = false

    /// Stops all separating for good, waiting (up to 3 seconds) for the segment on the GPU to
    /// finish: called as the app quits.
    public static func close() {
        guard gate.lock(before: Date().addingTimeInterval(3)) else { return }
        closing = true
        gate.unlock()
    }

    public func separate(_ a: TrackAudio, progress: (Double) -> Void = { _ in },
                         cancelled: () -> Bool = { false }) throws -> StemAudio {
        // The track at 44.1 kHz, normalised as Demucs does (by the mono mix's mean and spread).
        var (l, r) = a.sampleRate == Self.sampleRate
            ? (Array(a.left), Array(a.right))
            : Resampler.convert(a.left, a.right, from: a.sampleRate, to: Self.sampleRate)
        let n = l.count
        var mean = 0.0, sq = 0.0
        for i in 0..<n { let m = Double(l[i] + r[i]) * 0.5; mean += m; sq += m * m }
        mean /= Double(max(1, n))
        let std = Float(sqrt(max(0, (sq - Double(n) * mean * mean) / Double(max(1, n - 1)))) + 1e-8)
        let fmean = Float(mean)
        for i in 0..<n { l[i] = (l[i] - fmean) / std; r[i] = (r[i] - fmean) / std }

        // Segments a quarter overlapping, cross-faded with a triangle.
        let seg = Self.segment, stride = Int(0.75 * Double(seg))
        var out = [[Float]](repeating: [Float](repeating: 0, count: n), count: 8)
        var total = [Float](repeating: 0, count: n)
        let half = seg / 2
        let weight = (0..<seg).map { Float($0 < half ? $0 + 1 : seg - $0) / Float(half) }
        let mix = try MLMultiArray(shape: [1, 2, NSNumber(value: seg)], dataType: .float32)
        let mag = try MLMultiArray(shape: [1, 4, NSNumber(value: Self.bins), NSNumber(value: Self.steps)], dataType: .float32)
        let offsets = Array(Swift.stride(from: 0, to: n, by: stride))
        for (k, offset) in offsets.enumerated() {
            if cancelled() { throw Failure.cancelled }
            // A short last segment is centred in a whole one, as Demucs does.
            let length = min(seg, n - offset)
            let start = offset - (seg - length) / 2
            let m = mix.dataPointer.assumingMemoryBound(to: Float.self)
            for i in 0..<seg {
                let j = start + i
                m[i] = j >= 0 && j < n ? l[j] : 0
                m[seg + i] = j >= 0 && j < n ? r[j] : 0
            }
            fft.spectrogram(m, m + seg, into: mag.dataPointer.assumingMemoryBound(to: Float.self))
            let result: MLFeatureProvider
            // Never on the GPU while the app quits (it crashes in Metal as it's torn down).
            Self.gate.lock()
            defer { Self.gate.unlock() }
            if Self.closing { throw Failure.cancelled }
            do {
                result = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["mix": mix, "mag": mag]))
            } catch { throw Failure.model(error.localizedDescription) }
            guard let spec = result.featureValue(for: "spec")?.multiArrayValue,
                  let wave = result.featureValue(for: "wave")?.multiArrayValue else { throw Failure.model("no output") }
            let stems = fft.stems(spec: Self.contiguous(spec), wave: Self.contiguous(wave))
            let skip = (seg - length) / 2
            for c in 0..<8 {
                stems[c].withUnsafeBufferPointer { s in
                    out[c].withUnsafeMutableBufferPointer { o in
                        for i in 0..<length { o[offset + i] += weight[i] * s[skip + i] }
                    }
                }
            }
            for i in 0..<length { total[offset + i] += weight[i] }
            progress(Double(k + 1) / Double(offsets.count))
        }
        l = []; r = []
        for c in 0..<8 {
            out[c].withUnsafeMutableBufferPointer { o in
                for i in 0..<n { o[i] = o[i] / total[i] * std + fmean }
            }
        }
        // Back to the track's rate and length.
        let stems = StemAudio(frames: a.frames, sampleRate: a.sampleRate)
        for s in 0..<4 {
            var (sl, sr) = (out[s * 2], out[s * 2 + 1])
            if a.sampleRate != Self.sampleRate {
                (sl, sr) = Resampler.convert(sl, sr, from: Self.sampleRate, to: a.sampleRate)
            }
            out[s * 2] = []; out[s * 2 + 1] = []
            for (c, src) in [sl, sr].enumerated() {
                src.withUnsafeBufferPointer { stems.fill(Stem(rawValue: s)!, c, from: $0) }
            }
        }
        return stems
    }

    /// A model output as plain float32, whatever its strides and type.
    static func contiguous(_ a: MLMultiArray) -> [Float] {
        let shape = a.shape.map(\.intValue), strides = a.strides.map(\.intValue)
        let count = shape.reduce(1, *)
        var out = [Float](repeating: 0, count: count)
        var plain = 1, isPlain = true
        for d in (0..<shape.count).reversed() {
            if strides[d] != plain && shape[d] > 1 { isPlain = false }
            plain *= shape[d]
        }
        let last = shape.count - 1
        a.withUnsafeBytes { raw in
            func copy<T>(_ type: T.Type, _ conv: (T) -> Float) {
                let p = raw.bindMemory(to: T.self)
                if isPlain { for i in 0..<count { out[i] = conv(p[i]) }; return }
                // Row by row along the last dimension.
                let rows = count / shape[last]
                var idx = [Int](repeating: 0, count: shape.count)
                for row in 0..<rows {
                    var base = 0
                    for d in 0..<last { base += idx[d] * strides[d] }
                    for i in 0..<shape[last] { out[row * shape[last] + i] = conv(p[base + i * strides[last]]) }
                    var d = last - 1
                    while d >= 0 { idx[d] += 1; if idx[d] < shape[d] { break }; idx[d] = 0; d -= 1 }
                }
            }
            switch a.dataType {
            case .float16: copy(UInt16.self, halfToFloat)
            case .double: copy(Double.self) { Float($0) }
            default: copy(Float.self) { $0 }
            }
        }
        return out
    }
}

/// A 16-bit float's bits as a Float (Float16 itself isn't available on Intel Macs).
func halfToFloat(_ h: UInt16) -> Float {
    let sign = UInt32(h & 0x8000) << 16
    let exp = Int((h >> 10) & 0x1F), man = UInt32(h & 0x3FF)
    if exp == 0 {
        // Zero or subnormal.
        let v = Float(man) * Float(sign != 0 ? -1 : 1) / 16_777_216 // man × 2⁻²⁴
        return v
    }
    if exp == 31 { return Float(bitPattern: sign | 0x7F80_0000 | (man << 13)) }
    return Float(bitPattern: sign | (UInt32(exp + 112) << 23) | (man << 13))
}

/// Demucs's STFT and its inverse for one segment (htdemucs `_spec`, `_ispec`; torch.stft with a
/// periodic Hann window, centred, reflect-padded and normalised).
final class Spectral {
    private let n = StemSeparator.nfft, hop = StemSeparator.hop, bins = StemSeparator.bins, steps = StemSeparator.steps
    private let forward: vDSP_DFT_Setup, inverse: vDSP_DFT_Setup
    private let window: [Float]
    /// The overlap-added window², for the inverse.
    private let envelope: [Float]

    init() {
        forward = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(StemSeparator.nfft), .FORWARD)!
        inverse = vDSP_DFT_zrop_CreateSetup(forward, vDSP_Length(StemSeparator.nfft), .INVERSE)!
        let n = StemSeparator.nfft, hop = StemSeparator.hop
        window = (0..<n).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(n))) }
        let frames = StemSeparator.steps + 4
        var env = [Float](repeating: 0, count: n + (frames - 1) * hop)
        for t in 0..<frames { for i in 0..<n { env[t * hop + i] += window[i] * window[i] } }
        envelope = env
    }

    deinit {
        vDSP_DFT_DestroySetup(forward)
        vDSP_DFT_DestroySetup(inverse)
    }

    /// The padded signal the STFT reads: Demucs's reflect padding to whole hops, then the
    /// STFT's own centring (half a window, reflected).
    private func padded(_ x: UnsafePointer<Float>) -> [Float] {
        let len = StemSeparator.segment, pad = StemSeparator.pad
        let right = pad + steps * hop - len
        var a = [Float](repeating: 0, count: len + pad + right)
        for i in 0..<pad { a[i] = x[pad - i] }
        for i in 0..<len { a[pad + i] = x[i] }
        for j in 0..<right { a[pad + len + j] = x[len - 2 - j] }
        let c = n / 2
        var b = [Float](repeating: 0, count: a.count + 2 * c)
        for i in 0..<c { b[i] = a[c - i] }
        for i in 0..<a.count { b[c + i] = a[i] }
        for j in 0..<c { b[c + a.count + j] = a[a.count - 2 - j] }
        return b
    }

    /// The model's `mag` input (4 × 2048 × 336: left real, left imaginary, right real, right
    /// imaginary) for a segment's two channels.
    func spectrogram(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>, into out: UnsafeMutablePointer<Float>) {
        var frame = [Float](repeating: 0, count: n)
        var ir = [Float](repeating: 0, count: n / 2), ii = ir, or = ir, oi = ir
        // vDSP's real DFT is twice the true one; torch's "normalized" divides by √n.
        let scale = 1 / (2 * Float(n).squareRoot())
        for (c, x) in [left, right].enumerated() {
            let p = padded(x)
            for t in 0..<steps {
                let at = (t + 2) * hop // frames 2…337 of 340
                for i in 0..<n { frame[i] = p[at + i] * window[i] }
                frame.withUnsafeBufferPointer { f in
                    ir.withUnsafeMutableBufferPointer { irp in
                        ii.withUnsafeMutableBufferPointer { iip in
                            var split = DSPSplitComplex(realp: irp.baseAddress!, imagp: iip.baseAddress!)
                            f.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2)) }
                        }
                    }
                }
                vDSP_DFT_Execute(forward, ir, ii, &or, &oi)
                let re = out + (c * 2) * bins * steps, im = out + (c * 2 + 1) * bins * steps
                re[t] = or[0] * scale
                im[t] = 0
                for f in 1..<bins {
                    re[f * steps + t] = or[f] * scale
                    im[f * steps + t] = oi[f] * scale
                }
            }
        }
    }

    /// The four stems' two channels (8 × segment, `Stem` order) from the model's outputs: the
    /// spectral branch through the inverse STFT, plus the time branch.
    func stems(spec: [Float], wave: [Float]) -> [[Float]] {
        let len = StemSeparator.segment
        let total = n + (steps + 3) * hop
        var y = [Float](repeating: 0, count: total)
        var ir = [Float](repeating: 0, count: n / 2), ii = ir, or = ir, oi = ir
        var frame = [Float](repeating: 0, count: n)
        // vDSP's inverse is n × the true one; torch's "normalized" multiplies by √n.
        let scale = 1 / Float(n).squareRoot()
        let skip = n / 2 + StemSeparator.pad
        var out: [[Float]] = []
        for sc in 0..<8 {
            y.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
            let re = (sc * 2) * bins * steps, im = (sc * 2 + 1) * bins * steps
            for t in 0..<steps {
                ir[0] = spec[re + t]
                ii[0] = 0 // the Nyquist bin, which Demucs drops
                for f in 1..<bins {
                    ir[f] = spec[re + f * steps + t]
                    ii[f] = spec[im + f * steps + t]
                }
                vDSP_DFT_Execute(inverse, ir, ii, &or, &oi)
                or.withUnsafeMutableBufferPointer { orp in
                    oi.withUnsafeMutableBufferPointer { oip in
                        var split = DSPSplitComplex(realp: orp.baseAddress!, imagp: oip.baseAddress!)
                        frame.withUnsafeMutableBufferPointer { f in
                            f.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) { vDSP_ztoc(&split, 1, $0, 2, vDSP_Length(n / 2)) }
                        }
                    }
                }
                let at = (t + 2) * hop
                for i in 0..<n { y[at + i] += frame[i] * scale * window[i] }
            }
            var s = [Float](repeating: 0, count: len)
            let w = sc * len
            for i in 0..<len { s[i] = y[skip + i] / envelope[skip + i] + wave[w + i] }
            out.append(s)
        }
        return out
    }
}

/// Sample-rate conversion of a stereo signal, as the decks' decoder does it.
enum Resampler {
    static func convert(_ l: UnsafeMutableBufferPointer<Float>, _ r: UnsafeMutableBufferPointer<Float>, from: Double, to: Double) -> ([Float], [Float]) {
        convert(Array(l), Array(r), from: from, to: to)
    }

    static func convert(_ l: [Float], _ r: [Float], from: Double, to: Double) -> ([Float], [Float]) {
        guard let inFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: from, channels: 2, interleaved: false),
              let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: to, channels: 2, interleaved: false),
              let conv = AVAudioConverter(from: inFmt, to: outFmt) else { return (l, r) }
        conv.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        let chunk = 32768
        let n = min(l.count, r.count)
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: AVAudioFrameCount(chunk)),
              let outBuf = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: AVAudioFrameCount(Double(chunk) * to / from) + 2048)
        else { return (l, r) }
        var ol = [Float](), or = [Float]()
        ol.reserveCapacity(Int(Double(n) * to / from) + 4096); or.reserveCapacity(ol.capacity)
        var at = 0
        while true {
            let status = conv.convert(to: outBuf, error: nil) { _, st in
                if at >= n { st.pointee = .endOfStream; return nil }
                let m = min(chunk, n - at)
                let ch = inBuf.floatChannelData!
                l.withUnsafeBufferPointer { ch[0].update(from: $0.baseAddress! + at, count: m) }
                r.withUnsafeBufferPointer { ch[1].update(from: $0.baseAddress! + at, count: m) }
                inBuf.frameLength = AVAudioFrameCount(m)
                at += m
                st.pointee = .haveData
                return inBuf
            }
            let m = Int(outBuf.frameLength)
            if m > 0, let ch = outBuf.floatChannelData {
                ol.append(contentsOf: UnsafeBufferPointer(start: ch[0], count: m))
                or.append(contentsOf: UnsafeBufferPointer(start: ch[1], count: m))
            }
            if status == .endOfStream || status == .error || (at >= n && m == 0) { break }
        }
        return (ol, or)
    }
}
