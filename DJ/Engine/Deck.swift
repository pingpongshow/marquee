import Foundation

/// One deck: plays a decoded track from memory at a tempo, with key lock, loops, cue points and
/// starts scheduled to the sample (DJ-5, DJ-6). The audio thread renders it; the interface
/// changes it through the methods below, which take its lock briefly.
public final class Deck: @unchecked Sendable {
    public let index: Int
    let lock = RenderLock()
    let sampleRate: Double

    // Guarded by `lock`.
    private(set) var audio: TrackAudio?
    private var pos: Double = 0
    private var playing = false
    private var rateValue: Double = 1
    private var keyLockOn = true
    /// Semitones up (+) or down (−) the track plays, for harmonic mixing (needs the time-pitch unit).
    private var keyShiftValue = 0
    private var loopRange: (start: Double, end: Double)?
    private var startAt: Int64?
    private var stopAt: Int64?
    private var fadeIn = 0
    private var fadeOut = 0
    private var stretchNeedsReset = true
    /// Whether the last block went through the stretcher (key lock with the tempo changed).
    private var stretching = false
    private let stretcher: Stretcher
    /// Apple's time-pitch unit for key lock (nil if it couldn't be set up, or failed: then the
    /// stretcher above is used).
    private var timePitch: TimePitch?
    /// The same with two stereo pairs, for when one stem is read out on its own (`StemMix.split`).
    private var timePitch4: TimePitch?
    /// Whether the last block went through `timePitch4`.
    private var usedSplitUnit = false
    private let fade = 256
    /// Slip mode: while a loop or scratching holds the playhead, the track carries on silently
    /// underneath at `slipPos`, and the deck goes back to it when they're let go.
    private var slipOn = false
    private var slipPos: Double = 0
    private var slipping = false
    /// Whether the track was playing when scratching began (it carries on underneath only then).
    private var slipPlaying = false
    /// Scratching (a jog wheel's top held): the platter moves `scratchTarget` and the playhead
    /// follows it, forwards or backwards, at the speed the hand moves it.
    private var scratching = false
    private var scratchTarget: Double = 0
    private var scratchSpeed: Double = 0
    /// The track's stems, if it has been separated (DJ-10), and how they're mixed.
    private var stemAudio: StemAudio?
    let mix: StemMix

    // Read by the interface without the lock.
    public let position = AtomicDouble(0)      // seconds, of what's heard
    public let isPlaying = AtomicInt(0)
    public let rate = AtomicDouble(1)
    public let duration = AtomicDouble(0)
    /// Set when the track ran to its end (the interface clears it).
    public let ended = AtomicInt(0)
    /// The engine time `position` was true at (the end of the last block rendered).
    public let stamp = AtomicInt(0)
    // What the interface reads often, kept outside the lock: the audio thread skips a block it
    // can't lock, so every read through the lock risks a gap in the sound.
    private let loopStart = AtomicDouble(0), loopEnd = AtomicDouble(0)   // seconds; end 0 = no loop
    private let keyLockFlag = AtomicInt(1)
    /// The key shift in semitones (see `setKeyShift`).
    public let keyShift = AtomicInt(0)
    private let startAtValue = AtomicInt(-1)                               // -1 = none
    /// 1 when the track on the deck has its stems.
    public let hasStems = AtomicInt(0)
    /// Slip mode on (1), and where the track is underneath while a loop or scratching holds it
    /// (seconds; -1 when it isn't held).
    public let slip = AtomicInt(0)
    public let slipPosition = AtomicDouble(-1)

    init(index: Int, sampleRate: Double) {
        self.index = index
        self.sampleRate = sampleRate
        stretcher = Stretcher(sampleRate: sampleRate)
        timePitch = TimePitch(sampleRate: sampleRate)
        timePitch4 = TimePitch(sampleRate: sampleRate, channels: 4)
        mix = StemMix(sampleRate: sampleRate)
    }

    // MARK: Interface

    public var track: TrackAudio? { lock.lock { audio } }

    /// Puts a track on the deck, stopped, at `at` seconds.
    public func load(_ a: TrackAudio?, at seconds: Double = 0) {
        var old: TrackAudio?
        var oldStems: StemAudio?
        lock.lock {
            old = audio
            oldStems = stemAudio
            audio = a
            stemAudio = nil
            mix.attach(nil)
            playing = false
            startAt = nil
            stopAt = nil
            loopRange = nil
            pos = seconds * sampleRate
            slipPos = pos
            slipping = false
            stretchNeedsReset = true
        }
        loopEnd.value = 0
        slipPosition.value = -1
        startAtValue.value = -1
        old = nil // released here, not on the audio thread
        oldStems = nil
        _ = (old, oldStems)
        hasStems.value = 0
        position.value = seconds
        isPlaying.value = 0
        duration.value = a?.duration ?? 0
        ended.value = 0
    }

    /// Gives the track on the deck its stems (or takes them away with nil). Only if `a` is still
    /// the track on the deck and the stems are as long as it; returns whether they were given.
    @discardableResult
    public func setStems(_ s: StemAudio?, for a: TrackAudio) -> Bool {
        var old: StemAudio?
        let done: Bool = lock.lock {
            guard audio === a, s == nil || s!.frames == a.frames else { return false }
            old = stemAudio
            stemAudio = s
            mix.attach(s)
            return true
        }
        if done { hasStems.value = s == nil ? 0 : 1 }
        old = nil // released here, not on the audio thread
        _ = old
        return done
    }

    public var stems: StemAudio? { lock.lock { stemAudio } }

    public func play() {
        lock.lock {
            guard audio != nil, !playing || fadeOut > 0 else { return }
            playing = true
            fadeOut = 0
            fadeIn = fade
            stretchNeedsReset = true
        }
        isPlaying.value = 1
    }

    public func pause() {
        lock.lock {
            if playing { fadeOut = fade }
            startAt = nil
        }
        startAtValue.value = -1
    }

    public func togglePlay() { isPlaying.value != 0 ? pause() : play() }

    public func seek(_ seconds: Double) {
        lock.lock {
            pos = max(0, seconds * sampleRate)
            if !slipping { slipPos = pos }
            if playing { fadeIn = fade }
            stretchNeedsReset = true
        }
        position.value = max(0, seconds)
    }

    /// Moves the playhead by a small amount (nudging into phase) without a declick.
    public func shift(_ seconds: Double) {
        lock.lock {
            let before = pos
            pos = max(0, pos + seconds * sampleRate)
            if let tp = timePitch, stretching, !stretchNeedsReset {
                tp.shift(pos - before)
            } else {
                stretcher.reset(at: pos)
                stretchNeedsReset = false
            }
        }
    }

    public func setRate(_ r: Double) {
        let v = r.clamped(0.5, 2)
        lock.lock { rateValue = v }
        rate.value = v
    }

    public func setKeyLock(_ on: Bool) {
        lock.lock {
            if keyLockOn != on { stretchNeedsReset = true }
            keyLockOn = on
        }
        keyLockFlag.value = on ? 1 : 0
    }

    public var keyLock: Bool { keyLockFlag.value != 0 }

    /// Plays the track `semitones` higher (+) or lower (−) without changing its tempo, so its
    /// key mixes with another's (−6…6).
    public func setKeyShift(_ semitones: Int) {
        let v = max(-6, min(6, semitones))
        lock.lock { keyShiftValue = v }
        keyShift.value = Int64(v)
    }

    /// A loop between two times (seconds); nil ends it.
    public func setLoop(_ range: ClosedRange<Double>?) {
        lock.lock {
            if let range, range.upperBound - range.lowerBound > 0.01 {
                loopRange = (range.lowerBound * sampleRate, range.upperBound * sampleRate)
                if slipOn && !slipping { slipping = true; slipPos = pos }
            } else {
                loopRange = nil
                if slipping && !scratching { slipBack() }
            }
        }
        if let range, range.upperBound - range.lowerBound > 0.01 {
            loopStart.value = range.lowerBound
            loopEnd.value = range.upperBound
        } else {
            loopEnd.value = 0
        }
    }

    public var loop: ClosedRange<Double>? {
        let e = loopEnd.value
        return e > 0 ? loopStart.value...e : nil
    }

    /// Starts playing at an engine sample time, from `seconds` (beat-exact transitions).
    public func schedulePlay(atSample t: Int64, from seconds: Double) {
        lock.lock {
            guard audio != nil else { return }
            pos = seconds * sampleRate
            startAt = t
            stretchNeedsReset = true
        }
        startAtValue.value = t
        position.value = seconds
    }

    public func scheduleStop(atSample t: Int64) { lock.lock { stopAt = t } }

    public func cancelSchedule() {
        lock.lock { startAt = nil; stopAt = nil }
        startAtValue.value = -1
    }

    public var scheduledStart: Int64? {
        let v = startAtValue.value
        return v >= 0 ? v : nil
    }

    /// Starts (touching the platter) or ends scratching. Touched while playing, the record
    /// stops under the hand; let go, it plays on from where it is.
    public func scratch(_ on: Bool) {
        lock.lock {
            guard on != scratching, audio != nil || !on else { return }
            if on {
                scratchTarget = pos
                scratchSpeed = playing && fadeOut == 0 ? rateValue : 0
                if slipOn && !slipping { slipping = true; slipPos = pos }
                slipPlaying = playing && fadeOut == 0
            }
            scratching = on
            stretchNeedsReset = true
            if !on && slipping && loopRange == nil { slipBack() }
        }
    }

    /// Moves the platter by `seconds` of the record (the jog wheel turned while held).
    public func scratchMove(_ seconds: Double) {
        lock.lock { if scratching { scratchTarget += seconds * sampleRate } }
    }

    public var isScratching: Bool { lock.lock { scratching } }

    /// Slip mode on or off (see `slipOn`). Off while held: the deck stays where it is.
    public func setSlip(_ on: Bool) {
        lock.lock {
            slipOn = on
            if !on { slipping = false; slipPos = pos }
        }
        slip.value = on ? 1 : 0
        if !on { slipPosition.value = -1 }
    }

    /// Back to where the track is underneath (under the lock).
    private func slipBack() {
        slipping = false
        pos = max(0, slipPos)
        if playing { fadeIn = fade }
        stretchNeedsReset = true
        slipPosition.value = -1
    }

    /// Loops one stem on its own between two times (seconds) while the rest plays on; nil lets
    /// it go (DJ-10).
    public func setStemLoop(_ s: Stem, _ range: ClosedRange<Double>?) {
        lock.lock { mix.setLoop(s, range.map { ($0.lowerBound * sampleRate, $0.upperBound * sampleRate) }) }
    }

    public func stemLoop(_ s: Stem) -> ClosedRange<Double>? {
        lock.lock { mix.loop(s).map { ($0.start / sampleRate)...($0.end / sampleRate) } }
    }

    // MARK: Rendering (audio thread)

    private func wrap(_ p: Double) -> Double {
        guard let lp = loopRange, p >= lp.end else { return p }
        let len = lp.end - lp.start
        return len > 0 ? lp.start + (p - lp.start).truncatingRemainder(dividingBy: len) : p
    }

    /// Renders `n` frames starting at engine time `now` into l/r (overwrites). Silent when the
    /// interface holds the lock.
    ///
    /// With `split` a stem (and stems for the track), that stem goes into sl/sr on its own and
    /// the rest into l/r; returns whether it did (otherwise sl/sr are left alone).
    @discardableResult
    func render(now: Int64, l: UnsafeMutablePointer<Float>, r: UnsafeMutablePointer<Float>, n: Int,
                stems levels: SIMD4<Float> = SIMD4(repeating: 1), split: Int = -1,
                sl: UnsafeMutablePointer<Float>? = nil, sr: UnsafeMutablePointer<Float>? = nil) -> Bool {
        // The interface holds the lock only for a few instructions, so try again for a moment
        // (a few microseconds at most) before giving up on the block: a skipped block is a gap.
        for _ in 0..<2000 {
            let done: Bool? = lock.tryLock {
                mix.setTarget(levels)
                let want = sl != nil && sr != nil && stemAudio != nil ? split : -1
                if want != mix.split { mix.setSplit(want) }
                if let sl, let sr, mix.split >= 0 {
                    sl.update(repeating: 0, count: n)
                    sr.update(repeating: 0, count: n)
                    renderLocked(now: now, l: l, r: r, sl: sl, sr: sr, n: n)
                    return true
                }
                renderLocked(now: now, l: l, r: r, sl: nil, sr: nil, n: n)
                return false
            }
            if let done { return done }
        }
        l.update(repeating: 0, count: n)
        r.update(repeating: 0, count: n)
        return false
    }

    private func renderLocked(now: Int64, l: UnsafeMutablePointer<Float>, r: UnsafeMutablePointer<Float>,
                              sl: UnsafeMutablePointer<Float>?, sr: UnsafeMutablePointer<Float>?, n: Int) {
        l.update(repeating: 0, count: n)
        r.update(repeating: 0, count: n)
        guard let a = audio else { return }
        if scratching {
            // Scratching reads the whole mix (a stem's effect waits until it's let go).
            renderScratch(a, l: l, r: r, n: n)
            if slipping && slipPlaying { slipPos += Double(n) * rateValue; slipPosition.value = slipPos / sampleRate }
            position.value = pos / sampleRate
            stamp.value = now + Int64(n)
            return
        }
        var from = 0
        if let s = startAt, !playing {
            let off = Int(s - now)
            if off >= n { return }
            from = max(0, off)
            playing = true
            fadeIn = 0 // a scheduled start lands on its beat: no declick ramp
            startAt = nil
            startAtValue.value = -1
            stretchNeedsReset = true
            isPlaying.value = 1
        }
        guard playing else { return }
        var count = n - from
        var stopAfter: Int? = nil
        if let s = stopAt {
            let off = Int(s - now)
            if off < n { stopAfter = max(0, off) }
        }
        if let st = stopAfter, st < from + count { count = max(0, st - from) }
        let ol = l + from, or = r + from
        let split = sl != nil && sr != nil && mix.split >= 0
        let osl = split ? sl! + from : nil, osr = split ? sr! + from : nil
        // Key lock stretches only when the tempo is really changed: within about a quarter of a
        // percent (a pitch change of some 4 cents, which nobody hears) the track plays untouched,
        // with no stretching artefacts at all. A little hysteresis keeps it from flipping, and a
        // switch while playing gets a short declick.
        let off = abs(rateValue - 1)
        // A key shift always goes through the time-pitch unit (the fallback stretcher can't).
        let shifting = keyShiftValue != 0 && timePitch != nil
        let stretch = shifting || keyLockOn && (stretching ? off > 0.0015 : off > 0.0025)
        if stretch != stretching {
            stretching = stretch
            if from == 0 && fadeIn == 0 && fadeOut == 0 { fadeIn = 128 }
        }
        // A stem read out on its own goes through the four-channel unit; switching units starts
        // the new one afresh, with a short declick.
        let useSplit = split && timePitch4 != nil
        if stretch && useSplit != usedSplitUnit {
            usedSplitUnit = useSplit
            stretchNeedsReset = true
            if from == 0 && fadeIn == 0 && fadeOut == 0 { fadeIn = 128 }
        }
        if stretch, let tp = useSplit ? timePitch4 : timePitch {
            // The key shift, plus the pitch a record would have at this tempo when key lock is off.
            tp.setPitch(Float(keyShiftValue * 100) + (keyLockOn ? 0 : Float(1200 * log2(rateValue))))
            if stretchNeedsReset { tp.reset(a, mix: mix, at: pos, rate: rateValue, loop: loopRange); stretchNeedsReset = false }
            if !tp.render(a, mix: mix, rate: rateValue, loop: loopRange, l: ol, r: or, sl: osl, sr: osr, count: count) {
                // Fall back to the stretcher from the next block.
                if useSplit { timePitch4 = nil } else { timePitch = nil }
                stretchNeedsReset = true
            }
            pos = wrap(pos + Double(count) * rateValue)
        } else if stretch {
            if stretchNeedsReset { stretcher.reset(at: pos); stretchNeedsReset = false }
            // The stretcher reads the whole mix (no stem on its own).
            stretcher.render(a, mix: mix, rate: rateValue, l: ol, r: or, count: count, wrap: wrap)
            // The playhead moves on at the rate; the stretcher reads a little ahead of it.
            pos = wrap(pos + Double(count) * rateValue)
        } else {
            stretchNeedsReset = true
            let frames = a.frames
            for i in 0..<count {
                let p = pos
                // Before the track starts (a start lined up on a bar before its first sample):
                // silence until it does.
                if p < 0 {
                    if mix.on { mix.advance() }
                    pos = wrap(p + rateValue)
                    continue
                }
                let k = Int(p)
                if k >= frames - 1 { break }
                let f = Float(p - Double(k))
                // Cubic (Catmull-Rom) interpolation.
                let k0 = max(0, k - 1), k2 = min(frames - 1, k + 1), k3 = min(frames - 1, k + 2)
                if let osl, let osr {
                    let s0 = mix.read4(a, k0), s1 = mix.read4(a, k), s2 = mix.read4(a, k2), s3 = mix.read4(a, k3)
                    ol[i] = cubic(s0.0, s1.0, s2.0, s3.0, f)
                    or[i] = cubic(s0.1, s1.1, s2.1, s3.1, f)
                    osl[i] = cubic(s0.2, s1.2, s2.2, s3.2, f)
                    osr[i] = cubic(s0.3, s1.3, s2.3, s3.3, f)
                    mix.advance()
                } else if mix.on {
                    let s0 = mix.read(a, k0), s1 = mix.read(a, k), s2 = mix.read(a, k2), s3 = mix.read(a, k3)
                    ol[i] = cubic(s0.0, s1.0, s2.0, s3.0, f)
                    or[i] = cubic(s0.1, s1.1, s2.1, s3.1, f)
                    mix.advance()
                } else {
                    ol[i] = cubic(a.left[k0], a.left[k], a.left[k2], a.left[k3], f)
                    or[i] = cubic(a.right[k0], a.right[k], a.right[k2], a.right[k3], f)
                }
                pos = wrap(p + rateValue)
            }
        }
        // Declick ramps.
        if fadeIn > 0 {
            for i in 0..<count where fadeIn > 0 {
                let g = 1 - Float(fadeIn) / Float(fade)
                ol[i] *= g; or[i] *= g
                if let osl, let osr { osl[i] *= g; osr[i] *= g }
                fadeIn -= 1
            }
        }
        if fadeOut > 0 {
            for i in 0..<count {
                if fadeOut > 0 {
                    let g = Float(fadeOut) / Float(fade)
                    ol[i] *= g; or[i] *= g
                    if let osl, let osr { osl[i] *= g; osr[i] *= g }
                    fadeOut -= 1
                } else {
                    ol[i] = 0; or[i] = 0
                    if let osl, let osr { osl[i] = 0; osr[i] = 0 }
                }
            }
            if fadeOut == 0 { playing = false; isPlaying.value = 0 }
        }
        if slipping {
            slipPos += Double(count) * rateValue
            slipPosition.value = slipPos / sampleRate
        } else {
            slipPos = pos
        }
        if let st = stopAfter, st < n {
            // A scheduled stop: a short fade before it.
            let start = max(from, st - 64)
            for i in start..<st {
                let g = Float(st - i) / 64
                l[i] *= g; r[i] *= g
                if let sl, let sr, split { sl[i] *= g; sr[i] *= g }
            }
            playing = false
            stopAt = nil
            isPlaying.value = 0
        }
        if pos >= Double(a.frames) {
            playing = false
            isPlaying.value = 0
            ended.value = 1
            pos = Double(a.frames)
        }
        position.value = pos / sampleRate
        stamp.value = now + Int64(n)
    }
}

extension Deck {
    /// The playhead chases the platter: its speed eases (over about 5 ms) towards what closes
    /// the gap in about 15 ms, so a hand's movement becomes a smooth forwards-and-back.
    fileprivate func renderScratch(_ a: TrackAudio, l: UnsafeMutablePointer<Float>, r: UnsafeMutablePointer<Float>, n: Int) {
        let follow = 1 / (0.015 * sampleRate), ease = 1 / (0.005 * sampleRate)
        let last = Double(a.frames - 2)
        for i in 0..<n {
            let want = max(-8, min(8, (scratchTarget - pos) * follow))
            scratchSpeed += (want - scratchSpeed) * ease
            pos = max(0, min(last, pos + scratchSpeed))
            let k = Int(pos)
            let f = Float(pos - Double(k))
            let k0 = max(0, k - 1), k2 = min(a.frames - 1, k + 1), k3 = min(a.frames - 1, k + 2)
            let s0 = mix.read(a, k0), s1 = mix.read(a, k), s2 = mix.read(a, k2), s3 = mix.read(a, k3)
            l[i] = cubic(s0.0, s1.0, s2.0, s3.0, f)
            r[i] = cubic(s0.1, s1.1, s2.1, s3.1, f)
            mix.advance()
        }
    }
}

@inline(__always) private func cubic(_ y0: Float, _ y1: Float, _ y2: Float, _ y3: Float, _ t: Float) -> Float {
    let a = -0.5 * y0 + 1.5 * y1 - 1.5 * y2 + 0.5 * y3
    let b = y0 - 2.5 * y1 + 2 * y2 - 0.5 * y3
    let c = -0.5 * y0 + 0.5 * y2
    return ((a * t + b) * t + c) * t + y1
}
