// SPDX-License-Identifier: MIT

// XG key 29, only for a recognized GS kit without its own roll.
// Reuse each layer of the original strike. No MIDI queue, extra voice,
// shared clock or random state. The first stroke keeps the SF2 onset.
struct SnareRoll {
    var remaining: Int32 = 0, modulationDelay: Int32 = 0
    var stroke: UInt8 = 0

    var active: Bool { stroke != 0 }

    mutating func start(_ rate: Double, _ delay: Int, _ modulation: Int) {
        modulationDelay = Int32(max(0, modulation - delay))
        next(rate)
        remaining += Int32(delay)
    }

    mutating func next(_ rate: Double) {
        // Alternate accents and vary the stick spacing over a 132 ms cycle.
        stroke = (stroke & 3) + 1
        let ms: Double = switch stroke { case 1: 35; case 2: 30; case 3: 36; default: 31 }
        remaining = Int32((rate * 0.001 * ms).rounded())
    }

    var accent: Float {
        switch stroke { case 1: 1; case 2: 0.69; case 3: 0.88; default: 0.73 }
    }
}

private extension Envelope {
    mutating func strike(after delay: Int) {
        stage = .delay
        remaining = delay
        level = 0
        delta = 0
        multiplier = 1
    }
}

extension Voice {
    // All other voices keep their ordinary rendering and advance paths.
    // Retain the layer in silence between short one-shots. Its slot can
    // still be stolen, released or choked without leaving a pending hit.
    mutating func playRoll(_ bank: Bank?, _ rate: Double, _ frames: Int,
                           _ samples: UnsafeMutablePointer<Float>, _ scratch: UnsafeMutablePointer<Float>) -> Int {
        guard let layer = region else { return 0 }
        let fade = Int((rate * 0.004).rounded())
        var i = 0
        while i < frames {
            if roll.remaining == 0 {
                // A setup edit can disable Note Off while the key is held.
                // Finish the last fade and stop instead of latching the roll.
                guard pressed && drumKey.noteOff else { region = nil; return i }
                roll.next(rate)
                position = 0
                wrapped = false
                volume.strike(after: 0)
                modulation.strike(after: Int(roll.modulationDelay))
                envelopeHeld = false
                filter = Filter()
                dirtied = true
            }
            let left = Int(roll.remaining)
            let n = pressed ? min(frames - i, left) : frames - i
            let start = age
            if let bank {
                let block = samples + i
                let written = render(bank, rate, block, n, scratch: scratch)
                let level = roll.accent
                // Smooth each tail before rewinding. Freeze the multiplier
                // during release so a Note Off cannot raise the level.
                for j in 0..<written {
                    let until = pressed ? left - j : left
                    block[j] *= level * Float(min(until, fade)) / Float(fade)
                }
                if written < n {
                    // Only a held roll spans the silent gap until the next
                    // stroke. Retire a released layer from the insert send
                    // mix at its actual end, independent of the block size.
                    if !pressed { return i + written }
                    (block + written).update(repeating: 0, count: n - written)
                }
            } else {
                advance(n, rate)
            }
            if pressed {
                if region == nil {
                    region = layer
                    volume.stage = .done
                }
                age = start &+ UInt64(n)
                roll.remaining -= Int32(n)
            }
            i += n
        }
        return i
    }
}
