// SPDX-License-Identifier: MIT
import NeiroCore

// Common ordering for GS 40 1x 03 and XG 08 nn 30 receive switches.
enum Receive: Int {
    case pitch, channelPressure, programChange, controlChange, polyPressure, notes
    case registered, nonRegistered, modWheel, volumeCC, panCC, expressionCC, holdPedal
    case portamento, sostenutoPedal, softPedal, bankSelect, bankLSB, count
}

struct Switches {
    var mask: UInt32 = (1 << Receive.count.rawValue) - 1

    subscript(_ control: Receive) -> Bool {
        get { mask & (1 << control.rawValue) != 0 }
        set {
            if newValue { mask |= 1 << control.rawValue }
            else { mask &= ~(1 << control.rawValue) }
        }
    }
}

enum Modify: Int {
    case vibratoRate, vibratoDepth, vibratoDelay, brightness, resonance, attackTime, decayTime, releaseTime

    static func gsIndex(_ field: Int) -> Int {
        Int(SIMD8<UInt8>(0, 1, 3, 4, 5, 6, 7, 2)[field])
    }
}

extension SIMD8 where Scalar == Int8 {
    subscript(_ control: Modify) -> Int { Int(self[control.rawValue]) }
}

enum Assignment: Int {
    // The first three values follow XG 08 nn 06. Limited Multi is GS only.
    case single, multi, instrument, limited
}

// The last program request may have been ignored, and CC0/32 may already
// describe the next request. Preserve the address of the sounding tone.
struct ToneAddress {
    enum Source: Int { case none, midi, direct }
    var source: Source = .none
    var percussion: PercussionMap = .native
    var request = Request()
    var previousLSB = 0
    var bank = 0, program = 0

    // XG Format 1.26, Drum Default Data, Electro and Analog.
    // Test the original program, including when the SF2 uses an alias.
    var extendedScratches: Bool {
        (percussion == .xgDrums || percussion == .drums) &&
            request.map == Profile.xg && (request.program == 24 || request.program == 25)
    }
}

// Drum edits belong to a synth, never to the shared SoundFont.
struct DrumKey {
    var coarse: Int8 = 0, fine: Int8 = 0
    var level: UInt8 = 127, pan: UInt8 = 64, reverb: UInt8 = 127, chorus: UInt8 = 127, delay: UInt8 = 127
    var group: UInt8 = 0
    var cutoff: Int8 = 0, resonance: Int8 = 0, attack: Int8 = 0, decay: Int8 = 0, release: Int8 = 0
    var noteOn = true, noteOff = true, single = true
    var velocityPitch: Int8 = 0, velocityCutoff: Int8 = 0
}

struct DrumSetup {
    let keys: UnsafeMutablePointer<DrumKey>

    // A reset often arrives with the first Note On. Reuse a pristine
    // map instead of rewriting 128 keys for each of the 36 drum setups.
    private enum Layout: Equatable { case plain, gm, xg, xgElectronic, gs(GSDrumGroups) }
    private var layout = Layout.plain
    private var edited: UInt128 = 0

    init(keys: UnsafeMutablePointer<DrumKey>) { self.keys = keys }

    mutating func invalidateKeys() { edited = .max }
    mutating func invalidateKey(_ note: Int) { edited |= 1 << note }
    var preset: Tone?
    var tone = ToneAddress()

    // An explicit Rcv NOTE OFF = ON overrides the standard XG decay.
    // The ordinary switch alone cannot distinguish it from the initial
    // value of a custom kit. Each DrumS setup owns these edits.
    var receiveOff: UInt128 = 0

    // MU100 Sound List, XG Drum Map. Brush swirls, the roll, whistles
    // and long guiro take Note Off. Let unlooped hits decay naturally.
    static func oneShot(_ note: Int) -> Bool {
        switch note {
        case 13...25, 27, 30...70, 73, 75...84: true
        default: false
        }
    }

    // Compute the same groups for choking old voices and for the new
    // voice. An older snapshot may still have the generic GM1 groups.
    func hit(_ address: borrowing ToneAddress, _ note: Int) -> DrumKey {
        var key = keys[note]
        if address.percussion.isGM2 {
            key.group = PercussionMap.gm2Group(address.request.program, note)
        }
        return key
    }

    func settings(_ ch: borrowing Channel, _ note: Int, _ mode: UInt8) -> DrumKey {
        var settings = hit(ch.tone, note)
        // A looped SF2 layer still needs an endpoint. Respect explicit
        // edits and the original layout of direct or custom selections.
        let layout = ch.tone.percussion
        var shared = false
        if layout.isGM2 {
            if mode & 1 == 0, (27...88).contains(note), !PercussionMap.gm2Gated(ch.tone.request.program, note) {
                settings.noteOff = false
            }
            return settings
        }
        if layout == .partialStandard, let source = ch.preset {
            shared = source.pointee.sharedXGKeys & (1 << note) != 0
        }
        if ch.xgPart && mode & 1 == 0 && (layout == .drums || layout == .xgDrums || layout == .sakura || shared) &&
            Self.oneShot(note) && receiveOff & (1 << note) == 0 {
            settings.noteOff = false
        }
        return settings
    }

    mutating func resetKeys(gm: Bool = false, xg: Bool = false, gs: GSDrumGroups = .none,
                            extendedScratches: Bool = false) {
        let target: Layout = if gs != .none { .gs(gs) }
            else if xg { extendedScratches ? .xgElectronic : .xg }
            else { gm ? .gm : .plain }
        if layout == target && edited == 0 { return }
        if case .gs = layout, layout != target { edited = .max }
        // Sparse edits are common. Prefer a sequential fill for dense
        // changes, restored snapshots and changes of a GS layout.
        if edited.nonzeroBitCount > 8 {
            keys.update(repeating: DrumKey(), count: 128)
            edited = 0
        } else {
            while edited != 0 {
                keys[edited.trailingZeroBitCount] = DrumKey()
                edited &= edited &- 1
            }
        }
        if layout != target && (layout == .xg || layout == .xgElectronic || layout == .gm) {
            // On a profile change only these keys differ from plain.
            keys[13].group = 0
            keys[14].group = 0
            keys[17].group = 0
            keys[18].group = 0
            keys[42].group = 0
            keys[44].group = 0
            keys[46].group = 0
            keys[78].group = 0
            keys[79].group = 0
            keys[80].group = 0
            keys[81].group = 0
        }
        layout = target
        receiveOff = 0
        gs.apply(keys)
        // GM Level 1 Developer Guidelines, mutually-exclusive percussion.
        // XG uses the same first two groups. Each setup is independent,
        // including when a SoundFont has no SF2 exclusiveClass.
        if gm || xg {
            keys[42].group = 1
            keys[44].group = 1
            keys[46].group = 1
            keys[80].group = 2
            keys[81].group = 2
        }
        if xg {
            keys[13].group = 3
            keys[14].group = 3
            keys[17].group = 4
            keys[18].group = 4
            if extendedScratches {
                keys[78].group = 4
                keys[79].group = 4
            }
        }
    }

    mutating func reset(gm: Bool = false, xg: Bool = false, gs: GSDrumGroups = .none) {
        resetKeys(gm: gm, xg: xg, gs: gs)
        preset = nil
        tone = ToneAddress()
    }
}

typealias Kit = UnsafeMutablePointer<DrumSetup>

// Value storage for the whole MIDI controller space. Copying a channel
// never shares a mutable array or triggers a copy-on-write allocation.
struct MIDIValues {
    var low = SIMD64<UInt8>()
    var high = SIMD64<UInt8>()

    subscript(_ i: Int) -> Int {
        get { i < 64 ? Int(low[i]) : Int(high[i - 64]) }
        set {
            if i < 64 { low[i] = UInt8(newValue) }
            else { high[i - 64] = UInt8(newValue) }
        }
    }
}

struct Channel {
    var cc = MIDIValues(), pressure = MIDIValues()
    var receive = Switches()
    var xgControls = XGControls()
    var xgPitch = XGPitchEG()
    var vlTuning = VLIntonation()
    var vl = VLEdits()
    var vlControls = VLControls()
    var xgPart = false
    var usesVL: Bool { xgPart && tone.source == .midi && tone.request.kind == Kind.vl }
    var usesSG: Bool { tone.request.kind == Kind.sg && tone.source == .midi && xgPart }
    var gsControls = GSControls()
    var gsPart = false
    var usesGS: Bool { gsPart || gsControls.changed }
    var hasPartControls: Bool { xgControls.changed || gsControls.changed }
    func assignable(_ cc: Int) -> Bool {
        (xgControls.changed && (cc == xgControls.ac1 || cc == xgControls.ac2)) ||
        (gsControls.changed && (cc == gsControls.firstCC || cc == gsControls.secondCC)) ||
        vlControls.uses(cc)
    }
    var input = 0, aftertouch = 0
    var selection = NeiroSelection()
    var user = GSUserTone()
    var tone = ToneAddress(), kitTone = ToneAddress()
    var program = 0, rhythm = 0, mapZero = 3, lastLSB = 0, kitProgram = 0
    var lastKit: Tone?, preset: Tone?
    var drum: Kit?

    var paramMSB = 127, paramLSB = 127
    var assignment: Assignment = .multi
    var nrpn = false, mono = false, randomPan = false
    var bend = 8192, bendSemitones = 2, bendCents = 0, fine = 8192, coarse = 64, shift = 0
    var masterCents: Float = 0, detuneHz: Float = 0
    var lowKey = 0, highKey = 127, dry = 127, velocityDepth = 64, velocityOffset = 64
    var lowVelocity = 0, highVelocity = 127
    var lastKey = -1, portamentoSource = -1
    var scale = SIMD16<Int8>()
    var modify = SIMD8<Int8>()

    init() {
        cc[7] = 100
        cc[10] = 64
        cc[11] = 127
        for i in 71...74 { cc[i] = 64 }
    }

    subscript(_ control: Modify) -> Int {
        get { Int(modify[control.rawValue]) }
        set { modify[control.rawValue] = Int8(newValue) }
    }
}

struct ControlChanges {
    static let pitch: UInt8 = 1, vibrato: UInt8 = 2, level: UInt8 = 4
    static let pan: UInt8 = 8, sends: UInt8 = 16, auxiliary: UInt8 = 32
    static let filter: UInt8 = 128
    // A custom modulator can read the CC or alter the destination
    // directly. Restrict partial filter updates to the built-in routes.
    static let tone = filter | latched
    static let all: UInt8 = 255
    var pending: UInt32 = 0
    var fields = SIMD32<UInt8>()
}
