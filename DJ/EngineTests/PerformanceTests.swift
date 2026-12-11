import XCTest
@testable import DJEngine

/// Stem effects and stem loops (DJ-10), slip mode, the second effect slot, the noise riser, the
/// sampler and transitions heard ahead (DJ-5, DJ-11).
final class PerformanceTests: XCTestCase {
    private let sr = 48000.0

    /// A track whose four stems are four different tones (each a quarter of it), with a small
    /// residual of its own.
    private func toned(_ seconds: Double) -> (TrackAudio, StemAudio) {
        let n = Int(seconds * sr)
        let freqs = [90.0, 180.0, 660.0, 1200.0] // drums, bass, melody, vocals
        var stemL = [[Float]](repeating: [Float](repeating: 0, count: n), count: 4)
        var l = [Float](repeating: 0, count: n)
        for s in 0..<4 {
            for i in 0..<n { stemL[s][i] = 0.2 * Float(sin(2 * .pi * freqs[s] * Double(i) / sr)) }
        }
        for i in 0..<n { l[i] = stemL.reduce(0) { $0 + $1[i] } + 0.001 * Float(sin(Double(i) * 0.3)) }
        let a = TrackAudio(left: l, right: l, sampleRate: sr)
        let st = StemAudio(frames: n, sampleRate: sr)
        for s in Stem.allCases {
            stemL[s.rawValue].withUnsafeBufferPointer { b in st.fill(s, 0, from: b); st.fill(s, 1, from: b) }
        }
        return (a, st)
    }

    func testAStemLoopsOnItsOwnWhileTheRestPlaysOn() {
        let (a, st) = toned(1)
        let mix = StemMix(sampleRate: sr)
        mix.attach(st)
        mix.setLoop(.vocals, (start: 1000, end: 2000))
        XCTAssertTrue(mix.on)
        // Inside the loop's first pass: untouched.
        XCTAssertEqual(mix.read(a, 1500).0, a.left[1500], accuracy: 1e-3)
        // Past it: the vocals from inside the loop, the rest where the track is.
        let i = 2500, j = 1500
        let want = a.left[i] - st.sample(.vocals, 0, i) + st.sample(.vocals, 0, j)
        XCTAssertEqual(mix.read(a, i).0, want, accuracy: 1e-3)
        // Let go: after a short fade, the track itself again.
        mix.setLoop(.vocals, nil)
        mix.advance(48000)
        XCTAssertEqual(mix.read(a, 9000).0, a.left[9000], accuracy: 1e-3)
    }

    func testAStemOnItsOwnAndTheRestAddUpToTheMix() {
        let (a, st) = toned(1)
        let mix = StemMix(sampleRate: sr)
        mix.attach(st)
        mix.setTarget(SIMD4(1, 0.5, 1, 1))
        mix.advance(48000)
        let whole = mix.read(a, 3000)
        mix.setSplit(Stem.vocals.rawValue)
        let parts = mix.read4(a, 3000)
        XCTAssertEqual(parts.0 + parts.2, whole.0, accuracy: 1e-5)
        XCTAssertEqual(parts.2, st.sample(.vocals, 0, 3000), accuracy: 1e-4, "the vocals alone")
    }

    /// Rendered with the vocals apart, the deck plays what it would anyway (through key lock, as
    /// loud), the vocals in the side buffers.
    func testDeckRendersAStemApart() {
        let (a, st) = toned(2)
        for rate in [1.0, 1.06] {
            let whole = Deck(index: 0, sampleRate: sr), split = Deck(index: 1, sampleRate: sr)
            for d in [whole, split] {
                d.load(a); d.setStems(st, for: a); d.setRate(rate); d.setKeyLock(true); d.play()
            }
            let n = 512
            let l1 = UnsafeMutablePointer<Float>.allocate(capacity: n), r1 = UnsafeMutablePointer<Float>.allocate(capacity: n)
            let l2 = UnsafeMutablePointer<Float>.allocate(capacity: n), r2 = UnsafeMutablePointer<Float>.allocate(capacity: n)
            let sl = UnsafeMutablePointer<Float>.allocate(capacity: n), sr2 = UnsafeMutablePointer<Float>.allocate(capacity: n)
            defer { for p in [l1, r1, l2, r2, sl, sr2] { p.deallocate() } }
            var a1: [Float] = [], a2: [Float] = [], side = 0.0, total = 0.0
            for k in 0..<40 {
                whole.render(now: Int64(k * n), l: l1, r: r1, n: n)
                XCTAssertTrue(split.render(now: Int64(k * n), l: l2, r: r2, n: n, split: Stem.vocals.rawValue, sl: sl, sr: sr2))
                guard k >= 10 else { continue }
                for i in 0..<n {
                    a1.append(l1[i]); a2.append(l2[i] + sl[i])
                    side += Double(sl[i] * sl[i])
                    total += Double(l1[i] * l1[i])
                }
            }
            if rate == 1 {
                let diff = (0..<a1.count).reduce(0.0) { $0 + Double((a2[$1] - a1[$1]) * (a2[$1] - a1[$1])) }
                XCTAssertLessThan(diff / total, 1e-8)
            } else {
                // Through key lock the parts are stretched apart: a phase vocoder doesn't keep a
                // sound's exact phase, so they add up in loudness, not sample for sample.
                let sum = a2.reduce(0.0) { $0 + Double($1 * $1) }
                XCTAssertEqual(sum / total, 1, accuracy: 0.2)
            }
            // The vocals are a quarter of the four tones' energy.
            XCTAssertEqual(side / total, 0.25, accuracy: 0.05, "rate \(rate)")
        }
    }

    func testSlipModeGoesBackToWhereTheTrackWouldBe() {
        let (a, _) = toned(10)
        let d = Deck(index: 0, sampleRate: sr)
        d.load(a)
        d.setKeyLock(false)
        d.setSlip(true)
        d.play()
        let n = 480
        let l = UnsafeMutablePointer<Float>.allocate(capacity: n), r = UnsafeMutablePointer<Float>.allocate(capacity: n)
        defer { l.deallocate(); r.deallocate() }
        var now: Int64 = 0
        func run(_ seconds: Double) { for _ in 0..<Int(seconds * sr) / n { d.render(now: now, l: l, r: r, n: n); now += Int64(n) } }
        run(1)
        d.setLoop(1.0...1.25)
        run(2)
        XCTAssertLessThan(d.position.value, 1.26, "looping")
        XCTAssertEqual(d.slipPosition.value, 3, accuracy: 0.02, "the track carries on underneath")
        d.setLoop(nil)
        XCTAssertEqual(d.position.value, 1.25, accuracy: 0.26)
        run(0.01)
        XCTAssertEqual(d.position.value, 3.01, accuracy: 0.02, "back where it would have been")
        // Without slip, a loop let go plays on from where it is.
        d.setSlip(false)
        d.setLoop(4.0...4.5)
        run(2)
        d.setLoop(nil)
        run(0.01)
        XCTAssertLessThan(d.position.value, 4.6)
    }

    func testTheSecondSlotAndAStemTarget() {
        let (a, st) = toned(4)
        let e = MixEngine(decks: 2, sampleRate: sr)
        let d = e.decks[0]
        d.load(a); d.setStems(st, for: a); d.setKeyLock(false); d.play()
        e.crossfader.value = -1
        e.channels[0].fxBeatLength.value = 0.5
        // A gate on the vocals alone, in slot 2, fully closing every quarter beat.
        e.channels[0].fxTarget.value = Int64(Stem.vocals.rawValue)
        e.channels[0].fx2Kind.value = Int64(FXKind.gate.rawValue)
        e.channels[0].fx2Depth.value = 1
        e.channels[0].fx2Beats.value = 0.25
        e.channels[0].fx2On.value = 1
        _ = e.renderForTesting(Int(sr)) // settle
        let out = e.renderForTesting(Int(sr)).left
        // Each 1/16 (62.5 ms): open for the first half, closed for the second.
        let step = Int(0.125 * sr), half = step / 2
        var open = 0.0, closed = 0.0
        for k in 2..<7 {
            let s = k * step
            for i in (s + 400)..<(s + half - 400) { open += Double(out[i] * out[i]) }
            for i in (s + half + 400)..<(s + step - 400) { closed += Double(out[i] * out[i]) }
        }
        // Closed, the other three stems are still there: about three quarters of the energy.
        XCTAssertEqual(closed / open, 0.75, accuracy: 0.12)
    }

    func testNoiseRises() {
        let fx = BeatFX(sampleRate: sr)
        let n = 4800
        let l = UnsafeMutablePointer<Float>.allocate(capacity: n), r = UnsafeMutablePointer<Float>.allocate(capacity: n)
        defer { l.deallocate(); r.deallocate() }
        var energies: [Double] = []
        for _ in 0..<40 {
            l.update(repeating: 0, count: n); r.update(repeating: 0, count: n)
            fx.process(l, r, n, kind: .noise, on: true, depth: 1, beats: 8, beat: 0.5, phase: nil)
            energies.append((0..<n).reduce(0.0) { $0 + Double(l[$1] * l[$1]) })
        }
        // Over 4 seconds (8 beats of half a second) it gets louder, then holds.
        XCTAssertGreaterThan(energies[30], energies[3] * 4)
        XCTAssertEqual(energies[38], energies[39], accuracy: energies[39] * 0.5)
    }

    func testSamplerPlaysOnTheBeatItsAskedFor() {
        let e = MixEngine(decks: 2, sampleRate: sr)
        let tone = (0..<Int(0.3 * sr)).map { i in Float(0.8 * sin(2 * .pi * 60 * Double(i) / sr) * exp(-Double(i) / (0.08 * sr))) }
        let sound = TrackAudio(left: tone, right: tone, sampleRate: sr)
        e.sampler.load(sound, pad: 2)
        e.sampler.trigger(2, atSample: 3000)
        XCTAssertNotEqual(e.sampler.active.value, 0)
        let out = e.renderForTesting(12000).left
        XCTAssertTrue(out[0..<3000].allSatisfy { $0 == 0 }, "silent until its beat")
        XCTAssertGreaterThan(out[3000..<6000].map(abs).max() ?? 0, 0.1)
        _ = e.renderForTesting(Int(sr))
        XCTAssertEqual(e.sampler.active.value, 0, "played once")
    }

    func testATransitionRendersAhead() {
        let (a, sa) = toned(60), (b, sb) = toned(60)
        let plan = TransitionPlan(outStart: 30, inStart: 10, bars: 8, moves: [.bassSwap], incomingRate: 1, beat: 0.5, beatMatched: true, reason: "")
        let audio = MixEngine.renderTransition(plan, from: PreviewDeck(audio: a, stems: sa, rate: 1, keyShift: 0),
                                               to: PreviewDeck(audio: b, stems: sb, rate: 1, keyShift: 0), sampleRate: sr)
        XCTAssertEqual(audio.duration, 4 + plan.length + 4, accuracy: 0.01)
        XCTAssertGreaterThan(audio.left[Int(2 * sr)..<Int(3 * sr)].map(abs).max() ?? 0, 0.1, "the outgoing track before it")
        XCTAssertGreaterThan(audio.left[Int((4 + plan.length + 2) * sr)..<Int((4 + plan.length + 3) * sr)].map(abs).max() ?? 0, 0.1,
                             "the incoming one after it")
    }
}
