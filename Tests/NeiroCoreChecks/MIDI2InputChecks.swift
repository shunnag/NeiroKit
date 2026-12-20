// SPDX-License-Identifier: MIT
import NeiroCore

// Inspect the published events independently of SF2 sensitivity, channel
// routing and envelope timing. Run on the existing single-threaded fixture.
enum MIDI2InputChecks {
    static func run(_ handle: OpaquePointer) {
        let live = UnsafeMutablePointer<Live>(handle)
        let q = live.pointee.schedule
        let time: UInt64 = 0x1234_5678_9abc_def0
        var count = 0
        typealias Message = (UInt8, UInt8, UInt8)
        func expect(_ header: UInt32, _ value: UInt32, _ messages: [Message]) {
            let channel = UInt8(count % 16)
            let group = UInt32((count / 16) % 16)
            let port = UInt32((count / 256) % 2)
            let first = header | (group << 24) | (UInt32(channel) << 16)
            let order = q.pointee.read
            let accepted = [first, value].withUnsafeBytes {
                receiveMIDI2Words(handle, port, Int32(group), $0.baseAddress!, 2, time)
            }
            precondition(accepted == (messages.isEmpty ? 0 : 1))
            live.pointee.collect(1)
            precondition(q.pointee.count == Int(accepted))
            if accepted == 1 {
                let event = q.pointee.pending[q.pointee.head]
                precondition(event.time == time && event.order == order)
                precondition(event.stream == 2 + Int(2 * group + port))
                var i = 0
                func verify(_ status: UInt8, _ a: UInt8, _ b: UInt8) {
                    let m = messages[i]
                    precondition((status, a, b) == (m.0 | channel, m.1, m.2))
                    i += 1
                }
                verify(event.status, event.a, event.b)
                if event.trailing != 0 {
                    precondition(!event.continuous)
                    event.finishSequence(fixed: false, verify)
                }
                precondition(i == messages.count)
                q.pointee.pop()
            }
            count += 1
        }

        for velocity: UInt32 in 0...65535 {
            let n = UInt8(velocity % 128)
            let hi = UInt8(velocity / 512)
            let pitch = UInt32(n) << 8
            expect(0x4090_0003 | pitch, velocity << 16 | 0xcafe, [(0x90, n, max(hi, 1))])
            expect(0x4080_0000 | pitch, velocity << 16, [(0x80, n, hi)])
        }
        for bend: UInt32 in 0...16383 {
            let hi = UInt8(bend / 128), lo = UInt8(bend % 128)
            for value in [bend << 18, (bend << 18) + 262143] {
                expect(0x40e0_0000, value, [(0xe0, lo, hi)])
                expect(0x40a0_7a00, value, [(0xa0, 122, hi)])
                expect(0x40d0_0000, value, [(0xd0, hi, 0)])
                expect(0x4020_0102, value, [(0xb0, 101, 1), (0xb0, 100, 2), (0xb0, 6, hi), (0xb0, 38, lo)])
                expect(0x4030_7907, value, [(0xb0, 99, 121), (0xb0, 98, 7), (0xb0, 6, hi), (0xb0, 38, lo)])
            }
            expect(0x40c0_0001, 0x3100_0000 | UInt32(hi) << 8 | UInt32(lo),
                   [(0xb0, 0, hi), (0xb0, 32, lo), (0xc0, 49, 0)])
        }
        for index: UInt8 in 0..<128 {
            let ignored = [0, 6, 32, 38, 98, 99, 100, 101].contains(Int(index))
            expect(0x40b0_0000 | (UInt32(index) << 8), 0x83ff_ffff, ignored ? [] : [(0xb0, index, 65)])
            expect(0x40c0_0000, UInt32(index) << 24, [(0xc0, index, 0)])
        }
        // Reserved fields must not interfere with defined fields.
        expect(0x40c0_fffe, 0xff12_3456, [(0xc0, 127, 0)])
        expect(0x40c0_ffff, 0xfedc_ba98, [(0xb0, 0, 58), (0xb0, 32, 24), (0xc0, 126, 0)])
        expect(0x4090_ff00, 0, [(0x90, 127, 1)])
        precondition(neiro_live_overruns(handle) == 0 && q.pointee.count == 0)
        print("MIDI 2.0 translation passed for \(count) channel messages")
    }
}
