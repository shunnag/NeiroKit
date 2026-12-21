// SPDX-License-Identifier: MIT
import Foundation
import Testing
#if !NEIRO_LIVE_EXAMPLE
@testable import NeiroLiveExample
#endif

@Test func keyboardHitsPaintedKeysAtBothWidths() {
    for width: CGFloat in [288, 479, 480, 614] {
        let layout = KeyLayout(size: CGSize(width: width, height: 120))
        let last = width < 480 ? 12 : 24
        #expect(layout.keys.map(\.id).sorted() == Array(0...last))
        for key in layout.keys {
            let inside = CGPoint(x: key.frame.midX, y: key.frame.midY)
            #expect(layout.note(at: inside) == key.id)
            if key.black {
                let lower = CGPoint(x: key.frame.minX + 1, y: key.frame.maxY + 1)
                #expect(layout.note(at: lower) == key.id - 1)
            }
        }
        #expect(layout.note(at: .init(x: -1, y: 20)) == nil)
        #expect(layout.note(at: .init(x: width + 1, y: 20)) == nil)
        #expect(layout.note(at: .init(x: 0, y: 121)) == nil)
    }
}

@Test func keyboardReleasesLastContactAndCanSlideAcrossKeys() {
    var fingers = PressedKeys()
    var events = [Int]()
    func send(_ key: UInt8, _ pressed: Bool) { events.append(pressed ? Int(key) : -Int(key)) }
    fingers.set(.typing(0), 60, send: send)
    fingers.set(.typing(0), 60, send: send)
    fingers.set(.mouse, 60, send: send)
    fingers.set(.typing(0), nil, send: send)
    #expect(events == [60])
    #expect(fingers.contains(60))
    fingers.set(.mouse, 61, send: send)
    fingers.set(.typing(13), 61, send: send)
    fingers.set(.mouse, nil, send: send)
    #expect(events == [60, -60, 61])
    fingers.release(send: send)
    fingers.set(.typing(13), nil, send: send)
    fingers.set(.mouse, 128, send: send)
    #expect(events == [60, -60, 61, -61])
    #expect(!fingers.contains(61))
}

#if os(macOS)
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["NEIRO_AUDIO_TEST"] == "1"))
func keyboardReopensTheSameCoreMIDIClient() throws {
    let first = Performance()
    defer { first.close() }
    first.open()
    let shared = first.client
    try #require(shared != 0)
    first.open()
    #expect(first.client == shared)
    weak var released: Performance?
    autoreleasepool {
        let second = Performance()
        released = second
        second.open()
        #expect(second.client == shared)
        first.close()
        #expect(first.client == 0)
        #expect(second.client == shared)
        second.close()
        #expect(second.client == 0)
    }
    #expect(released == nil)
    for _ in 0..<4 {
        first.open()
        #expect(first.client == shared)
        first.close()
        #expect(first.client == 0)
        #expect(first.inputs.isEmpty)
    }
}
#endif
