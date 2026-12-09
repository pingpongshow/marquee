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
}

final class DeckTests: XCTestCase {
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
    private func dropTrack(vocals: [Span] = []) -> PlannerTrack {
        let bar = 4 * 60 / 128.0
        let t = { (b: Int) in 0.2 + Double(b) * bar }
        let grid = BeatGrid(firstBeat: 0.2, firstDownbeat: 0.2, segments: [.init(start: 0.2, bpm: 128)])
        let parts: [(Int, Int, Section.Kind)] = [(0, 16, .intro), (16, 24, .build), (24, 56, .drop), (56, 72, .breakdown),
                                                 (72, 104, .drop), (104, 176, .body), (176, 192, .outro)]
        let a = TrackAnalysis(bpm: 128, grid: grid, camelot: "8A", energy: 0.7,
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
}

final class LaneTests: XCTestCase {
    func testLane() {
        let l = Lane([(100, 0), (200, 1)])
        XCTAssertEqual(l.value(at: 50), 0)
        XCTAssertEqual(l.value(at: 150)!, 0.5, accuracy: 1e-9)
        XCTAssertEqual(l.value(at: 250), 1)
    }
}
