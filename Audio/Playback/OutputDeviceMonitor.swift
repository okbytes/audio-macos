import CoreAudio
import Foundation

/// Listens for default audio output device changes on macOS. Fires `onOutputDisconnected` only
/// when the previously active output device disappeared (e.g., headphones unplugged or AirPods
/// disconnected), leaving playback running when the user manually switches output devices.
final class OutputDeviceMonitor {
    private final class CallbackBox: @unchecked Sendable {
        let onChange: @Sendable () -> Void
        init(_ onChange: @escaping @Sendable () -> Void) {
            self.onChange = onChange
        }
    }

    private var currentDeviceID: AudioDeviceID?
    private var callbackBox: CallbackBox?
    private var isRegistered = false
    private let onOutputDisconnected: () -> Void

    init(onOutputDisconnected: @escaping () -> Void) {
        self.onOutputDisconnected = onOutputDisconnected
        self.currentDeviceID = Self.defaultOutputDeviceID()
        start()
    }

    isolated deinit {
        stop()
    }

    private func start() {
        let box = CallbackBox { [weak self] in
            Task { @MainActor in
                self?.handleDefaultOutputChange()
            }
        }
        let status = Self.addPropertyListener(box: box)
        if status == noErr {
            callbackBox = box
            isRegistered = true
        }
    }

    func stop() {
        guard isRegistered, let box = callbackBox else { return }
        _ = Self.removePropertyListener(box: box)
        isRegistered = false
        callbackBox = nil
    }

    private func handleDefaultOutputChange() {
        let previous = currentDeviceID
        let next = Self.defaultOutputDeviceID()
        currentDeviceID = next
        guard let previous, previous != next else { return }
        if !Self.availableDeviceIDs().contains(previous) {
            onOutputDisconnected()
        }
    }

    /// Registered via a C function pointer outside the main actor so the CoreAudio HAL thread never
    /// touches MainActor isolation and unregistration matches the exact function pointer + context.
    nonisolated static let propertyListenerProc: AudioObjectPropertyListenerProc = { _, _, _, clientData in
        guard let clientData else { return noErr }
        let box = Unmanaged<CallbackBox>.fromOpaque(clientData).takeUnretainedValue()
        box.onChange()
        return noErr
    }

    private nonisolated static func addPropertyListener(box: CallbackBox) -> OSStatus {
        var address = defaultOutputAddress
        return AudioObjectAddPropertyListener(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            propertyListenerProc,
            Unmanaged.passUnretained(box).toOpaque()
        )
    }

    private nonisolated static func removePropertyListener(box: CallbackBox) -> OSStatus {
        var address = defaultOutputAddress
        return AudioObjectRemovePropertyListener(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            propertyListenerProc,
            Unmanaged.passUnretained(box).toOpaque()
        )
    }

    private nonisolated static var defaultOutputAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private nonisolated static func defaultOutputDeviceID() -> AudioDeviceID? {
        var address = defaultOutputAddress
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    private nonisolated static func availableDeviceIDs() -> Set<AudioDeviceID> {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard
            AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize)
                == noErr,
            dataSize > 0
        else { return [] }
        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        let status = devices.withUnsafeMutableBytes { buffer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                0,
                nil,
                &dataSize,
                buffer.baseAddress!
            )
        }
        guard status == noErr else { return [] }
        return Set(devices)
    }
}
