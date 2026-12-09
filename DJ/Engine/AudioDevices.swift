import CoreAudio
import Foundation

/// An output device the mix can play to (DJ-12).
public struct OutputDevice: Identifiable, Hashable, Sendable {
    public enum Transport: Sendable { case builtIn, usb, bluetooth, airPlay, hdmi, aggregate, other }
    public let id: AudioDeviceID
    public let uid: String
    public let name: String
    public let transport: Transport
    public let channels: Int
    /// What the device itself adds before sound comes out, seconds (AirPlay: about 2 s).
    public let latency: Double

    /// Too slow for mixing by ear against headphones (AirPlay, Bluetooth).
    public var isDelayed: Bool { transport == .airPlay || transport == .bluetooth || latency > 0.1 }
    public var hasCueOutputs: Bool { channels >= 4 }
}

public enum AudioDevices {
    private static func address(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    public static func defaultOutput() -> AudioDeviceID? {
        var a = address(kAudioHardwarePropertyDefaultOutputDevice)
        var id: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return id
    }

    /// Calls `changed` on the main queue when devices come and go or the default changes.
    public static func observe(_ changed: @escaping @Sendable () -> Void) {
        for sel in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice] {
            var a = address(sel)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, DispatchQueue.main) { _, _ in changed() }
        }
    }

    public static func outputs() -> [OutputDevice] {
        var a = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap(device).sorted { ($0.transport == .builtIn ? 0 : 1, $0.name) < ($1.transport == .builtIn ? 0 : 1, $1.name) }
    }

    public static func device(_ id: AudioDeviceID) -> OutputDevice? {
        let channels = outputChannels(id)
        guard channels > 0 else { return nil }
        var hidden: UInt32 = 0
        var hs = UInt32(MemoryLayout<UInt32>.size)
        var ha = address(kAudioDevicePropertyIsHidden)
        if AudioObjectGetPropertyData(id, &ha, 0, nil, &hs, &hidden) == noErr, hidden != 0 { return nil }
        guard let uid = string(id, kAudioDevicePropertyDeviceUID), let name = string(id, kAudioObjectPropertyName) else { return nil }
        if uid.hasPrefix("CADefaultDeviceAggregate") { return nil }
        var transport: UInt32 = 0
        var ts = UInt32(MemoryLayout<UInt32>.size)
        var ta = address(kAudioDevicePropertyTransportType)
        AudioObjectGetPropertyData(id, &ta, 0, nil, &ts, &transport)
        let kind: OutputDevice.Transport
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: kind = .builtIn
        case kAudioDeviceTransportTypeUSB: kind = .usb
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: kind = .bluetooth
        case kAudioDeviceTransportTypeAirPlay: kind = .airPlay
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: kind = .hdmi
        case kAudioDeviceTransportTypeAggregate: kind = .aggregate
        default: kind = .other
        }
        return OutputDevice(id: id, uid: uid, name: name, transport: kind, channels: channels, latency: latency(id))
    }

    static func outputChannels(_ id: AudioDeviceID) -> Int {
        var a = address(kAudioDevicePropertyStreamConfiguration, scope: kAudioDevicePropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// The device's own delay: its latency, safety offset and stream latency, in seconds.
    static func latency(_ id: AudioDeviceID) -> Double {
        func u32(_ sel: AudioObjectPropertySelector) -> UInt32 {
            var a = address(sel, scope: kAudioDevicePropertyScopeOutput)
            var v: UInt32 = 0
            var s = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(id, &a, 0, nil, &s, &v) == noErr ? v : 0
        }
        var rate: Float64 = 0
        var ra = address(kAudioDevicePropertyNominalSampleRate)
        var rs = UInt32(MemoryLayout<Float64>.size)
        AudioObjectGetPropertyData(id, &ra, 0, nil, &rs, &rate)
        guard rate > 0 else { return 0 }
        var frames = Double(u32(kAudioDevicePropertyLatency) + u32(kAudioDevicePropertySafetyOffset))
        // The first output stream's latency.
        var sa = address(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeOutput)
        var size: UInt32 = 0
        if AudioObjectGetPropertyDataSize(id, &sa, 0, nil, &size) == noErr, size >= UInt32(MemoryLayout<AudioStreamID>.size) {
            var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
            if AudioObjectGetPropertyData(id, &sa, 0, nil, &size, &streams) == noErr, let s = streams.first {
                var la = address(kAudioStreamPropertyLatency)
                var v: UInt32 = 0
                var vs = UInt32(MemoryLayout<UInt32>.size)
                if AudioObjectGetPropertyData(s, &la, 0, nil, &vs, &v) == noErr { frames += Double(v) }
            }
        }
        return frames / rate
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var a = address(selector)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(id, &a, 0, nil, &size, $0) }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}
