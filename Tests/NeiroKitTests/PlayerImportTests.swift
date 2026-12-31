// SPDX-License-Identifier: MIT
#if os(macOS) && canImport(NeiroPlayer)
import Foundation
import NeiroKit
@testable import NeiroPlayer
import Testing

@MainActor private func waitForBanks(_ library: Library) async throws {
    for _ in 0..<500 {
        if !library.loading { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw NeiroError.output("Bank load timed out")
}

@MainActor private func withPlayerBanks(_ body: @MainActor (Library, UserDefaults, [URL]) async throws -> Void)
    async throws {
    let suite = "io.github.shunnag.NeiroPlayer.tests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
    let urls = ["Base", "Extra", "Third"].map { root.appendingPathComponent($0 + ".sf2") }
    try Fixture.sf2().write(to: urls[0])
    try Fixture.sf2(cycles: 2, patches: [Wire.patch(0, 1, "New"), Wire.patch(8, 3, "Special")]).write(to: urls[1])
    try Fixture.sf2(cycles: 3, patches: [Wire.patch(0, 0, "Different")]).write(to: urls[2])
    let library = Library(defaults: defaults)
    library.open(urls)
    try await waitForBanks(library)
    try #require(library.error == nil && library.references.count == urls.count)
    try await body(library, defaults, urls)
}

@Test @MainActor func playerImportsRestoreBeforeMappingsAndRevertWithoutWritingFiles() async throws {
    try await withPlayerBanks { library, defaults, urls in
        let originalData = try urls.map { try Data(contentsOf: $0) }
        let original = try #require(library.bank)
        let add = SoundFontAddress(bank: 8, program: 3)
        let replace = SoundFontAddress(bank: 0, program: 0)
        let imports = [add: library.references[1].id, replace: library.references[2].id]
        try await library.applyImports(imports, to: original)
        let bank = try #require(library.bank)
        #expect(bank !== original && bank.hasRegion(at: add))
        #expect(bank.presets.first?.name == "Different")
        #expect(bank.presets.count == 4 && bank.presets[1].name == "Octave")
        let mapping = MIDIMapping(map: .xg, program: 66, target: add)
        let settings = MIDIConfiguration(profile: .xg, mappings: [mapping])
        try library.apply(settings, to: bank)
        let copy = Library(defaults: defaults)
        try await waitForBanks(copy)
        let reopened = try #require(copy.bank)
        #expect(copy.error == nil && copy.imports == imports)
        #expect(copy.configuration == settings && reopened.presets == bank.presets)
        // Removing a required target must not invalidate the saved rules.
        await #expect(throws: NeiroError.self) { try await copy.applyImports([:], to: reopened) }
        #expect(copy.imports == imports && copy.bank === reopened)
        try copy.apply(.init(), to: reopened)
        try await copy.applyImports([:], to: reopened)
        #expect(copy.bank?.presets == original.presets && copy.imports.isEmpty)
        let plain = Library(defaults: defaults)
        try await waitForBanks(plain)
        #expect(plain.imports.isEmpty && plain.bank?.presets == original.presets)
        #expect(try urls.map { try Data(contentsOf: $0) } == originalData)
    }
}

@Test @MainActor func playerRejectsStaleOrIncompleteImportsAndCanRecoverAMissingDonor() async throws {
    try await withPlayerBanks { library, defaults, urls in
        let initial = try #require(library.bank)
        let add = SoundFontAddress(bank: 8, program: 3)
        let missing = SoundFontAddress(bank: 8, program: 19)
        let donor = library.references[1].id
        for bad in [[add: UUID()], [add: library.references[0].id], [add: donor, missing: donor]] {
            await #expect(throws: NeiroError.self) { try await library.applyImports(bad, to: initial) }
            #expect(library.bank === initial && library.imports.isEmpty)
        }
        try await library.applyImports([add: donor], to: initial)
        await #expect(throws: NeiroError.self) { try await library.applyImports([:], to: initial) }
        #expect(library.imports == [add: donor])
        let profile = MIDIConfiguration(profile: .sc88)
        try library.apply(profile, to: try #require(library.bank))
        let backup = try Data(contentsOf: urls[1])
        try FileManager.default.removeItem(at: urls[1])
        let degraded = Library(defaults: defaults)
        try await waitForBanks(degraded)
        let plain = try #require(degraded.bank)
        #expect(degraded.error != nil && degraded.imports == [add: donor])
        #expect(degraded.importsPending && degraded.activeImports.isEmpty)
        #expect(!plain.hasRegion(at: add) && degraded.configuration == profile)
        try backup.write(to: urls[1])
        degraded.error = nil
        degraded.open([urls[1]])
        try await waitForBanks(degraded)
        let newID = try #require(degraded.selected)
        degraded.select(library.references[0].id)
        try await waitForBanks(degraded)
        if newID != donor {
            // A replaced file may receive a different bookmark on some volumes.
            let current = try #require(degraded.bank)
            degraded.error = nil
            try await degraded.applyImports([add: newID], to: current)
        }
        #expect(!degraded.importsPending && degraded.activeImports == [add: newID])
        #expect(degraded.error == nil && degraded.bank?.hasRegion(at: add) == true)
    }
}
@Test @MainActor func playerReplacingARemovedSourcePreservesOtherImportsAndRequiredTargets() async throws {
    try await withPlayerBanks { library, defaults, urls in
        let baseID = library.references[0].id
        let sourceID = library.references[1].id
        let third = library.references[2].id
        let addition = SoundFontAddress(bank: 8, program: 3)
        let replace = SoundFontAddress(bank: 0, program: 0)
        let initial = try #require(library.bank)
        try await library.applyImports([addition: sourceID, replace: third], to: initial)
        let mapping = MIDIMapping(map: .xg, program: 0, target: addition)
        let settings = MIDIConfiguration(profile: .xg, mappings: [mapping])
        let full = try #require(library.bank)
        try library.apply(settings, to: full)
        library.select(sourceID)
        try await waitForBanks(library)
        library.remove()
        try await waitForBanks(library)
        let original = try #require(library.bank)
        #expect(library.selected == baseID && library.importsPending)
        #expect(library.activeImports.isEmpty && original.presets.first?.name != "Different")
        await #expect(throws: NeiroError.self) { try await library.applyImports([replace: third], to: original) }
        #expect(library.bank === original && library.imports.count == 2)
        library.open([urls[1]])
        try await waitForBanks(library)
        let other = try #require(library.selected)
        #expect(other != sourceID)
        library.select(baseID)
        try await waitForBanks(library)
        let pending = try #require(library.bank)
        try await library.applyImports([addition: other, replace: third], to: pending)
        #expect(library.configuration == settings && !library.importsPending)
        let saved = Library(defaults: defaults)
        try await waitForBanks(saved)
        #expect(saved.error == nil && saved.configuration == settings)
        #expect(saved.bank?.presets == full.presets && saved.activeImports == library.imports)
    }
}

@Test @MainActor func playerImportDestinationsSurviveReloadAndKeepLegacyRecordsReadable() async throws {
    try await withPlayerBanks { library, defaults, urls in
        let files = try urls.map { try Data(contentsOf: $0) }
        let base = try #require(library.bank)
        let key = "soundFontImports." + library.references[0].id.uuidString
        let piano = SoundFontAddress(bank: 0, program: 0)
        let first = SoundFontAddress(bank: 8, program: 107)
        let second = SoundFontAddress(bank: 96, program: 107)
        let direct = SoundFontAddress(bank: 8, program: 3)
        let id = library.references[2].id
        let other = library.references[1].id
        let assignments: Library.Assignments = [first: .init(id: id, address: piano),
                                                second: .init(id: id, address: piano),
                                                direct: .init(id: other, address: direct)]
        try await library.applyAssignments(assignments, to: base)
        let full = try #require(library.bank)
        #expect(full.presets.count == 6 && full.decodedSampleBytes == 800)
        #expect(full.presets.first == base.presets.first)
        #expect(full.presets.filter { $0.name == "Different" }.count == 2)
        #expect(library.activeImports == [first: id, second: id, direct: other])
        let copy = Library(defaults: defaults)
        try await waitForBanks(copy)
        let reopened = try #require(copy.bank)
        #expect(copy.assignments == assignments && copy.error == nil)
        #expect(reopened.presets == full.presets)
        try await copy.applyAssignments([direct: .init(id: other, address: direct)], to: reopened)
        let old = try #require(defaults.data(forKey: key))
        #expect(try JSONDecoder().decode(Library.Imports.self, from: old) == [direct: other])
        let legacy = Library(defaults: defaults)
        try await waitForBanks(legacy)
        #expect(legacy.assignments[direct]?.address == direct)
        #expect(legacy.assignments.count == 1 && legacy.error == nil)
        #expect(try urls.map { try Data(contentsOf: $0) } == files)
    }
}

@Test @MainActor func playerImportDestinationsRejectMissingSourcesWithoutLosingSettings() async throws {
    try await withPlayerBanks { library, defaults, _ in
        let base = try #require(library.bank)
        let key = "soundFontImports." + library.references[0].id.uuidString
        let piano = SoundFontAddress(bank: 0, program: 0)
        let flute = SoundFontAddress(bank: 0, program: 75)
        let id = library.references[2].id
        let assignments: Library.Assignments = [flute: .init(id: id, address: piano)]
        try await library.applyAssignments(assignments, to: base)
        let combined = try #require(library.bank)
        let saved = try #require(defaults.data(forKey: key))
        let rules = MIDIConfiguration(mappings: [MIDIMapping(map: .xg, program: 75, target: flute)])
        try library.apply(rules, to: combined)
        for plan: Library.Assignments in [[flute: .init(id: id, address: flute)], [:]] {
            do {
                try await library.applyAssignments(plan, to: combined)
                Issue.record("Accepted an unavailable donor sound or an invalidated mapping")
            } catch {
                #expect(library.bank === combined && library.assignments == assignments)
                #expect(library.configuration == rules && defaults.data(forKey: key) == saved)
            }
        }
        let copy = Library(defaults: defaults)
        try await waitForBanks(copy)
        #expect(copy.configuration == rules && copy.assignments == assignments && copy.error == nil)
    }
}

@Test @MainActor func playerOverlayRestoresPartialDrumsAndLegacyImportsTogether() async throws {
    try await withPlayerBanks { library, defaults, urls in
        let files = try urls.map { try Data(contentsOf: $0) }
        let initial = try #require(library.bank)
        let piano = SoundFontAddress(bank: 0, program: 0)
        let octave = SoundFontAddress(bank: 0, program: 1)
        let drum = SoundFontAddress(bank: 128, program: 0)
        let extra = SoundFontAddress(bank: 8, program: 3)
        let id = library.references[2].id
        let keys = try SoundFontKeyMapping.parseList("48=36,49=35")
        let plan: Library.Assignments = [
            drum: .init(id: id, address: piano, overlay: .keys(keys)),
            extra: .init(id: library.references[1].id, address: extra),
            octave: .init(id: id, address: piano, overlay: .ranges),
            piano: .init(id: id, address: piano)
        ]
        try await library.applyAssignments(plan, to: initial)
        let copy = Library(defaults: defaults)
        try await waitForBanks(copy)
        let restored = try #require(copy.bank)
        #expect(copy.assignments == plan && copy.error == nil)
        #expect(restored.presets.first?.name == "Different")
        #expect(restored.presets.last?.name == "Test Drum")
        #expect(restored.hasRegion(at: extra))
        func attack(_ bank: SoundFont, _ slot: SoundFontAddress, _ key: UInt8) throws -> [Float] {
            let synth = try Synthesizer(soundFont: bank)
            try #require(synth.select(bank: slot.bank, program: slot.program))
            synth.send([0x90, key, 100])
            return synth.render(frames: 768)
        }
        let donor = try SoundFont(url: urls[2])
        #expect(try attack(restored, drum, 36) == attack(donor, piano, 48))
        #expect(try attack(restored, drum, 38) == attack(initial, drum, 38))
        #expect(try attack(restored, octave, 64) == attack(donor, piano, 64))
        #expect(try urls.map { try Data(contentsOf: $0) } == files)
    }
}

@Test @MainActor func playerOverlaySameAddressPreservesItsModeAndFailedEditsKeepThePreviousPlan() async throws {
    try await withPlayerBanks { library, defaults, _ in
        let bank = try #require(library.bank)
        let key = "soundFontImports." + library.references[0].id.uuidString
        let slot = SoundFontAddress(bank: 0, program: 0)
        let id = library.references[2].id
        let plan: Library.Assignments = [slot: .init(id: id, address: slot, overlay: .keys([.init(source: 69, destination: 60)]))]
        try await library.applyAssignments(plan, to: bank)
        let data = try #require(defaults.data(forKey: key))
        #expect((try? JSONDecoder().decode(Library.Imports.self, from: data)) == nil)
        #expect((try? JSONDecoder().decode(Library.Assignments.self, from: data)) == nil)
        let copy = Library(defaults: defaults)
        try await waitForBanks(copy)
        let combined = try #require(copy.bank)
        #expect(copy.assignments == plan && copy.error == nil)
        let invalid: Library.Assignments = [slot: .init(id: id, address: slot, overlay: .keys([]))]
        await #expect(throws: NeiroError.self) { try await copy.applyAssignments(invalid, to: combined) }
        #expect(copy.bank === combined && copy.assignments == plan)
        #expect(defaults.data(forKey: key) == data)
        try await copy.applyAssignments([:], to: combined)
        #expect(copy.bank === copy.original && defaults.data(forKey: key) == nil)
    }
}

@Test @MainActor func playerOverlayFillsOnlyRequestedEmptyKitsBeforeApplyingKeys() async throws {
    try await withPlayerBanks { library, defaults, urls in
        let base = try #require(library.bank)
        let slot = SoundFontAddress(bank: 0, program: 0)
        let standard = SoundFontAddress(bank: 128, program: 0)
        let electro = SoundFontAddress(bank: 128, program: 24)
        let analog = SoundFontAddress(bank: 128, program: 25)
        let id = library.references[2].id
        let mode = Library.Overlay.keys([.init(source: 48, destination: 36)])
        let partial = Library.ImportSource(id: id, address: slot, overlay: mode)
        let filled = Library.ImportSource(id: id, address: slot, overlay: mode, copyStandardKit: true)
        try await library.applyAssignments([electro: partial], to: base)
        let bare = try #require(library.bank)
        #expect(bare.hasRegion(at: electro, key: 36) && !bare.hasRegion(at: electro, key: 38))
        let plan = [electro: filled, analog: filled, standard: Library.ImportSource(id: id, address: slot)]
        try await library.applyAssignments(plan, to: bare)
        let reopened = Library(defaults: defaults)
        try await waitForBanks(reopened)
        let result = try #require(reopened.bank)
        #expect(reopened.assignments == plan)
        #expect(result.decodedSampleBytes == 1_200)
        func hit(_ bank: SoundFont, _ preset: SoundFontAddress, _ key: UInt8) throws -> [Float] {
            let synth = try Synthesizer(soundFont: bank)
            try #require(synth.select(bank: preset.bank, program: preset.program))
            synth.send([0x90, key, 100])
            return synth.render(frames: 768)
        }
        let donor = try SoundFont(url: urls[2])
        for target in [electro, analog] {
            #expect(try hit(result, target, 36) == hit(donor, slot, 48))
            #expect(try hit(result, target, 38) == hit(base, standard, 38))
        }
        #expect(try hit(result, standard, 38) == hit(donor, slot, 38))
        for target in [standard, slot, SoundFontAddress(bank: 0, program: 17)] {
            await #expect(throws: NeiroError.self) {
                try await reopened.applyAssignments([target: filled], to: result)
            }
            #expect(reopened.assignments == plan && reopened.bank === result)
        }
    }
}
#endif
