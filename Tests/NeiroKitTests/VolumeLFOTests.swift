// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func tremolo(_ depth: Int, _ attenuation: Int = 0, attack: Int = -32768,
                     filter: Int = 13500, expression: UInt8 = 127,
                     setup: [UInt8] = []) throws -> Synthesizer {
    let g: [Fixture.Generator] = [
        (8, filter), (13, depth), (21, -32768), (22, -1238),
        (33, -32768), (34, attack), (35, -32768), (38, 0),
        (48, attenuation), (54, 1), (53, 0)
    ]
    let s = try Fixture.synth(Fixture.sf2(zones: [.init(generators: g)]))
    if !setup.isEmpty { s.send(setup) }
    s.send([0xb0, 7, 127, 11, expression, 91, 0, 93, 0, 0x90, 69, 127])
    return s
}

private func predicted(_ reference: [Float], _ depth: Int, _ initial: Int, start: Int = 0,
                       attack: Bool = false, expression: UInt8 = 127) -> [Float] {
    let hz = 8.1757989156 * exp2(-1238.0 / 1200)
    let ratio = pow(Double(expression) / 127, 2) * pow(10, -0.4 * Double(initial) / 200)
    return reference.enumerated().map { index, x -> Float in
        let frame = start + index / 2
        let tick = max(start, frame / 16 * 16)
        let cycle = 0.25 + Double(tick) * hz / 44_000
        let lfo = 1 - 4 * abs(cycle - floor(cycle) - 0.5)
        let env = attack ? min(1, Double(frame) / 44_000) : 1
        let amplitude = min(1, env * ratio * pow(10, lfo * Double(depth) / 200))
        return x * Float(amplitude)
    }
}

private func difference(_ x: [Float], _ y: [Float]) -> Float {
    zip(x,y).reduce(0) { max($0, abs($1.0 - $1.1)) }
}

@Test func modulationLFOLimitsOnlyTheGainAboveFullScale() throws {
    for cutoff in [7200, 13500] {
        let dry = try tremolo(0, filter: cutoff).render(frames: 12_113)
        for (depth, initial) in [(60, 0), (-60, 0), (60, 150), (240, 575), (960, 1200)] {
            let synth = try tremolo(depth, initial, filter: cutoff)
            let expected = predicted(dry, depth, initial)
            let actual = synth.render(frames: 12_113)
            let error = difference(expected, actual)
            #expect(error < 0.00003, "\(depth) at \(initial) with cutoff \(cutoff)")
        }
    }
}

@Test func modulationLFOUsesAvailableHeadroomThroughAttackAndExpression() throws {
    let dry = try tremolo(0)
    let fade = try tremolo(120, attack: 0)
    let window = dry.render(frames: 50_000)
    let expected = predicted(window, 120, 0, attack: true)
    let attackError = difference(expected, fade.render(frames: 50_000))
    #expect(attackError < 0.001)
    let plain = try tremolo(0)
    let one = try tremolo(60)
    let split = try tremolo(60)
    var frame = 0
    for value: UInt8 in [127, 90, 64, 0, 127] {
        for s in [one, split] { s.send([0xb0,11,value]) }
        let n = 7343
        let ref = predicted(plain.render(frames: n), 60, 0, start: frame, expression: value)
        let sound = one.render(frames: n)
        var grouped = [Float]()
        for count in [1, 2, 13, 31, 63, 128, 4096, 3009] { grouped += split.render(frames: count) }
        #expect(grouped.elementsEqual(sound))
        let error = difference(ref, sound)
        #expect(error < 0.00003, "expression \(value)")
        frame += n
    }
}

@Test func modulationLFODoesNotShortenTheFadeAfterSilentAdvance() throws {
    let depth = 120
    for start in [2107, 2816, 3459, 8310] {
        let dry = try tremolo(0)
        let modulated = try tremolo(depth)
        dry.advance(frames: start)
        modulated.advance(frames: start)
        let reference = dry.render(frames: 160)
        let offset = start % 16 * 2
        let padded = [Float](repeating: 0, count: offset) + reference
        let expected = predicted(padded, depth, 0, start: start - start % 16).dropFirst(offset)
        let actual = modulated.render(frames: 160)
        #expect(reference.prefix(176).contains { $0 != 0 })
        #expect(difference(Array(expected.prefix(176)), Array(actual.prefix(176))) < 0.00004)
    }
}

@Test func modulationLFOKeepsTheBankLimitWhileXGAmplitudeModulationIsActive() throws {
    let setup = Wire.xgOn + Wire.xg([8, 0, 0x20, 0]) + Wire.xg([8, 0, 0x22, 40])
    let dry = try tremolo(0, setup: setup)
    let modulated = try tremolo(60, setup: setup)
    var time = 0
    for cc: UInt8 in [0, 1, 63, 127, 0] {
        for s in [dry, modulated] { s.send([0xb0,1,cc]) }
        let reference = dry.render(frames: 8000)
        let actual = modulated.render(frames: 8000)
        #expect(reference.contains { $0 != 0 })
        #expect(difference(predicted(reference, 60, 0, start: time), actual) < 0.00004)
        time += 8000
    }
}
