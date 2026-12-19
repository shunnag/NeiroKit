// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

// Send the controller to pitch so the test can recover its value from
// the rendered period, independently of the effects or output gain.
@Test func linearControllersUseAll128StepsWhileHoldingANote() throws {
    for source in [0x81, 0x82, 0xdb, 0xdd, 10, 13] {
        for direction in [0, 0x100] {
            for secondary in [false, true] {
                let op = source | direction
                let test = [secondary ? 0x0c8b : op, 52, 1200, secondary ? op : 0, 0]
                // Cancel implicit vibrato and sends. The secondary
                // case uses CC11 as a switch held at one.
                let routes = [[0x81, 6, 0, 0, 0], [13, 6, 0, 0, 0],
                              [0xdb, 16, 0, 0, 0], [0xdd, 15, 0, 0, 0], test]
                let zone = Fixture.Zone(generators: Fixture.base + [(53, 0)], modulators: routes)
                let synth = try Fixture.synth(Fixture.sf2(zones: [zone]))
                synth.send([0xb0, 11, 127, 91, 0, 93, 0, 0x90, 69, 127])
                for n: UInt8 in [64, 127, 0, 96] {
                    switch source {
                    case 10: synth.send([0xa0, 69, n])
                    case 13: synth.send([0xd0, n])
                    default: synth.send([0xb0, UInt8(source & 127), n])
                    }
                    _ = synth.render(frames: 256)
                    let hz = frequency(synth.render(frames: 8_800))
                    let fraction = Double(direction == 0 ? n : 127 - n) / 128
                    let expected = 440 * exp2(fraction)
                    #expect(abs(hz - expected) < 0.2,
                            "SF2 source \(op), secondary \(secondary), value \(n)")
                }
            }
        }
    }
}
