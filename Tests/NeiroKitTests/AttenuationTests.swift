// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

private func attenuationBank(instrument: Int, preset: Int = 0, modulators: [[Int]] = []) -> Data {
    let patch = Fixture.Patch(name: "Level", bank: 0, program: 0, zones: [
        .init(generators: [(48, preset), (41, 0)])
    ])
    let zone = Fixture.Zone(generators: Fixture.base + [(48, instrument), (53, 0)], modulators: modulators)
    return Fixture.sf2(patches: [patch], zones: [zone])
}

private func start(_ synth: Synthesizer, velocity: UInt8 = 127) {
    synth.send([0xb0, 7, 127, 11, 127, 91, 0, 93, 0, 0x90, 69, velocity])
}

private func level(_ synth: Synthesizer) -> Double {
    20 * log10(Double(peak(synth.render(frames: 1_000))))
}

@Test func storedAttenuationFollowsSoundBlasterLevels() throws {
    let reference = try Fixture.synth()
    start(reference)
    let full = level(reference)
    // A 50-unit step in the bank produces a 2 dB drop on the hardware.
    for (instrument, preset, drop) in [
        (50, 0, 2.0), (0, 100, 4.0), (50, 100, 6.0), (200, 0, 8.0),
        (300, -50, 10.0), (0, 300, 12.0), (7, 0, 0.28), (50, -100, 0.0)
    ] {
        let synth = try Fixture.synth(attenuationBank(instrument: instrument, preset: preset))
        start(synth)
        #expect(abs(full - level(synth) - drop) < 0.001)
    }
}

@Test func attenuationModulatorsKeepTheirFullRange() throws {
    let synth = try Fixture.synth(attenuationBank(instrument: 100))
    start(synth)
    let full = level(synth)
    let drop = 40 * log10(127.0 / 64)
    for cc: UInt8 in [7, 11] {
        synth.send([0xb0, cc, 64])
        #expect(abs(full - level(synth) - drop) < 0.001)
        synth.send([0xb0, cc, 127])
        #expect(abs(full - level(synth)) < 0.001)
    }
    synth.reset()
    start(synth, velocity: 64)
    #expect(abs(full - level(synth) - drop) < 0.01)

    // CC16 adds up to 100 × 127/128 centibels. The preset covers the
    // first 5 dB of that loss, but cannot raise the unmodulated level.
    let mod = [[0x0090, 48, 100, 0, 0]]
    let offset = try Fixture.synth(attenuationBank(instrument: 0, preset: -125, modulators: mod))
    start(offset)
    let zero = level(offset)
    #expect(abs(zero - full - 4) < 0.001)
    offset.send([0xb0, 16, 127])
    let residual = 10.0 * 127 / 128 - 5
    #expect(abs(zero - level(offset) - residual) < 0.001)
    offset.send([0xb0, 16, 0])
    #expect(abs(zero - level(offset)) < 0.001)
}

@Test func preparedLiveVoicesApplyStoredAttenuationOnce() throws {
    let bank = try Fixture.bank(attenuationBank(instrument: 197, preset: 53))
    let address = SoundFontAddress(bank: 0, program: 0)
    let prepared = try bank.preparing([address]).preparing([address])
    let live = try LiveInstrument(prepared: prepared, sampleRate: 48_000, fixedPreset: address)
    let ref = try Synthesizer(soundFont: bank)
    ref.send([0x90, 69, 100])
    #expect(live.send(0x90, 69, 100))
    for volume: UInt8 in [127, 64, 0, 110] {
        ref.send([0xb0, 7, volume])
        #expect(live.send(0xb0, 7, volume))
        var samples = [Float](repeating: .nan, count: 128)
        samples.withUnsafeMutableBufferPointer { live.render(into: $0, at: 0) }
        #expect(samples == ref.render(frames: 64))
        #expect((peak(samples) > 0) == (volume > 0))
    }
}
