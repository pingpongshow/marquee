import XCTest
@testable import DJEngine

final class AnalysisTests: XCTestCase {
    /// A click track at 128 BPM with an accented downbeat: the grid, tempo and bars come out.
    func testClickTrack() throws {
        let sr = 22_050.0, bpm = 128.0, seconds = 60.0
        var y = [Float](repeating: 0, count: Int(sr * seconds))
        let period = 60 / bpm
        var k = 0
        var t = 0.5
        while t < seconds - 0.1 {
            let at = Int(t * sr)
            let accent: Float = k % 4 == 0 ? 1 : 0.5
            for i in 0..<2000 where at + i < y.count {
                let env = exp(-Float(i) / 300)
                y[at + i] += accent * env * sin(2 * .pi * 60 * Float(i) / Float(sr)) + 0.2 * env * Float.random(in: -1...1)
            }
            k += 1
            t += period
        }
        let r = try DJAnalyzer.analyze(mono: y)
        XCTAssertEqual(r.bpm, 128, accuracy: 0.05)
        // The first beat at 0.5 s (to a frame).
        XCTAssertEqual(r.grid.firstBeat.truncatingRemainder(dividingBy: period), 0.5.truncatingRemainder(dividingBy: period), accuracy: 0.03)
        XCTAssertEqual(r.grid.firstDownbeat, 0.5, accuracy: 0.03)
        XCTAssertFalse(r.energyCurve.isEmpty)
        XCTAssertEqual(r.sound.count, 31)
    }

    /// A 1 kHz sine at −20 dBFS in both channels measures about −20 LUFS (BS.1770's reference
    /// is −3.01 LUFS for a full-scale sine in one channel; two channels add 3 dB).
    func testLoudness() {
        let sr = 22_050.0
        let x = (0..<Int(sr * 5)).map { Float(0.1 * sin(2 * Double.pi * 1000 * Double($0) / sr)) }
        let l = Loudness.integrated(left: x, right: x, sampleRate: sr) ?? 0
        XCTAssertEqual(l, -20, accuracy: 0.5)
    }

    /// Against the server's analysis of the same files (set DJ_COMPARE to a TSV of item id,
    /// bpm, camelot, energy, grid, sections and cues; the files are read from the app's track cache).
    func testCompareWithServer() throws {
        let env = ProcessInfo.processInfo.environment
        guard let tsv = env["DJ_COMPARE"],
              let rows = try? String(contentsOfFile: tsv, encoding: .utf8) else { throw XCTSkip("no comparison file") }
        let audio = URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/Caches/app.marquee.DJ/audio")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: audio.path)) ?? []
        var out = ""
        var bpmOK = 0, keyOK = 0, keyNear = 0, n = 0, downOK = 0
        var seconds = 0.0
        for line in rows.split(separator: "\n") {
            let c = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard c.count >= 7, let file = files.first(where: { $0.hasPrefix(c[0] + "-") }) else { continue }
            let start = Date()
            guard let r = try? DJAnalyzer.analyze(url: audio.appending(path: file)) else { out += "\(c[0])\tFAILED\n"; continue }
            seconds += Date().timeIntervalSince(start)
            n += 1
            let sb = Double(c[1]) ?? 0
            if abs(sb - r.bpm) < 0.5 { bpmOK += 1 }
            if c[2] == r.camelot { keyOK += 1 }
            if c[2] == r.camelot || Self.neighbours(c[2], r.camelot) { keyNear += 1 }
            let grid = try? JSONSerialization.jsonObject(with: Data(c[4].utf8)) as? [String: Any]
            let sd = ((grid?["firstDownbeatMs"] as? Double) ?? 0) / 1000
            let bar = 240 / max(1, r.bpm)
            let d = abs((sd - r.grid.firstDownbeat).truncatingRemainder(dividingBy: bar))
            if min(d, bar - d) < 0.04 { downOK += 1 }
            let kinds = r.sections.map { "\($0.kind.rawValue)\($0.bars)" }.joined(separator: " ")
            let skinds = ((try? JSONSerialization.jsonObject(with: Data(c[5].utf8)) as? [[String: Any]]) ?? []).map { "\($0["kind"] ?? "")\($0["bars"] ?? "")" }.joined(separator: " ")
            out += "\(c[0])\tbpm \(c[1]) / \(r.bpm)\tkey \(c[2]) / \(r.camelot)\tenergy \(c[3]) / \(String(format: "%.3f", r.energy ?? 0))\tdown \(String(format: "%.3f", sd)) / \(String(format: "%.3f", r.grid.firstDownbeat))\tLUFS \(r.loudness ?? 0)\n\t\(skinds)\n\t\(kinds)\n"
        }
        out += "n \(n) bpm \(bpmOK) key \(keyOK) keyNear \(keyNear) downbeat \(downOK) seconds/track \(seconds / Double(max(1, n)))\n"
        try out.write(toFile: tsv + ".out", atomically: true, encoding: .utf8)
    }

    static func neighbours(_ a: String, _ b: String) -> Bool {
        guard let an = Int(a.dropLast()), let bn = Int(b.dropLast()) else { return false }
        let d = (an - bn + 12) % 12
        return (a.last == b.last && (d == 1 || d == 11)) || (an == bn)
    }
}
