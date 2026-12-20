// SPDX-License-Identifier: MIT
import NeiroKit
import Testing

private let later: [MIDIProfile] = [.sc55Map, .sc88, .sc88Pro, .xg]
private let lite: [MIDIProfile] = [.xgLite, .xgLiteExtended]
private let a: [UInt8] = [0x90, 69, 110]
private let chord: [UInt8] = [0x90, 57, 96, 69, 99, 81, 103]
private let dry: [UInt8] = [0xb0, 91, 0, 93, 0]

private func modePlayer(_ bank: SoundFont, _ profile: MIDIProfile) throws -> Synthesizer {
    let s = try Synthesizer(soundFont: bank, sampleRate: 44_000, polyphony: 16,
                            configuration: .init(profile: profile))
    s.send(dry)
    return s
}

@Test func channelModeMonoAndPolyClearHeldSoundOnLaterGSAndXG() throws {
    let bank = try Fixture.bank()
    for profile in later + lite {
        let s = try modePlayer(bank, profile)
        let pedals: [UInt8] = lite.contains(profile) ? [64] : [64, 66]
        for cc: UInt8 in [126, 127] {
            for pedal in pedals {
                s.send(a)
                _ = s.render(frames: 1024)
                s.send([0xb0, pedal, 127, 0x80, 69, 0])
                #expect(peak(s.render(frames: 1024)) > 0.01)
                s.send([0xb0, cc, 0])
                #expect(s.activeVoices == 0)
                #expect(peak(s.render(frames: 256)) == 0)
                // All Sound Off leaves the controller state intact.
                if pedal == 64 {
                    s.send(a + [0x80, 69, 0])
                    #expect(peak(s.render(frames: 1024)) > 0.01)
                }
                s.send([0xb0, pedal, 0])
                _ = s.render(frames: 1024)
                #expect(s.activeVoices == 0)
            }
        }
    }
}

@Test func channelModeOriginalSC55AndOmniKeepThePedals() throws {
    let bank = try Fixture.bank()
    for profile in [.sc55] + later + lite {
        let s = try modePlayer(bank, profile)
        let commands: [UInt8] = profile == .sc55 ? [123, 124, 125, 126, 127] : [123, 124, 125]
        for cc in commands {
            s.send([0xb0, 64, 127] + a)
            _ = s.render(frames: 1024)
            s.send([0xb0, cc, 0])
            #expect(s.activeVoices == 1)
            #expect(peak(s.render(frames: 1024)) > 0.01)
            s.send([0xb0, 64, 0])
            _ = s.render(frames: 1024)
            #expect(s.activeVoices == 0)
        }
    }
}

@Test func channelModeOmniAndMonoNumbersRetainModelSpecificBehavior() throws {
    let bank = try Fixture.bank()
    for profile in [.sc55] + later + lite {
        let s = try modePlayer(bank, profile)
        for value: UInt8 in [0, 1, 16, 17, 127] {
            s.send([0xb0, 127, 0] + a)
            _ = s.render(frames: 1024)
            s.send([0xb0, 126, value])
            if profile != .sc55 { #expect(s.activeVoices == 0) }
            _ = s.render(frames: 1024)
            s.send(chord)
            _ = s.render(frames: 1024)
            let remainsPoly = lite.contains(profile) || (profile == .xg && value > 16)
            #expect(s.activeVoices == (remainsPoly ? 3 : 1))
            s.send([0xb0, 127, 0])
            _ = s.render(frames: 1024)
            s.send(chord)
            _ = s.render(frames: 1024)
            #expect(s.activeVoices == 3)
            s.send([0xb0, 120, 0, 125, 0, 0x91, 69, 100])
            #expect(s.activeVoices == 1)
            s.send([0xb1, 120, 0])
        }
    }
    let xg = try modePlayer(bank, .xg)
    xg.send([0xb0, 126, 16] + a)
    _ = xg.render(frames: 512)
    xg.send([0xb0, 126, 17])
    #expect(xg.activeVoices == 0)
    xg.send(chord)
    _ = xg.render(frames: 1024)
    #expect(xg.activeVoices == 1)
}

@Test func channelModeTargetsOnlyReceivingPartsAndKeepsEachMap() throws {
    let bank = try Fixture.bank()
    let s = try modePlayer(bank, .sc88Pro)
    s.send(Wire.select(0, 1, 0) + a)
    #expect(s.selection()?.map == .sc55Map)
    s.send(a, port: .b)
    s.send([0x91, 69, 110])
    _ = s.render(frames: 512)
    #expect(s.activeVoices == 3)
    s.send([0xb0, 126, 1])
    #expect(s.activeVoices == 2)
    #expect(s.selection()?.map == .sc55Map)
    s.send([0xb0, 127, 0], port: .b)
    #expect(s.activeVoices == 1)
    s.send([0xb1, 120, 0])
    #expect(s.activeVoices == 0)

    let xg = try modePlayer(bank, .xg)
    xg.send(Wire.xg([8, 1, 4, 0]) + a)
    #expect(xg.activeVoices == 2)
    xg.send([0xb0, 126, 1])
    #expect(xg.activeVoices == 0)
    xg.send(chord)
    _ = xg.render(frames: 1024)
    #expect(xg.activeVoices == 2)
}

@Test func channelModeTreatsDrumsAsPolyAndLeavesOtherControlsAlone() throws {
    let s = try modePlayer(Fixture.bank(), .xg)
    s.send([0xb9, 126, 0, 0x99, 36, 104, 38, 104, 51, 104])
    _ = s.render(frames: 500)
    #expect(s.activeVoices == 3)
    s.send([0xb9, 127, 0])
    #expect(s.activeVoices == 0)
    s.send([0xb0, 7, 0, 126, 1] + chord)
    #expect(peak(s.render(frames: 1024)) == 0)
    s.send([0xb0, 7, 100])
    #expect(peak(s.render(frames: 1024)) > 0)
}

@Test func channelModeOnASilentPartLeavesSharedTailsAndModulationIntact() throws {
    let bank = try Fixture.bank()
    for profile in later {
        for cc: UInt8 in [126, 127] {
            let reference = try modePlayer(bank, profile)
            let switched = try modePlayer(bank, profile)
            for s in [reference, switched] {
                s.send([0xb1, 91, 127, 93, 127, 0x91, 69, 115])
                _ = s.render(frames: 4096)
                s.send([0x81, 69, 0])
                _ = s.render(frames: 2048)
                #expect(s.activeVoices == 0)
            }
            switched.send([0xb0, cc, 0])
            let tail = reference.render(frames: 2048)
            #expect(peak(tail) > 0.0001)
            #expect(switched.render(frames: 2048).elementsEqual(tail))
            for s in [reference, switched] {
                s.send([0x91, 76, 102])
            }
            #expect(switched.render(frames: 4096).elementsEqual(reference.render(frames: 4096)))
            // An explicit All Sound Off on the last part still silences it.
            switched.send([0xb1, 120, 0])
            #expect(peak(switched.render(frames: 2048)) == 0)
        }
    }
}
