// SPDX-License-Identifier: MIT

// MU100 pp. 8 and 41-42: system programs have two-byte type selectors
// and two banks of 7-bit parameters. Only the return level, pan and
// Chorus -> Reverb send live in the original module record.
struct XGSystemPrograms: Equatable {
    var reverb = program(1, 0, room: true)
    var chorus = program(0x41, 0, room: false)

    static func supports(_ p: XGProgram, room: Bool) -> Bool {
        if p.msb == 0 { return p.lsb == 0 }
        if !p.active { return false }
        if room { return p.room }
        return (0x41...0x44).contains(p.msb) || (p.msb == 0x48 && p.lsb == 0) || p.msb == 0x57
    }

    static func program(_ high: Int, _ low: Int, room: Bool) -> XGProgram {
        var p = XGProgram()
        p.select(high, low)
        // Unassigned subtypes select this row's basic effect. Unsupported
        // rows turn the block off. No insert or Variation can leak in here.
        if !supports(p, room: room) {
            p.select(high, 0)
            if !supports(p, room: room) { return XGProgram() }
        }
        if p.msb == 0x41 { p.edit(12, 64) }
        if p.msb == 0x42 { p.edit(12, 68) }
        return p
    }

    // Before the optional system block, only a subset of XG parameters
    // survived as normalized values in EffectSettings. Recover each known
    // device step once. The old file cannot identify an LSB.
    mutating func upgrade(_ old: inout EffectSettings) {
        let initial = EffectSettings()
        if old.reverbType != initial.reverbType {
            reverb = Self.program(old.reverbType, 0, room: true)
            old.reverbType = initial.reverbType
        }
        if old.chorusType != initial.chorusType {
            chorus = Self.program(old.chorusType, 0, room: false)
            old.chorusType = initial.chorusType
        }
        if old.feedback != initial.feedback {
            reverb.edit(1, Int(((old.feedback - 0.75) * 254).rounded()))
            old.feedback = initial.feedback
        }
        if old.chorusRate != initial.chorusRate {
            chorus.edit(1, Int((old.chorusRate / 0.06).rounded()))
            old.chorusRate = initial.chorusRate
        }
        if old.chorusDepth != initial.chorusDepth {
            chorus.edit(2, Int((old.chorusDepth * 10_000).rounded()))
            old.chorusDepth = initial.chorusDepth
        }
        if old.chorusFeedback != initial.chorusFeedback {
            chorus.edit(3, Int((64 + old.chorusFeedback * 70).rounded()))
            old.chorusFeedback = initial.chorusFeedback
        }
    }
}

struct XGSystem {
    private let primary: Bool
    private let corners: FilterCorners
    private let reverb: UnsafeMutablePointer<XGSpace>
    private let chorus: UnsafeMutablePointer<XGProcessor>
    private(set) var programs = XGSystemPrograms()
    private(set) var active = false
    private var roomOn = false, chorusOn = false

    init(_ rate: Double, _ corners: FilterCorners, _ curves: XGCurves,
         primary: Bool, storage: Storage) throws {
        self.primary = primary
        self.corners = corners
        reverb = try storage.allocate(XGSpace.self, count: 1)
        chorus = try storage.allocate(XGProcessor.self, count: 1)
        // No XG blocks on a second GS module. Maximum reverb pre-delay
        // is 2 x 99.3ms, followed by four lines up to 55ms per side.
        let a = try storage.buffer(repeating: SIMD2<Float>.zero, count: primary ? Int(rate * 0.45) + 16 : 2)
        let b = try storage.buffer(repeating: SIMD2<Float>.zero, count: primary ? Int(rate * 0.12) + 2 : 2)
        reverb.initialize(to: try XGSpace(rate, a, storage))
        let motion = try XGMotion(rate, curves, b, storage)
        let space = try XGSpace(rate, b, storage)
        chorus.initialize(to: XGProcessor(rate, corners, motion, space, variation: false))
    }

    var hasTail: Bool {
        active && ((roomOn && reverb.pointee.hasTail) || (chorusOn && chorus.pointee.hasTail))
    }

    func clear() {
        reverb.pointee.clear()
        chorus.pointee.clear()
    }

    mutating func restore(_ p: XGSystemPrograms, enabled: Bool) {
        clear()
        active = primary && enabled
        programs = active ? p : XGSystemPrograms()
        roomOn = active && programs.reverb.msb != 0
        chorusOn = active && programs.chorus.msb != 0
        if roomOn { reverb.pointee.configure(programs.reverb, corners, dedicated: false) }
        if chorusOn { chorus.pointee.configure(programs.chorus) }
    }

    mutating func parameter(_ address: Int, _ value: Int) {
        guard active else { return }
        let room = address < 0x20
        let field = address & 31
        let old = room ? programs.reverb : programs.chorus
        var p = old
        switch field {
        case 0: p = XGSystemPrograms.program(value >> 7, value & 127, room: room)
        case 2...11: p.edit(field - 1, value)
        case 0x10...0x15: p.edit(field - 0x10 + 11, value)
        default: return
        }
        guard old != p || field == 0 else { return }
        if room {
            programs.reverb = p
            roomOn = p.msb != 0
            if roomOn {
                reverb.pointee.configure(p, corners, dedicated: false, previous: field == 0 ? nil : old)
            } else { reverb.pointee.clear() }
        } else {
            programs.chorus = p
            chorusOn = p.msb != 0
            chorus.pointee.configure(p, preserving: field != 0)
        }
    }

    func skip(_ frames: Int) {
        if chorusOn { chorus.pointee.skip(frames) }
    }

    // Variation returns have already contributed to these sends. Feed
    // chorus into reverb before either is panned. Leave the dry bus and
    // its timing untouched. A disabled block never passes its input.
    func apply(_ mix: Mix, _ frames: Int, _ s: EffectSettings) {
        let runChorus = chorusOn && (mix.sends >= 2 || chorus.pointee.hasTail)
        let runRoom = roomOn && (mix.sends != 0 || reverb.pointee.hasTail || (runChorus && s.chorusToRoom != 0))
        if !runChorus { skip(frames) }
        if !runChorus && !runRoom { return }
        let pan = SIMD2(min(1, 1 - s.chorusPan), min(1, 1 + s.chorusPan))
        let roomGain = SIMD2(min(1, 1 - s.returnPan), min(1, 1 + s.returnPan)) * s.roomLevel
        let chorusGain: Float = 0.45 * s.chorusLevel
        // In XG mode the two GS insert scratch planes are otherwise
        // unused. Preserve chorus + room before adding either to dry.
        if runChorus {
            for i in 0..<frames {
                let raw = chorus.pointee.systemChorus(mix.chorus[i]) * chorusGain
                let out = raw * pan
                if runRoom {
                    if s.chorusToRoom != 0 {
                        mix.room[i] = mix.room[i].plusProduct((raw.x + raw.y) * 0.5, s.chorusToRoom)
                    }
                    mix.insertL[i] = out.x
                    mix.insertR[i] = out.y
                } else {
                    mix.left[i] += out.x
                    mix.right[i] += out.y
                }
            }
        }
        if runRoom {
            for i in 0..<frames {
                let wet = reverb.pointee.system(mix.room[i]) * roomGain
                let out = runChorus ? SIMD2(mix.insertL[i], mix.insertR[i]) + wet : wet
                mix.left[i] += out.x
                mix.right[i] += out.y
            }
        }
    }
}
