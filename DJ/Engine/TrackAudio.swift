import AVFoundation
import Foundation

/// A track decoded to stereo float samples at the engine's rate, held in memory while it's on a
/// deck (DJ-5). Decoding never writes anything: the downloaded original stays as it is.
public final class TrackAudio: @unchecked Sendable {
    public let left: UnsafeMutableBufferPointer<Float>
    public let right: UnsafeMutableBufferPointer<Float>
    public let frames: Int
    public let sampleRate: Double

    public var duration: Double { Double(frames) / sampleRate }

    public init(left: [Float], right: [Float], sampleRate: Double) {
        let n = min(left.count, right.count)
        self.left = .allocate(capacity: max(1, n))
        self.right = .allocate(capacity: max(1, n))
        _ = self.left.initialize(from: left.prefix(n))
        _ = self.right.initialize(from: right.prefix(n))
        frames = n
        self.sampleRate = sampleRate
    }

    deinit {
        left.deallocate()
        right.deallocate()
    }

    public enum DecodeError: LocalizedError {
        case unreadable(String)
        public var errorDescription: String? {
            switch self { case let .unreadable(s): "The file couldn't be decoded (\(s))." }
        }
    }

    /// Decodes a file macOS can read (MP3, AAC, ALAC, FLAC, WAV, AIFF), resampled to `sampleRate`.
    public static func decode(url: URL, sampleRate: Double) throws -> TrackAudio {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch { throw DecodeError.unreadable(error.localizedDescription) }
        let inFmt = file.processingFormat
        guard let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: false),
              let converter = AVAudioConverter(from: inFmt, to: outFmt) else { throw DecodeError.unreadable("format") }
        if inFmt.channelCount == 1 { converter.channelMap = [0, 0] }
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        let chunk: AVAudioFrameCount = 32768
        let ratio = sampleRate / inFmt.sampleRate
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: chunk),
              let outBuf = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: AVAudioFrameCount(Double(chunk) * ratio) + 2048)
        else { throw DecodeError.unreadable("memory") }
        let expected = Int(Double(file.length) * ratio) + 4096
        var l = [Float](); l.reserveCapacity(expected)
        var r = [Float](); r.reserveCapacity(expected)
        var eof = false
        var readError: Error?
        while true {
            var err: NSError?
            let status = converter.convert(to: outBuf, error: &err) { _, outStatus in
                if eof { outStatus.pointee = .endOfStream; return nil }
                do { try file.read(into: inBuf, frameCount: chunk) } catch { readError = error; eof = true }
                if inBuf.frameLength == 0 { eof = true; outStatus.pointee = .endOfStream; return nil }
                outStatus.pointee = .haveData
                return inBuf
            }
            let n = Int(outBuf.frameLength)
            if n > 0, let ch = outBuf.floatChannelData {
                l.append(contentsOf: UnsafeBufferPointer(start: ch[0], count: n))
                r.append(contentsOf: UnsafeBufferPointer(start: ch[1], count: n))
            }
            if status == .error { throw DecodeError.unreadable(err?.localizedDescription ?? "convert") }
            if status == .endOfStream || (eof && n == 0) { break }
        }
        if l.isEmpty, let readError { throw DecodeError.unreadable(readError.localizedDescription) }
        return TrackAudio(left: l, right: r, sampleRate: sampleRate)
    }
}

/// A three-band waveform (low, mid, high), `binsPerSecond` bins, each 0–1 (DJ-5).
public struct Waveform: Sendable {
    public static let binsPerSecond = 150.0
    public var low: [Float]
    public var mid: [Float]
    public var high: [Float]
    public var count: Int { low.count }

    public init(low: [Float], mid: [Float], high: [Float]) { self.low = low; self.mid = mid; self.high = high }

    public static func make(_ a: TrackAudio) -> Waveform {
        let hop = max(1, Int(a.sampleRate / binsPerSecond))
        let bins = a.frames / hop + 1
        var lo = [Float](repeating: 0, count: bins), mi = lo, hi = lo
        // One-pole splits: below ~200 Hz, above ~2.5 kHz, the rest between.
        let cl = Float(1 - exp(-2 * Double.pi * 200 / a.sampleRate))
        let ch = Float(1 - exp(-2 * Double.pi * 2500 / a.sampleRate))
        var lpLow: Float = 0, lpHigh: Float = 0
        var bLo: Float = 0, bMi: Float = 0, bHi: Float = 0
        var k = 0, bin = 0
        for i in 0..<a.frames {
            let x = (a.left[i] + a.right[i]) * 0.5
            lpLow += cl * (x - lpLow)
            lpHigh += ch * (x - lpHigh)
            let low = abs(lpLow), high = abs(x - lpHigh), mid = abs(lpHigh - lpLow)
            if low > bLo { bLo = low }
            if mid > bMi { bMi = mid }
            if high > bHi { bHi = high }
            k += 1
            if k == hop {
                lo[bin] = bLo; mi[bin] = bMi; hi[bin] = bHi
                bLo = 0; bMi = 0; bHi = 0; k = 0; bin += 1
            }
        }
        if bin < bins { lo[bin] = bLo; mi[bin] = bMi; hi[bin] = bHi }
        return Waveform(low: scaled(lo), mid: scaled(mi), high: scaled(hi))
    }

    /// One band on its own scale, so each fills the height: against its loudest stretches
    /// (the 99.5th percentile, so a lone peak doesn't flatten the rest) and on a gentle curve
    /// that keeps quieter detail visible. Within a band, breakdowns and drops still show.
    static func scaled(_ v: [Float]) -> [Float] {
        var sorted = v.filter { $0 > 0 }
        guard !sorted.isEmpty else { return v }
        sorted.sort()
        let ref = max(sorted[Int(Double(sorted.count - 1) * 0.995)], 0.0001)
        return v.map { min(1, pow($0 / ref, 0.75)) }
    }

    /// The whole track squeezed into `n` bins (the overview).
    public func overview(_ n: Int) -> Waveform {
        guard count > 0, n > 0 else { return self }
        func squeeze(_ v: [Float]) -> [Float] {
            (0..<n).map { i in
                let a = i * v.count / n, b = max(a + 1, (i + 1) * v.count / n)
                return v[a..<min(b, v.count)].max() ?? 0
            }
        }
        return Waveform(low: squeeze(low), mid: squeeze(mid), high: squeeze(high))
    }
}
