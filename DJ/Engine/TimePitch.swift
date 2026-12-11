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
///
/// It's driven through the plain audio unit calls (render, set parameter, reset), the way
/// these units are meant to be used from an audio thread. The AUAudioUnit wrapper passed each
/// rate change through a message queue, and with thousands queued, releasing the unit could
/// hang waiting on it.
final class TimePitch {
    /// 2 (the track) or 4 (the rest, then one stem on its own: see `StemMix.split`).
    let channels: Int
    private let unit: AudioUnit
    private let output: UnsafeMutableAudioBufferListPointer
    private let scratchL: UnsafeMutablePointer<Float>, scratchR: UnsafeMutablePointer<Float>
    private let scratchSL: UnsafeMutablePointer<Float>, scratchSR: UnsafeMutablePointer<Float>
    private var stamp = AudioTimeStamp()
    private var rate: Double = 1
    /// The pitch change last given to the unit, in cents (key shift, or vinyl pitch with key
    /// lock off).
    private var cents: Float = 0
    /// The rate last given to the unit (`rate`, trimmed).
    private var given: Double = 1
    private let sampleRate: Double
    // Steering: frames read since the reset, what the rates asked for, and the rate then.
    private var pulled: Double = 0, asked: Double = 0, rateAtReset: Double = 1, error: Double = 0
    /// How far ahead of what's heard the unit reads, in output frames.
    private(set) var latencyFrames: Double

    // Set before each render; read by the pull block (audio thread only).
    private unowned(unsafe) var track: TrackAudio?
    private unowned(unsafe) var mix: StemMix?
    /// The next source frame to feed (fractional only through rate changes), and the loop.
    private(set) var feed: Double = 0
    private var loop: (start: Double, end: Double)?

    init?(sampleRate: Double, quality: Float = 32, channels: Int = 2) {
        var desc = AudioComponentDescription(componentType: kAudioUnitType_FormatConverter, componentSubType: kAudioUnitSubType_NewTimePitch,
                                             componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &desc) else { return nil }
        var made: AudioUnit?
        guard AudioComponentInstanceNew(component, &made) == noErr, let unit = made else { return nil }
        // Stereo (or two stereo pairs), 32-bit float, one buffer per channel, in and out.
        var fmt = AudioStreamBasicDescription(mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
                                              mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
                                              mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: UInt32(channels),
                                              mBitsPerChannel: 32, mReserved: 0)
        var maxFrames: UInt32 = 4096
        let size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &fmt, size) == noErr,
              AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &fmt, size) == noErr,
              AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxFrames, 4) == noErr else {
            AudioComponentInstanceDispose(unit)
            return nil
        }
        self.unit = unit
        self.channels = channels
        self.sampleRate = sampleRate
        output = AudioBufferList.allocate(maximumBuffers: channels)
        scratchL = .allocate(capacity: 4096); scratchR = .allocate(capacity: 4096)
        scratchSL = .allocate(capacity: 4096); scratchSR = .allocate(capacity: 4096)
        stamp.mFlags = .sampleTimeValid
        // The unit asks for the track through this, with `self` as its context.
        var callback = AURenderCallbackStruct(inputProc: { context, _, _, _, frames, data in
            guard let data else { return kAudioUnitErr_InvalidParameter }
            let me = Unmanaged<TimePitch>.fromOpaque(context).takeUnretainedValue()
            let abl = UnsafeMutableAudioBufferListPointer(data)
            guard abl.count >= me.channels, let l = abl[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = abl[1].mData?.assumingMemoryBound(to: Float.self) else { return kAudioUnitErr_InvalidParameter }
            if me.channels == 4, let sl = abl[2].mData?.assumingMemoryBound(to: Float.self), let sr = abl[3].mData?.assumingMemoryBound(to: Float.self) {
                me.fill4(l, r, sl, sr, Int(frames))
            } else {
                me.fill(l, r, Int(frames))
            }
            return noErr
        }, inputProcRefCon: nil)
        var latency: Float64 = 0
        var latencySize = UInt32(MemoryLayout<Float64>.size)
        AudioUnitGetProperty(unit, kAudioUnitProperty_Latency, kAudioUnitScope_Global, 0, &latency, &latencySize)
        latencyFrames = latency * sampleRate
        callback.inputProcRefCon = Unmanaged.passUnretained(self).toOpaque()
        guard AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback,
                                   UInt32(MemoryLayout<AURenderCallbackStruct>.size)) == noErr,
              AudioUnitInitialize(unit) == noErr else {
            return nil // fully set up by now, so deinit releases it all
        }
        // More overlap is cleaner and costs more; 32 is the unit's best.
        AudioUnitSetParameter(unit, kNewTimePitchParam_Smoothness, kAudioUnitScope_Global, 0, quality, 0)
        AudioUnitSetParameter(unit, kNewTimePitchParam_Rate, kAudioUnitScope_Global, 0, 1, 0)
        // Initialising can change the latency it reports.
        latencySize = UInt32(MemoryLayout<Float64>.size)
        if AudioUnitGetProperty(unit, kAudioUnitProperty_Latency, kAudioUnitScope_Global, 0, &latency, &latencySize) == noErr {
            latencyFrames = latency * sampleRate
        }
    }

    deinit {
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
        output.unsafeMutablePointer.deallocate()
        scratchL.deallocate(); scratchR.deallocate(); scratchSL.deallocate(); scratchSR.deallocate()
    }

    fileprivate func fill4(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ sl: UnsafeMutablePointer<Float>,
                           _ sr: UnsafeMutablePointer<Float>, _ n: Int) {
        guard let t = track else {
            for b in [l, r, sl, sr] { b.update(repeating: 0, count: n) }
            return
        }
        var p = feed
        for k in 0..<n {
            if let lp = loop, p >= lp.end, lp.end > lp.start { p = lp.start + (p - lp.start).truncatingRemainder(dividingBy: lp.end - lp.start) }
            let i = Int(p)
            if let m = mix {
                (l[k], r[k], sl[k], sr[k]) = m.read4(t, i)
                m.advance()
            } else if i >= 0 && i < t.frames {
                l[k] = t.left[i]; r[k] = t.right[i]; sl[k] = 0; sr[k] = 0
            } else {
                l[k] = 0; r[k] = 0; sl[k] = 0; sr[k] = 0
            }
            p += 1
        }
        feed = p
        pulled += Double(n)
    }

    fileprivate func fill(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int) {
        guard let t = track else {
            l.update(repeating: 0, count: n); r.update(repeating: 0, count: n)
            return
        }
        var p = feed
        for k in 0..<n {
            if let lp = loop, p >= lp.end, lp.end > lp.start { p = lp.start + (p - lp.start).truncatingRemainder(dividingBy: lp.end - lp.start) }
            let i = Int(p)
            if i >= 0 && i < t.frames {
                if let m = mix, m.on {
                    (l[k], r[k]) = m.read(t, i)
                    m.advance()
                } else {
                    l[k] = t.left[i]; r[k] = t.right[i]
                }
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

    /// Changes the pitch by `c` cents (100 = a semitone) without changing the tempo.
    func setPitch(_ c: Float) {
        guard c != cents else { return }
        cents = c
        AudioUnitSetParameter(unit, kNewTimePitchParam_Pitch, kAudioUnitScope_Global, 0, c, 0)
    }

    private func give(_ value: Double) {
        guard abs(value - given) > 1e-6 else { return }
        given = value
        AudioUnitSetParameter(unit, kNewTimePitchParam_Rate, kAudioUnitScope_Global, 0, AudioUnitParameterValue(value), 0)
    }

    /// Starts afresh so the next output is `a` at `position` (source frames), on time.
    func reset(_ a: TrackAudio, mix: StemMix? = nil, at position: Double, rate: Double, loop: (start: Double, end: Double)?) {
        AudioUnitReset(unit, kAudioUnitScope_Global, 0)
        self.rate = rate
        given = 0
        give(rate)
        pulled = 0; asked = 0; error = 0; rateAtReset = rate
        stamp.mSampleTime = 0
        feed = (position - latencyFrames * rate).rounded()
        var left = Int((2 * latencyFrames).rounded())
        while left > 0 {
            let m = min(4096, left)
            guard render(a, mix: mix, rate: rate, loop: loop, l: scratchL, r: scratchR, sl: scratchSL, sr: scratchSR, count: m) else { return }
            left -= m
        }
    }

    /// Renders `count` frames (at most 4096) at `rate` into l/r. Returns false if the unit failed
    /// (the deck then falls back to its own stretcher).
    func render(_ a: TrackAudio, mix: StemMix? = nil, rate newRate: Double, loop: (start: Double, end: Double)?, l: UnsafeMutablePointer<Float>,
                r: UnsafeMutablePointer<Float>, sl: UnsafeMutablePointer<Float>? = nil, sr: UnsafeMutablePointer<Float>? = nil, count: Int) -> Bool {
        guard count > 0 else { return true }
        track = a
        self.mix = mix
        self.loop = loop
        rate = newRate
        // How far ahead of the asked-for reading it is (its read-ahead grows with the rate), smoothed
        // over a few blocks since it reads in chunks, then a trim that closes it over about a second.
        let ahead = pulled - asked - latencyFrames * (rate - rateAtReset)
        error += (ahead - error) * min(1, Double(count) / (0.25 * sampleRate))
        give(rate * (1 - max(-0.02, min(0.02, error / sampleRate))))
        asked += Double(count) * rate
        let xl = sl ?? scratchSL, xr = sr ?? scratchSR
        let bytes = UInt32(count * 4)
        output[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes, mData: l)
        output[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes, mData: r)
        if channels == 4 {
            output[2] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes, mData: xl)
            output[3] = AudioBuffer(mNumberChannels: 1, mDataByteSize: bytes, mData: xr)
        }
        var flags = AudioUnitRenderActionFlags()
        let status = AudioUnitRender(unit, &flags, &stamp, 0, UInt32(count), output.unsafeMutablePointer)
        // Kept small: the unit's own clock loses precision past a few million samples.
        stamp.mSampleTime += Double(count)
        if stamp.mSampleTime >= 1_048_576 { stamp.mSampleTime = 0 }
        track = nil
        self.mix = nil
        // The unit may have rendered into buffers of its own.
        @inline(__always) func copy(_ c: Int, _ b: UnsafeMutablePointer<Float>) {
            if let o = output[c].mData, o != UnsafeMutableRawPointer(b) { b.update(from: o.assumingMemoryBound(to: Float.self), count: count) }
        }
        copy(0, l); copy(1, r)
        if channels == 4 { copy(2, xl); copy(3, xr) }
        return status == noErr
    }
}
