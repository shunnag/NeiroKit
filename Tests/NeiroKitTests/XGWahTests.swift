// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func setup(_ slot: UInt8, _ type: UInt8, _ alt: UInt8) -> [UInt8] {
    if slot == 2 { return Wire.xg([2, 1, 64, type, alt]) + Wire.xg([2, 1, 0x5b, 0]) }
    return Wire.xg([3, slot, 0, type, alt]) + Wire.xg([3, slot, 12, 0])
}

private func param(_ slot: UInt8, _ n: UInt8, _ value: UInt8) -> [UInt8] {
    if slot == 2 {
        if n >= 11 { return Wire.xg([2, 1, 0x70 + (n - 11), value]) }
        return Wire.xg([2, 1, 64 + 2 * n, 0, value])
    }
    return Wire.xg([3, slot, n >= 11 ? 0x20 + (n - 11) : n + 1, value])
}

private let direct: [UInt8] = [0xb0, 10, 0, 91, 0, 93, 0, 0x90, 69, 115]

@Test func xgTouchWahRespondsToLevelAndKeepsTheStereoSignal() throws {
    let s = try Fixture.synth()
    func play(_ command: [UInt8], _ expression: UInt8) -> [Float] {
        // Vary only gain. Velocity would also move the SF2 cutoff.
        s.send(Wire.xgOn + command + [0xb0, 11, expression] + direct)
        return s.render(frames: 5000)
    }
    func transfer(_ cmd: [UInt8], _ expression: UInt8) -> Float {
        let signal = play(cmd, expression)
        let source = play([], expression)
        return peak(Array(signal.suffix(4000))) / peak(Array(source.suffix(4000)))
    }
    for slot: UInt8 in 0...2 {
        for alt: UInt8 in [0, 8] {
            let p = setup(slot, 0x52, alt) + param(slot, 7, 64) + param(slot, 2, 0)
            let fixed = p + param(slot, 1, 0)
            #expect(abs(transfer(fixed, 45) - transfer(fixed, 120)) < 1e-5)
            let moving = p + param(slot, 1, 50)
            #expect(abs(transfer(moving, 45) - transfer(moving, 120)) > 0.01)
            #expect(peak(play(moving, 110), channel: 1) == 0)
            #expect(play(moving + param(slot, 10, 1), 110).elementsEqual(play([], 110)))
        }
    }
}

@Test func xgWahDriveAndCabinetProgramsAreLimitedToVariation() throws {
    let s = try Fixture.synth()
    func play(_ p: [UInt8]) -> [Float] {
        s.send(Wire.xgOn + p + direct)
        return s.render(frames: 2500)
    }
    let source = play([])
    for type: UInt8 in [0x4e, 0x52] {
        for alt: UInt8 in [1, 2] {
            for slot: UInt8 in [0, 1] {
                #expect(play(setup(slot, type, alt)).elementsEqual(source))
            }
            let p = setup(2, type, alt)
            let y = play(p)
            #expect(peak(y) > 0.001 && peak(y) == peak(y, channel: 1))
            #expect(!play(p + param(2, 11, 94)).elementsEqual(y))
            if type == 0x52 && alt == 1 {
                #expect(play(p + param(2, 15, 0)).elementsEqual(y))
            } else {
                #expect(play(p + param(2, 15, 0)).allSatisfy { $0 == 0 })
                #expect(!play(p + param(2, 14, 34)).elementsEqual(y))
            }
        }
    }
}

@Test func xgWahControllerDestinationsAndBoundariesSurviveSnapshots() throws {
    let s = try Fixture.synth(), r = try Fixture.synth()
    for (t, alt) in [(UInt8(0x52), UInt8(2)), (0x52, 8), (0x4e, 1)] {
        let n: UInt8 = t == 0x52 ? 2 : 3
        let p = Wire.xgOn + setup(2, t, alt) + param(2, n, 27)
        s.send(p + Wire.xg([2, 1, 0x5c, 93]))
        let snapshot = try s.snapshot()
        s.send(param(2, n + 1, 9) + param(2, 16, 51) + param(2, 12, 80))
        #expect(try s.snapshot() == snapshot)
        try s.restore(snapshot)
        s.send([0xb0, 1, 127] + direct)
        // Both voices receive identical SF2 wheel modulation.
        r.send(p + param(2, n, 56) + [0xb0, 1, 127] + direct)
        let expected = r.render(frames: 5000)
        let actual = [20, 1, 1111, 996, 2872].flatMap { s.render(frames: $0) }
        #expect(peak(expected) > 0.001 && actual.allSatisfy { $0.isFinite })
        #expect(actual.elementsEqual(expected))
    }
}

@Test func xgTouchWahReleaseAndResonanceAffectTheFollowingNote() throws {
    let s = try Fixture.synth()
    func play(_ time: UInt8, _ q: UInt8) -> [Float] {
        s.send(Wire.xgOn + setup(2, 0x52, 8) + param(2, 16, time) + param(2, 3, q) + direct)
        _ = s.render(frames: 2000)
        s.send([0x80, 69, 0, 0x90, 69, 36])
        return s.render(frames: 5000)
    }
    let reference = play(52, 10)
    #expect(play(51, 10).elementsEqual(play(64, 10)))
    #expect(!play(67, 10).elementsEqual(reference))
    #expect(!play(52, 120).elementsEqual(reference))
}
