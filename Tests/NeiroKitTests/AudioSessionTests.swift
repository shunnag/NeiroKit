// SPDX-License-Identifier: MIT
#if os(iOS)
import AVFAudio
import Foundation
@testable import NeiroKit
import Testing

@MainActor @Test func sessionLossStopsPlaybackWithoutRequestingAudio() async {
    let center = NotificationCenter()
    let session = AVAudioSession.sharedInstance()
    let (events, signal) = AsyncStream<Void>.makeStream()
    let observers = MIDIPlayer.observeSessionStops(center: center) { signal.yield(()) }
    center.post(name: AVAudioSession.mediaServicesWereLostNotification, object: session)
    center.post(name: AVAudioSession.mediaServicesWereResetNotification, object: session)
    #if compiler(>=6.4)
    if #available(iOS 27, *) {
        center.post(name: AVAudioSession.didBecomeInactiveNotification, object: session)
        center.post(name: AVAudioSession.didBecomeActiveNotification, object: session)
    } else {
        postLegacyInterruptions(center, session)
    }
    #else
    postLegacyInterruptions(center, session)
    #endif
    for token in observers { center.removeObserver(token) }
    center.post(name: AVAudioSession.mediaServicesWereLostNotification, object: session)
    signal.finish()
    var count = 0
    for await _ in events { count += 1 }
    #expect(count == 3)
}

@available(iOS, obsoleted: 27)
private func postLegacyInterruptions(_ center: NotificationCenter, _ session: AVAudioSession) {
    for type in [AVAudioSession.InterruptionType.began, .ended] {
        center.post(name: AVAudioSession.interruptionNotification, object: session,
                    userInfo: [AVAudioSessionInterruptionTypeKey: type.rawValue])
    }
}
#endif
