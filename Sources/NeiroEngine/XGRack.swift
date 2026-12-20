// SPDX-License-Identifier: MIT

// The two insertion blocks and Variation may target three different parts
// or form a series on the same part. Sum the layers *before* a nonlinear
// processor. A part number indexes the receiving part, not a MIDI channel.
struct XGRack {
    private let dsp: UnsafeMutablePointer<XGProcessor>
    private let lines: UnsafeMutablePointer<Variation>
    private let parts: UnsafeMutablePointer<Float>
    private let sends: UnsafeMutablePointer<XGPartSends>
    private let ends: UnsafeMutablePointer<SIMD4<Double>>
    private var assigned = SIMD4<UInt8>(repeating: 127)
    private var system = false
    private(set) var pitchSend = false
    private(set) var mask: UInt32 = 0, pitchMask: UInt32 = 0
    private(set) var hasTail = false

    init(rate: Double, corners: FilterCorners, curves: XGCurves, primary: Bool, storage: Storage) throws {
        dsp = try storage.allocate(XGProcessor.self, count: 3)
        // Only the main module accepts XG. A second GS module still
        // borrows its own independent reflection buffer from slot 2.
        lines = try storage.allocate(Variation.self, count: 3)
        for i in 0..<3 {
            let duration = primary ? (i == 2 ? 1.486 : 0.7429) : (i == 2 ? 0.715 : 0)
            (lines + i).initialize(to: try Variation(rate: rate, storage: storage, maximum: duration))
            let motion = try XGMotion(rate, curves, lines[i].history, storage)
            let space = try XGSpace(rate, lines[i].history, storage)
            (dsp + i).initialize(to: XGProcessor(rate, corners, motion, space, variation: i == 2))
        }
        parts = try storage.buffer(repeating: Float(0), count: 6 * Mix.blockSize).baseAddress!
        sends = try storage.buffer(repeating: XGPartSends(), count: 32).baseAddress!
        ends = try storage.buffer(repeating: .zero, count: primary ? 3 * Mix.blockSize : 1).baseAddress!
        restore(XGPrograms(), VariationSettings())
    }

    var history: UnsafeMutableBufferPointer<SIMD2<Float>> { lines[2].history }
    var variation: VariationSettings { lines[2].settings }
    var programs: XGPrograms {
        XGPrograms(first: dsp[0].program, second: dsp[1].program, variation: dsp[2].program)
    }
    var active: Bool { mask != 0 || system }

    mutating func clear() {
        sends.update(repeating: XGPartSends(), count: 32)
        for i in 0..<3 {
            dsp[i].clear()
            lines[i].clear()
        }
        hasTail = false
    }

    mutating func restore(_ image: XGPrograms, _ v: VariationSettings) {
        clear()
        configure(0, image.first, replace: true)
        configure(1, image.second, replace: true)
        dsp[2].configure(image.variation)
        lines[2].restore(v)
        if image.variation.compound { lines[2].configureCompound(image.variation) }
        route()
    }

    private func configure(_ index: Int, _ p: XGProgram, replace: Bool) {
        let previous = dsp[index].program
        dsp[index].configure(p, preserving: !replace)
        if replace || p.part != previous.part { lines[index].clear() }
        if p.delay {
            if replace { lines[index].set(0x40, p.msb << 7) }
            for id in 1...10 where p.accepts(id, p[id]) && (replace || p[id] != previous[id]) {
                lines[index].set(0x40 + 2 * id, p[id])
            }
        }
    }

    private mutating func route() {
        let previous = mask
        mask = 0
        hasTail = false
        let v = variation
        system = v.system && (lines[2].enabled || dsp[2].program.active || v.type == 0x40)
        for i in 0..<3 {
            let p = dsp[i].program
            let part = i < 2 ? p.part : (v.system ? 127 : v.part)
            let enabled = i == 2 ? p.active || lines[2].enabled : p.dedicated
            assigned[i] = enabled && part < 32 ? UInt8(part) : 127
            if assigned[i] < 32 { mask |= 1 << part }
            if dsp[i].hasTail || lines[i].hasTail { hasTail = true }
        }
        let part = assigned[2]
        pitchMask = part < 32 && part != assigned[0] && part != assigned[1] && dsp[2].program.msb == 0x50
            ? 1 << part : 0
        pitchSend = system && mask == 0 && dsp[2].program.msb == 0x50
        var newParts = mask & ~previous
        while newParts != 0 {
            sends[newParts.trailingZeroBitCount] = XGPartSends()
            newParts &= newParts &- 1
        }
    }

    // A program write resets its parameters. Control depths and part
    // assignment are independent fields and survive a program change.
    mutating func insert(_ index: Int, _ address: Int, _ data: Payload, bulk: Bool) {
        var p = dsp[index].program
        let replace = address == 0
        if bulk {
            switch address {
            case 0:
                guard XGProgram.validPart(data[12]) else { return }
                p.selectInsert(data[0], data[1])
                if !p.delay {
                    for id in 1...10 { p.edit(id, data[id + 1]) }
                }
                p.part = data[12]
                for i in 0..<5 { p.controls[i] = UInt8(data[i + 13]) }
            case 0x20:
                for i in 0..<6 { p.edit(i + 11, data[i]) }
            case 0x30 where p.delay:
                for i in 0..<10 { p.edit(i + 1, data[2 * i] * 128 + data[2 * i + 1]) }
            default: return
            }
        } else {
            switch (address, data.count) {
            case (0, 2): p.selectInsert(data[0], data[1])
            case (2...11, 1) where !p.delay: p.edit(address - 1, data[0])
            case (12, 1) where XGProgram.validPart(data[0]): p.part = data[0]
            case (13...17, 1): p.controls[address - 13] = UInt8(data[0])
            case (0x20...0x25, 1): p.edit(address - 0x20 + 11, data[0])
            case (0x30...0x42, 2) where p.delay && address & 1 == 0:
                p.edit((address - 0x30) / 2 + 1, data[0] * 128 + data[1])
            default: return
            }
        }
        if p.room && p[12] > 2 {
            p.edit(12, replace ? 2 : dsp[index].program[12])
        }
        if replace || p != dsp[index].program {
            configure(index, p, replace: replace)
            route()
        }
    }

    mutating func parameter(_ address: Int, _ value: Int) {
        var p = dsp[2].program
        switch address {
        case 0x40:
            // MU100 p. 9. Unassigned LSBs use the basic program of
            // the row. Empty rows in the upper half pass a system send
            // through. Lower empty rows silence the return.
            p.select(value >> 7, value & 127)
            if !p.active && p.lsb != 0 { p.select(p.msb, 0) }
            let type = p.active ? p.msb : (p.msb >= 64 ? 64 : 0)
            lines[2].set(address, type << 7 | p.lsb)
            // The original snapshot prefix already stores delay settings.
            // Only add a section when there is extra information to save.
            if !p.active || p.delay { p.select(0, 0) }
        case 0x42...0x54 where address & 1 == 0:
            if lines[2].enabled {
                lines[2].set(address, value)
                return
            }
            p.edit((address - 0x40) / 2, value)
        case 0x5c...0x60:
            p.controls[address - 0x5c] = UInt8(value)
        case 0x70...0x75:
            let id = address - 0x70 + 11
            if lines[2].enabled && p.msb == 0 {
                p.select(variation.type, 0)
                guard p.accepts(id, value), p[id] != value else { return }
            }
            p.edit(id, value)
        default:
            let v = variation
            lines[2].set(address, value)
            if v.system != variation.system || (!v.system && v.part != variation.part) {
                dsp[2].clear()
                dsp[2].control(0)
                lines[2].control(0)
                route()
            }
            return
        }
        if address == 0x40 || p != dsp[2].program {
            dsp[2].configure(p, preserving: address != 0x40)
            if p.compound { lines[2].configureCompound(p) }
            route()
        }
    }

    func skip(_ frames: Int) {
        for i in 0..<3 where assigned[i] != 127 || (i == 2 && system) {
            dsp[i].skip(frames)
        }
    }

    func clearMix() {
        parts.update(repeating: 0, count: mask.nonzeroBitCount * 2 * Mix.blockSize)
        var todo = mask
        while todo != 0 {
            sends[todo.trailingZeroBitCount].begin()
            todo &= todo &- 1
        }
    }

    @inline(__always)
    func add(_ voice: UnsafePointer<Voice>, _ samples: UnsafePointer<Float>, _ count: Int, bit: UInt32) {
        let slot = (mask & (bit &- 1)).nonzeroBitCount
        let left = parts + slot * 2 * Mix.blockSize
        Mix.addPart(samples, count, left, left + Mix.blockSize, voice.pointee.left, voice.pointee.right)
        sends[voice.pointee.channel].add(voice, count, ends + slot * Mix.blockSize)
    }

    @inline(__always)
    private func step(_ i: Int, _ x: SIMD2<Float>, system: Bool, attack: SIMD2<Float>? = nil) -> SIMD2<Float> {
        if i == 2 ? lines[i].enabled : dsp[i].program.delay {
            let filtered = dsp[i].program.delay ? dsp[i].step(x, variation: i == 2, system: system) : x
            let wet = lines[i].wet(filtered)
            return system ? wet : lines[i].mixed(filtered, wet)
        }
        if system && lines[i].settings.type == 0x40 { return x * 0.5 }
        let out = dsp[i].step(x, variation: i == 2, system: system, attack: attack)
        if i == 2 && dsp[i].program.compound {
            let echo = lines[i].echo(out.x)
            return system ? echo * 0.5 : dsp[i].mixed(x, echo)
        }
        return system ? out * 0.5 : out
    }

    private func runPart(_ part: Int, _ left: UnsafeMutablePointer<Float>, _ end: UnsafePointer<SIMD4<Double>>,
                         _ mix: inout Mix, _ count: Int, _ ch: UnsafePointer<Channel>) {
        for i in 0..<3 where assigned[i] == part {
            let delta = dsp[i].program.control(ch)
            if i == 2 ? lines[i].enabled : dsp[i].program.delay { lines[i].control(delta) }
            else { dsp[i].control(delta) }
        }
        let right = left + Mix.blockSize
        let dry = Float(ch.pointee.dry) / 127
        let controls = SIMD4(Float(ch.pointee.cc[91]) * (0.2 / 127), Float(ch.pointee.cc[93]) * (0.2 / 127),
                             Float(ch.pointee.cc[94]) / 127, 1)
        var levels = sends[part].values(controls)
        var next = sends[part].next
        var room = levels.x, chorus = levels.y, send = system ? levels.z : 0
        if send != 0 { mix.sends = 3 }
        else if chorus != 0 { mix.sends = max(mix.sends, 2) }
        else if room != 0 { mix.sends = max(mix.sends, 1) }
        let a = assigned[0] == part, b = assigned[1] == part, v = assigned[2] == part
        for n in 0..<count {
            if n == next {
                sends[part].advance(n, end)
                next = sends[part].next
                levels = sends[part].values(controls)
                room = levels.x
                chorus = levels.y
                send = system ? levels.z : 0
            }
            var out = SIMD2(left[n], right[n])
            if a { out = step(0, out, system: false) }
            if b { out = step(1, out, system: false) }
            if v { out = step(2, out, system: false, attack: pitchMask != 0 ? mix.attack[n] : nil) }
            mix.left[n] = mix.left[n].plusProduct(out.x, dry)
            mix.right[n] = mix.right[n].plusProduct(out.y, dry)
            // Part sends follow the whole chain. A center-panned mono
            // source has 1/sqrt(2) gain in each side of the stereo bus.
            let mono = (out.x + out.y) * 0.70710677
            if room != 0 { mix.room[n] = mix.room[n].plusProduct(mono, room) }
            if chorus != 0 { mix.chorus[n] = mix.chorus[n].plusProduct(mono, chorus) }
            if send != 0 { mix.delay[n] = mix.delay[n].plusProduct(mono, send) }
        }
    }

    mutating func process(_ mix: inout Mix, _ count: Int, _ channels: UnsafePointer<Channel>) {
        var todo = mask, left = parts, end = ends
        while todo != 0 {
            let part = todo.trailingZeroBitCount
            runPart(part, left, UnsafePointer(end), &mix, count, channels + part)
            end += Mix.blockSize
            left += 2 * Mix.blockSize
            todo &= todo &- 1
        }
        if system {
            let s = variation
            let gain = SIMD2(min(1, 1 - s.pan), min(1, 1 + s.pan)) * s.level
            if s.toChorus != 0 { mix.sends = max(mix.sends, 2) }
            else if s.toRoom != 0 { mix.sends = max(mix.sends, 1) }
            for n in 0..<count {
                let out = step(2, .init(repeating: mix.delay[n]), system: true,
                               attack: pitchSend ? mix.attack[n] : nil) * gain
                let sum = (out.x + out.y) * 0.5
                mix.room[n] = mix.room[n].plusProduct(sum, s.toRoom)
                mix.chorus[n] = mix.chorus[n].plusProduct(sum, s.toChorus)
                mix.left[n] += out.x
                mix.right[n] += out.y
            }
        }
        hasTail = false
        for i in 0..<3 where dsp[i].hasTail || lines[i].hasTail { hasTail = true }
    }
}
