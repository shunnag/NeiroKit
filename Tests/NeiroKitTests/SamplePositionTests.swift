// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

// Insert sparse holes inside smpl and sm24, leaving the sound and relative
// loop addresses unchanged. Neither the mapping nor preparation should cause
// the overall file layout to affect pitch, onset or phase.
private func relocated(_ original: Data, depth: Int) throws -> SoundFont {
    var data = original
    func chunk(_ id: String) throws -> Int {
        try #require(data.range(of: Data(id.utf8))).lowerBound
    }
    let high = try chunk("smpl") + 8
    let low = depth == 24 ? try chunk("sm24") + 8 : data.count
    let shifted: UInt8 = depth == 24 ? 0xc0 : 0x80
    data[7] |= shifted
    data[try chunk("sdta") - 1] |= shifted
    data[high - 1] |= 0x80
    if depth == 24 { data[low - 1] |= 0x40 }
    let header = try chunk("shdr") + 8
    for sample in [header, header + 46] {
        for field in [20, 24, 28, 32] { data[sample + field + 3] |= 0x40 }
    }
    return try Fixture.withFile(data.prefix(high)) { url in
        let file = try FileHandle(forWritingTo: url)
        try file.seek(toOffset: UInt64(high) + (1 << 31))
        try file.write(contentsOf: data[high..<low])
        if depth == 24 {
            try file.seek(toOffset: UInt64(low) + (3 << 30))
            try file.write(contentsOf: data[low...])
        }
        try file.close()
        return try SoundFont(url: url)
    }
}

@Test func samplePoolPlacementCannotChangeFractionalPosition() throws {
    let preset = SoundFontAddress(bank: 0, program: 0)
    for depth in [16, 24] {
        let data = Fixture.sf2(depth: depth, cycles: 3, zones: [
            .init(generators: Fixture.base + [(17, -500), (53, 0)]),
            .init(generators: Fixture.base + [(17, 500), (53, 1)])
        ])
        let near = try Fixture.bank(data)
        let far = try relocated(data, depth: depth)
        let prepared = try far.preparing([preset])
        #expect(prepared.bitDepth == depth)
        for rate in [44_100, 48_000, 96_000] {
            func play(_ bank: SoundFont, split: Bool) throws -> [Float] {
                let synth = try Synthesizer(soundFont: bank, sampleRate: rate, polyphony: 16)
                synth.send([0xb0, 91, 0, 93, 0, 0x90, 69, 127, 74, 92])
                var samples: [Float] = []
                func render(_ frames: Int) {
                    var left = frames
                    while left > 0 {
                        let n = split ? min(left, 47) : left
                        samples += synth.render(frames: n)
                        left -= n
                    }
                }
                render(28_115)
                synth.send([0xe0, 33, 88])
                synth.advance(frames: 77_117)
                render(4141)
                synth.releaseNotes()
                render(rate / 20)
                return samples
            }
            let normal = try play(near, split: false)
            #expect(peak(normal) > 0.05 && peak(normal, channel: 1) > 0.05)
            for bank in [far, prepared] {
                let shifted = try play(bank, split: true)
                #expect(shifted.elementsEqual(normal), "depth \(depth), rate \(rate)")
            }
        }
    }
}

// Three overlapping regions share one pool, but the imported piano and
// the original piano have independent storage. Keep only the union of each.
@Test func importingShiftedAndOverlappingRegionsKeepsEachWaveform() throws {
    let piano = SoundFontAddress(bank: 0, program: 0)
    let octave = SoundFontAddress(bank: 0, program: 1)
    let notes = [piano, octave]
    let perBank = (96 - 5) * MemoryLayout<Float>.stride
    func region(_ start: Int, _ end: Int, _ pan: Int) -> Fixture.Zone {
        Fixture.Zone(generators: Fixture.base + [
            (0, start), (1, end - 100), (2, start), (3, end - 100), (17, pan), (53, 0)
        ])
    }
    let ranges = [region(29, 96, 500), region(5, 80, -500), region(15, 58, 0)]
    func hear(_ bank: SoundFont, _ p: SoundFontAddress) throws -> [Float] {
        let s = try Synthesizer(soundFont: bank, sampleRate: 48_000, polyphony: 16)
        try #require(s.select(bank: p.bank, program: p.program))
        s.send([0xb0, 91, 0, 93, 0, 0x90, 58, 106, 78, 90])
        var pcm = s.render(frames: 2053)
        s.send([0xe0, 27, 95])
        s.advance(frames: 47_117)
        pcm += s.render(frames: 1025)
        s.releaseNotes()
        pcm += s.render(frames: 1279)
        return pcm
    }
    let ordinary = try Fixture.bank(Fixture.sf2(depth: 16, cycles: 1, zones: ranges))
    let other = Fixture.sf2(depth: 24, cycles: 3, zones: ranges)
    let near = try Fixture.bank(other)
    let far = try relocated(other, depth: 24)
    let referenceA = try hear(ordinary, piano)
    let referenceB = try hear(near, octave)
    #expect(peak(referenceA) > 0.01 && peak(referenceB) > 0.01)
    #expect(!referenceA.elementsEqual(referenceB))
    for donor in [far, try far.preparing(notes)] {
        #expect(throws: NeiroError.self) {
            try ordinary.importing([octave], from: donor, maximumSampleBytes: perBank - 1)
        }
        let mixed = try ordinary.importing([octave], from: donor, maximumSampleBytes: perBank)
        #expect(mixed.decodedSampleBytes == perBank)
        #expect(throws: NeiroError.self) {
            try mixed.preparing(notes, maximumSampleBytes: 2 * perBank - 1)
        }
        let unpacked = try mixed.preparing(notes, maximumSampleBytes: 2 * perBank)
        let again = try unpacked.preparing([octave, piano])
        #expect(again.preparedSampleBytes == 2 * perBank)
        for bank in [mixed, unpacked, again] {
            let a = try hear(bank, piano)
            let b = try hear(bank, octave)
            #expect(a.elementsEqual(referenceA))
            #expect(b.elementsEqual(referenceB))
        }
    }
}
