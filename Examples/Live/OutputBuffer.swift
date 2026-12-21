// SPDX-License-Identifier: MIT
// The keyboard owns its output policy.
import AVFAudio
import Foundation
#if os(macOS)
import CoreAudio

// Isolate the four operations the keyboard needs so device removal can
// be exercised in tests without changing a shared device's buffer size.
@MainActor
protocol KeyboardOutputDevice: AnyObject {
    var uid: String { get throws }
    var isAlive: Bool { get throws }
    var bufferFrameSize: Int { get throws }
    func setBufferFrameSize(_ size: Int) throws
}

extension AudioHardwareDevice: KeyboardOutputDevice {}
#endif

@MainActor
struct OutputBuffer {
    #if os(macOS)
    private struct Change {
        let device: any KeyboardOutputDevice
        let uid: String
        let original: Int
        let requested: Int
    }

    private var change: Change?

    mutating func request(_ frames: UInt32, output: () throws -> (any KeyboardOutputDevice)? = {
        try AudioHardwareSystem.shared.defaultOutputDevice
    }) throws {
        // Leave the default buffer alone unless the player selected a size.
        guard frames != 0 else { return }
        if change != nil { try restore() }
        guard let device = try output(), try device.isAlive else {
            throw AudioHardwareError(kAudioHardwareBadDeviceError)
        }
        let uid = try device.uid
        let original = try device.bufferFrameSize
        guard !uid.isEmpty, original > 0 else {
            throw AudioHardwareError(kAudioHardwareBadDeviceError)
        }
        let requested = Int(frames)
        guard original != requested else { return }
        try device.setBufferFrameSize(requested)
        change = Change(device: device, uid: uid, original: original, requested: requested)
    }

    mutating func restore() throws {
        guard let saved = change else { return }
        let device = saved.device
        do {
            // A disconnected device can disappear while the keyboard is
            // open. Never apply its settings to a replacement or undo a
            // later change by another application.
            if try device.isAlive, try device.uid == saved.uid,
               try device.bufferFrameSize == saved.requested {
                try device.setBufferFrameSize(saved.original)
            }
        } catch let failure as AudioHardwareError where
            failure.error == kAudioHardwareBadObjectError || failure.error == kAudioHardwareBadDeviceError {
            // The old handle is gone. Keeping it would block every restart.
        }
        change = nil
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
