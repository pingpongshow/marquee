import CoreML
import XCTest
@testable import DJEngine

/// Stems (DJ-10): how a deck mixes them, and the separator against Demucs in PyTorch.
final class StemTests: XCTestCase {
    private func track(_ frames: Int, sampleRate: Double = 48000) -> TrackAudio {
        TrackAudio(left: (0..<frames).map { Float(sin(Double($0) * 0.01)) * 0.5 },
                   right: (0..<frames).map { Float(cos(Double($0) * 0.013)) * 0.5 }, sampleRate: sampleRate)
    }

    /// Stems that add up to `a` but for a small residual: a quarter of it each, less 1 %.
    private func stems(for a: TrackAudio) -> StemAudio {
        let s = StemAudio(frames: a.frames, sampleRate: a.sampleRate)
        for stem in Stem.allCases {
            s.fill(stem, 0, from: UnsafeBufferPointer(start: a.left.map { $0 * 0.2475 }, count: a.frames))
            s.fill(stem, 1, from: UnsafeBufferPointer(start: a.right.map { $0 * 0.2475 }, count: a.frames))
        }
        return s
    }

    func testLevelsAtOneLeaveTheTrackUntouched() {
        let a = track(10_000)
        let mix = StemMix(sampleRate: 48000)
        mix.attach(stems(for: a))
        mix.setTarget(SIMD4(repeating: 1))
        XCTAssertFalse(mix.on)
        for i in [0, 123, 9999] {
            let (l, r) = mix.read(a, i)
            XCTAssertEqual(l, a.left[i]); XCTAssertEqual(r, a.right[i])
        }
    }

    func testAllMutedIsSilentAndOneMutedTakesItsShare() {
        let a = track(48000)
        let mix = StemMix(sampleRate: 48000)
        let s = stems(for: a) // the mix doesn't keep them: the deck does
        mix.attach(s)
        mix.setTarget(.zero)
        mix.advance(48000) // well past the 10 ms glide
        XCTAssertEqual(mix.level, .zero)
        XCTAssertEqual(mix.read(a, 500).0, 0, accuracy: 1e-6)
        // Vocals off: three stems (3 × 24.75 %) plus three quarters of the 1 % residual.
        mix.setTarget(SIMD4(1, 1, 1, 0))
        mix.advance(48000)
        let i = 700
        XCTAssertEqual(mix.read(a, i).0, a.left[i] * (3 * 0.2475 + 0.75 * 0.01), accuracy: 1e-3)
        withExtendedLifetime(s) {}
    }

    func testLevelsGlideRatherThanJump() {
        let a = track(48000)
        let mix = StemMix(sampleRate: 48000)
        mix.attach(stems(for: a))
        mix.setTarget(SIMD4(1, 1, 1, 0))
        mix.advance()
        XCTAssertGreaterThan(mix.level[3], 0.99) // one frame in: hardly moved
        mix.advance(480)                          // 10 ms: about two thirds of the way
        XCTAssertEqual(mix.level[3], Float(exp(-481.0 / 480)), accuracy: 0.01)
    }

    func testDeckTakesStemsOnlyForItsOwnTrack() {
        let a = track(1000), b = track(1000)
        let deck = Deck(index: 0, sampleRate: 48000)
        deck.load(a)
        XCTAssertFalse(deck.setStems(stems(for: b), for: b))
        XCTAssertFalse(deck.setStems(StemAudio(frames: 999, sampleRate: 48000), for: a))
        XCTAssertTrue(deck.setStems(stems(for: a), for: a))
        XCTAssertEqual(deck.hasStems.value, 1)
        deck.load(b)
        XCTAssertEqual(deck.hasStems.value, 0)
        XCTAssertNil(deck.stems)
    }

    func testDeckPlaysStemLevels() {
        let a = track(48000)
        let deck = Deck(index: 0, sampleRate: 48000)
        deck.setKeyLock(false)
        deck.load(a)
        deck.setStems(stems(for: a), for: a)
        deck.play()
        var l = [Float](repeating: 0, count: 512), r = l
        // Everything muted: after the glide, silence.
        for k in 0..<20 { deck.render(now: Int64(k * 512), l: &l, r: &r, n: 512, stems: .zero) }
        XCTAssertLessThan(l.map(abs).max()!, 1e-4)
        // Back up: the track again.
        for k in 20..<40 { deck.render(now: Int64(k * 512), l: &l, r: &r, n: 512, stems: SIMD4(repeating: 1)) }
        XCTAssertGreaterThan(l.map(abs).max()!, 0.1)
    }

    func testStemsSurviveAFLACRoundTrip() throws {
        let a = track(48000)
        let s = stems(for: a)
        let dir = FileManager.default.temporaryDirectory.appending(path: "stems-test-\(UUID().uuidString)/1-2")
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        try s.write(to: dir)
        try s.write(to: dir) // replacing what's there
        let back = try StemAudio.read(dir, like: a)
        XCTAssertEqual(back.frames, a.frames)
        for stem in Stem.allCases {
            for i in [0, 1234, 47999] {
                XCTAssertEqual(back.sample(stem, 1, i), s.sample(stem, 1, i), accuracy: 1e-3)
            }
        }
    }

    func testHalfFloats() {
        XCTAssertEqual(halfToFloat(0x3C00), 1)
        XCTAssertEqual(halfToFloat(0xC000), -2)
        XCTAssertEqual(halfToFloat(0x3555), 0.333251953125)
        XCTAssertEqual(halfToFloat(0x0001), 5.960464477539063e-8)
        XCTAssertEqual(halfToFloat(0x0000), 0)
    }

    func testResamplingThereAndBackKeepsTiming() {
        // A click at 1 s stays at 1 s through 48 → 44.1 → 48 kHz.
        var l = [Float](repeating: 0, count: 96000)
        l[48000] = 1
        let (dl, dr) = Resampler.convert(l, l, from: 48000, to: 44100)
        XCTAssertEqual(dl.count, 88200, accuracy: 2)
        let (bl, _) = Resampler.convert(dl, dr, from: 44100, to: 48000)
        let peak = bl.indices.max { abs(bl[$0]) < abs(bl[$1]) }!
        XCTAssertEqual(peak, 48000, accuracy: 1)
    }

    /// A whole track from disk (TEST_RUNNER_MARQUEE_STEMS_TRACK=path), at 48 kHz as on a
    /// Mac's own output: how fast, and whether the stems line up with the deck's audio.
    func testWholeTrackAt48k() throws {
        guard let path = ProcessInfo.processInfo.environment["MARQUEE_STEMS_TRACK"] else { throw XCTSkip("set MARQUEE_STEMS_TRACK") }
        let pkg = models.appending(path: "HTDemucs.mlpackage")
        let sep = try StemSeparator(modelURL: try MLModel.compileModel(at: pkg))
        let a = try TrackAudio.decode(url: URL(fileURLWithPath: path), sampleRate: 48000)
        let t = Date()
        let stems = try sep.separate(a)
        let took = Date().timeIntervalSince(t)
        print("STEMS: \(Int(a.duration)) s track separated in \(String(format: "%.1f", took)) s (\(String(format: "%.0f", a.duration / took))× real time)")
        XCTAssertEqual(stems.frames, a.frames)
        // The stems add up to the track, lined up to the sample: compare 10 s from a minute in.
        let from = min(a.frames / 3, 60 * 48000), n = 10 * 48000
        func sum(_ i: Int) -> Float { Stem.allCases.reduce(0) { $0 + stems.sample($1, 0, i) } }
        var best = (lag: 0, score: -Double.infinity)
        for lag in -20...20 {
            var c = 0.0
            for i in stride(from: from, to: from + n, by: 7) { c += Double(a.left[i] * sum(i + lag)) }
            if c > best.score { best = (lag, c) }
        }
        XCTAssertEqual(best.lag, 0)
        var sig = 0.0, err = 0.0
        for i in from..<(from + n) { let d = Double(a.left[i] - sum(i)); sig += Double(a.left[i] * a.left[i]); err += d * d }
        let db = 10 * log10(sig / err)
        print("STEMS: they add back up to the track within \(String(format: "%.1f", db)) dB")
        XCTAssertGreaterThan(db, 15)
    }

    // MARK: Against PyTorch (needs DJ/Models from make-stems-model.py --check)

    private var models: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Models") }

    private func checkVector() throws -> [[Float]] {
        let url = models.appending(path: "stems-check.bin")
        guard let data = try? Data(contentsOf: url) else { throw XCTSkip("no \(url.path) (make-stems-model.py --check)") }
        let s = StemSeparator.segment, b = StemSeparator.bins, t = StemSeparator.steps
        let sizes = [2 * s, 4 * b * t, 16 * b * t, 8 * s, 8 * s, 8 * s]
        let all = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        XCTAssertEqual(all.count, sizes.reduce(0, +))
        var at = 0
        return sizes.map { n in defer { at += n }; return Array(all[at..<at + n]) }
    }

    private func snr(_ got: ArraySlice<Float>, _ want: ArraySlice<Float>) -> Double {
        var sig = 0.0, err = 0.0
        for (g, w) in zip(got, want) { sig += Double(w * w); err += Double((g - w) * (g - w)) }
        return 10 * log10(sig / max(err, 1e-20))
    }

    func testSpectrogramMatchesDemucs() throws {
        let v = try checkVector()
        let mag = UnsafeMutablePointer<Float>.allocate(capacity: v[1].count)
        defer { mag.deallocate() }
        v[0].withUnsafeBufferPointer { m in
            Spectral().spectrogram(m.baseAddress!, m.baseAddress! + StemSeparator.segment, into: mag)
        }
        let got = Array(UnsafeBufferPointer(start: mag, count: v[1].count))
        XCTAssertGreaterThan(snr(got[...], v[1][...]), 80)
    }

    func testInverseMatchesDemucs() throws {
        let v = try checkVector()
        let stems = Spectral().stems(spec: v[2], wave: v[3])
        let s = StemSeparator.segment
        for c in 0..<8 {
            XCTAssertGreaterThan(snr(stems[c][...], v[4][(c * s)..<((c + 1) * s)]), 80, "stem channel \(c)")
        }
    }

    func testModelSeparatesASegmentAsPyTorchDoes() throws {
        let v = try checkVector()
        let pkg = models.appending(path: "HTDemucs.mlpackage")
        guard FileManager.default.fileExists(atPath: pkg.path) else { throw XCTSkip("no model") }
        let compiled = try MLModel.compileModel(at: pkg)
        let sep = try StemSeparator(modelURL: compiled)
        // The segment separated as a whole track must match Demucs's own (in 32-bit on the CPU;
        // this runs in 16-bit on the GPU, so close rather than exact).
        let s = StemSeparator.segment
        let a = TrackAudio(left: Array(v[0][0..<s]), right: Array(v[0][s..<2 * s]), sampleRate: 44100)
        let stems = try sep.separate(a)
        for stem in Stem.allCases {
            for c in 0..<2 {
                let got = (0..<s).map { stems.sample(stem, c, $0) }
                let at = (stem.rawValue * 2 + c) * s
                XCTAssertGreaterThan(snr(got[...], v[5][at..<at + s]), 25, "\(stem.name) \(c)")
            }
        }
    }
}

/// Where a track is sung, from its vocal stem (DJ-10).
final class StemVocalsTests: XCTestCase {
    func testVocalSpansFollowTheVocalStem() {
        let sr = 8000.0, bpm = 120.0, beat = 60 / bpm
        let frames = Int(64 * 4 * beat * sr)
        let s = StemAudio(frames: frames, sampleRate: sr)
        let grid = BeatGrid(firstBeat: 0, firstDownbeat: 0, segments: [.init(start: 0, bpm: bpm)])
        func wave(_ amp: Float, _ f: Double) -> [Float] { (0..<frames).map { amp * Float(sin(Double($0) * f)) } }
        // Drums and melody all through; a little bleed in the vocals everywhere; singing in
        // bars 8–24, with a one-bar breath at bar 16, and a half-bar ad-lib at bar 40.
        var vocals = wave(0.004, 0.31)
        let sung = wave(0.25, 0.23)
        func sing(_ from: Double, _ to: Double) { for i in Int(from * 4 * beat * sr)..<Int(to * 4 * beat * sr) { vocals[i] += sung[i] } }
        sing(8, 16); sing(17, 24); sing(40, 40.5)
        for (stem, x) in [(Stem.drums, wave(0.3, 0.05)), (.other, wave(0.2, 0.11)), (.vocals, vocals)] {
            x.withUnsafeBufferPointer { s.fill(stem, 0, from: $0); s.fill(stem, 1, from: $0) }
        }
        // Line by line: the breath splits them, and the ad-lib is a line of its own.
        let spans = s.vocalSpans(grid: grid)
        XCTAssertEqual(spans.count, 3, "\(spans)")
        XCTAssertEqual(spans.first?.start ?? 0, 8 * 4 * beat, accuracy: 0.01)
        XCTAssertEqual(spans.first?.end ?? 0, 16 * 4 * beat, accuracy: 0.01)
        XCTAssertEqual(spans[1].end, 24 * 4 * beat, accuracy: 0.01)
        // Joined into one section across the breath.
        let x = TrackAnalysis(bpm: bpm, grid: grid, vocals: spans)
        XCTAssertEqual(TransitionPlanner.vocalPhrases(x).first?.bars, 16)
        XCTAssertEqual(TransitionPlanner.vocalSections(x, most: 32).first?.bar, 8)
        XCTAssertEqual(TransitionPlanner.vocalSections(x, most: 32).first?.bars, 16)

        // An instrumental: only bleed, nothing sung.
        let quiet = StemAudio(frames: frames, sampleRate: sr)
        for (stem, x) in [(Stem.drums, wave(0.3, 0.05)), (.vocals, wave(0.004, 0.31))] {
            x.withUnsafeBufferPointer { quiet.fill(stem, 0, from: $0); quiet.fill(stem, 1, from: $0) }
        }
        XCTAssertEqual(quiet.vocalSpans(grid: grid), [])
    }
}
