import Accelerate
import Foundation

/// Drum fills and rolls (DJ-9): the beats before a downbeat that are much busier than the bars
/// before them, as when a snare roll or a fill leads into the next phrase. Each is a span from
/// where it gets busy to the downbeat it lands on. A transition that cuts the track on that
/// downbeat sounds intended; one that fades or cuts in the middle of it sounds like a mistake.
/// Found on the Mac in the track's audio, or in its drum stem once that's made.
public enum Fills {
    /// Samples per step of the transient curve (about 6 ms at 44.1 kHz).
    static let hop = 256

    /// In a track's audio. `sections` are where its sections start: a fill into a new section
    /// (a roll into a drop) needn't stand out from what follows.
    public static func find(in audio: TrackAudio, grid: BeatGrid, sections: [Double] = []) -> [Span] {
        let curve = transients(frames: audio.frames, channels: 2) { c, start, n, out in
            let src = c == 0 ? audio.left : audio.right
            out.update(from: src.baseAddress! + start, count: n)
        }
        return find(transients: curve, sampleRate: audio.sampleRate, duration: audio.duration, grid: grid, sections: sections)
    }

    /// The transient strength every `hop` samples: how much the level of the signal's first
    /// difference (a gentle high-pass that favours snares, claps and hats over sustained
    /// sound and the kick's body) rises from one step to the next.
    static func transients(frames: Int, channels: Int, read: (_ channel: Int, _ start: Int, _ count: Int, _ out: UnsafeMutablePointer<Float>) -> Void) -> [Float] {
        let steps = frames / hop
        guard steps > 2 else { return [] }
        var level = [Float](repeating: 0, count: steps)
        let buf = UnsafeMutablePointer<Float>.allocate(capacity: hop + 1)
        let diff = UnsafeMutablePointer<Float>.allocate(capacity: hop)
        defer { buf.deallocate(); diff.deallocate() }
        for c in 0..<channels {
            for s in 0..<steps {
                let start = s * hop
                if start == 0 {
                    buf[0] = 0
                    read(c, 0, hop, buf + 1)
                } else {
                    read(c, start - 1, hop + 1, buf)
                }
                vDSP_vsub(buf, 1, buf + 1, 1, diff, 1, vDSP_Length(hop))
                var e: Float = 0
                vDSP_svesq(diff, 1, &e, vDSP_Length(hop))
                level[s] += e
            }
        }
        var out = [Float](repeating: 0, count: steps)
        var last = level[0].squareRoot()
        for s in 1..<steps {
            let a = level[s].squareRoot()
            out[s] = max(0, a - last)
            last = a
        }
        return out
    }

    /// The fills, from the transient curve: before each downbeat, the longest run of its last
    /// 1, 2, 4 or 8 beats that's much busier than the 8 beats before it.
    static func find(transients curve: [Float], sampleRate: Double, duration: Double, grid g: BeatGrid, sections: [Double] = []) -> [Span] {
        guard !curve.isEmpty else { return [] }
        let stepSec = Double(hop) / sampleRate
        let first = max(g.beat(at: 0), 0).rounded(.up), last = g.beat(at: duration).rounded(.down)
        guard last - first >= 24 else { return [] }
        // How busy each beat is: its transients per second.
        var busy: [Double] = []
        var b = first
        while b < last {
            let t0 = g.time(ofBeat: b), t1 = g.time(ofBeat: b + 1)
            let i0 = max(0, Int(t0 / stepSec)), i1 = min(curve.count, Int(t1 / stepSec))
            var sum: Float = 0
            if i1 > i0 { vDSP_sve(Array(curve[i0..<i1]), 1, &sum, vDSP_Length(i1 - i0)) }
            busy.append(Double(sum) / max(0.05, t1 - t0))
            b += 1
        }
        let typical = busy.sorted()[busy.count / 2]
        guard typical > 0 else { return [] }
        let perBar = Double(g.beatsPerBar)
        var spans: [Span] = []
        for i in 16..<(busy.count - 8) {
            // Downbeats only: beat `i` starts a bar.
            let beat = first + Double(i)
            let inBar = (beat - g.downbeatIndex).truncatingRemainder(dividingBy: perBar)
            guard abs(inBar) < 0.01 || abs(inBar - perBar) < 0.01 || abs(inBar + perBar) < 0.01 else { continue }
            // What comes after: a fill stands out from the groove it lands in, too (a section
            // that simply gets busier isn't one).
            let t = g.time(ofBeat: beat)
            let newSection = sections.contains { abs($0 - t) < 60 / g.bpm(at: t) / 2 }
            let after = newSection ? 0 : busy[i..<(i + 8)].sorted()[4]
            for w in [8, 4, 2, 1] where i - w - 8 >= 0 {
                let window = busy[(i - w)..<i]
                let before = busy[(i - w - 8)..<(i - w)].sorted()
                let base = max(before[before.count / 2], typical * 0.25)
                let mean = window.reduce(0, +) / Double(w)
                // Longer runs need less to stand out, but every one must end busy.
                let need = w >= 8 ? 1.4 : w == 4 ? 1.5 : 1.6
                // And busy from its start: a longer window that's only busy at the end is the
                // shorter fill plus ordinary beats.
                let firstHalf = busy[(i - w)..<(i - w + max(1, w / 2))]
                let early = firstHalf.reduce(0, +) / Double(firstHalf.count)
                guard mean >= base * need, mean >= after * 1.25, mean >= typical * 0.5, busy[i - 1] >= max(base, after) * 1.3,
                      early >= base * 1.25 else { continue }
                spans.append(Span(start: g.time(ofBeat: beat - Double(w)), end: g.time(ofBeat: beat)))
                break
            }
        }
        return spans
    }
}
