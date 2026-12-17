// SPDX-License-Identifier: MIT
// This policy belongs to the sample app, not to NeiroKit.
import AVFAudio
import Foundation
#if os(macOS)
import CoreAudio
#endif

@MainActor
struct OutputBuffer {
    #if os(macOS)
    private var device = AudioObjectID()
    private var original: UInt32 = 0
    private var requested: UInt32 = 0

    private static func read(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> UInt32 {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        let result = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
        guard result == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(result)) }
        return value
    }

    private func write(_ frames: UInt32) throws {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyBufferFrameSize,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value = frames
        let result = AudioObjectSetPropertyData(device, &address, 0, nil,
                                                 UInt32(MemoryLayout.size(ofValue: value)), &value)
        guard result == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(result)) }
    }

    mutating func request(_ frames: UInt32) throws {
        // A device can be shared. Change its quantum only after explicit selection.
        guard frames != 0 else { return }
        device = try Self.read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice)
        original = try Self.read(device, kAudioDevicePropertyBufferFrameSize)
        guard frames != original else { return }
        try write(frames)
        requested = frames
    }

    mutating func restore() throws {
        guard requested != 0 else { return }
        // Do not overwrite a subsequent change made by someone else.
        if try Self.read(device, kAudioDevicePropertyBufferFrameSize) == requested {
            try write(original)
        }
        requested = 0
    }
    #else
    private var preferred: TimeInterval?
    private var active = false

    mutating func request(_ frames: UInt32) throws {
        let session = AVAudioSession.sharedInstance()
        if frames != 0 {
            preferred = session.preferredIOBufferDuration
            let rate = session.sampleRate > 0 ? session.sampleRate : 48_000
            try session.setPreferredIOBufferDuration(Double(frames) / rate)
        }
        try session.setActive(true)
        active = true
    }

    mutating func restore() throws {
        let session = AVAudioSession.sharedInstance()
        if active {
            try session.setActive(false, options: .notifyOthersOnDeactivation)
            active = false
        }
        if let preferred {
            try session.setPreferredIOBufferDuration(preferred)
            self.preferred = nil
        }
    }
    #endif
}
