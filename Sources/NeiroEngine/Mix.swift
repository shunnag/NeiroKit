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
    var sends = 0

    init(storage: Storage) throws {
        let block = Self.blockSize
        left = try storage.allocate(Float.self, count: block * 7)
        right = left + block
        insertL = right + block
        insertR = insertL + block
        room = insertR + block
        chorus = room + block
        delay = chorus + block
        left.initialize(repeating: 0, count: block * 7)
    }

    mutating func clear() {
        left.update(repeating: 0, count: Self.blockSize * 7)
        sends = 0
    }

    // Keep just the mix coefficients in registers. Passing the whole voice
    // would copy its envelopes, filter and playback state for every block.
    private struct Send {
        let left, right, dry, reverbSend, chorusSend, delaySend: Float
    }

    @inline(__always)
    mutating func add(_ source: UnsafePointer<Voice>, _ samples: UnsafePointer<Float>, _ count: Int,
                      insert: Bool, gs: Bool) {
        let v = Send(left: source.pointee.left, right: source.pointee.right, dry: source.pointee.dry,
                     reverbSend: source.pointee.reverbSend, chorusSend: source.pointee.chorusSend,
                     delaySend: source.pointee.delaySend)
        // Choose the last send once so dry voices avoid unused buses.
        // GS applies the system effect sends to the combined insertion return.
        if gs { add(v, samples, count, true, last: 0) }
        else if v.delaySend != 0 { add(v, samples, count, insert, last: 3) }
        else if v.chorusSend != 0 { add(v, samples, count, insert, last: 2) }
        else if v.reverbSend != 0 { add(v, samples, count, insert, last: 1) }
        else { add(v, samples, count, insert, last: 0) }
    }

    @inline(__always)
    private mutating func add(_ v: Send, _ samples: UnsafePointer<Float>, _ count: Int,
                              _ insert: Bool, last: Int) {
        let l = insert ? insertL : left, r = insert ? insertR : right
        sends = max(sends, insert ? 3 : last)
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
}
