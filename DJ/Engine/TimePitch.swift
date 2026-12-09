import AVFoundation
import AudioToolbox

/// Key lock through Apple's time-pitch audio unit (a phase vocoder with peak locking): it
/// changes tempo without changing pitch far more cleanly than overlap-adding windows, which
/// smears chords and sounds "compressed" (DJ-5). One per deck, rendered on the audio thread:
/// nothing is allocated there, the pull block is made once, and the track is read in place.
///
/// The unit holds back about 90 ms of sound. So that a start lands on its beat, a reset feeds
/// it from that much before the playhead and renders (and drops) twice that much at once: the
/// next output is then the track exactly where the playhead is, with the unit already primed.
///
/// The unit doesn't read at quite the rate it's given (it rounds its steps, by up to some 0.2 %),
/// which would slide a synced deck off the beat over a track. So it's steered: what it has read
/// is compared with what the rate asked for, and the rate it's given is trimmed (by at most 2 %,
/// a tempo change nobody hears; the pitch stays put) to close the gap over about a second.
final class TimePitch {
    private let au: AUAudioUnit
    private let renderBlock: AURenderBlock
    private let schedule: AUScheduleParameterBlock
    private var pull: AURenderPullInputBlock!
    private let output: UnsafeMutableAudioBufferListPointer
    private let scratchL: UnsafeMutablePointer<Float>, scratchR: UnsafeMutablePointer<Float>
    private var stamp = AudioTimeStamp()
    private var rate: Double = 1
    /// The rate last given to the unit (`rate`, trimmed).
    private var given: Double = 1
    private let sampleRate: Double
    // Steering: frames read since the reset, what the rates asked for, and the rate then.
    private var pulled: Double = 0, asked: Double = 0, rateAtReset: Double = 1, error: Double = 0
    /// How far ahead of what's heard the unit reads, in output frames.
    let latencyFrames: Double

    // Set before each render; read by the pull block (audio thread only).
    private unowned(unsafe) var track: TrackAudio?
    /// The next source frame to feed (fractional only through rate changes), and the loop.
    private(set) var feed: Double = 0
    private var loop: (start: Double, end: Double)?

    init?(sampleRate: Double, quality: Float = 32) {
        let desc = AudioComponentDescription(componentType: kAudioUnitType_FormatConverter, componentSubType: kAudioUnitSubType_NewTimePitch,
                                             componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let au = try? AUAudioUnit(componentDescription: desc),
              let fmt = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else { return nil }
        do {
            try au.inputBusses[0].setFormat(fmt)
            try au.outputBusses[0].setFormat(fmt)
            au.inputBusses[0].isEnabled = true
            au.maximumFramesToRender = 4096
            try au.allocateRenderResources()
        } catch { return nil }
        // More overlap is cleaner and costs more; 32 is the unit's best.
        au.parameterTree?.parameter(withAddress: AUParameterAddress(kNewTimePitchParam_Smoothness))?.value = quality
        au.parameterTree?.parameter(withAddress: AUParameterAddress(kNewTimePitchParam_Rate))?.value = 1
        self.au = au
        self.sampleRate = sampleRate
        renderBlock = au.renderBlock
        schedule = au.scheduleParameterBlock
        latencyFrames = au.latency * sampleRate
        output = AudioBufferList.allocate(maximumBuffers: 2)
        scratchL = .allocate(capacity: 4096); scratchR = .allocate(capacity: 4096)
        stamp.mFlags = .sampleTimeValid
        pull = { [unowned self] _, _, count, _, input in
            let abl = UnsafeMutableAudioBufferListPointer(input)
            guard abl.count >= 2, let l = abl[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = abl[1].mData?.assumingMemoryBound(to: Float.self) else { return kAudioUnitErr_InvalidParameter }
            self.fill(l, r, Int(count))
            return noErr
        }
    }

    deinit {
        output.unsafeMutablePointer.deallocate()
        scratchL.deallocate(); scratchR.deallocate()
    }

    private func fill(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int) {
        guard let t = track else {
            l.update(repeating: 0, count: n); r.update(repeating: 0, count: n)
            return
        }
        var p = feed
        for k in 0..<n {
            if let lp = loop, p >= lp.end, lp.end > lp.start { p = lp.start + (p - lp.start).truncatingRemainder(dividingBy: lp.end - lp.start) }
            let i = Int(p)
            if i >= 0 && i < t.frames {
                l[k] = t.left[i]; r[k] = t.right[i]
            } else {
                l[k] = 0; r[k] = 0
            }
            p += 1
        }
        feed = p
        pulled += Double(n)
    }

    /// Moves where the track is read by `frames` without starting afresh (nudging into phase).
    func shift(_ frames: Double) { feed = (feed + frames).rounded() }

    private func give(_ value: Double) {
        guard abs(value - given) > 1e-6 else { return }
        given = value
        schedule(AUEventSampleTimeImmediate, 0, AUParameterAddress(kNewTimePitchParam_Rate), AUValue(value))
    }

    /// Starts afresh so the next output is `a` at `position` (source frames), on time.
    func reset(_ a: TrackAudio, at position: Double, rate: Double, loop: (start: Double, end: Double)?) {
        au.reset()
        self.rate = rate
        given = 0
        give(rate)
        pulled = 0; asked = 0; error = 0; rateAtReset = rate
        stamp.mSampleTime = 0
        feed = (position - latencyFrames * rate).rounded()
        var left = Int((2 * latencyFrames).rounded())
        while left > 0 {
            let m = min(4096, left)
            guard render(a, rate: rate, loop: loop, l: scratchL, r: scratchR, count: m) else { return }
            left -= m
        }
    }

    /// Renders `count` frames (at most 4096) at `rate` into l/r. Returns false if the unit failed
    /// (the deck then falls back to its own stretcher).
    func render(_ a: TrackAudio, rate newRate: Double, loop: (start: Double, end: Double)?, l: UnsafeMutablePointer<Float>,
                r: UnsafeMutablePointer<Float>, count: Int) -> Bool {
        guard count > 0 else { return true }
        track = a
        self.loop = loop
        rate = newRate
        // How far ahead of the asked-for reading it is (its read-ahead grows with the rate), smoothed
        // over a few blocks since it reads in chunks, then a trim that closes it over about a second.
        let ahead = pulled - asked - latencyFrames * (rate - rateAtReset)
        error += (ahead - error) * min(1, Double(count) / (0.25 * sampleRate))
        give(rate * (1 - max(-0.02, min(0.02, error / sampleRate))))
        asked += Double(count) * rate
        output[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(count * 4), mData: l)
        output[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(count * 4), mData: r)
        var flags = AudioUnitRenderActionFlags()
        let status = renderBlock(&flags, &stamp, AUAudioFrameCount(count), 0, output.unsafeMutablePointer, pull)
        // Kept small: the unit's own clock loses precision past a few million samples.
        stamp.mSampleTime += Double(count)
        if stamp.mSampleTime >= 1_048_576 { stamp.mSampleTime = 0 }
        track = nil
        // The unit may have rendered into buffers of its own.
        if let o = output[0].mData, o != UnsafeMutableRawPointer(l) { l.update(from: o.assumingMemoryBound(to: Float.self), count: count) }
        if let o = output[1].mData, o != UnsafeMutableRawPointer(r) { r.update(from: o.assumingMemoryBound(to: Float.self), count: count) }
        return status == noErr
    }
}
