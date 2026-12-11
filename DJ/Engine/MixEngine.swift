import AVFoundation
import CoreAudio
import Foundation

/// A mixer channel's controls (one per deck). The interface and the automation write them; the
/// audio thread reads them each block.
public final class Channel: @unchecked Sendable {
    /// −1 (kill) … 0 (flat) … 1 (+6 dB).
    public let low = AtomicDouble(0), mid = AtomicDouble(0), high = AtomicDouble(0)
    /// −1 low-pass … 0 off … 1 high-pass.
    public let filter = AtomicDouble(0)
    /// Channel fader 0…1.
    public let volume = AtomicDouble(1)
    /// Trim in dB, and the track's loudness levelling gain in dB (MUSIC-9).
    public let trim = AtomicDouble(0)
    public let trackGain = AtomicDouble(0)
    /// Headphone cue on or off.
    public let cue = AtomicInt(0)
    /// Echo send 0…1, and its delay in seconds (set from the tempo: half a beat by default).
    public let echoSend = AtomicDouble(0)
    public let echoDelay = AtomicDouble(0.25)
    public let echoFeedback = AtomicDouble(0.55)
    /// The beat effect (an `FXKind`), on or off, its depth 0…1 and its length in beats.
    public let fxKind = AtomicInt(0)
    public let fxOn = AtomicInt(0)
    public let fxDepth = AtomicDouble(0.5)
    public let fxBeats = AtomicDouble(0.5)
    /// The second effect slot, the same way.
    public let fx2Kind = AtomicInt(1)
    public let fx2On = AtomicInt(0)
    public let fx2Depth = AtomicDouble(0.5)
    public let fx2Beats = AtomicDouble(1)
    /// What the effects play on: the whole channel (-1) or one stem (a `Stem`'s raw value), when
    /// the track has stems.
    public let fxTarget = AtomicInt(-1)
    /// The track's beat (seconds of the track) and where an 8-bar phrase starts (track seconds),
    /// from its beat grid, so the effect locks to the music. Set by the interface; 0 = not known.
    public let fxBeatLength = AtomicDouble(0)
    public let fxBarStart = AtomicDouble(0)
    /// A click on every beat of the grid (louder on the bar), mixed into the channel, for
    /// checking the grid in track prep.
    public let metronome = AtomicInt(0)
    /// Post-fader peak, for the meter.
    public let peak = AtomicDouble(0)
    /// Which side of the crossfader the channel is on: 0 left (A), 1 right (B), 2 neither (thru).
    public let crossfaderSide = AtomicInt(2)
    /// Each stem's level 0…1 (DJ-10), in `Stem` order; heard only when the track has stems.
    public let stems: [AtomicDouble] = Stem.allCases.map { _ in AtomicDouble(1) }

    var stemLevels: SIMD4<Float> {
        SIMD4(Float(stems[0].value), Float(stems[1].value), Float(stems[2].value), Float(stems[3].value)).clamped(lowerBound: .zero, upperBound: .one)
    }
}

/// Automatable controls (DJ-8): what transitions and sets move.
public enum Control: Hashable, Codable, Sendable {
    case volume(Int), low(Int), mid(Int), high(Int), filter(Int), echo(Int), crossfader
    /// A stem's level on a deck (DJ-10).
    case stem(Int, Stem)

    var deck: Int? {
        switch self {
        case let .volume(d), let .low(d), let .mid(d), let .high(d), let .filter(d), let .echo(d), let .stem(d, _): d
        case .crossfader: nil
        }
    }
}

/// A control's movement over time: straight lines between points (engine sample time, value).
public struct Lane: Sendable {
    public var points: [(t: Int64, v: Double)]
    public init(_ points: [(t: Int64, v: Double)]) { self.points = points.sorted { $0.t < $1.t } }

    func value(at t: Int64) -> Double? {
        guard let first = points.first else { return nil }
        if t <= first.t { return first.v }
        for i in 1..<points.count where t <= points[i].t {
            let a = points[i - 1], b = points[i]
            let f = Double(t - a.t) / Double(max(1, b.t - a.t))
            return a.v + f * (b.v - a.v)
        }
        return points.last?.v
    }

    var end: Int64 { points.last?.t ?? 0 }
}

/// The mix: decks → tone → trim → fader and crossfader → master, a headphone cue bus, echo,
/// meters, a limiter, automation and recording (DJ-5, DJ-8, DJ-12). Plays to any output device
/// macOS offers, AirPlay included.
public final class MixEngine: @unchecked Sendable {
    public let engine = AVAudioEngine()
    public let sampleRate: Double
    public let decks: [Deck]
    public let channels: [Channel]

    /// −1 (deck A) … 1 (deck B); the curve: 0 smooth (both full in the middle), 1 sharp (cut).
    public let crossfader = AtomicDouble(0)
    public let crossfaderCurve = AtomicInt(0)
    public let master = AtomicDouble(0.85)
    /// Headphones: 0 = cue only … 1 = master only; and their level.
    public let cueMix = AtomicDouble(0.3)
    public let headphones = AtomicDouble(0.8)
    public let masterPeak = AtomicDouble(0)
    /// Set when the limiter had to work hard (the interface shows red and clears it).
    public let clipped = AtomicInt(0)
    /// Frames played since the engine started (the clock automation and scheduling use).
    public let sampleTime = AtomicInt(0)
    /// The sample clock against the host clock, so the interface can tell where the playhead
    /// is between audio callbacks: the engine was at `clockSample` at host time `clockHost`
    /// (mach ticks; 0 = not known yet).
    public let clockHost = AtomicInt(0)
    public let clockSample = AtomicInt(0)
    /// Pauses the whole mix (1) or plays it (0). The sound fades out over a moment, then the
    /// clock stops: the decks, scheduled starts, automation and everything planned against the
    /// clock hold where they are, and carry on together when it's 0 again.
    public let paused = AtomicInt(0)
    /// 1 once the mix has faded out and the clock has stopped.
    public let frozen = AtomicInt(0)
    /// Callbacks that took longer than the buffer allows.
    public let dropouts = AtomicInt(0)
    public let load = AtomicDouble(0)

    /// 2 (stereo out only, no separate headphone cue) or 4+ (master 1–2, cue 3–4).
    public private(set) var outputChannels = 2
    public var hasCueOutput: Bool { outputChannels >= 4 }

    private var source: AVAudioSourceNode?
    private let maxBlock = 1024
    private var deckL: [UnsafeMutablePointer<Float>] = []
    private var deckR: [UnsafeMutablePointer<Float>] = []
    private let mL: UnsafeMutablePointer<Float>, mR: UnsafeMutablePointer<Float>
    private let cL: UnsafeMutablePointer<Float>, cR: UnsafeMutablePointer<Float>
    private var tones: [ChannelTone]
    /// A stem read out on its own for the effects (DJ-10): its buffers and its own EQ.
    private var sideL: [UnsafeMutablePointer<Float>] = []
    private var sideR: [UnsafeMutablePointer<Float>] = []
    private var sideTones: [ChannelTone]
    private var echoes: [Echo]
    private var effects: [BeatFX]
    private var effects2: [BeatFX]
    /// The sampler's pads (DJ-5).
    public let sampler: Sampler
    /// A preview playing (a transition heard before it happens): on the headphones, or on the
    /// master when there are none. Guarded by `previewLock`.
    private let previewLock = RenderLock()
    private var previewAudio: TrackAudio?
    private var previewPos = 0
    private var previewToCue = true
    /// Where the preview is (seconds; -1 when none is playing).
    public let previewPosition = AtomicDouble(-1)
    /// The metronome's click: its phase, how loud it still is, and its pitch (audio thread).
    private var clicks: [(phase: Double, env: Float, freq: Double)]
    private var lastFader: [Float]
    private var lastTrim: [Float]
    private var lastMaster: Float = 0.85
    /// The pause fade: 1 playing … 0 paused (audio thread).
    private var pauseGain: Float = 1
    private let limiter: Limiter

    private let automationLock = RenderLock()
    private var lanes: [Control: Lane] = [:]
    /// Controls whose lanes finished or were taken over, for the interface to sync.
    public let automationVersion = AtomicInt(0)

    private var recorder: Recorder?

    /// - Parameter rate: the sample rate to mix at (nil: the output device's), for rendering
    ///   offline at the rate tracks were decoded at.
    public init(decks count: Int = 2, sampleRate rate: Double? = nil) {
        let sr = rate ?? engine.outputNode.outputFormat(forBus: 0).sampleRate
        sampleRate = sr > 8000 ? sr : 48000
        decks = (0..<count).map { Deck(index: $0, sampleRate: sr > 8000 ? sr : 48000) }
        channels = (0..<count).map { i in
            let c = Channel()
            c.crossfaderSide.value = i < 2 ? Int64(i) : 2
            return c
        }
        deckL = (0..<count).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: 1024) }
        deckR = (0..<count).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: 1024) }
        mL = .allocate(capacity: 1024); mR = .allocate(capacity: 1024)
        cL = .allocate(capacity: 1024); cR = .allocate(capacity: 1024)
        tones = Array(repeating: ChannelTone(), count: count)
        sideTones = Array(repeating: ChannelTone(), count: count)
        sideL = (0..<count).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: 1024) }
        sideR = (0..<count).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: 1024) }
        echoes = (0..<count).map { _ in Echo(seconds: 3, sampleRate: sr > 8000 ? sr : 48000) }
        effects = (0..<count).map { _ in BeatFX(sampleRate: sr > 8000 ? sr : 48000) }
        effects2 = (0..<count).map { _ in BeatFX(sampleRate: sr > 8000 ? sr : 48000) }
        sampler = Sampler(sampleRate: sr > 8000 ? sr : 48000)
        clicks = Array(repeating: (0, 0, 1000), count: count)
        limiter = Limiter(sampleRate: sr > 8000 ? sr : 48000)
        lastFader = Array(repeating: 1, count: count)
        lastTrim = Array(repeating: 1, count: count)
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.restart()
        }
    }

    deinit {
        for p in deckL + deckR + sideL + sideR + [mL, mR, cL, cR] { p.deallocate() }
        for e in echoes { e.free() }
    }

    // MARK: Running

    public func start() throws {
        connect()
        engine.prepare()
        try engine.start()
    }

    public func stop() { engine.stop() }

    /// After a device change: reconnect with the device's channels and start again.
    public func restart() {
        engine.stop()
        connect()
        try? engine.start()
    }

    /// Plays to a device (nil = the Mac's default output).
    public func setOutput(_ device: AudioDeviceID?) throws {
        engine.stop()
        let id = device ?? AudioDevices.defaultOutput() ?? 0
        if id != 0 { try engine.outputNode.auAudioUnit.setDeviceID(id) }
        connect()
        try engine.start()
    }

    public var outputDevice: AudioDeviceID { engine.outputNode.auAudioUnit.deviceID }

    private func connect() {
        if let s = source {
            engine.disconnectNodeOutput(s)
            engine.detach(s)
        }
        let hw = engine.outputNode.outputFormat(forBus: 0)
        let ch = max(2, min(8, Int(hw.channelCount)))
        outputChannels = ch
        // The mix keeps the rate it started with (tracks are decoded at it); the engine converts
        // to a device that runs at another.
        let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | AudioChannelLayoutTag(ch))!
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, interleaved: false, channelLayout: layout)
        let node = AVAudioSourceNode(format: fmt) { [unowned self] _, ts, frames, abl in
            if ts.pointee.mFlags.contains(.hostTimeValid) {
                self.clockSample.value = self.sampleTime.value
                self.clockHost.value = Int64(bitPattern: ts.pointee.mHostTime)
            }
            self.render(Int(frames), UnsafeMutableAudioBufferListPointer(abl))
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.outputNode, format: fmt)
        source = node
        if let rec = recorder { rec.attach(to: node) }
    }

    // MARK: Automation

    /// Moves controls over time; replaces any lanes already on those controls.
    public func automate(_ new: [Control: Lane]) {
        automationLock.lock { for (k, v) in new { lanes[k] = v } }
    }

    /// The person touched a control: it stops following the automation.
    public func takeOver(_ c: Control) {
        automationLock.lock { _ = lanes.removeValue(forKey: c) }
    }

    public func clearAutomation(deck: Int? = nil) {
        automationLock.lock {
            if let deck { lanes = lanes.filter { $0.key.deck != deck && $0.key != .crossfader } } else { lanes.removeAll() }
        }
    }

    public var isAutomating: Bool { automationLock.lock { !lanes.isEmpty } }

    private func atomic(_ c: Control) -> AtomicDouble {
        switch c {
        case let .volume(d): channels[d].volume
        case let .low(d): channels[d].low
        case let .mid(d): channels[d].mid
        case let .high(d): channels[d].high
        case let .filter(d): channels[d].filter
        case let .echo(d): channels[d].echoSend
        case let .stem(d, s): channels[d].stems[s.rawValue]
        case .crossfader: crossfader
        }
    }

    /// Writes the lanes' values into the controls (so the interface follows them) and drops
    /// finished lanes.
    private func runAutomation(at t: Int64) {
        _ = automationLock.tryLock {
            guard !lanes.isEmpty else { return }
            var finished: [Control] = []
            for (c, lane) in lanes {
                if let v = lane.value(at: t), t >= lane.points.first!.t { atomic(c).value = v }
                if t > lane.end { finished.append(c) }
            }
            for c in finished { lanes.removeValue(forKey: c) }
            if !finished.isEmpty { automationVersion.add(1) }
        }
    }

    // MARK: Recording

    public enum RecordingFormat: String, CaseIterable, Sendable { case wav, flac, aac }

    /// Records the master output to a file (DJ-8).
    public func startRecording(to url: URL, format: RecordingFormat) throws {
        let rec = try Recorder(url: url, format: format, sampleRate: sampleRate, paused: frozen)
        recorder = rec
        if let s = source { rec.attach(to: s) }
    }

    public func stopRecording() {
        recorder?.detach()
        recorder = nil
    }

    public var isRecording: Bool { recorder != nil }

    // MARK: Rendering (audio thread)

    private func xfaderGains() -> (Float, Float) {
        let x = Float(crossfader.value.clamped(-1, 1))
        if crossfaderCurve.value == 1 {
            return (x >= 0.95 ? 0 : 1, x <= -0.95 ? 0 : 1)
        }
        let a: Float = x <= 0 ? 1 : cos(x * .pi / 2)
        let b: Float = x >= 0 ? 1 : cos(-x * .pi / 2)
        return (a, b)
    }

    private func render(_ frames: Int, _ out: UnsafeMutableAudioBufferListPointer) {
        let started = DispatchTime.now().uptimeNanoseconds
        var done = 0
        while done < frames {
            let m = min(maxBlock, frames - done)
            if paused.value != 0 && pauseGain == 0 {
                // Paused: silence, and the clock stands still.
                if frozen.value == 0 { frozen.value = 1 }
                for buf in out {
                    buf.mData?.assumingMemoryBound(to: Float.self).advanced(by: done).update(repeating: 0, count: frames - done)
                }
                break
            }
            if frozen.value != 0 { frozen.value = 0 }
            renderBlock(m, out, offset: done)
            fadeForPause(m, out, offset: done)
            done += m
        }
        let took = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9
        let budget = Double(frames) / sampleRate
        load.value = load.value * 0.95 + (took / budget) * 0.05
        if took > budget * 0.9 { dropouts.add(1) }
    }

    private func renderBlock(_ m: Int, _ out: UnsafeMutableAudioBufferListPointer, offset: Int) {
        let now = sampleTime.value
        runAutomation(at: now)
        mL.update(repeating: 0, count: m); mR.update(repeating: 0, count: m)
        cL.update(repeating: 0, count: m); cR.update(repeating: 0, count: m)
        let (xa, xb) = xfaderGains()
        var anyCue = false
        for i in 0..<decks.count {
            let ch = channels[i]
            let l = deckL[i], r = deckR[i]
            // A deck with nothing on it adds nothing (decks C and D are often empty), unless an
            // effect's tail is still ringing.
            if decks[i].duration.value == 0 && ch.echoSend.value == 0 && !effects[i].active && !effects2[i].active {
                lastFader[i] = 0
                ch.peak.value *= 0.9
                continue
            }
            let before = decks[i].position.value
            // With the effects on one stem, it comes out on its own (sl, sr) and goes through
            // the channel beside the rest until the effects; then they're added back together.
            let sl = sideL[i], sr = sideR[i]
            let split = decks[i].render(now: now, l: l, r: r, n: m, stems: ch.stemLevels, split: Int(ch.fxTarget.value), sl: sl, sr: sr)
            if ch.metronome.value != 0 || clicks[i].env > 0.001 { click(i, l, r, m, from: before) }
            tones[i].update(low: ch.low.value, mid: ch.mid.value, high: ch.high.value, filter: ch.filter.value, sampleRate: sampleRate)
            tones[i].process(l, r, m)
            if split {
                sideTones[i].update(low: ch.low.value, mid: ch.mid.value, high: ch.high.value, filter: ch.filter.value, sampleRate: sampleRate)
                sideTones[i].process(sl, sr, m)
            }
            // Trim and levelling.
            let trim = Float(pow(10, (ch.trim.value + ch.trackGain.value) / 20))
            if split { ramp(sl, sr, m, from: lastTrim[i], to: trim) }
            ramp(l, r, m, from: lastTrim[i], to: trim)
            lastTrim[i] = trim
            if ch.cue.value != 0 {
                anyCue = true
                for k in 0..<m { cL[k] += l[k]; cR[k] += r[k] }
                if split { for k in 0..<m { cL[k] += sl[k]; cR[k] += sr[k] } }
            }
            // Fader (a gentle curve) and crossfader.
            let v = Float(ch.volume.value.clamped(0, 1))
            let side = ch.crossfaderSide.value
            let xf: Float = side == 0 ? xa : (side == 1 ? xb : 1)
            let fader = v * v * (3 - 2 * v) * xf
            if split { ramp(sl, sr, m, from: lastFader[i], to: fader) }
            ramp(l, r, m, from: lastFader[i], to: fader)
            lastFader[i] = fader
            // The beat effects, after the fader: an echo or reverb rings on when it comes down.
            // On a stem, they play on it alone.
            let fl = split ? sl : l, fr = split ? sr : r
            if ch.fxOn.value != 0 || effects[i].active || ch.fx2On.value != 0 || effects2[i].active {
                let beatLen = ch.fxBeatLength.value > 0 ? ch.fxBeatLength.value : 0.5
                let rate = max(0.25, decks[i].rate.value)
                let moving = decks[i].isPlaying.value != 0 && decks[i].position.value != before
                let phase: Double? = moving ? (before - ch.fxBarStart.value) / beatLen : nil
                if ch.fxOn.value != 0 || effects[i].active {
                    effects[i].process(fl, fr, m, kind: FXKind(rawValue: Int(ch.fxKind.value)) ?? .echo, on: ch.fxOn.value != 0,
                                       depth: ch.fxDepth.value, beats: ch.fxBeats.value, beat: beatLen / rate, phase: phase)
                }
                if ch.fx2On.value != 0 || effects2[i].active {
                    effects2[i].process(fl, fr, m, kind: FXKind(rawValue: Int(ch.fx2Kind.value)) ?? .reverb, on: ch.fx2On.value != 0,
                                        depth: ch.fx2Depth.value, beats: ch.fx2Beats.value, beat: beatLen / rate, phase: phase)
                }
            }
            if split { for k in 0..<m { l[k] += sl[k]; r[k] += sr[k] } }
            var pk: Float = 0
            for k in 0..<m {
                mL[k] += l[k]; mR[k] += r[k]
                pk = max(pk, abs(l[k]), abs(r[k]))
            }
            ch.peak.value = max(Double(pk), ch.peak.value * 0.9)
            let send = Float(ch.echoSend.value)
            echoes[i].process(inL: l, inR: r, send: send, delayFrames: Int(ch.echoDelay.value * sampleRate),
                              feedback: Float(ch.echoFeedback.value.clamped(0, 0.9)), outL: mL, outR: mR, m)
        }
        // The sampler, and a preview, then the master level and limiter.
        sampler.render(now: now, l: mL, r: mR, n: m)
        if previewPosition.value >= 0 { renderPreview(m, &anyCue) }
        let mg = Float(master.value.clamped(0, 1.2))
        ramp(mL, mR, m, from: lastMaster, to: mg)
        lastMaster = mg
        let hard = limiter.process(mL, mR, m) < 0.7
        var pk: Float = 0
        for k in 0..<m { pk = max(pk, abs(mL[k]), abs(mR[k])) }
        masterPeak.value = max(Double(pk), masterPeak.value * 0.9)
        if hard { clipped.value = 1 }
        // Out: master on 1–2, headphones on 3–4.
        for (c, buf) in out.enumerated() {
            guard let d = buf.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let dst = d + offset
            switch c {
            case 0: dst.update(from: mL, count: m)
            case 1: dst.update(from: mR, count: m)
            case 2, 3:
                let src = c == 2 ? cL : cR, mas = c == 2 ? mL : mR
                let mix = Float(cueMix.value.clamped(0, 1)), hp = Float(headphones.value.clamped(0, 1.2))
                let cueAmt: Float = anyCue ? 1 - mix : 0
                let masAmt: Float = anyCue ? mix : 1
                for k in 0..<m { dst[k] = (src[k] * cueAmt + mas[k] * masAmt) * hp }
            default: dst.update(repeating: 0, count: m)
            }
        }
        sampleTime.add(Int64(m))
    }

    // MARK: Preview

    /// Plays a rendered preview (nil stops it): on the headphones when there are any and
    /// `toHeadphones`, otherwise on the master.
    public func playPreview(_ a: TrackAudio?, toHeadphones: Bool = true) {
        var old: TrackAudio?
        previewLock.lock {
            old = previewAudio
            previewAudio = a
            previewPos = 0
            previewToCue = toHeadphones && hasCueOutput
        }
        previewPosition.value = a == nil ? -1 : 0
        old = nil // released here, not on the audio thread
        _ = old
    }

    private func renderPreview(_ m: Int, _ anyCue: inout Bool) {
        var cue = false
        let playing: Bool = previewLock.tryLock {
            guard let a = previewAudio else { return false }
            let n = min(m, a.frames - previewPos)
            guard n > 0 else { return false }
            let dl = previewToCue ? cL : mL, dr = previewToCue ? cR : mR
            // A short fade in and out at its ends.
            for k in 0..<n {
                let i = previewPos + k
                let g = Float(min(1, Double(min(i, a.frames - i)) / (0.02 * sampleRate)))
                dl[k] += a.left[i] * g
                dr[k] += a.right[i] * g
            }
            previewPos += n
            cue = previewToCue
            previewPosition.value = Double(previewPos) / sampleRate
            return true
        } ?? true
        if cue { anyCue = true }
        if !playing { previewPosition.value = -1 }
    }

    /// Adds the metronome's clicks: a short tone on each beat the playhead crosses in this
    /// block, an octave and a half up on the bar.
    private func click(_ i: Int, _ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ m: Int, from before: Double) {
        let ch = channels[i]
        let beatLen = ch.fxBeatLength.value > 0 ? ch.fxBeatLength.value : 0.5
        let after = decks[i].position.value
        if ch.metronome.value != 0, decks[i].isPlaying.value != 0, after > before, after - before < 0.5 {
            let b0 = (before - ch.fxBarStart.value) / beatLen, b1 = (after - ch.fxBarStart.value) / beatLen
            let next = b0.rounded(.up)
            if next < b1 || b0 == next {
                // Where in the block the beat falls.
                let at = Int(((next - b0) / max(1e-9, b1 - b0)) * Double(m))
                let bar = Int(next) % 4 == 0
                clicks[i] = (0, 0, bar ? 1600 : 1000)
                renderClick(i, l + min(at, m), r + min(at, m), m - min(at, m), start: true)
                return
            }
        }
        renderClick(i, l, r, m, start: false)
    }

    private func renderClick(_ i: Int, _ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int, start: Bool) {
        var c = clicks[i]
        if start { c.env = 0.35 }
        guard c.env > 0.001 else { return }
        let decay = Float(exp(-1 / (0.012 * sampleRate)))
        let step = 2 * Double.pi * c.freq / sampleRate
        for k in 0..<n {
            let v = Float(sin(c.phase)) * c.env
            l[k] += v; r[k] += v
            c.phase += step
            c.env *= decay
        }
        clicks[i] = c
    }

    /// Renders `frames` of the master (left, right) without an audio device, for tests.
    func renderForTesting(_ frames: Int) -> (left: [Float], right: [Float]) {
        let abl = AudioBufferList.allocate(maximumBuffers: 2)
        defer { for b in abl { b.mData?.deallocate() }; free(abl.unsafeMutablePointer) }
        for i in 0..<2 {
            let p = UnsafeMutablePointer<Float>.allocate(capacity: frames)
            p.initialize(repeating: 0, count: frames)
            abl[i] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: p)
        }
        render(frames, abl)
        let l = abl[0].mData!.assumingMemoryBound(to: Float.self), r = abl[1].mData!.assumingMemoryBound(to: Float.self)
        return (Array(UnsafeBufferPointer(start: l, count: frames)), Array(UnsafeBufferPointer(start: r, count: frames)))
    }

    /// Fades every output in or out as the mix pauses or plays again (25 ms, no click).
    private func fadeForPause(_ m: Int, _ out: UnsafeMutableAudioBufferListPointer, offset: Int) {
        let target: Float = paused.value != 0 ? 0 : 1
        if pauseGain == target && target == 1 { return }
        let step = Float(1 / (0.025 * sampleRate)) * (target > pauseGain ? 1 : -1)
        var end = pauseGain
        for buf in out {
            guard let d = buf.mData?.assumingMemoryBound(to: Float.self) else { continue }
            var g = pauseGain
            for k in offset..<(offset + m) {
                g = step > 0 ? min(target, g + step) : max(target, g + step)
                d[k] *= g
            }
            end = g
        }
        pauseGain = end
    }

    private func ramp(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int, from a: Float, to b: Float) {
        if a == b {
            if b == 1 { return }
            for k in 0..<n { l[k] *= b; r[k] *= b }
            return
        }
        let step = (b - a) / Float(n)
        var g = a
        for k in 0..<n { g += step; l[k] *= g; r[k] *= g }
    }

    // MARK: Time

    /// Engine time `seconds` from now.
    /// The engine's time now, in frames, between callbacks (from the host clock).
    public func engineTimeNow() -> Double {
        let h = clockHost.value, s = clockSample.value
        guard h > 0, frozen.value == 0 else { return Double(sampleTime.value) }
        let ticks = Int64(bitPattern: mach_absolute_time()) - h
        let seconds = Double(ticks) * Self.tickSeconds
        return Double(s) + min(0.25, max(0, seconds)) * sampleRate
    }

    private static let tickSeconds: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return Double(tb.numer) / Double(tb.denom) / 1e9
    }()

    public func sample(after seconds: Double) -> Int64 { sampleTime.value + Int64(seconds * sampleRate) }

    /// How far ahead the output is (device latency and buffer), in seconds.
    public var outputLatency: Double {
        engine.outputNode.presentationLatency
    }
}

/// Writes the master (the first two channels) to a file from a tap, off the audio thread.
final class Recorder: @unchecked Sendable {
    let file: AVAudioFile
    weak var node: AVAudioNode?
    /// The engine's `frozen`: the silence while the mix is paused is left out of the recording.
    let paused: AtomicInt

    init(url: URL, format: MixEngine.RecordingFormat, sampleRate: Double, paused: AtomicInt) throws {
        self.paused = paused
        var settings: [String: Any] = [AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2]
        switch format {
        case .wav:
            settings[AVFormatIDKey] = kAudioFormatLinearPCM
            settings[AVLinearPCMBitDepthKey] = 24
            settings[AVLinearPCMIsFloatKey] = false
            settings[AVLinearPCMIsBigEndianKey] = false
        case .flac:
            settings[AVFormatIDKey] = kAudioFormatFLAC
            settings[AVEncoderBitDepthHintKey] = 24
        case .aac:
            settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
            settings[AVEncoderBitRateKey] = 256_000
        }
        file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    func attach(to node: AVAudioNode) {
        self.node = node
        let fmt = node.outputFormat(forBus: 0)
        guard let stereo = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: fmt.sampleRate, channels: 2, interleaved: false) else { return }
        node.installTap(onBus: 0, bufferSize: 4096, format: fmt) { [weak self] buf, _ in
            guard let self, let out = AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: buf.frameLength),
                  let src = buf.floatChannelData, let dst = out.floatChannelData else { return }
            out.frameLength = buf.frameLength
            let n = Int(buf.frameLength)
            if self.paused.value != 0, (0..<Int(buf.format.channelCount)).allSatisfy({ c in (0..<n).allSatisfy { src[c][$0] == 0 } }) { return }
            dst[0].update(from: src[0], count: n)
            dst[1].update(from: src[min(1, Int(buf.format.channelCount) - 1)], count: n)
            try? self.file.write(from: out)
        }
    }

    func detach() { node?.removeTap(onBus: 0) }
}
