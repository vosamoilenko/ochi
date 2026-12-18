import CoreAudio
import Foundation

enum AudioObjects {
    // MARK: Property plumbing

    private static func address(
        _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func string(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector
    ) -> String? {
        var address = address(selector)
        // The property returns a +1 reference. `Unmanaged` takes ownership; writing into a `CFString?` lets ARC over-release it.
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var out: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &out) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let out else { return nil }
        return out.takeRetainedValue() as String
    }

    private static func list(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector
    ) -> [AudioObjectID] {
        var address = address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var ids = [AudioObjectID](
            repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size
        )
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids
    }

    private static let system = AudioObjectID(kAudioObjectSystemObject)

    // MARK: Input devices

    struct InputDevice: Equatable, Sendable, Identifiable {
        let id: AudioObjectID
        let uid: String
        let name: String
    }

    static func inputDevices() -> [InputDevice] {
        list(system, kAudioHardwarePropertyDevices).compactMap { id in
            guard inputChannels(of: id) > 0 else { return nil }
            guard let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            return InputDevice(
                id: id, uid: uid, name: string(id, kAudioObjectPropertyName) ?? "Device \(id)"
            )
        }
    }

    /// Resolved by uid, because `AudioObjectID`s are reassigned across replugs.
    static func inputDevice(uid: String?) -> AudioObjectID? {
        guard let uid, !uid.isEmpty else { return nil }
        return inputDevices().first { $0.uid == uid }?.id
    }

    static func defaultInputDevice() -> AudioObjectID? {
        var address = address(kAudioHardwarePropertyDefaultInputDevice)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }
        return device
    }

    private static func inputChannels(of device: AudioObjectID) -> Int {
        var address = address(
            kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr,
              size > 0 else { return 0 }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { buffer.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, buffer) == noErr else {
            return 0
        }
        let bufferList = buffer.assumingMemoryBound(to: AudioBufferList.self)
        return UnsafeMutableAudioBufferListPointer(bufferList).reduce(0) {
            $0 + Int($1.mNumberChannels)
        }
    }
}
