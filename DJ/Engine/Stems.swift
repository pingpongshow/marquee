import Accelerate
import AVFoundation
import Foundation

/// The four parts a track is separated into (DJ-10), in the separation model's order.
public enum Stem: Int, CaseIterable, Codable, Sendable, Identifiable {
    case drums, bass, other, vocals

    public var id: Int { rawValue }

    public var name: String {
        switch self {
        case .drums: "Drums"
        case .bass: "Bass"
        case .other: "Melody"
        case .vocals: "Vocals"
        }
    }

    /// The order the interface shows them in, top to bottom.
    public static let shown: [Stem] = [.vocals, .other, .bass, .drums]
}

/// A track's stems at the engine's sample rate, exactly as long as the track (so its beat
/// grid and cues fit them unchanged). 16-bit, with 6 dB of headroom (16-bit floats aren't
/// available on Intel Macs): a 5-minute track's stems take about 230 MB at 48 kHz.
public final class StemAudio: @unchecked Sendable {
    public let frames: Int
    public let sampleRate: Double
    /// (stem × 2 + channel) × frames + frame.
    let data: UnsafeMutableBufferPointer<Int16>
    /// A sample's value is `Int16 / scale` (±2 at most).
    static let scale: Float = 16383

    @inline(__always) static func encode(_ x: Float) -> Int16 { Int16(max(-32767, min(32767, (x * scale).rounded()))) }
    @inline(__always) static func decode(_ v: Int16) -> Float { Float(v) * (1 / scale) }

    public var bytes: Int { data.count * 2 }

    public init(frames: Int, sampleRate: Double) {
        self.frames = max(1, frames)
        self.sampleRate = sampleRate
        data = .allocate(capacity: self.frames * 8)
        data.initialize(repeating: 0)
    }

    deinit { data.deallocate() }

    /// One channel (0 left, 1 right) of one stem, as stored.
    func channel(_ s: Stem, _ c: Int) -> UnsafeMutableBufferPointer<Int16> {
        UnsafeMutableBufferPointer(rebasing: data[(s.rawValue * 2 + c) * frames ..< (s.rawValue * 2 + c + 1) * frames])
    }

    /// One sample of one stem's channel.
    public func sample(_ s: Stem, _ c: Int, _ i: Int) -> Float { Self.decode(data[(s.rawValue * 2 + c) * frames + i]) }

    /// Fills one stem's channel from `x` (as much of it as fits).
    func fill(_ s: Stem, _ c: Int, from x: UnsafeBufferPointer<Float>) {
        let dst = channel(s, c)
        for i in 0..<min(dst.count, x.count) { dst[i] = Self.encode(x[i]) }
    }
}

extension StemAudio {
    /// A stem's file name in a track's stems folder.
    public static func file(_ s: Stem) -> String { "\(s.name.lowercased()).flac" }

    /// Writes the stems as four 16-bit stereo FLAC files (one per stem, at their rate) in
    /// `dir`, replacing what's there; written beside it first, so it's never half done.
    public func write(to dir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = dir.deletingLastPathComponent().appending(path: ".\(dir.lastPathComponent)-\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2]
        let chunk = 65536
        for stem in Stem.allCases {
            let f = try AVAudioFile(forWriting: tmp.appending(path: Self.file(stem)), settings: settings, commonFormat: .pcmFormatInt16, interleaved: false)
            guard let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(chunk)),
                  let ch = buf.int16ChannelData else { throw TrackAudio.DecodeError.unreadable("memory") }
            let l = channel(stem, 0), r = channel(stem, 1)
            var at = 0
            while at < frames {
                let n = min(chunk, frames - at)
                for i in 0..<n {
                    ch[0][i] = Int16(max(-32767, min(32767, (Self.decode(l[at + i]) * 32767).rounded())))
                    ch[1][i] = Int16(max(-32767, min(32767, (Self.decode(r[at + i]) * 32767).rounded())))
                }
                buf.frameLength = AVAudioFrameCount(n)
                try f.write(from: buf)
                at += n
            }
            f.close()
        }
        try? fm.removeItem(at: dir)
        try fm.moveItem(at: tmp, to: dir)
    }

    /// Stems read back from `dir`, fitted to the track `a` as it's decoded now.
    public static func read(_ dir: URL, like a: TrackAudio) throws -> StemAudio {
        let s = StemAudio(frames: a.frames, sampleRate: a.sampleRate)
        for stem in Stem.allCases {
            let t = try TrackAudio.decode(url: dir.appending(path: file(stem)), sampleRate: a.sampleRate)
            // Written at this rate they're exactly as long; from another, within a few frames.
            guard abs(t.frames - a.frames) <= 8 else { throw TrackAudio.DecodeError.unreadable("stems don't match the track") }
            s.fill(stem, 0, from: UnsafeBufferPointer(t.left))
            s.fill(stem, 1, from: UnsafeBufferPointer(t.right))
        }
        return s
    }
}

/// How a deck reads its track when it has stems (audio thread).
///
/// With every level at 1 and nothing looped it reads the track itself, untouched. Otherwise it
/// plays `(track − Σ stem) × mean + Σ stem′ × level`: each stem at its level, plus what the
/// separation left in no stem at their average level (so all at 0 is silence), where `stem′`
/// is the stem itself or, for a stem looping on its own, the stem read inside its loop.
///
/// One stem can also be read out on its own (`split`), for an effect on just that stem: the
/// deck then renders it apart from the rest, and the two add up to what it would play anyway.
final class StemMix {
    /// Set by the deck under its lock; the deck keeps the stems alive.
    unowned(unsafe) var stems: StemAudio?
    private(set) var level = SIMD4<Float>(repeating: 1)
    private var target = SIMD4<Float>(repeating: 1)
    /// Whether the mix makes any difference (stems, and a level not at 1, a loop or a split).
    private(set) var on = false
    /// A level change glides over about 10 ms, so a mute doesn't click.
    private let step: Float
    /// Each stem's own loop (source frames; end 0 = none), in `Stem` order.
    private var loopStart = SIMD4<Double>(repeating: 0), loopEnd = SIMD4<Double>(repeating: 0)
    /// A loop just let go of fades back into the stem over `fadeFrames`.
    private var fadeStart = SIMD4<Double>(repeating: 0), fadeEnd = SIMD4<Double>(repeating: 0)
    private var fadeLeft = SIMD4<Float>(repeating: 0)
    private let fadeFrames: Float
    /// The stem read out on its own (-1 none).
    private(set) var split = -1

    init(sampleRate: Double) {
        step = Float(1 - exp(-1 / (0.01 * sampleRate)))
        fadeFrames = Float(0.006 * sampleRate)
    }

    func attach(_ s: StemAudio?) {
        stems = s
        level = SIMD4(repeating: 1)
        loopEnd = .zero
        fadeLeft = .zero
        update()
    }

    func setTarget(_ t: SIMD4<Float>) {
        guard t != target else { return }
        target = t
        update()
    }

    /// Loops one stem on its own between two source frames, or lets it go (nil).
    func setLoop(_ s: Stem, _ range: (start: Double, end: Double)?) {
        let k = s.rawValue
        if let range, range.end > range.start + 1 {
            loopStart[k] = range.start
            loopEnd[k] = range.end
            fadeLeft[k] = 0
        } else if loopEnd[k] > 0 {
            fadeStart[k] = loopStart[k]
            fadeEnd[k] = loopEnd[k]
            fadeLeft[k] = fadeFrames
            loopEnd[k] = 0
        }
        update()
    }

    func loop(_ s: Stem) -> (start: Double, end: Double)? {
        loopEnd[s.rawValue] > 0 ? (loopStart[s.rawValue], loopEnd[s.rawValue]) : nil
    }

    /// Reads a stem out on its own (-1: none).
    func setSplit(_ k: Int) {
        split = (0..<4).contains(k) ? k : -1
        update()
    }

    private func update() {
        let one = SIMD4<Float>(repeating: 1)
        on = stems != nil && (level != one || target != one || loopEnd.max() > 0 || fadeLeft.max() > 0 || split >= 0)
    }

    @inline(__always) private static func inLoop(_ i: Int, _ start: Double, _ end: Double) -> Int {
        let s = Int(start), len = Int(end) - s
        guard len > 0, i >= Int(end) else { return i }
        return s + (i - s) % len
    }

    /// One frame of the track (left, right) as the stems' levels and loops make it.
    @inline(__always) func read(_ a: TrackAudio, _ i: Int) -> (Float, Float) {
        let f = read4(a, i)
        return (f.0 + f.2, f.1 + f.3)
    }

    /// One frame, as the rest (left, right) and the split stem on its own (left, right); with
    /// no split, all of it is in the rest.
    @inline(__always) func read4(_ a: TrackAudio, _ i: Int) -> (Float, Float, Float, Float) {
        guard i >= 0, i < a.frames else { return (0, 0, 0, 0) }
        guard on, let s = stems, i < s.frames else { return (a.left[i], a.right[i], 0, 0) }
        let g = level
        let mean = (g[0] + g[1] + g[2] + g[3]) * 0.25
        let f = s.frames
        let p = s.data.baseAddress!
        let k = 1 / StemAudio.scale
        let sl = SIMD4<Float>(Float(p[i]), Float(p[2 * f + i]), Float(p[4 * f + i]), Float(p[6 * f + i])) * k
        let sr = SIMD4<Float>(Float(p[f + i]), Float(p[3 * f + i]), Float(p[5 * f + i]), Float(p[7 * f + i])) * k
        var ql = sl, qr = sr
        if loopEnd.max() > 0 || fadeLeft.max() > 0 {
            for c in 0..<4 {
                if loopEnd[c] > 0 {
                    let j = Self.inLoop(i, loopStart[c], loopEnd[c])
                    if j != i && j >= 0 && j < f {
                        ql[c] = Float(p[2 * c * f + j]) * k
                        qr[c] = Float(p[(2 * c + 1) * f + j]) * k
                    }
                } else if fadeLeft[c] > 0 {
                    // Let go: from where the loop was back to the stem itself.
                    let j = Self.inLoop(i, fadeStart[c], fadeEnd[c])
                    if j != i && j >= 0 && j < f {
                        let w = fadeLeft[c] / fadeFrames
                        ql[c] += (Float(p[2 * c * f + j]) * k - ql[c]) * w
                        qr[c] += (Float(p[(2 * c + 1) * f + j]) * k - qr[c]) * w
                    }
                }
            }
        }
        var l = (a.left[i] - sl.sum()) * mean + (ql * g).sum()
        var r = (a.right[i] - sr.sum()) * mean + (qr * g).sum()
        guard split >= 0 else { return (l, r, 0, 0) }
        let xl = ql[split] * g[split], xr = qr[split] * g[split]
        l -= xl; r -= xr
        return (l, r, xl, xr)
    }

    /// Moves the levels on by `n` frames towards their targets.
    @inline(__always) func advance(_ n: Int = 1) {
        guard on else { return }
        if fadeLeft.max() > 0 {
            fadeLeft = (fadeLeft - Float(n)).replacing(with: 0, where: fadeLeft .< Float(n))
            if fadeLeft.max() == 0 { update() }
        }
        guard level != target else { return }
        if n == 1 {
            level += (target - level) * step
        } else {
            level = target + (level - target) * Float(pow(Double(1 - step), Double(n)))
        }
        let gap = target - level
        if (gap * gap).max() < 0.0005 * 0.0005 { level = target; update() }
    }
}

extension StemAudio {
    /// Where the track is sung (DJ-10), heard in its vocal stem beat by beat: a beat counts when
    /// its vocals are within 16 dB of the whole mix there, within 24 dB of the track's loudest
    /// sung beats and above −45 dBFS (so what the separation leaves of other parts doesn't).
    /// Each span is a line: beats joined across gaps of up to two beats, and those shorter than
    /// two beats left out (vocalPhrases joins lines into sections). Much finer than the server's
    /// analysis, which hears vocals in 10-second windows.
    /// Drum fills and rolls (DJ-9), heard in the drum stem alone: clearer than in the whole mix.
    public func fills(grid: BeatGrid, sections: [Double] = []) -> [Span] {
        let curve = Fills.transients(frames: frames, channels: 2) { c, start, n, out in
            let src = channel(.drums, c)
            vDSP_vflt16(src.baseAddress! + start, 1, out, 1, vDSP_Length(n))
            var k = 1 / Self.scale
            vDSP_vsmul(out, 1, &k, out, 1, vDSP_Length(n))
        }
        return Fills.find(transients: curve, sampleRate: sampleRate, duration: Double(frames) / sampleRate, grid: grid, sections: sections)
    }

    public func vocalSpans(grid g: BeatGrid) -> [Span] {
        let duration = Double(frames) / sampleRate
        let first = max(g.beat(at: 0), 0).rounded(.up), last = g.beat(at: duration).rounded(.down)
        guard last - first >= 8 else { return [] }
        let chans = Stem.allCases.flatMap { [channel($0, 0), channel($0, 1)] }
        let vl = channel(.vocals, 0), vr = channel(.vocals, 1)
        func db(_ x: Double) -> Float { Float(10 * log10(max(x, 1e-18))) }
        var beats: [(t0: Double, t1: Double, vocal: Float, mix: Float)] = []
        var b = first
        while b < last {
            let t0 = g.time(ofBeat: b), t1 = g.time(ofBeat: b + 1)
            let i0 = max(0, Int(t0 * sampleRate)), i1 = min(frames, Int(t1 * sampleRate))
            b += 1
            guard i1 > i0 + 16 else { continue }
            var v = 0.0, m = 0.0
            // Every fourth sample is plenty for a level.
            for i in stride(from: i0, to: i1, by: 4) {
                let vs = Float(vl[i]) + Float(vr[i])
                var l: Float = 0, r: Float = 0
                for s in 0..<4 { l += Float(chans[s * 2][i]); r += Float(chans[s * 2 + 1][i]) }
                v += Double(vs * vs) * 0.25
                m += Double(l * l + r * r) * 0.5
            }
            let n = Double((i1 - i0 + 3) / 4) * Double(Self.scale * Self.scale)
            beats.append((t0, t1, db(v / n), db(m / n)))
        }
        guard !beats.isEmpty else { return [] }
        let levels = beats.map(\.vocal).sorted()
        let loud = levels[Int(Double(levels.count - 1) * 0.95)]
        let floor = max(loud - 24, -45)
        var spans: [Span] = []
        var lastBeat = -Double.infinity
        for (i, x) in beats.enumerated() where x.vocal >= floor && x.vocal >= x.mix - 16 {
            if let s = spans.last, Double(i) - lastBeat <= 3 {
                spans[spans.count - 1] = Span(start: s.start, end: x.t1)
            } else {
                spans.append(Span(start: x.t0, end: x.t1))
            }
            lastBeat = Double(i)
        }
        let beat = 60 / g.mainBPM
        return spans.filter { $0.end - $0.start >= 2 * beat - 0.01 }
    }
}
