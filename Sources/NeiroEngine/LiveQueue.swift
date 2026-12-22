// SPDX-License-Identifier: MIT
import Synchronization

struct Event {
    var time: UInt64 = 0, order: UInt64 = 0, generation: UInt64 = 0
    // The low bit selects the MIDI port. UMP sources also carry a group
    // and SysEx7 fragments carry their status in the upper two bits.
    var route: UInt8 = 0, status: UInt8 = 0, a: UInt8 = 0, b: UInt8 = 0
    var trailing: UInt32 = 0 // SysEx7 bytes or a packed controller sequence.

    var port: Int { Int(route & 1) }
    var stream: Int { Int(route & 63) }

    // Notes, pedals, patches and parameter operations must observe all
    // preceding controls immediately. Only adjacent continuous changes batch.
    var continuous: Bool {
        switch status & 0xf0 {
        case 0xa0, 0xd0, 0xe0: return true
        case 0xb0:
            switch a {
            case 1, 2, 4, 7, 10, 11, 67, 71, 72, 73, 74, 91, 93, 94: return true
            default: return false
            }
        default: return false
        }
    }

    // Equal timestamps retain the ordering of the producer tickets.
    @inline(__always)
    func earlier(than other: Event) -> Bool {
        time != other.time ? time < other.time : order < other.order
    }
}

struct Slot: ~Copyable {
    let ready = Atomic<Bool>(false)
    var event = Event()
}

// Only the render thread mutates this state. Ordered traffic (typical of
// Core MIDI) drains in FIFO order. A new, earlier timestamp switches the
// remaining sorted range to a min-heap without sorting the block.
struct Schedule {
    let pending: UnsafeMutablePointer<Event>
    var exclusive: ExclusiveInput
    var read: UInt64 = 0, playing: UInt64 = 0
    var count = 0
    private(set) var head = 0
    private(set) var ordered = true

    mutating func push(_ event: Event) {
        if count == 0 {
            head = 0
            ordered = true
        }
        if ordered {
            let end = head + count
            if end < Live.capacity && (count == 0 || !event.earlier(than: pending[end - 1])) {
                pending[end] = event
                count += 1
                return
            }
            // A sorted sequence already satisfies the heap invariant.
            // Compact at most once before the queue empties, even if it
            // stays nearly full and one event is consumed per callback.
            if head != 0 { pending.update(from: pending + head, count: count) }
            head = 0
            ordered = false
        }
        var i = count
        count += 1
        while i > 0 {
            let parent = (i - 1) >> 1
            if !event.earlier(than: pending[parent]) { break }
            pending[i] = pending[parent]
            i = parent
        }
        pending[i] = event
    }

    // No frame or note can observe intermediate values in an adjacent run
    // of these controls. Keep the last value per destination and route it
    // through normal receive switches. GS insert controllers can rebuild
    // a processor on each edit, so they must see every message.
    mutating func foldControls(_ first: Event, _ synth: Instrument, _ changes: inout ControlChanges) -> Bool {
        guard ordered, !synth.pointee.modules[0].effects.insertion.controlled else { return false }
        let channel = first.status & 15
        var wheel = -1, volume = -1, expression = -1, pressure = -1, bend = -1
        var used = 0
        scan: while used < count {
            let e = pending[head + used]
            if e.time != first.time || e.route != first.route || e.status & 15 != channel { break }
            switch e.status & 0xf0 {
            case 0xb0:
                switch e.a {
                case 1: wheel = Int(e.b)
                case 7: volume = Int(e.b)
                case 11: expression = Int(e.b)
                default: break scan
                }
            case 0xd0: pressure = Int(e.a)
            case 0xe0: bend = Int(e.a) | Int(e.b) << 7
            default: break scan
            }
            used += 1
        }
        if used < 6 { return false }
        head += used
        count -= used
        if first.route >= 2 { exclusive.cancel(first.stream) }
        let port = first.port, cc = 0xb0 | Int(channel)
        if wheel >= 0 { synth.pointee.message(port, cc, 1, wheel, &changes) }
        if volume >= 0 { synth.pointee.message(port, cc, 7, volume, &changes) }
        if expression >= 0 { synth.pointee.message(port, cc, 11, expression, &changes) }
        if pressure >= 0 { synth.pointee.message(port, 0xd0 | Int(channel), pressure, 0, &changes) }
        if bend >= 0 { synth.pointee.message(port, 0xe0 | Int(channel), bend & 127, bend >> 7, &changes) }
        return true
    }

    mutating func pop() {
        count -= 1
        if count == 0 { return }
        if ordered {
            head += 1
            return
        }
        let last = pending[count]
        var i = 0
        while 2 * i + 1 < count {
            var next = 2 * i + 1
            if next + 1 < count && pending[next + 1].earlier(than: pending[next]) { next += 1 }
            if !pending[next].earlier(than: last) { break }
            pending[i] = pending[next]
            i = next
        }
        pending[i] = last
    }
}

struct Live: ~Copyable {
    static let capacity = 1024
    let write = Atomic<UInt64>(0)
    // Keep the ticket RMW and the capacity shared with the consumer on
    // separate cache lines, even if the allocation starts within a line.
    private let padding = SIMD16<UInt64>()
    let occupied = Atomic<UInt64>(0)
    let generation = Atomic<UInt64>(0)
    let overruns = Atomic<UInt64>(0)
    let references = Atomic<UInt64>(1)
    let lastFrames = Atomic<Int>(0)
    let rendering = Atomic<Bool>(false)
    let refresh = Atomic<Bool>(false)
    // Producer hint only. Skip untimed clocks on inputs that
    // have never used Active Sensing. Only the consumer arms a timer.
    let sensingPorts = Atomic<UInt32>(0)
    let inbox: UnsafeMutablePointer<Slot>
    let schedule: UnsafeMutablePointer<Schedule>
    let synth: Instrument
    let fixed: Tone?
    let framesPerTick: Double
    let trimFrames: Int
    let storage: Unmanaged<Storage>

    init(synth: Instrument, fixed: Tone?, scale: Double, trim: Bool, storage: Storage,
         inbox: UnsafeMutablePointer<Slot>, schedule: UnsafeMutablePointer<Schedule>) {
        self.synth = synth
        self.fixed = fixed
        self.framesPerTick = scale
        self.trimFrames = trim ? Int((synth.pointee.rate / 1024).rounded()) : 0
        self.schedule = schedule
        self.inbox = inbox
        for i in 0..<Self.capacity { (inbox + i).initialize(to: Slot()) }
        self.storage = .passUnretained(storage)
        reset(0)
    }

    func reset(_ epoch: UInt64) {
        schedule.pointee.playing = epoch
        schedule.pointee.count = 0
        schedule.pointee.exclusive.reset()
        synth.pointee.reset()
        if let fixed {
            for i in 0..<32 { synth.pointee.select(i, fixed) }
        }
    }

    @discardableResult
    func overflow() -> UInt64 {
        overruns.wrappingAdd(1, ordering: .relaxed)
        return generation.wrappingAdd(1, ordering: .acquiringAndReleasing).newValue
    }

    @inline(__always)
    func reserve(_ count: UInt64) -> UInt64? {
        guard let first = tryReserve(count) else {
            overflow()
            return nil
        }
        return first
    }

    // Callers that can still retry one message at a time have not lost
    // input yet. Only report an overrun when a message cannot be queued.
    @inline(__always)
    func tryReserve(_ count: UInt64) -> UInt64? {
        // Reserve before taking tickets. Even a multi-packet submission
        // cannot leave a hole. No producer waits or spins on another sender.
        if occupied.wrappingAdd(count, ordering: .acquiring).oldValue > UInt64(Self.capacity) - count {
            occupied.wrappingSubtract(count, ordering: .releasing)
            return nil
        }
        return write.wrappingAdd(count, ordering: .acquiringAndReleasing).oldValue
    }

    @inline(__always)
    func publish(_ event: Event) {
        let slot = inbox + Int(event.order % UInt64(Self.capacity))
        slot.pointee.event = event
        slot.pointee.ready.store(true, ordering: .releasing)
    }

    func submit(_ message: Event) -> Bool {
        if message.status == 0xfe {
            _ = sensingPorts.bitwiseOr(1 << message.port, ordering: .relaxed)
        }
        var event = message
        event.generation = generation.load(ordering: .acquiring)
        guard let order = reserve(1) else { return false }
        event.order = order
        publish(event)
        return true
    }

    func collect(_ start: UInt64) {
        collect(start, through: write.load(ordering: .acquiring))
    }

    // Snapshot the ticket range. New traffic cannot extend this pass.
    func collect(_ start: UInt64, through end: UInt64) {
        let epoch = generation.load(ordering: .acquiring)
        if schedule.pointee.playing != epoch { reset(epoch) }
        let first = schedule.pointee.read
        var cursor = first
        while cursor != end {
            let slot = inbox + Int(cursor % UInt64(Self.capacity))
            if !slot.pointee.ready.load(ordering: .acquiring) { break }
            var event = slot.pointee.event
            slot.pointee.ready.store(false, ordering: .relaxed)
            cursor &+= 1
            if event.generation != schedule.pointee.playing { continue }
            if schedule.pointee.count == Self.capacity {
                reset(overflow())
                continue
            }
            // A late Note Off cannot jump ahead of an immediate Note On.
            if event.time < start || start == 0 { event.time = start }
            schedule.pointee.push(event)
        }
        if cursor != first {
            schedule.pointee.read = cursor
            occupied.wrappingSubtract(cursor &- first, ordering: .releasing)
        }
    }
}
