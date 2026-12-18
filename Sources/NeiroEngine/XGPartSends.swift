// SPDX-License-Identifier: MIT

// A nonlinear insert takes a single part sum. The individual SF2 and
// drum-key sends therefore cannot be separated afterwards. Use the
// layers' level-weighted mean on this part's return. For a shared send,
// or a single voice, that is exactly the original controller value.
// Use the gain before envelope and PCM modulation to avoid audio-rate
// modulation of the shared return.
struct XGPartSends {
    private var level = SIMD4<Double>.zero
    private var last = SIMD4<Float>.zero, base = SIMD4<Float>.zero
    private var longest = 0
    private var changes: UInt64 = 0

    mutating func begin() {
        level = .zero
        longest = 0
        changes = 0
    }

    mutating func add(_ v: UnsafePointer<Voice>, _ frames: Int, _ ends: UnsafeMutablePointer<SIMD4<Double>>) {
        if frames == 0 || v.pointee.gain <= 0 { return }
        let weight = Double(v.pointee.gain)
        let contribution = SIMD4(Double(v.pointee.reverbSend), Double(v.pointee.chorusSend),
                                 Double(v.pointee.delaySend), 1) * weight
        level += contribution
        longest = max(longest, frames)
        if frames < Mix.blockSize {
            // A voice may end in the middle of this request. Retire it
            // at the exact frame even if other layers are still playing.
            let bit: UInt64 = 1 << frames
            if changes & bit != 0 { ends[frames] += contribution }
            else { ends[frames] = contribution }
            changes |= bit
        }
    }

    var next: Int { changes.trailingZeroBitCount }

    mutating func advance(_ n: Int, _ ends: UnsafePointer<SIMD4<Double>>) {
        changes &= changes &- 1
        if n < longest { level -= ends[n] }
        else { level = .zero }
    }

    mutating func values(_ controls: SIMD4<Float>) -> SIMD4<Float> {
        if level.w > 0 {
            let scaled = level / level.w
            last = SIMD4(Float(scaled.x), Float(scaled.y), Float(scaled.z), 1)
            base = controls
            return last
        }
        // A delayed or ringing insert can outlive the note. Follow later
        // part CC changes from its last known level without losing the
        // preset offset at a block boundary.
        if last.w == 0 { return controls }
        if controls == base { return last }
        let adjusted = last + (controls - base)
        return SIMD4(adjusted.x.clamped(0, 1), adjusted.y.clamped(0, 1), adjusted.z.clamped(0, 1), 1)
    }
}
