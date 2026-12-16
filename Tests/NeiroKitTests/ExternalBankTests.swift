// SPDX-License-Identifier: MIT
import Foundation
import NeiroKit
import Testing

/// Optional local check. This never copies a SoundFont or writes audio to disk.
/// Probe a likely note, then try other keys for split or percussion-only patches.
@Test(.enabled(if: ProcessInfo.processInfo.environment["NEIRO_SF2"] != nil))
func externalBankPresets() throws {
    let path = try #require(ProcessInfo.processInfo.environment["NEIRO_SF2"])
    let bank = try SoundFont(url: URL(fileURLWithPath: path))
    let synth = try Synthesizer(soundFont: bank)
    var block = [Float](repeating: 0, count: 8192)
    var sounded = 0
    for p in bank.presets {
        synth.reset()
        try #require(synth.select(bank: p.bank, program: p.program))
        let primary: [UInt8] = p.bank == 128 ? [38, 36, 42, 46] : [60, 64, 67, 72]
        var peak: Float = 0
        search: for velocity: UInt8 in [110, 64, 127, 32] {
            for key in primary + Array(UInt8(0)...127) {
                synth.send([0x90, key, velocity])
                guard synth.activeVoices > 0 else { continue }
                for _ in 0..<24 {
                    block.withUnsafeMutableBufferPointer { synth.render(into: $0) }
                    guard block.allSatisfy(\.isFinite) else {
                        Issue.record("Non-finite audio for bank \(p.bank), program \(p.program)")
                        return
                    }
                    peak = block.reduce(peak) { max($0, abs($1)) }
                    if peak > 0.0000001 || synth.activeVoices == 0 { break }
                }
                synth.send([0xb0, 120, 0])
                if peak > 0.0000001 { break search }
            }
        }
        if peak > 0 { sounded += 1 }
        else { Issue.record("No audible sample for bank \(p.bank), program \(p.program)") }
    }
    print("External SF2 · \(bank.bitDepth)-bit · \(sounded) of \(bank.presets.count) presets sounded")
    #expect(sounded == bank.presets.count)
}
