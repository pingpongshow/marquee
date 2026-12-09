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
    private var loopRange: (start: Double, end: Double)?
    private var startAt: Int64?
    private var stopAt: Int64?
    private var fadeIn = 0
    private var fadeOut = 0
    private var stretchNeedsReset = true
    private let stretcher: Stretcher
    private let fade = 256

    // Read by the interface without the lock.
    public let position = AtomicDouble(0)      // seconds, of what's heard
    public let isPlaying = AtomicInt(0)
    public let rate = AtomicDouble(1)
    public let duration = AtomicDouble(0)
    /// Set when the track ran to its end (the interface clears it).
    public let ended = AtomicInt(0)
    /// The engine time `position` was true at (the end of the last block rendered).
    public let stamp = AtomicInt(0)

    init(index: Int, sampleRate: Double) {
        self.index = index
        self.sampleRate = sampleRate
        stretcher = Stretcher(sampleRate: sampleRate)
    }

    // MARK: Interface

    public var track: TrackAudio? { lock.lock { audio } }

    /// Puts a track on the deck, stopped, at `at` seconds.
    public func load(_ a: TrackAudio?, at seconds: Double = 0) {
        var old: TrackAudio?
        lock.lock {
            old = audio
            audio = a
            playing = false
            startAt = nil
            stopAt = nil
            loopRange = nil
            pos = seconds * sampleRate
            stretchNeedsReset = true
        }
        old = nil // released here, not on the audio thread
        _ = old
        position.value = seconds
        isPlaying.value = 0
        duration.value = a?.duration ?? 0
        ended.value = 0
    }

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
    }

    public func togglePlay() { isPlaying.value != 0 ? pause() : play() }

    public func seek(_ seconds: Double) {
        lock.lock {
            pos = max(0, seconds * sampleRate)
            if playing { fadeIn = fade }
            stretchNeedsReset = true
        }
        position.value = max(0, seconds)
    }

    /// Moves the playhead by a small amount (nudging into phase) without a declick.
    public func shift(_ seconds: Double) {
        lock.lock {
            pos = max(0, pos + seconds * sampleRate)
            stretcher.reset(at: pos)
            stretchNeedsReset = false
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
    }

    public var keyLock: Bool { lock.lock { keyLockOn } }

    /// A loop between two times (seconds); nil ends it.
    public func setLoop(_ range: ClosedRange<Double>?) {
        lock.lock {
            if let range, range.upperBound - range.lowerBound > 0.01 {
                loopRange = (range.lowerBound * sampleRate, range.upperBound * sampleRate)
            } else {
                loopRange = nil
            }
        }
    }

    public var loop: ClosedRange<Double>? {
        lock.lock { loopRange.map { ($0.start / sampleRate)...($0.end / sampleRate) } }
    }

    /// Starts playing at an engine sample time, from `seconds` (beat-exact transitions).
    public func schedulePlay(atSample t: Int64, from seconds: Double) {
        lock.lock {
            guard audio != nil else { return }
            pos = seconds * sampleRate
            startAt = t
            stretchNeedsReset = true
        }
        position.value = seconds
    }

    public func scheduleStop(atSample t: Int64) { lock.lock { stopAt = t } }

    public func cancelSchedule() { lock.lock { startAt = nil; stopAt = nil } }

    public var scheduledStart: Int64? { lock.lock { startAt } }

    // MARK: Rendering (audio thread)

    private func wrap(_ p: Double) -> Double {
        guard let lp = loopRange, p >= lp.end else { return p }
        let len = lp.end - lp.start
        return len > 0 ? lp.start + (p - lp.start).truncatingRemainder(dividingBy: len) : p
    }

    /// Renders `n` frames starting at engine time `now` into l/r (overwrites). Silent when the
    /// interface holds the lock.
    func render(now: Int64, l: UnsafeMutablePointer<Float>, r: UnsafeMutablePointer<Float>, n: Int) {
        let done: Bool? = lock.tryLock {
            renderLocked(now: now, l: l, r: r, n: n)
            return true
        }
        if done == nil {
            l.update(repeating: 0, count: n)
            r.update(repeating: 0, count: n)
        }
    }

    private func renderLocked(now: Int64, l: UnsafeMutablePointer<Float>, r: UnsafeMutablePointer<Float>, n: Int) {
        l.update(repeating: 0, count: n)
        r.update(repeating: 0, count: n)
        guard let a = audio else { return }
        var from = 0
        if let s = startAt, !playing {
            let off = Int(s - now)
            if off >= n { return }
            from = max(0, off)
            playing = true
            fadeIn = 0 // a scheduled start lands on its beat: no declick ramp
            startAt = nil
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
        if keyLockOn {
            if stretchNeedsReset { stretcher.reset(at: pos); stretchNeedsReset = false }
            stretcher.render(a, rate: rateValue, l: ol, r: or, count: count, wrap: wrap)
            // The playhead moves on at the rate; the stretcher reads a little ahead of it.
            pos = wrap(pos + Double(count) * rateValue)
        } else {
            stretchNeedsReset = true
            let frames = a.frames
            for i in 0..<count {
                let p = pos
                let k = Int(p)
                if k >= frames - 1 { break }
                let f = Float(p - Double(k))
                // Cubic (Catmull-Rom) interpolation.
                let k0 = max(0, k - 1), k2 = min(frames - 1, k + 1), k3 = min(frames - 1, k + 2)
                ol[i] = cubic(a.left[k0], a.left[k], a.left[k2], a.left[k3], f)
                or[i] = cubic(a.right[k0], a.right[k], a.right[k2], a.right[k3], f)
                pos = wrap(p + rateValue)
            }
        }
        // Declick ramps.
        if fadeIn > 0 {
            for i in 0..<count where fadeIn > 0 {
                let g = 1 - Float(fadeIn) / Float(fade)
                ol[i] *= g; or[i] *= g
                fadeIn -= 1
            }
        }
        if fadeOut > 0 {
            for i in 0..<count {
                if fadeOut > 0 {
                    let g = Float(fadeOut) / Float(fade)
                    ol[i] *= g; or[i] *= g
                    fadeOut -= 1
                } else {
                    ol[i] = 0; or[i] = 0
                }
            }
            if fadeOut == 0 { playing = false; isPlaying.value = 0 }
        }
        if let st = stopAfter, st < n {
            // A scheduled stop: a short fade before it.
            let start = max(from, st - 64)
            for i in start..<st { let g = Float(st - i) / 64; l[i] *= g; r[i] *= g }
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

@inline(__always) private func cubic(_ y0: Float, _ y1: Float, _ y2: Float, _ y3: Float, _ t: Float) -> Float {
    let a = -0.5 * y0 + 1.5 * y1 - 1.5 * y2 + 0.5 * y3
    let b = y0 - 2.5 * y1 + 2 * y2 - 0.5 * y3
    let c = -0.5 * y0 + 0.5 * y2
    return ((a * t + b) * t + c) * t + y1
}
