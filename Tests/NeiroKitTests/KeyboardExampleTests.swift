// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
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

@Test func keyboardOffersAnOctaveOnlyIfNoVisibleKeyHasASample() {
    let low = ScreenSamples(IndexSet(integersIn: 0...57))
    #expect(low.count(base: 60, width: 25) == 0)
    #expect(low.count(base: 36, width: 13) == 13)
    #expect(low.suggestion(from: 60, width: 25) == 24)
    #expect(low.suggestion(from: 60, width: 13) == 36)
    #expect(low.suggestion(from: 36, width: 25) == nil)
    #expect(low.contains(57))
    #expect(!low.contains(58))
    let holes = ScreenSamples(IndexSet([11, 13, 20, 51, 94, 96, 121, 127]))
    #expect(holes.suggestion(from: 60, width: 13) == 84)
    #expect(holes.suggestion(from: 60, width: 25) == 72)
    #expect(holes.suggestion(from: 24, width: 13) == 12)
    #expect(ScreenSamples().suggestion(from: 60, width: 13) == nil)
    #expect(ScreenSamples(IndexSet([3, 122])).suggestion(from: 60, width: 25) == nil)
    #expect(ScreenSamples.velocity == 106)
}

@Test func keyboardChecksSampleAvailabilityAtItsOwnVelocity() throws {
    let v = Int(ScreenSamples.velocity)
    let zones = [
        Fixture.Zone(generators: [(43, 36 | (57 << 8)), (44, 1 | (v << 8))] + Fixture.base + [(53, 0)]),
        Fixture.Zone(generators: [(43, 60 | (84 << 8)), (44, v + 1 | (127 << 8))] + Fixture.base + [(53, 1)])
    ]
    let file = try Fixture.bank(Fixture.sf2(zones: zones))
    let patch = SoundFontAddress(bank: 0, program: 0)
    let prepared = try file.preparing([patch])
    let samples = ScreenSamples(font: prepared, preset: patch)
    #expect(samples.count(base: 36, width: 25) == 22)
    #expect(samples.count(base: 60, width: 25) == 0)
    #expect(samples.suggestion(from: 60, width: 25) == 36)
    #expect(prepared.hasRegion(at: patch, key: 60, velocity: UInt8(v + 1)))
    #expect(!samples.contains(60))
}

@Test func keyboardKeepsSharedNotesDuringSimultaneousMoves() {
    var held = PressedKeys()
    var changes = [Int]()
    func send(_ pitch: UInt8, _ on: Bool) { changes.append((on ? 1 : -1) * Int(pitch)) }

    held.set([(.typing(1), 60), (.typing(2), 64), (.mouse, 60)], send: send)
    #expect(changes == [60,64])
    changes.removeAll()
    held.set([(.typing(1), 64), (.typing(2), 60), (.mouse, nil)], send: send)
    #expect(changes.isEmpty)
    held.set([(.typing(1), 67), (.typing(2), 72)], send: send)
    #expect(changes == [-60,-64,67,72])
    changes.removeAll()
    held.release(send: send)
    #expect(changes == [-67,-72])
}

@Test func keyboardBudgetsOnlyTheSelectedPreset() throws {
    let bank = try Fixture.bank()
    let piano = SoundFontAddress(bank: 0, program: 0)
    #expect(KeyboardPatch.byteLimit == 128 * 1024 * 1024)
    #expect(throws: NeiroError.self) {
        try KeyboardPatch.prepare(bank, piano, maximumSampleBytes: 399)
    }
    #expect(bank.decodedSampleBytes == 0)
    let ready = try KeyboardPatch.prepare(bank, piano, maximumSampleBytes: 400)
    #expect(ready.preparedSampleBytes == 400 && ready.presets == [bank.presets[0]])
    let instrument = try LiveInstrument(prepared: ready, sampleRate: 48_000, fixedPreset: piano)
    #expect(instrument.send(0x90, 69, 100))
    var data = [Float](repeating: 0, count: 128)
    data.withUnsafeMutableBufferPointer { instrument.render(into: $0) }
    #expect(data.allSatisfy(\.isFinite) && peak(data) > 0.01)
}
