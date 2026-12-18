// SPDX-License-Identifier: MIT
import Darwin

// First-order antiderivative antialiasing. Integrate each curve between
// adjacent input samples, including crossings of either clipping corner.
// A soft saturator x/sqrt(1+x*x) has primitive sqrt(1+x*x). Rationalizing
// the difference gives the same expression even for equal input samples.
struct XGDrive {
    private var last = 0.0, root = 1.0

    private func primitive(_ x: Double) -> Double {
        abs(x) <= 1 ? 0.5 * x * x : abs(x) - 0.5
    }

    mutating func sample(_ x: Double, edge: Double) -> Double {
        let next = sqrt(1 + x * x)
        let soft = (last + x) / (root + next)
        let hard: Double
        if abs(x - last) < 1e-8 { hard = ((x + last) * 0.5).clamped(-1, 1) }
        else { hard = (primitive(x) - primitive(last)) / (x - last) }
        last = x
        root = next
        return soft.addingProduct(edge, hard - soft)
    }

    var drained: Bool { last == 0 }
}

// Inline state, constructed off the audio thread. Reconfigure coefficients
// only on program/parameter edits. The cabinet, gain and gate curves are
// approximations, independent of any hardware samples or impulse responses.
struct XGProcessor {
    private(set) var program = XGProgram()
    private var low = StereoSection(), mid = StereoSection(), high = StereoSection()
    private var useLow = false, useMid = false, useHigh = false
    private var cabinet = StereoSection(), useCabinet = false
    private var drive = XGDrive()
    private var dynamics = XGDynamics()
    private var talking: XGTalking
    private var lofi: XGLoFi
    private var touch = XGTouch(), wahDrive = XGDriveStage()
    private var drivenWah = false
    private var motion: XGMotion
    private var space: XGSpace
    private var spatial = false
    private let variationBlock: Bool
    private var moving = false, plainChorus = false
    private var shift = 0, trim = 1.0
    private var amount = 1.0, edge = 0.0, level = 1.0, envelope = 0.0
    private var wet = 1.0, dry = 0.0
    private var tail = 0
    private let corners: FilterCorners
    private let release: Double
    private let lifetime: Int

    init(_ rate: Double, _ corners: FilterCorners, _ motion: XGMotion, _ space: XGSpace, variation: Bool) {
        self.motion = motion
        self.space = space
        talking = XGTalking(rate)
        lofi = XGLoFi(rate)
        self.variationBlock = variation
        self.corners = corners
        lifetime = Int(rate * 6)
        release = motion.curves.peakDecay
    }

    var hasTail: Bool { tail != 0 || space.hasTail }

    mutating func skip(_ frames: Int) {
        if moving { motion.advance(frames) }
    }

    mutating func clear(restart: Bool = true) {
        motion.clear(restart: restart)
        space.clear()
        drive = XGDrive()
        dynamics.clear()
        touch.clear()
        talking.clear()
        lofi.clear()
        wahDrive.clear()
        envelope = 0
        tail = 0
        low.clear()
        mid.clear()
        high.clear()
        cabinet.clear()
    }

    mutating func configure(_ patch: XGProgram, preserving: Bool = false) {
        let old = program
        let keep = preserving && patch.msb == old.msb && patch.lsb == old.lsb && patch.part == old.part
        program = patch
        if keep && patch.values == old.values { return }
        if !keep || !(spatial || moving || (0x5d...0x61).contains(patch.msb)) || (patch.msb == 0x48 && old[11] != patch[11]) { clear() }
        shift = 0
        useLow = false
        useMid = false
        useHigh = false
        useCabinet = false
        moving = false
        plainChorus = false
        drivenWah = false
        spatial = patch.active && patch.space
        if !patch.active { return }
        if spatial {
            space.configure(patch, corners, dedicated: !variationBlock, previous: keep ? old : nil)
            dry = min(1, Double(127 - patch[10]) / 63)
            wet = min(1, Double(patch[10] - 1) / 63)
            return
        }
        let p = patch
        switch p.msb {
        case 5...8:
            shelves(p[13], p[14] - 64, p[15], p[16] - 64)
        case 0x41...0x48, 0x4e, 0x50, 0x52, 0x56...0x58:
            moving = true
            if p.touch {
                touch.configure(p[1], p[2], p[3], p.driveEQ ? p[16] - 52 : 9, motion.curves)
            } else {
                motion.configure(p, variation: variationBlock)
            }
            if p.msb == 0x56 {
                let k = corners[p[11]]
                amount = k / (1 + k)
            }
            if p.msb == 0x57 { shelves(p[11], p[12] - 64, p[13], p[14] - 64) }
            else if p.msb != 0x50 { shelves(p[6], p[7] - 64, p[8], p[9] - 64) }
            if p.msb <= 0x47 && variationBlock { peak(p[11], p[12] - 64, p[13]) }
            plainChorus = (p.msb == 0x41 || p.msb == 0x43) && !useLow && !useMid && !useHigh
            let mix = p[10] == 0 ? 127 : p[10]
            dry = min(1, Double(127 - mix) / 63)
            wet = min(1, Double(mix - 1) / 63)
            if variationBlock && (p.msb == 0x4e || p.touch) {
                drivenWah = p[11] != 0 || p.lsb == 1 || p.lsb == 2
                if p.driveEQ {
                    wahDrive.configure(corners, drive: p[11], soft: p.lsb == 2, bass: p[12],
                                       presence: p[13], lpf: p[14], volume: p[15])
                } else if drivenWah {
                    wahDrive.configure(corners, drive: p[11], soft: p.lsb == 0)
                }
            }
        case 0x5d:
            talking.configure(p, corners, motion.curves, sounding: tail != 0)
        case 0x5e...0x61:
            if p.msb == 0x5e {
                lofi.configure(p, corners)
            } else {
                let base = p.msb == 0x5f ? 6 : 4
                if !keep || old[base] != p[base] || old[base + 1] != p[base + 1] ||
                    old[base + 2] != p[base + 2] || old[base + 3] != p[base + 3] {
                    wahDrive.configure(corners, drive: p[base], soft: p.lsb == 1, bass: p[base + 2],
                                       presence: p[base + 3], volume: p[base + 1])
                }
                if p.msb == 0x60 && (!keep || old[11] != p[11] || old[12] != p[12] ||
                                     old[13] != p[13] || old[14] != p[14]) {
                    dynamics.configure(p, motion.curves)
                }
                if p.msb == 0x61 { touch.configure(p[11], p[12], p[13], p[14] - 52, motion.curves) }
            }
            dry = min(1, Double(127 - p[10]) / 63)
            wet = min(1, Double(p[10] - 1) / 63)
        case 0x51:
            high = StereoSection(.highPass, corner: corners[p[1]])
            amount = exp2(Double(p[2]) * 5 / 127)
            level = Double(p[3]) / 127 / sqrt(amount)
        case 0x53, 0x54:
            dynamics.configure(p, motion.curves)
        case 0x55:
            low = StereoSection(.highPass, corner: corners[8 + p[11]])
            high = StereoSection(.lowPass, corner: corners[34 + p[12]])
        case 0x4c:
            shelves(p[6], p[1] - 64, p[7], p[5] - 64)
            peak(p[2], p[3] - 64, p[4])
        case 0x4d:
            shelves(p[1], p[2] - 64, p[3], p[4] - 64)
        default:
            if p.lsb == 1 { dynamics.configure(p, motion.curves) }
            let amp = p.msb == 0x4b
            if amp {
                switch p[2] {
                case 1: shelves(26, 4, 45, -6); peak(30, -3, 10); trim = 1
                case 2: shelves(25, -3, 45, -2); peak(37, 4, 10); trim = 0.8
                case 3: shelves(24, 2, 44, -5); peak(33, 2, 10); trim = 0.6
                default: trim = 1
                }
            } else {
                shelves(p[2], p[3] - 64, 0, 0)
                peak(p[7], p[8] - 64, p[9])
                trim = p.msb == 0x49 ? 1.4 : 0.85
            }
            let cutoff = p[amp ? 3 : 4]
            if cutoff < 60 {
                useCabinet = true
                cabinet = StereoSection(.lowPass, corner: corners[cutoff])
            }
            amount = trim * exp2(Double(p[1]) * 6 / 127)
            edge = Double(p[11]) / 127
            level = Double(p[amp ? 4 : 5]) / 64 / sqrt(amount)
            dry = min(1, Double(127 - p[10]) / 63)
            wet = min(1, Double(p[10] - 1) / 63)
        }
    }

    mutating func control(_ value: Int) {
        if shift == value { return }
        shift = value
        let p = program
        let v = max(0, min(127, p[1] + shift))
        switch p.msb {
        case 0x45...0x47, 0x56: motion.speed(v)
        case 0x49...0x4b:
            amount = trim * exp2(Double(v) * 6 / 127)
            level = Double(p[p.msb == 0x4b ? 4 : 5]) / 64 / sqrt(amount)
        case 0x4e: motion.cutoff(max(0, min(127, p[3] + shift)))
        case 0x52: touch.offset = max(0, min(127, p[2] + shift))
        case 0x51: high = StereoSection(.highPass, corner: corners[min(58, max(28, v))])
        case 1...4, 9...11, 0x10...0x14, 0x41...0x44, 0x48, 0x50, 0x57...0x58, 0x5e...0x61:
            let u = max(1, min(127, p[10] + shift))
            dry = min(1, Double(127 - u) / 63)
            wet = min(1, Double(u - 1) / 63)
        default: break
        }
    }

    private mutating func shelves(_ lf: Int, _ lg: Int, _ hf: Int, _ hg: Int) {
        useLow = lg != 0
        if useLow { low = StereoSection(.lowShelf, corner: corners[lf], gain: lg) }
        useHigh = hg != 0
        if useHigh { high = StereoSection(.highShelf, corner: corners[hf], gain: hg) }
    }

    private mutating func peak(_ frequency: Int, _ gain: Int, _ width: Int) {
        useMid = gain != 0
        if useMid { mid = StereoSection(.peak, corner: corners[frequency], gain: gain, q: Double(width) * 0.1) }
    }

    @inline(__always)
    mutating func systemChorus(_ value: Float) -> SIMD2<Float> {
        guard plainChorus else { return step(.init(repeating: value), variation: false, system: true) }
        if value != 0 { tail = lifetime }
        else if tail == 0 || (tail & 127 == 0 && motion.drained) {
            if tail != 0 { clear(restart: false) }
            motion.advance(1)
            return .zero
        }
        let result = motion.chorus(value)
        tail &-= 1
        if tail == 0 { clear(restart: false) }
        return result
    }

    func mixed(_ input: SIMD2<Float>, _ effect: SIMD2<Float>) -> SIMD2<Float> {
        effect * Float(wet) + input * Float(dry)
    }

    private mutating func gate(_ mono: Double) -> Double {
        envelope = max(abs(mono), envelope * release)
        let k = ((envelope - 0.00001) * 10_000).clamped(0, 1)
        return mono * (k * k * (3 - 2 * k))
    }

    mutating func step(_ input: SIMD2<Float>, variation: Bool, system: Bool) -> SIMD2<Float> {
        if spatial {
            let y = space.process(input)
            return system ? y : y * Float(wet) + input * Float(dry)
        }
        if input != .zero {
            tail = lifetime
        } else if tail == 0 {
            skip(1)
            return .zero
        } else if tail & 127 == 0 && drive.drained && dynamics.settled &&
            low.drained && mid.drained && high.drained && cabinet.drained && (!moving || motion.drained) &&
            touch.drained && wahDrive.drained && lofi.drained && talking.drained {
            clear(restart: false)
            skip(1)
            return .zero
        }
        let pair = SIMD2(Double(input.x), Double(input.y))
        let guitar = (0x49...0x4b).contains(program.msb)
        var out = pair
        switch program.msb {
        case 0x56:
            let bands = motion.split(pair, amount)
            let bass = useLow ? low.step(bands).x : bands.x
            let horn = useHigh ? high.step(bands).y : bands.y
            tail -= 1
            let y = motion.rotor(SIMD2(bass, horn))
            if tail == 0 { clear(restart: false) }
            return .init(Float(y.x), Float(y.y))
        case 0x5f...0x61:
            let mono = SIMD2<Double>(repeating: 0.5 * (pair.x + pair.y))
            switch program.msb {
            case 0x60: out = dynamics.process(mono, stereo: false)
            case 0x61: out = touch.process(mono, motion.curves)
            default: out = .init(repeating: gate(mono.x))
            }
            out = wahDrive.process(out)
        case 0x5d:
            out = talking.process(pair)
        case 0x5e:
            out = lofi.process(pair)
            if !system { out = out * wet + pair * dry }
        case 0x51:
            let bright = high.step(pair)
            let mono = 0.5 * (bright.x + bright.y)
            let color = (variation ? bright : .init(repeating: mono)) * amount
            // Add an asymmetric overtone component above the high pass.
            let shaped = color / (.init(repeating: 1) + .init(abs(color.x), abs(color.y)))
            out = pair + (shaped + shaped * shaped * 0.2) * level
        case 0x53, 0x54:
            out = dynamics.process(pair, stereo: variation)
        case 0x55:
            let center = SIMD2<Double>(repeating: 0.5 * (pair.x + pair.y))
            out = pair - high.step(low.step(center))
        default: break
        }
        if guitar || (program.msb == 0x4c && program[15] == 0) {
            var mono = (pair.x + pair.y) * 0.5
            if guitar {
                if program.lsb == 1 {
                    mono = dynamics.process(pair, stereo: false).x
                } else if variation {
                    mono = gate(mono)
                }
                mono = drive.sample(mono * amount, edge: edge) * level
            }
            out = .init(repeating: mono)
        }
        if useLow { out = low.step(out) }
        if useMid { out = mid.step(out) }
        if useHigh { out = high.step(out) }
        if useCabinet { out = cabinet.step(out) }
        if moving {
            let filtered = out
            out = program.touch ? touch.process(filtered, motion.curves) : motion.process(filtered, type: program.msb)
            if drivenWah { out = wahDrive.process(out) }
            if !system { out = out * wet + filtered * dry }
        }
        if guitar && !system { out = out * wet + pair * dry }
        tail -= 1
        if tail == 0 { clear(restart: false) }
        return .init(Float(out.x), Float(out.y))
    }
}
