import XCTest
@testable import DJEngine

final class BeatGridTests: XCTestCase {
    func testSteadyGrid() {
        let g = BeatGrid(firstBeat: 0.5, firstDownbeat: 1.0, segments: [.init(start: 0.5, bpm: 120)])
        XCTAssertEqual(g.beat(at: 0.5), 0, accuracy: 1e-9)
        XCTAssertEqual(g.beat(at: 2.5), 4, accuracy: 1e-9)
        XCTAssertEqual(g.time(ofBeat: 8), 4.5, accuracy: 1e-9)
        XCTAssertEqual(g.downbeatIndex, 1)
        XCTAssertEqual(g.bar(at: 1.0), 0, accuracy: 1e-9)
        XCTAssertEqual(g.time(ofBar: 2), 5.0, accuracy: 1e-9)
        XCTAssertEqual(g.nextPhrase(after: 1.5, bars: 8), g.time(ofBar: 8), accuracy: 1e-9)
        XCTAssertEqual(g.nearestBeat(1.74), 1.5, accuracy: 1e-9)
    }

    func testSegmentsAndOffset() {
        // 120 BPM for 8 beats (4 s), then 60 BPM.
        let g = BeatGrid(firstBeat: 0, firstDownbeat: 0, segments: [.init(start: 0, bpm: 120), .init(start: 4, bpm: 60)])
        XCTAssertEqual(g.beat(at: 4), 8, accuracy: 1e-9)
        XCTAssertEqual(g.beat(at: 6), 10, accuracy: 1e-9)
        XCTAssertEqual(g.time(ofBeat: 10), 6, accuracy: 1e-9)
        XCTAssertEqual(g.bpm(at: 5), 60)
        var n = g
        n.offset = 0.1
        XCTAssertEqual(n.time(ofBeat: 2), 1.1, accuracy: 1e-9)
    }
}

final class SyncTests: XCTestCase {
    func testRate() {
        XCTAssertEqual(Sync.rate(leaderBPM: 128, followerBPM: 124)!, 128 / 124, accuracy: 1e-9)
        XCTAssertEqual(Sync.rate(leaderBPM: 128, followerBPM: 64)!, 1, accuracy: 1e-9)
        XCTAssertNil(Sync.rate(leaderBPM: 128, followerBPM: 100))
    }

    func testPhase() {
        let a = BeatGrid(bpm: 120, firstBeat: 0)     // beats every 0.5 s
        let b = BeatGrid(bpm: 120, firstBeat: 0.1)
        // Leader on a beat, follower 0.1 s before its next one: move the follower on 0.1 s.
        XCTAssertEqual(Sync.phaseShift(leader: a, leaderAt: 10, follower: b, followerAt: 10), 0.1, accuracy: 1e-9)
        // Bars: leader at bar start, follower at the second beat of a bar → move back a beat.
        let c = BeatGrid(bpm: 120, firstBeat: 0)
        XCTAssertEqual(Sync.phaseShift(leader: a, leaderAt: 8, follower: c, followerAt: 8.5, bars: true), -0.5, accuracy: 1e-9)
    }
}

final class StretcherTests: XCTestCase {
    private func tone(_ seconds: Double, sr: Double = 44100, freq: Double = 440) -> TrackAudio {
        let n = Int(seconds * sr)
        let s = (0..<n).map { Float(sin(2 * .pi * freq * Double($0) / sr)) * 0.5 }
        return TrackAudio(left: s, right: s, sampleRate: sr)
    }

    func testUnityRateReproducesTheTrack() {
        let a = tone(1)
        let st = Stretcher(sampleRate: 44100)
        st.reset(at: 0)
        let n = 20000
        let l = UnsafeMutablePointer<Float>.allocate(capacity: n), r = UnsafeMutablePointer<Float>.allocate(capacity: n)
        defer { l.deallocate(); r.deallocate() }
        st.render(a, rate: 1, l: l, r: r, count: n) { $0 }
        // After the first half window (the fade in), the output is the input.
        var err: Float = 0
        for i in 2048..<n { err = max(err, abs(l[i] - a.left[i])) }
        XCTAssertLessThan(err, 1e-3)
    }

    func testFasterKeepsPitch() {
        // At 1.1× the tone stays 440 Hz: count zero crossings over a second of output.
        let a = tone(3)
        let st = Stretcher(sampleRate: 44100)
        st.reset(at: 0)
        let n = 44100 + 4096
        let l = UnsafeMutablePointer<Float>.allocate(capacity: n), r = UnsafeMutablePointer<Float>.allocate(capacity: n)
        defer { l.deallocate(); r.deallocate() }
        st.render(a, rate: 1.1, l: l, r: r, count: n) { $0 }
        var crossings = 0
        for i in 4097..<n where (l[i - 1] < 0) != (l[i] < 0) { crossings += 1 }
        XCTAssertEqual(Double(crossings) / 2, 440, accuracy: 6)
        XCTAssertEqual(st.analysis, Double(n) * 1.1, accuracy: 1200)
    }
    /// A held chord stretched by 6 %: its level stays steady (the joins don't warble).
    func testStretchedChordHoldsItsLevel() {
        let sr = 44100.0, len = Int(4 * sr)
        let freqs = [220.0, 277.2, 329.6, 440, 523.3, 659.3]
        let s = (0..<len).map { i in Float(freqs.reduce(0) { $0 + sin(2 * .pi * $1 * Double(i) / sr) } / 8) }
        let a = TrackAudio(left: s, right: s, sampleRate: sr)
        let st = Stretcher(sampleRate: sr)
        st.reset(at: 0)
        let n = Int(3 * sr)
        let l = UnsafeMutablePointer<Float>.allocate(capacity: n), r = UnsafeMutablePointer<Float>.allocate(capacity: n)
        defer { l.deallocate(); r.deallocate() }
        st.render(a, rate: 1.06, l: l, r: r, count: n) { $0 }
        let block = Int(sr * 0.05)
        var levels: [Float] = []
        var i = 8192
        while i + block < n {
            var e: Float = 0
            for k in i..<(i + block) { e += l[k] * l[k] }
            levels.append(sqrt(e / Float(block)))
            i += block
        }
        let ratio = (levels.max() ?? 0) / max(levels.min() ?? 1, 1e-6)
        XCTAssertLessThan(ratio, 1.35, "level wobbles by \(ratio)×")
    }
}

final class LimiterTests: XCTestCase {
    /// Two loud tracks' worth (a sine at 1.5): turned down smoothly to the ceiling, never
    /// clipped, and held steady rather than pumping.
    func testLimitsWithoutClipping() {
        let sr = 48000.0, n = Int(sr)
        let lim = Limiter(sampleRate: sr)
        let l = UnsafeMutablePointer<Float>.allocate(capacity: n), r = UnsafeMutablePointer<Float>.allocate(capacity: n)
        defer { l.deallocate(); r.deallocate() }
        for i in 0..<n { l[i] = Float(1.5 * sin(2 * .pi * 100 * Double(i) / sr)); r[i] = l[i] }
        var block = 0
        while block < n { lim.process(l + block, r + block, min(512, n - block)); block += 512 }
        var peak: Float = 0
        for i in 0..<n { peak = max(peak, abs(l[i])) }
        XCTAssertLessThanOrEqual(peak, 0.98)
        // After it settles, each cycle peaks at the same level (no pumping).
        var cyclePeaks: [Float] = []
        for c in stride(from: n / 2, to: n - 480, by: 480) {
            var p: Float = 0
            for i in c..<(c + 480) { p = max(p, abs(l[i])) }
            cyclePeaks.append(p)
        }
        XCTAssertLessThan((cyclePeaks.max() ?? 0) - (cyclePeaks.min() ?? 0), 0.02)
        XCTAssertGreaterThan(cyclePeaks.min() ?? 0, 0.9)
    }

    func testQuietSignalPassesUntouched() {
        let lim = Limiter(sampleRate: 48000)
        let n = 4096
        let l = UnsafeMutablePointer<Float>.allocate(capacity: n), r = UnsafeMutablePointer<Float>.allocate(capacity: n)
        defer { l.deallocate(); r.deallocate() }
        let input = (0..<n).map { Float(0.5 * sin(Double($0) * 0.05)) }
        for i in 0..<n { l[i] = input[i]; r[i] = input[i] }
        lim.process(l, r, n)
        let delay = Int(48000 * 0.0015)
        for i in delay..<n { XCTAssertEqual(l[i], input[i - delay], accuracy: 1e-6) }
    }
}

final class DeckTests: XCTestCase {
    /// Four decks: C starts on neither side of the crossfader (heard wherever it is); A is on
    /// side A, so the crossfader full over to B silences it.
    func testCrossfaderSides() {
        let e = MixEngine(decks: 4)
        let sr = e.sampleRate
        let s = (0..<Int(sr * 2)).map { Float(0.5 * sin(2 * Double.pi * 220 * Double($0) / sr)) }
        XCTAssertEqual(e.channels[2].crossfaderSide.value, 2)
        e.crossfader.value = 1
        e.crossfaderCurve.value = 1
        e.decks[2].load(TrackAudio(left: s, right: s, sampleRate: sr))
        e.decks[2].setKeyLock(false)
        e.decks[2].play()
        let thru = e.renderForTesting(Int(sr / 4)).left
        XCTAssertGreaterThan(thru.suffix(1000).map(abs).max() ?? 0, 0.2)
        e.channels[2].crossfaderSide.value = 0
        _ = e.renderForTesting(Int(sr / 10))
        let left = e.renderForTesting(Int(sr / 10)).left
        XCTAssertLessThan(left.map(abs).max() ?? 1, 0.001)
    }

    /// Pausing the whole mix fades out, then holds the clock and the deck where they are;
    /// playing again carries on from there, fading in, with no jump in the sound.
    func testPauseTheWholeMix() {
        let e = MixEngine(decks: 2)
        let sr = e.sampleRate
        let s = (0..<Int(sr * 4)).map { Float(0.5 * sin(2 * Double.pi * 220 * Double($0) / sr)) }
        e.decks[0].load(TrackAudio(left: s, right: s, sampleRate: sr))
        e.decks[0].setKeyLock(false)
        e.decks[0].play()
        _ = e.renderForTesting(Int(sr / 2))
        XCTAssertGreaterThan(e.masterPeak.value, 0.1)

        e.paused.value = 1
        let fade = e.renderForTesting(Int(sr * 0.05)).left
        // A fade, not a cut: no step bigger than the tone itself makes, and silence at the end.
        let maxStep = zip(fade, fade.dropFirst()).map { abs($1 - $0) }.max() ?? 0
        XCTAssertLessThan(maxStep, Float(2 * Double.pi * 220 / sr) * 0.5 * 1.2)
        XCTAssertEqual(fade.last ?? 1, 0)
        XCTAssertEqual(e.frozen.value, 1)
        let clock = e.sampleTime.value, at = e.decks[0].position.value
        let held = e.renderForTesting(Int(sr))
        XCTAssertTrue(held.left.allSatisfy { $0 == 0 } && held.right.allSatisfy { $0 == 0 })
        XCTAssertEqual(e.sampleTime.value, clock)
        XCTAssertEqual(e.decks[0].position.value, at)
        XCTAssertEqual(e.engineTimeNow(), Double(clock))

        e.paused.value = 0
        let back = e.renderForTesting(Int(sr * 0.05)).left
        XCTAssertEqual(e.frozen.value, 0)
        XCTAssertEqual(back.first ?? 1, 0, accuracy: 0.01)
        XCTAssertGreaterThan(back.suffix(200).map(abs).max() ?? 0, 0.3)
        XCTAssertEqual(e.decks[0].position.value, at + 0.05, accuracy: 0.002)
    }

    func testScheduledStartAndLoop() {
        let sr = 44100.0
        let ramp = (0..<44100).map { Float($0) / 44100 }
        let a = TrackAudio(left: ramp, right: ramp, sampleRate: sr)
        let d = Deck(index: 0, sampleRate: sr)
        d.load(a)
        d.setKeyLock(false)
        d.schedulePlay(atSample: 300, from: 0.5)
        let l = UnsafeMutablePointer<Float>.allocate(capacity: 512), r = UnsafeMutablePointer<Float>.allocate(capacity: 512)
        defer { l.deallocate(); r.deallocate() }
        d.render(now: 0, l: l, r: r, n: 512)
        XCTAssertEqual(l[299], 0)
        XCTAssertEqual(l[300], 0.5, accuracy: 1e-4)        // starts on its sample, no ramp
        XCTAssertEqual(d.isPlaying.value, 1)
        d.setLoop(0.5...0.51)
        for k in 1..<20 { d.render(now: Int64(512 * k), l: l, r: r, n: 512) }
        XCTAssertGreaterThanOrEqual(d.position.value, 0.5)
        XCTAssertLessThan(d.position.value, 0.51)
    }

    /// Key lock leaves a tempo within a quarter of a percent untouched: the same sound as
    /// without key lock, with no stretching.
    func testKeyLockSkipsTinyTempoChanges() {
        let sr = 44100.0
        let s = (0..<44100).map { Float(sin(Double($0) * 0.07)) * 0.5 }
        let a = TrackAudio(left: s, right: s, sampleRate: sr)
        let locked = Deck(index: 0, sampleRate: sr), plain = Deck(index: 1, sampleRate: sr)
        for (d, lock) in [(locked, true), (plain, false)] {
            d.load(a)
            d.setKeyLock(lock)
            d.setRate(1.001)
            d.schedulePlay(atSample: 0, from: 0)
        }
        let l1 = UnsafeMutablePointer<Float>.allocate(capacity: 512), r1 = UnsafeMutablePointer<Float>.allocate(capacity: 512)
        let l2 = UnsafeMutablePointer<Float>.allocate(capacity: 512), r2 = UnsafeMutablePointer<Float>.allocate(capacity: 512)
        defer { [l1, r1, l2, r2].forEach { $0.deallocate() } }
        for k in 0..<8 {
            locked.render(now: Int64(512 * k), l: l1, r: r1, n: 512)
            plain.render(now: Int64(512 * k), l: l2, r: r2, n: 512)
        }
        for i in 0..<512 { XCTAssertEqual(l1[i], l2[i], accuracy: 1e-6) }
        XCTAssertTrue(locked.keyLock)
    }

    func testScheduledStop() {
        let a = TrackAudio(left: [Float](repeating: 0.5, count: 44100), right: [Float](repeating: 0.5, count: 44100), sampleRate: 44100)
        let d = Deck(index: 0, sampleRate: 44100)
        d.load(a)
        d.setKeyLock(false)
        d.schedulePlay(atSample: 0, from: 0)
        d.scheduleStop(atSample: 1000)
        let l = UnsafeMutablePointer<Float>.allocate(capacity: 1024), r = UnsafeMutablePointer<Float>.allocate(capacity: 1024)
        defer { l.deallocate(); r.deallocate() }
        d.render(now: 0, l: l, r: r, n: 1024)
        XCTAssertEqual(l[500], 0.5, accuracy: 1e-6)
        XCTAssertEqual(l[1010], 0)
        XCTAssertEqual(d.isPlaying.value, 0)
    }
}

final class PlannerTests: XCTestCase {
    /// A 128 BPM track: 16-bar intro, body, 16-bar outro, mix points at their edges.
    private func track(bpm: Double = 128, bars: Int = 96) -> PlannerTrack {
        let bar = 4 * 60 / bpm
        let dur = Double(bars) * bar + 2
        let grid = BeatGrid(firstBeat: 0.2, firstDownbeat: 0.2, segments: [.init(start: 0.2, bpm: bpm)])
        let introEnd = 0.2 + 16 * bar, outroStart = 0.2 + Double(bars - 16) * bar
        let a = TrackAnalysis(bpm: bpm, grid: grid, camelot: "8A", energy: 0.6,
                              sections: [Section(start: 0, end: introEnd, kind: .intro, bars: 16),
                                         Section(start: introEnd, end: outroStart, kind: .body, bars: bars - 32),
                                         Section(start: outroStart, end: dur, kind: .outro, bars: 16)],
                              cuePoints: ["mix_in": 0.2, "intro_end": introEnd, "mix_out": outroStart])
        return PlannerTrack(analysis: a, duration: dur)
    }

    func testOutroOverIntro() {
        let a = track(), b = track(bpm: 124)
        let p = TransitionPlanner.plan(outgoing: a, at: 30, rate: 1, incoming: b)!
        XCTAssertEqual(p.outStart, a.analysis.cuePoints["mix_out"]!, accuracy: 1e-6)
        XCTAssertEqual(p.inStart, 0.2, accuracy: 1e-6)
        XCTAssertEqual(p.bars, 16)
        XCTAssertTrue(p.moves.contains(.bassSwap))
        XCTAssertEqual(p.incomingRate, 128.0 / 124, accuracy: 1e-9)
        XCTAssertTrue(p.beatMatched)
        // The bass swaps on a bar in the middle.
        let lanes = p.lanes(a: 0, b: 1)
        let swap = lanes[.low(1)]!.last!.0
        XCTAssertEqual(swap / (4 * p.beat), 8, accuracy: 1e-6)
    }

    func testPastTheMixOutUsesTheNextPhrase() {
        let a = track(), b = track()
        let bar = 4 * 60 / 128.0
        let late = a.analysis.cuePoints["mix_out"]! + 2 * bar
        let p = TransitionPlanner.plan(outgoing: a, at: late, rate: 1, incoming: b)!
        XCTAssertGreaterThan(p.outStart, late)
        let g = a.analysis.grid!
        XCTAssertEqual(g.bar(at: p.outStart).truncatingRemainder(dividingBy: 4), 0, accuracy: 1e-6)
        XCTAssertLessThanOrEqual(p.outStart + Double(p.bars) * bar, a.duration)
    }

    /// A 6-minute 128 BPM track with two drops: intro 0–16, build 16–24, drop 24–56,
    /// breakdown 56–72, drop 72–104, body 104–176, outro 176–192 (bars).
    private func dropTrack(vocals: [Span] = [], bpm: Double = 128) -> PlannerTrack {
        let bar = 4 * 60 / bpm
        let t = { (b: Int) in 0.2 + Double(b) * bar }
        let grid = BeatGrid(firstBeat: 0.2, firstDownbeat: 0.2, segments: [.init(start: 0.2, bpm: bpm)])
        let parts: [(Int, Int, Section.Kind)] = [(0, 16, .intro), (16, 24, .build), (24, 56, .drop), (56, 72, .breakdown),
                                                 (72, 104, .drop), (104, 176, .body), (176, 192, .outro)]
        let a = TrackAnalysis(bpm: bpm, grid: grid, camelot: "8A", energy: 0.7,
                              sections: parts.map { Section(start: t($0.0), end: t($0.1), kind: $0.2, bars: $0.1 - $0.0) },
                              vocals: vocals, cuePoints: ["mix_in": 0.2, "mix_out": t(176)])
        return PlannerTrack(analysis: a, duration: t(192) + 2)
    }

    func testClubLeavesAfterADrop() {
        let a = dropTrack(), b = dropTrack()
        let bar = 4 * 60 / 128.0
        let p = TransitionPlanner.plan(outgoing: a, at: 30, rate: 1, incoming: b, style: .club, entry: 0.2)!
        XCTAssertEqual(p.outStart, 0.2 + 104 * bar, accuracy: 1e-6, "out as the second drop ends, about 3 minutes in")
        XCTAssertLessThan(p.outStart, a.analysis.cuePoints["mix_out"]!)
        XCTAssertTrue(p.reason.contains("after the drop"), p.reason)
        XCTAssertEqual(p.bars, 16)
    }

    func testQuickLandsTheNextDrop() {
        let a = dropTrack(), b = dropTrack()
        let bar = 4 * 60 / 128.0
        let p = TransitionPlanner.plan(outgoing: a, at: 30, rate: 1, incoming: b, style: .quick, entry: 0.2)!
        // About 75 s in, on an 8-bar phrase.
        XCTAssertEqual(p.outStart, 0.2 + 40 * bar, accuracy: 1e-6)
        // Same key: 16 bars layered, starting the incoming track 16 bars before its drop.
        XCTAssertEqual(p.bars, 16)
        XCTAssertEqual(p.inStart, 0.2 + 8 * bar, accuracy: 1e-6)
        XCTAssertTrue(p.reason.contains("drop lands"), p.reason)
    }

    func testStemBlendBringsDrumsFirstAndSwapsBasslines() {
        let a = track(), b = track(bpm: 124)
        let p = TransitionPlanner.plan(outgoing: a, at: 30, rate: 1, incoming: b, stems: true)!
        XCTAssertEqual(p.bars, 16)
        XCTAssertTrue(p.moves.contains(.stems))
        XCTAssertFalse(p.moves.contains(.bassSwap))
        let lanes = p.lanes(a: 0, b: 1)
        let bar = 4 * p.beat
        func at(_ c: Control, _ t: Double) -> Double { Lane(lanes[c]!.map { (Int64($0.0 * 1000), $0.1) }).value(at: Int64(t * 1000))! }
        // Bar 1: only the incoming drums.
        XCTAssertEqual(at(.stem(1, .drums), bar), 1)
        XCTAssertEqual(at(.stem(1, .bass), bar), 0)
        XCTAssertEqual(at(.stem(1, .other), bar), 0)
        XCTAssertEqual(at(.stem(1, .vocals), bar), 0)
        // After bar 8: the basslines have swapped, with no EQ kill.
        XCTAssertEqual(at(.stem(1, .bass), 8 * bar + 0.01), 1)
        XCTAssertEqual(at(.stem(0, .bass), 8 * bar + 0.01), 0)
        XCTAssertNil(lanes[.low(0)])
        // By bar 12 the outgoing drums are gone; once it has stopped, its stems are back up.
        XCTAssertEqual(at(.stem(0, .drums), 12 * bar + 0.01), 0)
        XCTAssertEqual(at(.stem(0, .drums), p.length + 1), 1)
    }

    func testStemsSwapVocalsRatherThanShortenTheMix() {
        let a = dropTrack(vocals: [Span(start: 60, end: 120)]), b = dropTrack(vocals: [Span(start: 10, end: 60)])
        let p = TransitionPlanner.plan(outgoing: a, at: 30, rate: 1, incoming: b, style: .quick, entry: 0.2, stems: true)!
        XCTAssertEqual(p.bars, 16)
        XCTAssertTrue(p.moves.isSuperset(of: [.stems, .vocalSwap]))
        XCTAssertTrue(p.reason.contains("vocals swapped"), p.reason)
        let lanes = p.lanes(a: 0, b: 1)
        // The incoming vocals stay out until the outgoing ones are gone.
        let outGone = lanes[.stem(0, .vocals)]!.first { $0.1 == 0 }!.0
        let inStarts = lanes[.stem(1, .vocals)]!.first { $0.1 > 0 }!.0
        XCTAssertLessThanOrEqual(outGone, inStarts)
    }

    /// Bar `b` of a 128 BPM `dropTrack`, in seconds.
    private func at128(_ b: Int) -> Double { 0.2 + Double(b) * 4 * 60 / 128.0 }

    private func value(_ lanes: [Control: [(Double, Double)]], _ c: Control, _ t: Double) -> Double {
        Lane(lanes[c]!.map { (Int64($0.0 * 1000), $0.1) }).value(at: Int64(t * 1000))!
    }

    /// A mashup (DJ-10): the incoming track's whole first vocal section alone over the outgoing
    /// music (its vocals out), on the outgoing track's phrases, at the start of its second drop,
    /// with a bar's lead-in; then the incoming music takes over in one go.
    func testMashupBringsTheIncomingVocalsOverTheOutgoingMusic() {
        let a = dropTrack(), b = dropTrack(vocals: [Span(start: at128(24) + 0.3, end: at128(56))])
        let p = TransitionPlanner.plan(outgoing: a, at: 30, rate: 1, incoming: b, style: .club, entry: 0.2, stems: true, mashups: true)!
        XCTAssertEqual(p.moves, [.mashupIn])
        XCTAssertEqual(p.bars, 34, "a bar's lead-in, the whole 32-bar section, a bar for the echo")
        XCTAssertEqual(p.outStart, at128(71), accuracy: 1e-6, "the section lands on the second drop")
        XCTAssertEqual(p.inStart, at128(23), accuracy: 1e-6, "a bar before the bar its vocal starts on")
        XCTAssertTrue(p.reason.contains("Mashup"), p.reason)
        let lanes = p.lanes(a: 0, b: 1), bar = 4 * p.beat
        // Its vocals alone, over the outgoing music without its vocals.
        XCTAssertEqual(value(lanes, .stem(1, .vocals), bar), 1)
        for s in [Stem.drums, .bass, .other] { XCTAssertEqual(value(lanes, .stem(1, s), 32 * bar), 0) }
        XCTAssertEqual(value(lanes, .stem(0, .vocals), bar), 0)
        XCTAssertEqual(value(lanes, .volume(0), 32 * bar), 1)
        // On the downbeat after the section its music takes over, the outgoing music echoing out.
        for s in [Stem.drums, .bass, .other] { XCTAssertEqual(value(lanes, .stem(1, s), 33 * bar + 0.01), 1) }
        XCTAssertEqual(value(lanes, .volume(0), 33 * bar + 0.05), 0)
        XCTAssertGreaterThan(value(lanes, .echo(0), 33 * bar - 0.01), 0)
        // Once the outgoing track has stopped, its stems are back up for its next track.
        XCTAssertEqual(value(lanes, .stem(0, .vocals), p.length + 1), 1)
    }

    /// A vocal section longer than a mashup takes is cut where a line ends, never across one.
    func testVocalSectionsEndWhereALineDoes() {
        let lines = [(24.0, 31.5), (32.2, 39.6), (40.1, 47.8), (48.3, 55.2), (55.6, 61.9), (62.4, 70.2)]
        let x = dropTrack(vocals: lines.map { Span(start: at128(0) + $0.0 * 1.875, end: at128(0) + $0.1 * 1.875) }).analysis
        let whole = TransitionPlanner.vocalSections(x, most: 64)
        XCTAssertEqual(whole.first?.bar, 24)
        XCTAssertEqual(whole.first?.bars, 48)
        let cut = TransitionPlanner.vocalSections(x, most: 32)
        XCTAssertEqual(cut.first?.bars, 24, "a pickup at 55.6 is sung across bar 56, and bar 52 mid-line; bar 48 ends a line")
        XCTAssertEqual(TransitionPlanner.vocalSections(x, most: 16).first?.bars, 16)
    }

    /// The other way: the outgoing track's vocal section carries on over the incoming music,
    /// which takes over as it starts; the incoming vocals come in as it ends.
    func testMashupCarriesTheOutgoingVocalsOver() {
        let a = dropTrack(vocals: [Span(start: at128(108), end: at128(132))]), b = dropTrack()
        let p = TransitionPlanner.plan(outgoing: a, at: 30, rate: 1, incoming: b, style: .club, entry: 0.2, stems: true, mashups: true)!
        XCTAssertEqual(p.moves, [.mashupOut])
        XCTAssertEqual(p.outStart, at128(108), accuracy: 1e-6, "as its vocal section starts")
        XCTAssertEqual(p.bars, 25)
        let lanes = p.lanes(a: 0, b: 1), bar = 4 * p.beat
        XCTAssertNil(lanes[.stem(0, .vocals)], "its vocals carry on")
        for s in [Stem.drums, .bass, .other] {
            XCTAssertEqual(value(lanes, .stem(0, s), 0.1), 0)
            XCTAssertEqual(value(lanes, .stem(1, s), 0.1), 1)
        }
        XCTAssertEqual(value(lanes, .stem(1, .vocals), 23 * bar), 0, "the incoming vocals wait")
        XCTAssertEqual(value(lanes, .stem(1, .vocals), 24 * bar + 0.01), 1)
        XCTAssertEqual(value(lanes, .volume(0), 24 * bar + 0.05), 0)
    }

    /// No mashup where a voice would sound stretched, or for full tracks, or without stems.
    func testMashupsOnlyWhenTheyFit() {
        let v = [Span(start: at128(24), end: at128(56))]
        let far = TransitionPlanner.plan(outgoing: dropTrack(), at: 30, rate: 1, incoming: dropTrack(vocals: v, bpm: 120),
                                         style: .club, entry: 0.2, stems: true, mashups: true)!
        XCTAssertFalse(far.moves.contains(where: \.isMashup), "6.7 % apart")
        XCTAssertTrue(far.moves.contains(.stems))
        let full = TransitionPlanner.plan(outgoing: dropTrack(), at: 30, rate: 1, incoming: dropTrack(vocals: v), stems: true, mashups: true)!
        XCTAssertFalse(full.moves.contains(where: \.isMashup))
        let noStems = TransitionPlanner.plan(outgoing: dropTrack(), at: 30, rate: 1, incoming: dropTrack(vocals: v), style: .club, entry: 0.2, mashups: true)!
        XCTAssertFalse(noStems.moves.contains(where: \.isMashup))
        XCTAssertEqual(TransitionPlanner.mashupShift("8A", over: "10A", limit: 2), 2)
        XCTAssertNil(TransitionPlanner.mashupShift("8A", over: "5B", limit: 2))
        XCTAssertNil(TransitionPlanner.mashupShift("8A", over: "10A", limit: 0))
    }

    /// A mashup within a track: another track's longest whole vocal section, with a bar's
    /// lead-in, where the playing track doesn't sing and is at its fullest, at a section's start,
    /// ending well before its transition.
    func testInterludeWhereTheTrackDoesntSing() {
        let a = dropTrack(vocals: [Span(start: at128(24), end: at128(56))])
        let c = dropTrack(vocals: [Span(start: at128(8), end: at128(14)), Span(start: at128(72) + 0.2, end: at128(104))])
        let p = TransitionPlanner.interlude(over: a, at: 30, rate: 1, before: at128(176), vocals: c)!
        XCTAssertEqual(p.moves, [.interlude])
        XCTAssertEqual(p.bars, 33)
        XCTAssertEqual(p.outStart, at128(71), accuracy: 1e-6, "the second drop: no vocals of its own")
        XCTAssertEqual(p.inStart, at128(71), accuracy: 1e-6, "the long vocal, not the short one")
        let lanes = p.lanes(a: 0, b: 2), bar = 4 * p.beat
        XCTAssertEqual(value(lanes, .stem(2, .vocals), bar), 1)
        XCTAssertEqual(value(lanes, .stem(2, .drums), bar), 0)
        XCTAssertEqual(value(lanes, .stem(0, .vocals), bar), 0)
        XCTAssertEqual(value(lanes, .stem(0, .vocals), p.length + 0.1), 1)
        XCTAssertNil(lanes[.volume(0)], "the playing track carries on as it was")
        // No room before the transition: none.
        XCTAssertNil(TransitionPlanner.interlude(over: a, at: 30, rate: 1, before: at128(36), vocals: c))
        // A vocal in double time: its 16 bars are 8 of this track's.
        let fast = dropTrack(vocals: [Span(start: 30, end: 30 + 16 * 4 * 60 / 256.0 + 0.1)], bpm: 256)
        XCTAssertEqual(TransitionPlanner.interlude(over: a, at: 30, rate: 1, before: at128(176), vocals: fast)?.bars, 9)
    }

    func testShortStylesKeepVocalsApart() {
        let a = dropTrack(vocals: [Span(start: 60, end: 120)]), b = dropTrack(vocals: [Span(start: 10, end: 60)])
        let p = TransitionPlanner.plan(outgoing: a, at: 30, rate: 1, incoming: b, style: .quick, entry: 0.2)!
        XCTAssertEqual(p.bars, 4)
        XCTAssertTrue(p.moves.contains(.echoOut))
        XCTAssertTrue(p.reason.contains("vocals apart"), p.reason)
    }

    func testFullTracksUnchanged() {
        let a = dropTrack(), b = dropTrack()
        let p = TransitionPlanner.plan(outgoing: a, at: 30, rate: 1, incoming: b, style: .full)!
        XCTAssertEqual(p.outStart, a.analysis.cuePoints["mix_out"]!, accuracy: 1e-6)
    }

    func testFarTempoIsACut() {
        let p = TransitionPlanner.plan(outgoing: track(bpm: 128), at: 30, rate: 1, incoming: track(bpm: 95))!
        XCTAssertTrue(p.moves.contains(.cut))
        XCTAssertEqual(p.incomingRate, 1)
    }

    func testNoGridIsACrossfade() {
        var b = track()
        b.analysis.grid = nil
        let p = TransitionPlanner.plan(outgoing: track(), at: 30, rate: 1, incoming: b)!
        XCTAssertFalse(p.beatMatched)
        XCTAssertEqual(p.moves, [.blend])
    }

    // MARK: Cutting on the one (DJ-9)

    private let beat128 = 60 / 128.0

    /// A busy ending with a fill landing as it ends: held through the fill and cut on that
    /// downbeat, its last beat thrown into the echo, rather than echoed out.
    func testDropSwapCutsOnTheOneAsTheFillLands() {
        var a = dropTrack()
        let b = dropTrack(), bar = 4 * beat128
        let before = TransitionPlanner.plan(outgoing: a, at: 30, rate: 1, incoming: b, style: .club, entry: 0.2)!
        XCTAssertTrue(before.moves.contains(.echoOut), "16 bars from the drop's end, ending in the body: busy")
        XCTAssertNil(before.cutAt)
        a.analysis.fills = [Span(start: at128(120) - 2 * beat128, end: at128(120))]
        let p = TransitionPlanner.plan(outgoing: a, at: 30, rate: 1, incoming: b, style: .club, entry: 0.2)!
        XCTAssertTrue(p.moves.contains(.dropSwap), "\(p.moves)")
        XCTAssertFalse(p.moves.contains(.echoOut))
        XCTAssertEqual(p.cutAt!, 16 * bar, accuracy: 1e-6)
        XCTAssertEqual(p.span, p.length, accuracy: 1e-6)
        XCTAssertTrue(p.reason.contains("cut on the one as its fill lands"), p.reason)
        let lanes = p.lanes(a: 0, b: 1)
        XCTAssertEqual(value(lanes, .volume(0), 16 * bar - 2 * beat128), 0.85, accuracy: 1e-6, "held through the fill")
        XCTAssertEqual(value(lanes, .volume(0), 16 * bar + 0.001), 0)
        XCTAssertGreaterThan(value(lanes, .echo(0), 16 * bar - 0.1), 0, "its last beat into the echo")
        XCTAssertEqual(value(lanes, .echo(0), 16 * bar + 0.1), 0)
        XCTAssertEqual(value(lanes, .volume(1), 16 * bar), 1)
    }

    /// In the middle of a roll as the mix ends: held until it lands, a bar later.
    func testDropSwapWaitsForARollToLand() {
        var a = dropTrack()
        a.analysis.fills = [Span(start: at128(119) + 2 * beat128, end: at128(121))]
        let p = TransitionPlanner.plan(outgoing: a, at: 30, rate: 1, incoming: dropTrack(), style: .club, entry: 0.2)!
        XCTAssertTrue(p.moves.contains(.dropSwap))
        XCTAssertEqual(p.cutAt!, 17 * 4 * beat128, accuracy: 1e-6)
        XCTAssertEqual(p.span, p.cutAt!, accuracy: 1e-6, "the outgoing deck plays on to the cut")
        XCTAssertTrue(p.reason.contains("roll lands"), p.reason)
        XCTAssertEqual(value(p.lanes(a: 0, b: 1), .volume(0), p.cutAt! - 0.05), 0.85, accuracy: 1e-6)
    }

    /// A long roll that lands well after the end: cut on the downbeat before it starts.
    func testDropSwapCutsBeforeALongRoll() {
        var a = dropTrack()
        a.analysis.fills = [Span(start: at128(118) + 2 * beat128, end: at128(124))]
        let p = TransitionPlanner.plan(outgoing: a, at: 30, rate: 1, incoming: dropTrack(), style: .club, entry: 0.2)!
        XCTAssertTrue(p.moves.contains(.dropSwap))
        XCTAssertEqual(p.cutAt!, 14 * 4 * beat128, accuracy: 1e-6)
        XCTAssertTrue(p.reason.contains("before its roll"), p.reason)
    }

    /// A quiet ending (an outro) still fades, fill or not.
    func testQuietEndingsStillFade() {
        var a = track()
        let bar = 4 * beat128
        let end = a.analysis.cuePoints["mix_out"]! + 16 * bar
        a.analysis.fills = [Span(start: end - beat128, end: end)]
        let p = TransitionPlanner.plan(outgoing: a, at: 30, rate: 1, incoming: track())!
        XCTAssertFalse(p.moves.contains(.dropSwap))
        XCTAssertNil(p.cutAt)
    }

    /// A set can ask for a drop swap: without a fill it's cut on the transition's last downbeat.
    func testDropSwapWithoutAFillCutsAtTheEnd() {
        var p = TransitionPlanner.plan(outgoing: track(), at: 30, rate: 1, incoming: track())!
        p.moves = [.bassSwap, .dropSwap]
        let lanes = p.lanes(a: 0, b: 1)
        XCTAssertEqual(value(lanes, .volume(0), p.length - 0.05), 0.85, accuracy: 1e-6)
        XCTAssertEqual(value(lanes, .volume(0), p.length + 0.001), 0)
    }

    /// A mashup's music changes over where this track's roll lands, not in the middle of it.
    func testMashupChangesOverAsTheRollLands() {
        var a = dropTrack()
        a.analysis.fills = [Span(start: at128(103) + 2 * beat128, end: at128(105))]
        let b = dropTrack(vocals: [Span(start: at128(24) + 0.3, end: at128(56))])
        let p = TransitionPlanner.plan(outgoing: a, at: 30, rate: 1, incoming: b, style: .club, entry: 0.2, stems: true, mashups: true)!
        XCTAssertEqual(p.moves, [.mashupIn])
        XCTAssertEqual(p.outStart, at128(71), accuracy: 1e-6)
        let bar = 4 * p.beat
        XCTAssertEqual(p.cutAt!, 34 * bar, accuracy: 1e-6)
        XCTAssertTrue(p.reason.contains("roll lands"), p.reason)
        let lanes = p.lanes(a: 0, b: 1)
        XCTAssertEqual(value(lanes, .volume(0), 33 * bar + 0.05), 1, "the outgoing music plays on through its roll")
        XCTAssertEqual(value(lanes, .stem(1, .drums), 33 * bar + 0.05), 0)
        XCTAssertEqual(value(lanes, .stem(1, .drums), 34 * bar + 0.001), 1)
        XCTAssertEqual(value(lanes, .volume(0), 34 * bar + 0.001), 0)
    }

    /// A cut between far tempos waits for a roll under way to land.
    func testCutWaitsForTheRoll() {
        var a = track(bpm: 128)
        let mixOut = a.analysis.cuePoints["mix_out"]!, bar = 4 * beat128
        a.analysis.fills = [Span(start: mixOut - 2 * beat128, end: mixOut + bar)]
        let p = TransitionPlanner.plan(outgoing: a, at: 30, rate: 1, incoming: track(bpm: 95))!
        XCTAssertTrue(p.moves.contains(.cut))
        XCTAssertEqual(p.outStart, mixOut + bar, accuracy: 1e-6)
        XCTAssertTrue(p.reason.contains("roll lands"), p.reason)
    }
}

final class FillTests: XCTestCase {
    /// A 128 BPM groove (kick on every beat, snare on 2 and 4, hats between) with a two-beat
    /// snare roll at the end of every eighth bar: the fills land on those downbeats and nowhere else.
    func testFindsFillsBeforeThePhrases() {
        let sr = 44100.0, bpm = 128.0, beat = 60 / bpm, bars = 48
        let n = Int(Double(bars * 4) * beat * sr) + Int(sr)
        var x = [Float](repeating: 0, count: n)
        var seed: UInt32 = 1
        func noise() -> Float { seed = seed &* 1664525 &+ 1013904223; return Float(Int32(bitPattern: seed)) / Float(Int32.max) }
        func hit(_ t: Double, _ ms: Double, _ amp: Float, tone: Double? = nil) {
            let i0 = Int(t * sr), len = Int(ms / 1000 * sr)
            for k in 0..<len where i0 + k < n {
                let env = amp * Float(exp(-Double(k) / Double(len) * 4))
                x[i0 + k] += env * (tone.map { Float(sin(2 * Double.pi * $0 * Double(k) / sr)) } ?? noise())
            }
        }
        let start = 0.5
        for bar in 0..<bars {
            for b in 0..<4 {
                let t = start + Double(bar * 4 + b) * beat
                hit(t, 150, 0.8, tone: 55)
                hit(t + beat / 2, 30, 0.15)
                let rolling = bar % 8 == 7 && b >= 2
                if rolling {
                    for k in 0..<4 { hit(t + Double(k) * beat / 4, 70, 0.5) }
                } else if b % 2 == 1 {
                    hit(t, 90, 0.5)
                }
            }
        }
        let audio = TrackAudio(left: x, right: x, sampleRate: sr)
        let grid = BeatGrid(bpm: bpm, downbeat: start)
        let fills = Fills.find(in: audio, grid: grid)
        let landing = Set(fills.map { Int(((grid.bar(at: $0.end) - grid.bar(at: start))).rounded()) })
        XCTAssertEqual(landing, [8, 16, 24, 32, 40], "\(fills)")
        for f in fills { XCTAssertEqual(f.end - f.start, 2 * beat, accuracy: 0.01, "the two beats of the roll") }
    }
}

final class EchoTests: XCTestCase {
    /// The echo leaves out the low end, so echoed kicks and bass don't thump under the next track.
    func testEchoIsHighPassed() {
        func echoed(_ hz: Double) -> Float {
            let sr = 48000.0, n = 48000
            var e = Echo(seconds: 1, sampleRate: sr)
            defer { e.free() }
            let input = (0..<n).map { Float(sin(2 * Double.pi * hz * Double($0) / sr)) }
            var l = [Float](repeating: 0, count: n), r = [Float](repeating: 0, count: n)
            input.withUnsafeBufferPointer { inp in
                e.process(inL: inp.baseAddress!, inR: inp.baseAddress!, send: 1, delayFrames: 4800, feedback: 0, outL: &l, outR: &r, n)
            }
            let tail = l[24000..<48000]
            return (tail.map { $0 * $0 }.reduce(0, +) / Float(tail.count)).squareRoot()
        }
        XCTAssertGreaterThan(echoed(2000), 0.6)
        XCTAssertLessThan(echoed(50), 0.05)
    }
}

final class LaneTests: XCTestCase {
    func testLane() {
        let l = Lane([(100, 0), (200, 1)])
        XCTAssertEqual(l.value(at: 50), 0)
        XCTAssertEqual(l.value(at: 150)!, 0.5, accuracy: 1e-9)
        XCTAssertEqual(l.value(at: 250), 1)
    }
}

final class TimePitchTests: XCTestCase {
    /// With key lock (Apple's unit) a scheduled start still lands on its sample: a tone burst
    /// half a second into the track comes out where it would without key lock.
    func testKeyLockStartIsOnTime() throws {
        let sr = 44100.0, len = Int(3 * sr)
        var s = [Float](repeating: 0, count: len)
        for i in Int(sr)..<Int(sr * 1.02) { s[i] = Float(sin(2 * .pi * 1000 * Double(i) / sr)) * 0.8 }
        let a = TrackAudio(left: s, right: s, sampleRate: sr)
        func centre(keyLock: Bool, rate: Double) -> Double {
            let d = Deck(index: 0, sampleRate: sr)
            d.load(a)
            d.setKeyLock(keyLock)
            d.setRate(rate)
            d.schedulePlay(atSample: 0, from: 0.5)
            let n = 512
            let l = UnsafeMutablePointer<Float>.allocate(capacity: n), r = UnsafeMutablePointer<Float>.allocate(capacity: n)
            defer { l.deallocate(); r.deallocate() }
            var sum = 0.0, weight = 0.0
            for k in 0..<Int(1.5 * sr) / n {
                d.render(now: Int64(k * n), l: l, r: r, n: n)
                for i in 0..<n { let e = Double(l[i] * l[i]); sum += e * Double(k * n + i); weight += e }
            }
            return sum / max(weight, 1e-12) / sr
        }
        for rate in [1.0, 1.05, 0.95] {
            let plain = centre(keyLock: false, rate: rate), locked = centre(keyLock: true, rate: rate)
            XCTAssertEqual(plain, (1.01 - 0.5) / rate, accuracy: 0.002)
            XCTAssertEqual(locked, plain, accuracy: 0.004, "rate \(rate): key lock puts the burst at \(locked) s, not \(plain) s")
        }
    }

    /// Over a few minutes the unit reads the track exactly as fast as the playhead moves, so beat
    /// sync doesn't drift.
    func testNoDrift() throws {
        let sr = 44100.0
        let a = TrackAudio(left: [Float](repeating: 0.1, count: Int(400 * sr)), right: [Float](repeating: 0.1, count: Int(400 * sr)), sampleRate: sr)
        for rate in [1.037, 0.963] {
            let tp = try XCTUnwrap(TimePitch(sampleRate: sr))
            tp.reset(a, at: 0, rate: rate, loop: nil)
            let l = UnsafeMutablePointer<Float>.allocate(capacity: 512), r = UnsafeMutablePointer<Float>.allocate(capacity: 512)
            defer { l.deallocate(); r.deallocate() }
            let blocks = Int(180 * sr) / 512
            for _ in 0..<blocks { _ = tp.render(a, rate: rate, loop: nil, l: l, r: r, count: 512) }
            let heard = tp.feed - tp.latencyFrames * rate          // where the output is in the track
            XCTAssertEqual(heard, Double(blocks * 512) * rate, accuracy: 0.003 * sr, "rate \(rate)")
        }
    }

    /// Key lock keeps a chord clean when the tempo changes: what's added is tens of decibels down.
    func testCleanStretch() throws {
        let sr = 44100.0, len = Int(4 * sr)
        let freqs = [220.0, 277.2, 329.6, 440, 523.3, 659.3]
        let s = (0..<len).map { i in Float(freqs.reduce(0) { $0 + sin(2 * .pi * $1 * Double(i) / sr) } / 8) }
        let a = TrackAudio(left: s, right: s, sampleRate: sr)
        let tp = try XCTUnwrap(TimePitch(sampleRate: sr))
        tp.reset(a, at: 0, rate: 1.03, loop: nil)
        let n = Int(2 * sr)
        let l = UnsafeMutablePointer<Float>.allocate(capacity: n), r = UnsafeMutablePointer<Float>.allocate(capacity: n)
        defer { l.deallocate(); r.deallocate() }
        var done = 0
        while done < n {
            let m = min(512, n - done)
            XCTAssertTrue(tp.render(a, rate: 1.03, loop: nil, l: l + done, r: r + done, count: m))
            done += m
        }
        // What's added (the energy the chord's partials don't explain, per 0.2 s block).
        let N = Int(sr * 0.2)
        var resid = 0.0, total = 0.0
        var start = 8192
        while start + N < n {
            var fit = [Double](repeating: 0, count: N)
            let w = (0..<N).map { 0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(N)) }
            for f in freqs {
                var sa = 0.0, ca = 0.0, ss = 0.0, cc = 0.0
                for k in 0..<N {
                    let ph = 2 * .pi * f * Double(k) / sr, x = Double(l[start + k])
                    sa += x * sin(ph) * w[k]; ca += x * cos(ph) * w[k]; ss += sin(ph) * sin(ph) * w[k]; cc += cos(ph) * cos(ph) * w[k]
                }
                for k in 0..<N { let ph = 2 * .pi * f * Double(k) / sr; fit[k] += sa / ss * sin(ph) + ca / cc * cos(ph) }
            }
            for k in 0..<N { let x = Double(l[start + k]); resid += (x - fit[k]) * (x - fit[k]) * w[k]; total += x * x * w[k] }
            start += N
        }
        XCTAssertLessThan(10 * log10(resid / total), -40)
    }
}

final class SongKeyTests: XCTestCase {
    private func same(_ a: (String, String), _ b: (String, String), file: StaticString = #filePath, line: UInt = #line) {
        var s = SongSet()
        s.insert(SongKey(title: a.0, artist: a.1))
        XCTAssertTrue(s.contains(SongKey(title: b.0, artist: b.1)), "\(a) should be the same song as \(b)", file: file, line: line)
    }

    private func different(_ a: (String, String), _ b: (String, String), file: StaticString = #filePath, line: UInt = #line) {
        var s = SongSet()
        s.insert(SongKey(title: a.0, artist: a.1))
        XCTAssertFalse(s.contains(SongKey(title: b.0, artist: b.1)), "\(a) shouldn't be the same song as \(b)", file: file, line: line)
    }

    func testVersionsAreOneSong() {
        same(("I'm Not Moving (2015 Remaster)", "Phil Collins"), ("I'm Not Moving", "Phil Collins"))
        same(("Emotional Rescue (Remastered 2009)", "The Rolling Stones"), ("Emotional Rescue - 2009 Remaster", "Rolling Stones"))
        same(("One On One", "Daryl Hall & John Oates"), ("One on One", "Various Artists"))
        same(("I Can’t Go for That (No Can Do)", "Daryl Hall & John Oates"), ("I Can't Go for That (No Can Do)", "Daryl Hall & John Oates"))
        same(("if you where me(Original Mix)", "Till von Sein"), ("If You Where Me", "Till von Sein"))
        same(("Pop Muzik (12 Inch Version)", "M / Robin Scott"), ("Pop Muzik", "M"))
        same(("Sunshine - Radio Edit", "Flight Facilities"), ("Sunshine", "Flight Facilities feat. Reggie Watts"))
        same(("Black Hole Sun", "Soundgarden"), ("Black Hole Sun [Live]", "Soundgarden"))
        same(("Hymne à l'amour", "Édith Piaf"), ("Hymne a l'Amour", "Edith Piaf"))
    }

    func testDifferentSongsStayApart() {
        different(("Impossible", "Röyksopp"), ("Impossible", "James Arthur"))
        different(("Summertime", "Louis Armstrong"), ("Summertime", "DJ Jazzy Jeff & The Fresh Prince"))
        different(("Blaze (Through the Night Mix)", "Booka Shade"), ("Blaze (Kölsch Remix)", "Booka Shade"))
        different(("Turning Stones", "CamelPhat"), ("Turning Stones (Part 2)", "CamelPhat"))
        different(("Professional", "The Weeknd"), ("Professionals", "The Weeknd"))
    }

    func testRecordingIDMatches() {
        var s = SongSet()
        s.insert(SongKey(title: "Untitled", artist: "A"), recording: "abc")
        XCTAssertTrue(s.contains(SongKey(title: "Something else", artist: "B"), recording: "abc"))
        XCTAssertFalse(s.contains(SongKey(title: "Something else", artist: "B"), recording: "def"))
    }
}

final class KeyShiftTests: XCTestCase {
    func testCamelot() {
        XCTAssertEqual(Camelot.shifted("8A", by: 1), "3A")
        XCTAssertEqual(Camelot.shifted("8A", by: -1), "1A")
        XCTAssertEqual(Camelot.shifted("12B", by: 12), "12B")
        XCTAssertEqual(Camelot.shifted("5A", by: 0), "5A")
        XCTAssertTrue(Camelot.compatible("8A", "9A"))
        XCTAssertTrue(Camelot.compatible("8A", "8B"))
        XCTAssertTrue(Camelot.compatible("12A", "1A"))
        XCTAssertFalse(Camelot.compatible("8A", "10A"))
        XCTAssertFalse(Camelot.compatible(nil, "8A"))
        XCTAssertEqual(Camelot.shift(toMix: "9A", with: "9A"), 0)
        // 3A a semitone down is 8A: it then mixes with 8A.
        XCTAssertEqual(Camelot.shift(toMix: "3A", with: "8A"), -1)
        XCTAssertEqual(Camelot.shift(toMix: "1A", with: "8A"), 1)
        XCTAssertNil(Camelot.shift(toMix: "11A", with: "8A"))
        XCTAssertEqual(Camelot.shift(toMix: "11A", with: "8A", limit: 2).map(abs), 2)
    }

    /// A key shift of a semitone plays a 440 Hz tone at about 466 Hz, at the same tempo.
    func testKeyShiftChangesPitchNotTime() throws {
        let sr = 44100.0
        let s = (0..<Int(sr * 6)).map { Float(sin(2 * .pi * 440 * Double($0) / sr)) * 0.5 }
        let d = Deck(index: 0, sampleRate: sr)
        d.load(TrackAudio(left: s, right: s, sampleRate: sr))
        d.setKeyShift(1)
        d.play()
        let n = Int(sr * 3), block = 512
        var out = [Float](repeating: 0, count: n)
        let l = UnsafeMutablePointer<Float>.allocate(capacity: block), r = UnsafeMutablePointer<Float>.allocate(capacity: block)
        defer { l.deallocate(); r.deallocate() }
        var done = 0
        while done < n {
            d.render(now: Int64(done), l: l, r: r, n: block)
            for k in 0..<min(block, n - done) { out[done + k] = l[k] }
            done += block
        }
        var crossings = 0
        for i in Int(sr)..<Int(sr * 2) where (out[i - 1] < 0) != (out[i] < 0) { crossings += 1 }
        XCTAssertEqual(Double(crossings) / 2, 440 * pow(2, 1.0 / 12), accuracy: 6)
        XCTAssertEqual(d.position.value, 3, accuracy: 0.05)
    }
}

final class ScratchTests: XCTestCase {
    func testScratchFollowsThePlatter() {
        let sr = 44100.0
        let ramp = (0..<Int(sr * 10)).map { Float($0) / Float(sr * 10) }
        let d = Deck(index: 0, sampleRate: sr)
        d.load(TrackAudio(left: ramp, right: ramp, sampleRate: sr), at: 5)
        d.setKeyLock(false)
        d.play()
        let l = UnsafeMutablePointer<Float>.allocate(capacity: 512), r = UnsafeMutablePointer<Float>.allocate(capacity: 512)
        defer { l.deallocate(); r.deallocate() }
        var now: Int64 = 0
        func run(_ seconds: Double) { for _ in 0..<Int(seconds * sr / 512) { d.render(now: now, l: l, r: r, n: 512); now += 512 } }
        run(0.5)
        XCTAssertEqual(d.position.value, 5.5, accuracy: 0.02)
        // Touched: the record stops under the hand.
        d.scratch(true)
        run(0.3)
        let held = d.position.value
        XCTAssertEqual(held, 5.5, accuracy: 0.05)
        // Pushed half a second forward, then pulled a second back.
        d.scratchMove(0.5)
        run(0.3)
        XCTAssertEqual(d.position.value, held + 0.5, accuracy: 0.01)
        d.scratchMove(-1)
        run(0.3)
        XCTAssertEqual(d.position.value, held - 0.5, accuracy: 0.01)
        // Let go: it plays on from there.
        d.scratch(false)
        run(0.5)
        XCTAssertEqual(d.position.value, held, accuracy: 0.03)
        XCTAssertEqual(d.isPlaying.value, 1)
    }
}

final class EffectTests: XCTestCase {
    private func engine(_ seconds: Double = 4) -> (MixEngine, Double) {
        let e = MixEngine(decks: 2)
        let sr = e.sampleRate
        let s = (0..<Int(sr * seconds)).map { Float(0.5 * sin(2 * Double.pi * 220 * Double($0) / sr)) }
        e.decks[0].load(TrackAudio(left: s, right: s, sampleRate: sr))
        e.decks[0].setKeyLock(false)
        e.channels[0].fxBeatLength.value = 0.5   // 120 BPM
        e.channels[0].fxBarStart.value = 0
        return (e, sr)
    }

    /// An echo turned on and the fader pulled down: the repeats ring on, then die away.
    func testEchoRingsOutAfterTheFader() {
        let (e, sr) = engine()
        e.channels[0].fxKind.value = Int64(FXKind.echo.rawValue)
        e.channels[0].fxBeats.value = 0.5
        e.channels[0].fxDepth.value = 0.5
        e.channels[0].fxOn.value = 1
        e.decks[0].play()
        _ = e.renderForTesting(Int(sr))
        e.channels[0].volume.value = 0
        e.channels[0].fxOn.value = 0
        _ = e.renderForTesting(Int(sr * 0.05))
        let after = e.renderForTesting(Int(sr * 0.5)).left
        XCTAssertGreaterThan(after.map(abs).max() ?? 0, 0.02, "the echo should still be heard")
        _ = e.renderForTesting(Int(sr * 6))
        let later = e.renderForTesting(Int(sr * 0.5)).left
        XCTAssertLessThan(later.map(abs).max() ?? 1, 0.001, "and then die away")
    }

    /// The gate at a quarter beat, fully closed: silent for the second half of each step,
    /// starting on the beat.
    func testGateChopsOnTheBeat() {
        let (e, sr) = engine()
        e.channels[0].fxKind.value = Int64(FXKind.gate.rawValue)
        e.channels[0].fxBeats.value = 0.25
        e.channels[0].fxDepth.value = 1
        e.channels[0].fxOn.value = 1
        e.decks[0].play()
        _ = e.renderForTesting(Int(sr * 0.5))  // one beat: from 0.5 s, steps of 0.125 s
        let out = e.renderForTesting(Int(sr * 0.125)).left
        let open = out[Int(sr * 0.01)..<Int(sr * 0.05)].map(abs).max() ?? 0
        let shut = out[Int(sr * 0.075)..<Int(sr * 0.12)].map(abs).max() ?? 1
        XCTAssertGreaterThan(open, 0.3)
        XCTAssertLessThan(shut, 0.01)
    }

    /// Every effect, on and off, stays finite and doesn't blow up.
    func testEveryEffectStaysSane() {
        for k in FXKind.allCases {
            let (e, sr) = engine(3)
            e.channels[0].fxKind.value = Int64(k.rawValue)
            e.channels[0].fxBeats.value = k.defaultBeats
            e.channels[0].fxDepth.value = 1
            e.channels[0].fxOn.value = 1
            e.decks[0].play()
            let on = e.renderForTesting(Int(sr))
            e.channels[0].fxOn.value = 0
            let off = e.renderForTesting(Int(sr))
            for v in on.left + on.right + off.left + off.right {
                XCTAssertTrue(v.isFinite, k.name)
                XCTAssertLessThanOrEqual(abs(v), 1.01, k.name)
            }
            XCTAssertGreaterThan(off.left.suffix(1000).map(abs).max() ?? 0, 0.2, "\(k.name): the dry track comes back")
        }
    }
}

final class TrackPrepTests: XCTestCase {
    private var analysed: BeatGrid { BeatGrid(firstBeat: 0.4, firstDownbeat: 1.4, segments: [.init(start: 0.4, bpm: 120)]) }

    /// A tempo of the person's own: a steady grid through their downbeat, counted back to the start.
    func testTempoRunsThroughTheDownbeat() {
        let g = BeatGrid.corrected(analysed, bpm: 125, downbeat: 10, offset: 0)!
        XCTAssertEqual(g.bpm(at: 30), 125, accuracy: 1e-9)
        XCTAssertEqual(g.time(ofBar: g.bar(at: 10).rounded()), 10, accuracy: 1e-6)
        XCTAssertEqual(g.bar(at: 10).truncatingRemainder(dividingBy: 1), 0, accuracy: 1e-6)
        XCTAssertLessThan(g.firstBeat, 60 / 125.0 + 1e-9)
        XCTAssertGreaterThanOrEqual(g.firstBeat, 0)
    }

    /// Only a downbeat: the analysed beats stay, and bars count from it.
    func testDownbeatOnlyMovesTheBars() {
        let g = BeatGrid.corrected(analysed, bpm: nil, downbeat: 1.9, offset: 0)!
        XCTAssertEqual(g.time(ofBeat: 3), analysed.time(ofBeat: 3), accuracy: 1e-9)
        XCTAssertEqual(g.bar(at: 1.9), 0, accuracy: 1e-9)
        XCTAssertEqual(analysed.bar(at: 1.4), 0, accuracy: 1e-9)
    }

    /// The nudge moves the corrected grid too, and nothing set leaves the analysis as it was.
    func testOffsetAndNoCorrection() {
        let g = BeatGrid.corrected(analysed, bpm: 125, downbeat: 10, offset: 0.02)!
        XCTAssertEqual(g.time(ofBar: g.bar(at: 10.02).rounded()), 10.02, accuracy: 1e-6)
        XCTAssertEqual(BeatGrid.corrected(analysed, bpm: nil, downbeat: nil, offset: 0), analysed)
        XCTAssertNil(BeatGrid.corrected(nil, bpm: nil, downbeat: 3, offset: 0))
    }

    /// The metronome clicks on the beats: at 120 BPM, a click every half second.
    func testMetronomeClicksOnTheBeat() {
        let e = MixEngine(decks: 2)
        let sr = e.sampleRate
        e.decks[0].load(TrackAudio(left: [Float](repeating: 0, count: Int(sr * 3)), right: [Float](repeating: 0, count: Int(sr * 3)), sampleRate: sr))
        e.decks[0].setKeyLock(false)
        e.channels[0].fxBeatLength.value = 0.5
        e.channels[0].fxBarStart.value = 0
        e.channels[0].metronome.value = 1
        e.decks[0].play()
        let out = e.renderForTesting(Int(sr * 2)).left
        // Loud just after each beat (0.5, 1.0, 1.5 s), quiet between them.
        for beat in [0.5, 1.0, 1.5] {
            let at = Int(beat * sr)
            XCTAssertGreaterThan(out[at..<(at + Int(sr * 0.01))].map(abs).max() ?? 0, 0.1, "click at \(beat)")
            XCTAssertLessThan(out[(at + Int(sr * 0.2))..<(at + Int(sr * 0.25))].map(abs).max() ?? 1, 0.01, "quiet after \(beat)")
        }
    }
}

final class InterludeEngineTests: XCTestCase {
    /// A mashup within a track plays the third deck and stops it, leaving the playing deck playing.
    func testInterludeStopsItsOwnDeck() {
        let e = MixEngine(decks: 3)
        let sr = e.sampleRate
        let s = (0..<Int(sr * 20)).map { Float(0.3 * sin(2 * Double.pi * 220 * Double($0) / sr)) }
        e.decks[0].load(TrackAudio(left: s, right: s, sampleRate: sr))
        e.decks[2].load(TrackAudio(left: s, right: s, sampleRate: sr))
        e.decks[0].play()
        let p = TransitionPlan(outStart: 0.5, inStart: 2, bars: 1, moves: [.interlude], incomingRate: 1, beat: 0.25, beatMatched: true, reason: "")
        XCTAssertNotNil(e.perform(p, from: 0, to: 2))
        _ = e.renderForTesting(Int(sr * 0.8))
        XCTAssertEqual(e.decks[2].isPlaying.value, 1)
        XCTAssertEqual(e.channels[0].stems[Stem.vocals.rawValue].value, 0)
        _ = e.renderForTesting(Int(sr * 1.5))
        XCTAssertEqual(e.decks[2].isPlaying.value, 0)
        XCTAssertEqual(e.decks[0].isPlaying.value, 1)
        XCTAssertEqual(e.channels[0].stems[Stem.vocals.rawValue].value, 1)
    }

    /// A vocal that starts at the very top of its track is lined up from the bar before it,
    /// before the track's first sample: silence until it starts, with or without its stems.
    func testStartBeforeTheTrackIsSilentUntilItStarts() {
        let sr = 48000.0, n = Int(sr * 2)
        let a = TrackAudio(left: [Float](repeating: 0.5, count: n), right: [Float](repeating: 0.5, count: n), sampleRate: sr)
        for stems in [false, true] {
            let d = Deck(index: 0, sampleRate: sr)
            d.load(a, at: -0.25)
            if stems { XCTAssertTrue(d.setStems(StemAudio(frames: n, sampleRate: sr), for: a)) }
            d.play()
            var l = [Float](repeating: 1, count: 512), r = l, heard = [Float]()
            for b in 0..<40 {
                l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in
                    d.render(now: Int64(b * 512), l: lp.baseAddress!, r: rp.baseAddress!, n: 512,
                             stems: stems ? SIMD4(0, 0, 0, 1) : SIMD4(repeating: 1))
                } }
                heard += l
            }
            XCTAssertEqual(heard[..<Int(0.24 * sr)].map(abs).max(), 0, "silent before the track starts")
            XCTAssertGreaterThan(heard[Int(0.3 * sr)...].map(abs).max() ?? 0, stems ? -1 : 0.4)
            XCTAssertGreaterThan(d.position.value, 0.15)
        }
    }
}
