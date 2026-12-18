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
}

enum Assignment: Int { case single, multi, instrument }

// The last program request may have been ignored, and CC0/32 may already
// describe the next request. Preserve the address of the sounding tone.
struct ToneAddress {
    enum Source: Int { case none, midi, direct }
    var source: Source = .none
    var percussion: PercussionMap = .native
    var request = Request()
    var previousLSB = 0
    var bank = 0, program = 0
}

// Drum edits belong to a synth, never to the shared SoundFont.
struct DrumKey {
    var coarse: Int8 = 0, fine: Int8 = 0
    var level: UInt8 = 127, pan: UInt8 = 64, reverb: UInt8 = 127, chorus: UInt8 = 127, delay: UInt8 = 127
    var group: UInt8 = 0
    var cutoff: Int8 = 0, resonance: Int8 = 0, attack: Int8 = 0, decay: Int8 = 0, release: Int8 = 0
    var noteOn = true, noteOff = true, single = true
}

struct DrumSetup {
    let keys: UnsafeMutablePointer<DrumKey>
    var preset: Tone?
    var tone = ToneAddress()

    mutating func reset(gm: Bool = false) {
        keys.update(repeating: DrumKey(), count: 128)
        // GM Level 1 Developer Guidelines, mutually-exclusive percussion.
        // Some kits omit SF2 exclusiveClass. Keep these two groups local
        // to the GM receiver, without changing the shared SoundFont.
        if gm {
            keys[42].group = 1
            keys[44].group = 1
            keys[46].group = 1
            keys[80].group = 2
            keys[81].group = 2
        }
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
    var xgPart = false
    var input = 0, aftertouch = 0
    var selection = NeiroSelection()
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
    static let pitch: UInt8 = 1, vibrato: UInt8 = 2, level: UInt8 = 4, all: UInt8 = 255
    var pending: UInt32 = 0
    var fields = SIMD32<UInt8>()
}
