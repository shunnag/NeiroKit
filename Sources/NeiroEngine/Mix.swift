// SPDX-License-Identifier: MIT

private extension SIMD4 where Scalar == Float {
    @inline(__always)
    func write(_ p: UnsafeMutablePointer<Float>) {
        UnsafeMutableRawPointer(p).storeBytes(of: self, as: Self.self)
    }
}

// These are scratch buffers for the current request, with no lookahead.
// Each synth owns two buses so independent ports keep separate effect tails.
struct Mix {
    static let blockSize = 64
    let left, right, insertL, insertR, room, chorus, delay: UnsafeMutablePointer<Float>
    let eqL, eqR: UnsafeMutablePointer<Float>
    let attack: UnsafeMutablePointer<SIMD2<Float>>
    var firstChord: UInt64 = 0
    var sends = 0

    init(storage: Storage) throws {
        let block = Self.blockSize
        left = try storage.allocate(Float.self, count: block * 9)
        right = left + block
        insertL = right + block
        insertR = insertL + block
        room = insertR + block
        chorus = room + block
        delay = chorus + block
        eqL = delay + block
        eqR = eqL + block
        attack = try storage.buffer(repeating: .zero, count: block).baseAddress!
        left.initialize(repeating: 0, count: block * 9)
    }

    mutating func clear(equalize: Bool = false) {
        left.update(repeating: 0, count: Self.blockSize * 7)
        if equalize { eqL.update(repeating: 0, count: Self.blockSize * 2) }
        sends = 0
    }

    // Separate just the start of a new voice before a direct pitch insert.
    // The aligned heads continue to read the sustain of the previous notes.
    func addAttack(_ voice: UnsafePointer<Voice>, _ samples: UnsafePointer<Float>, _ count: Int,
                   age: UInt64, rate: Double, send: Float) {
        // On an empty line the original heads already deliver the first
        // attack on time. Delayed layers can enter an active line later.
        if voice.pointee.note <= firstChord && Int(voice.pointee.onsetFrame) < Int(rate * 0.012) { return }
        let hold = Int(rate * 0.036)
        let ramp = Int(rate * 0.064)
        let begin = Int(clamping: age) - Int(voice.pointee.onsetFrame) - hold
        if begin >= ramp { return }
        let inverse = 1 / Float(ramp)
        for i in 0..<min(count, ramp - begin) {
            let t = Float(max(0, i + begin)) * inverse
            // The shifted sustain arrives later. Overlap two parabolic
            // fades to avoid a hole between them. x feeds the nominal
            // heads and y is removed from the input to the aligned heads.
            let amount = SIMD2(1 - t * t, (1 - t) * (1 - t))
            attack[i].addProduct(.init(repeating: send * samples[i]), amount)
        }
    }

    @inline(__always)
    static func addPart(_ samples: UnsafePointer<Float>, _ count: Int, _ l: UnsafeMutablePointer<Float>,
                        _ r: UnsafeMutablePointer<Float>, _ left: Float, _ right: Float) {
        var i = 0
        typealias V = SIMD4<Float>
        while i + 4 <= count {
            let x = V.read(samples + i)
            V.read(l + i).plusProduct(x, .init(repeating: left)).write(l + i)
            V.read(r + i).plusProduct(x, .init(repeating: right)).write(r + i)
            i += 4
        }
        while i < count {
            l[i] = l[i].plusProduct(samples[i], left)
            r[i] = r[i].plusProduct(samples[i], right)
            i += 1
        }
    }

    // Keep just the mix coefficients in registers. Passing the whole voice
    // would copy its envelopes, filter and playback state for every block.
    private struct Send {
        let left, right, dry, reverbSend, chorusSend, delaySend: Float

        @inline(__always)
        init(_ voice: UnsafePointer<Voice>) {
            left = voice.pointee.left
            right = voice.pointee.right
            dry = voice.pointee.dry
            reverbSend = voice.pointee.reverbSend
            chorusSend = voice.pointee.chorusSend
            delaySend = voice.pointee.delaySend
        }

        var last: Int {
            if delaySend != 0 { return 3 }
            if chorusSend != 0 { return 2 }
            return reverbSend != 0 ? 1 : 0
        }
    }

    @inline(__always)
    mutating func add(_ source: UnsafePointer<Voice>, _ samples: UnsafePointer<Float>, _ count: Int,
                      gs: Bool, equalize: Bool) {
        let v = Send(source)
        // Choose the last send once so dry voices avoid unused buses.
        // GS applies the system effect sends to the combined insertion return.
        let l = gs ? insertL : (equalize ? eqL : left)
        let r = gs ? insertR : (equalize ? eqR : right)
        if gs { sends = 3 }
        if gs { add(v, samples, count, l, r, last: 0) }
        else if v.delaySend != 0 { add(v, samples, count, l, r, last: 3) }
        else if v.chorusSend != 0 { add(v, samples, count, l, r, last: 2) }
        else if v.reverbSend != 0 { add(v, samples, count, l, r, last: 1) }
        else { add(v, samples, count, l, r, last: 0) }
    }

    @inline(__always)
    private mutating func add(_ v: Send, _ samples: UnsafePointer<Float>, _ count: Int,
                              _ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, last: Int) {
        sends = max(sends, last)
        var i = 0
        typealias Vector = SIMD4<Float>
        let dry = Vector(repeating: v.dry)
        while i + 4 <= count {
            let x = Vector.read(samples + i)
            Vector.read(l + i).plusProduct(x * v.left, dry).write(l + i)
            Vector.read(r + i).plusProduct(x * v.right, dry).write(r + i)
            if last >= 1 { Vector.read(room + i).plusProduct(x, .init(repeating: v.reverbSend)).write(room + i) }
            if last >= 2 { Vector.read(chorus + i).plusProduct(x, .init(repeating: v.chorusSend)).write(chorus + i) }
            if last >= 3 { Vector.read(delay + i).plusProduct(x, .init(repeating: v.delaySend)).write(delay + i) }
            i += 4
        }
        while i < count {
            let x = samples[i]
            l[i] = l[i].plusProduct(x * v.left, v.dry)
            r[i] = r[i].plusProduct(x * v.right, v.dry)
            if last >= 1 { room[i] = room[i].plusProduct(x, v.reverbSend) }
            if last >= 2 { chorus[i] = chorus[i].plusProduct(x, v.chorusSend) }
            if last >= 3 { delay[i] = delay[i].plusProduct(x, v.delaySend) }
            i += 1
        }
    }

    #if arch(arm64)
    // Use one read and one write per bus for two consecutive voices.
    // Per-sample multiplication and addition stay in the original order.
    @inline(never)
    mutating func addPair(_ first: UnsafePointer<Voice>, _ second: UnsafePointer<Voice>,
                          _ samples: UnsafePointer<Float>, _ count: Int) -> Bool {
        let a = Send(first), b = Send(second)
        let last = a.last
        guard b.last == last else { return false }
        switch last {
        case 0: mixPair(a, b, samples, count, last: 0)
        case 1: mixPair(a, b, samples, count, last: 1)
        case 2: mixPair(a, b, samples, count, last: 2)
        case 3: mixPair(a, b, samples, count, last: 3)
        default: return false
        }
        return true
    }

    @inline(__always)
    private mutating func mixPair(_ a: Send, _ b: Send, _ samples: UnsafePointer<Float>,
                                  _ count: Int, last: Int) {
        sends = max(sends, last)
        typealias V = SIMD4<Float>
        let dryA = V(repeating: a.dry), dryB = V(repeating: b.dry)
        var i = 0
        while i + 4 <= count {
            let x = V.read(samples + i)
            let y = V.read(samples + Self.blockSize + i)
            V.read(left + i).plusProduct(x * a.left, dryA).plusProduct(y * b.left, dryB).write(left + i)
            V.read(right + i).plusProduct(x * a.right, dryA).plusProduct(y * b.right, dryB).write(right + i)
            if last >= 1 {
                V.read(room + i).plusProduct(x, .init(repeating: a.reverbSend))
                    .plusProduct(y, .init(repeating: b.reverbSend)).write(room + i)
            }
            if last >= 2 {
                V.read(chorus + i).plusProduct(x, .init(repeating: a.chorusSend))
                    .plusProduct(y, .init(repeating: b.chorusSend)).write(chorus + i)
            }
            if last >= 3 {
                V.read(delay + i).plusProduct(x, .init(repeating: a.delaySend))
                    .plusProduct(y, .init(repeating: b.delaySend)).write(delay + i)
            }
            i &+= 4
        }
        while i < count {
            let x = samples[i], y = samples[Self.blockSize + i]
            left[i] = left[i].plusProduct(x * a.left, a.dry).plusProduct(y * b.left, b.dry)
            right[i] = right[i].plusProduct(x * a.right, a.dry).plusProduct(y * b.right, b.dry)
            if last >= 1 { room[i] = room[i].plusProduct(x, a.reverbSend).plusProduct(y, b.reverbSend) }
            if last >= 2 { chorus[i] = chorus[i].plusProduct(x, a.chorusSend).plusProduct(y, b.chorusSend) }
            if last >= 3 { delay[i] = delay[i].plusProduct(x, a.delaySend).plusProduct(y, b.delaySend) }
            i += 1
        }
    }
    #endif
}
