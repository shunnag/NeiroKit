// SPDX-License-Identifier: MIT
import AVFAudio
import Foundation
#if os(macOS)
import CoreAudio
import os

/// Only the single system listener outlives a play request. Never give
/// Core Audio a reference to an individual graph or its callback.
struct OutputSubscriptions: Sendable {
    private struct Request: Sendable {
        let device: AudioObjectID
        let changed: @Sendable () -> Void
    }

    private let requests = OSAllocatedUnfairLock(initialState: [UUID: Request]())

    func add(device: AudioObjectID, _ changed: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        let id = UUID()
        requests.withLock { $0[id] = Request(device: device, changed: changed) }
        return { requests.withLock { $0[id] = nil } }
    }

    func refresh(read: () -> AudioObjectID?) {
        let snapshot = requests.withLock { $0 }
        guard !snapshot.isEmpty else { return }
        let current = read()
        for request in snapshot.values where current != request.device {
            request.changed()
        }
    }
}
#endif

/// Some changes leave the graph running, for example two outputs with
/// the same format. Observe the system without changing its audio policy.
enum PlaybackRoute {
    #if os(macOS)
    private static let subscriptions = OutputSubscriptions()
    @MainActor private static var listening = false

    private static func current() -> AudioObjectID? {
        try? AudioHardwareSystem.shared.defaultOutputDevice?.id
    }

    @MainActor static func observe(_ changed: @escaping @Sendable () -> Void) throws -> () -> Void {
        if !listening {
            var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            let queue = DispatchQueue(label: "NeiroKit.output", qos: .userInitiated)
            let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                                              &address, queue) { @Sendable _, _ in
                subscriptions.refresh(read: current)
            }
            guard status == noErr else {
                throw NeiroError.output("Could not monitor the default audio output.")
            }
            listening = true
        }
        guard let original = current() else { throw NeiroError.output("No default audio output.") }
        let remove = subscriptions.add(device: original, changed)
        if current() != original { changed() }
        return remove
    }
    #elseif os(iOS)
    static func observe(center: NotificationCenter = .default,
                        _ changed: @escaping @Sendable () -> Void) throws -> () -> Void {
        let token = center.addObserver(forName: AVAudioSession.routeChangeNotification,
                                       object: AVAudioSession.sharedInstance(), queue: nil) { note in
            guard let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            changed()
        }
        return { center.removeObserver(token) }
    }
    #else
    static func observe(_ changed: @escaping @Sendable () -> Void) throws -> () -> Void { {} }
    #endif
}
