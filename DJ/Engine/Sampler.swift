import Foundation

/// The sampler (DJ-5): eight pads of short sounds, played over the mix on the master. A pad
/// plays its sound once from the start (pressed again, from the start again), on the next beat
/// when asked to; it can be stopped with a short fade.
public final class Sampler: @unchecked Sendable {
    public static let pads = 8
    let sampleRate: Double
    private let lock = RenderLock()

    // Guarded by `lock`.
    private var sounds: [TrackAudio?] = Array(repeating: nil, count: Sampler.pads)
    private var pos: [Double] = Array(repeating: 0, count: Sampler.pads)
    private var playing: [Bool] = Array(repeating: false, count: Sampler.pads)
    private var startAt: [Int64?] = Array(repeating: nil, count: Sampler.pads)
    /// Frames left of a stop's fade (0: not stopping).
    private var stopping: [Int] = Array(repeating: 0, count: Sampler.pads)
    private let fade: Int

    /// The sampler's level 0…1.
    public let level = AtomicDouble(0.8)
    /// Which pads are playing (or about to): bit `pad`.
    public let active = AtomicInt(0)

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        fade = Int(0.03 * sampleRate)
    }

    /// Puts a sound on a pad (nil empties it).
    public func load(_ a: TrackAudio?, pad: Int) {
        guard (0..<Self.pads).contains(pad) else { return }
        var old: TrackAudio?
        lock.lock {
            old = sounds[pad]
            sounds[pad] = a
            playing[pad] = false
            startAt[pad] = nil
            stopping[pad] = 0
        }
        old = nil // released here, not on the audio thread
        _ = old
        updateActive()
    }

    public func sound(_ pad: Int) -> TrackAudio? { lock.lock { sounds[pad] } }

    /// Plays a pad from the start: now, or at an engine sample time (on a beat).
    public func trigger(_ pad: Int, atSample t: Int64? = nil) {
        guard (0..<Self.pads).contains(pad) else { return }
        lock.lock {
            guard sounds[pad] != nil else { return }
            pos[pad] = 0
            stopping[pad] = 0
            if let t { startAt[pad] = t; playing[pad] = false } else { startAt[pad] = nil; playing[pad] = true }
        }
        updateActive()
    }

    /// Stops a pad with a short fade.
    public func stop(_ pad: Int) {
        guard (0..<Self.pads).contains(pad) else { return }
        lock.lock {
            startAt[pad] = nil
            if playing[pad] && stopping[pad] == 0 { stopping[pad] = fade }
        }
    }

    public func stopAll() { for p in 0..<Self.pads { stop(p) } }

    private func updateActive() {
        let mask: Int64 = lock.lock {
            var m: Int64 = 0
            for p in 0..<Self.pads where playing[p] || startAt[p] != nil { m |= 1 << p }
            return m
        }
        active.value = mask
    }

    /// Adds the pads playing into l/r (audio thread).
    func render(now: Int64, l: UnsafeMutablePointer<Float>, r: UnsafeMutablePointer<Float>, n: Int) {
        guard active.value != 0 else { return }
        let gain = Float(level.value.clamped(0, 1))
        _ = lock.tryLock {
            var mask: Int64 = 0
            for p in 0..<Self.pads {
                guard let a = sounds[p] else { continue }
                var from = 0
                if let s = startAt[p] {
                    let off = Int(s - now)
                    if off >= n { mask |= 1 << p; continue }
                    from = max(0, off)
                    startAt[p] = nil
                    playing[p] = true
                }
                guard playing[p] else { continue }
                var i = Int(pos[p])
                for k in from..<n {
                    guard i < a.frames else { break }
                    var g = gain
                    if stopping[p] > 0 {
                        g *= Float(stopping[p]) / Float(fade)
                        stopping[p] -= 1
                        if stopping[p] == 0 { i = a.frames; break }
                    }
                    l[k] += a.left[i] * g
                    r[k] += a.right[i] * g
                    i += 1
                }
                pos[p] = Double(i)
                if i >= a.frames { playing[p] = false; stopping[p] = 0 } else { mask |= 1 << p }
            }
            active.value = mask
        }
    }
}
