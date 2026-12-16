import AVFoundation
import AudioToolbox
#if os(macOS)
import CoreAudio
#endif

/// The interface channel(s) that feed PedalBeat's Side Chain in the standalone app: one channel
// Copied from PedalBeat (App/AudioIO.swift): the interfaces (macOS: Core Audio devices; iOS: the session's inputs).

/// An audio interface (Core Audio device) on macOS.
struct AudioDevice: Identifiable, Hashable {
    let uid: String
    let name: String
    let inputs: Int
    let outputs: Int
    var id: String { uid }
}

enum AudioIO {
    /// Sets which device channels the input unit delivers (input element 1, output scope).
    @discardableResult
    static func setChannelMap(_ map: [Int32], on unit: AudioUnit) -> OSStatus {
        var map = map
        return AudioUnitSetProperty(unit, kAudioOutputUnitProperty_ChannelMap, kAudioUnitScope_Output, 1,
                                    &map, UInt32(map.count * MemoryLayout<Int32>.size))
    }

    /// Asks for microphone / audio input access (the system asks the user once).
    static func requestInputAccess() async -> Bool {
        #if os(macOS)
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
        #else
        return await AVAudioApplication.requestRecordPermission()
        #endif
    }

    #if os(macOS)
    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    /// Every audio interface with inputs or outputs.
    static func devices() -> [AudioDevice] {
        var addr = address(kAudioHardwarePropertyDevices)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            let d = AudioDevice(uid: uid, name: string(id, kAudioObjectPropertyName) ?? uid,
                                inputs: channels(id, input: true), outputs: channels(id, input: false))
            return d.inputs + d.outputs > 0 ? d : nil
        }
    }

    static func deviceID(uid: String) -> AudioDeviceID? {
        var addr = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var cfUID = uid as CFString
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { uidPtr in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr,
                                       UInt32(MemoryLayout<CFString>.size), uidPtr, &size, &id)
        }
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    /// The system's default input or output device.
    static func defaultDeviceUID(input: Bool) -> String? {
        var addr = address(input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr
        else { return nil }
        return string(id, kAudioDevicePropertyDeviceUID)
    }

    /// Points an engine I/O unit (input or output node) at a device. The engine must be stopped.
    @discardableResult
    static func setDevice(uid: String, on unit: AudioUnit) -> OSStatus {
        guard var id = deviceID(uid: uid) else { return kAudioHardwareBadDeviceError }
        return AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                    &id, UInt32(MemoryLayout<AudioDeviceID>.size))
    }

    /// A device's I/O buffer (frames per cycle) for this app, and the sizes it allows.
    static func bufferFrames(uid: String) -> Int? {
        guard let id = deviceID(uid: uid) else { return nil }
        var addr = address(kAudioDevicePropertyBufferFrameSize)
        var frames = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &frames) == noErr else { return nil }
        return Int(frames)
    }

    static func bufferFrameRange(uid: String) -> ClosedRange<Int>? {
        guard let id = deviceID(uid: uid) else { return nil }
        var addr = address(kAudioDevicePropertyBufferFrameSizeRange)
        var range = AudioValueRange()
        var size = UInt32(MemoryLayout<AudioValueRange>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &range) == noErr else { return nil }
        return Int(range.mMinimum)...Int(range.mMaximum)
    }

    /// Asks a device for `frames` per I/O cycle (this app's own: other apps keep theirs), within what it allows.
    @discardableResult
    static func setBufferFrames(_ frames: Int, uid: String) -> OSStatus {
        guard let id = deviceID(uid: uid) else { return kAudioHardwareBadDeviceError }
        let r = bufferFrameRange(uid: uid) ?? frames...frames
        var value = UInt32(min(max(frames, r.lowerBound), r.upperBound))
        var addr = address(kAudioDevicePropertyBufferFrameSize)
        return AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }

    private static func channels(_ id: AudioDeviceID, input: Bool) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration,
                           input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
    #endif
}

/// An input the user can pick: an interface's UID (macOS) or an iOS input port's UID.
struct InputInterface: Identifiable, Hashable {
    let id: String
    let name: String
}
