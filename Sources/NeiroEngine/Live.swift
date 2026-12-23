// SPDX-License-Identifier: MIT
import Darwin
import NeiroCore
import Synchronization

private typealias LiveHandle = UnsafeMutablePointer<Live>

// Called only from the render consumer. Read the next slot's publication
// flag, not just the producer counter. A partially published batch must
// not keep waking the consumer. Check panic even with no new tickets.
struct RenderStop {
    let input: UnsafePointer<Live>

    #if NEIRO_ENGINE_TESTS
    // Only the single-threaded host harness can inject a sender here.
    nonisolated(unsafe) static var beforePoll: (() -> Void)?
    #endif

    @inline(__always)
    var requested: Bool {
        #if NEIRO_ENGINE_TESTS
        Self.beforePoll?()
        #endif
        let state = input.pointee.schedule
        let head = Int(state.pointee.read % UInt64(Live.capacity))
        return (input.pointee.inbox + head).pointee.ready.load(ordering: .acquiring)
            || input.pointee.generation.load(ordering: .acquiring) != state.pointee.playing
    }
}

private extension Live {
    // All layers of one key move together. Preserve explicit zero delay,
    // intentional longer delays and the relative timing between layers.
    // A legato layer can receive a new serial in the middle of this
    // range. Its envelope has already advanced and must not skip ahead.
    func trimLeadIn(_ previous: UInt64) {
        let voices = synth.pointee.voices
        let slots = voices.slots
        let added = voices.additions
        var earliest = trimFrames + 1
        for i in added
            where slots[i].region != nil && slots[i].note > previous && slots[i].age == 0 {
            earliest = min(earliest, slots[i].volume.remaining)
        }
        if earliest != trimFrames { return }
        for i in added
            where slots[i].region != nil && slots[i].note > previous && slots[i].age == 0 {
            slots[i].volume.move(trimFrames)
            if slots[i].roll.active { slots[i].roll.remaining -= Int32(trimFrames) }
            if slots[i].modulation.remaining >= trimFrames { slots[i].modulation.move(trimFrames) }
            else {
                for _ in 0..<trimFrames { _ = slots[i].modulation.next() }
            }
            slots[i].age &+= UInt64(trimFrames)
        }
    }

    @inline(__always)
    func flush(_ changes: inout ControlChanges) {
        while changes.pending != 0 {
            let part = changes.pending.trailingZeroBitCount
            synth.pointee.update(part, nil, changes.fields[part])
            changes.fields[part] = 0
            changes.pending &= changes.pending &- 1
        }
    }

    // Check at synthesis boundaries. In the common case, render the
    // entire span with a single call. Return true to inspect the updated
    // schedule again before touching any more frames.
    @inline(never)
    func fillWithInput(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>,
                       _ stride: Int, _ frames: Int, _ start: UInt64, _ target: Int,
                       _ cursor: inout Int, _ remaining: inout UInt64) -> Bool {
        let written = withUnsafePointer(to: self) { source in
            synth.pointee.render(left + cursor * stride, right + cursor * stride, target - cursor,
                                 stride: stride, add: false, stop: RenderStop(input: source))
        }
        cursor += written
        if cursor == frames { return false }
        let first = schedule.pointee.read
        let end = write.load(ordering: .acquiring)
        if end == first && generation.load(ordering: .acquiring) == schedule.pointee.playing {
            return cursor != target
        }
        // Stop polling for this callback if a snapshot could exhaust
        // the budget partway through a single group of events.
        if end &- first > remaining {
            remaining = 0
            // An explicit panic or an overflow does not consume slots.
            // Acknowledge it now even when the new tickets must wait.
            let epoch = generation.load(ordering: .acquiring)
            if epoch != schedule.pointee.playing {
                reset(epoch)
                return true
            }
            return cursor != target
        }
        // Clamp to the first unwritten frame using the original host
        // clock so repeated interruptions cannot accumulate rounding.
        var time: UInt64 = 0
        if start != 0 {
            let ticks = (Double(cursor) / framesPerTick).rounded()
            time = ticks >= Double(UInt64.max - start) ? .max : start &+ UInt64(ticks)
        }
        let playing = schedule.pointee.playing
        collect(time, through: end)
        let consumed = schedule.pointee.read &- first
        remaining &-= consumed
        return cursor != target || consumed != 0 || schedule.pointee.playing != playing
    }

    @inline(__always)
    func fill(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>,
              _ stride: Int, _ frames: Int, _ start: UInt64, _ target: Int,
              _ cursor: inout Int, _ remaining: inout UInt64) -> Bool {
        if remaining != 0 {
            return fillWithInput(left, right, stride, frames, start, target, &cursor, &remaining)
        }
        synth.pointee.render(left + cursor * stride, right + cursor * stride, target - cursor,
                             stride: stride, add: false)
        cursor = target
        return false
    }

    func render(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>,
                _ frames: Int, _ start: UInt64, stride: Int) {
        // Concurrent rendering is a host error. Silence the second request
        // without touching voice state or blocking the first callback.
        if rendering.exchange(true, ordering: .acquiring) {
            left.update(repeating: 0, count: frames * stride)
            if stride == 1 { right.update(repeating: 0, count: frames) }
            return
        }
        let checkAgain = frames > Mix.blockSize && refresh.load(ordering: .acquiring)
        let initial = schedule.pointee.read
        collect(start)
        let used = schedule.pointee.read &- initial
        var remaining = checkAgain ? UInt64(Self.capacity) &- used : 0
        var cursor = 0
        var changes = ControlChanges()
        repeat {
            while schedule.pointee.count != 0 {
                let next = schedule.pointee.pending[schedule.pointee.head]
                if start != 0 && next.time > start {
                    let offset = 0.5.plusProduct(Double(next.time - start), framesPerTick)
                    if offset >= Double(frames) { break }
                    let frame = Int(offset)
                    // An unmonitored transport clock must not split a
                    // render, even when delivered in reverse time order.
                    if next.status >= 0xf8 && next.status != 0xfe && synth.pointee.sensing.elapsed[next.port] < 0 {
                        schedule.pointee.pop()
                        continue
                    }
                    if frame > cursor {
                        flush(&changes)
                        if fill(left, right, stride, frames, start, frame, &cursor, &remaining) {
                            // The heap may now have an earlier event or have been reset.
                            continue
                        }
                    }
                }
                synth.pointee.sensing.receive(next.port, next.status)
                if schedule.pointee.count >= 8 && next.continuous &&
                    schedule.pointee.foldControls(next, synth, &changes) { continue }
                schedule.pointee.pop()
                if next.status >= 0xf8 { continue }
                if next.status >= 0xf0 {
                    let disconnected = synth.pointee.sensing.disconnected
                    if disconnected != 0 {
                        schedule.pointee.exclusive.disconnect(disconnected)
                        synth.pointee.sensing.disconnected = 0
                    }
                    if let data = schedule.pointee.exclusive.consume(next) {
                        flush(&changes)
                        synth.pointee.systemExclusive(next.port, data)
                    }
                    continue
                }
                if fixed != nil && next.status & 0xf0 == 0xc0 { continue }
                if next.route >= 2 { schedule.pointee.exclusive.cancel(next.stream) }
                let port = next.port, status = Int(next.status), a = Int(next.a), b = Int(next.b)
                if next.continuous {
                    synth.pointee.message(port, status, a, b, &changes)
                } else {
                    flush(&changes)
                    if status & 0xf0 == 0xb0 && schedule.pointee.applyTuning(next, synth, &changes) {
                        flush(&changes)
                        continue
                    }
                    let previous = synth.pointee.noteSerial
                    // A Note Off can bring a previous mono VL key back.
                    if trimFrames != 0 && status & 0xe0 == 0x80 { synth.pointee.voices.trackAdditions() }
                    synth.pointee.message(port, status, a, b)
                    if next.trailing != 0 {
                        next.finishSequence(fixed: fixed != nil) { command, first, second in
                            synth.pointee.message(port, Int(command), Int(first), Int(second))
                        }
                    }
                    if trimFrames != 0 && synth.pointee.noteSerial != previous { trimLeadIn(previous) }
                }
            }
            flush(&changes)
        } while fill(left, right, stride, frames, start, frames, &cursor, &remaining)
        lastFrames.store(frames, ordering: .relaxed)
        rendering.store(false, ordering: .releasing)
    }
}

@_cdecl("neiro_live_create")
public func createLive(_ handle: OpaquePointer?, _ address: UnsafePointer<NeiroPresetAddress>?,
                       _ info: UnsafeMutablePointer<NeiroErrorInfo>?) -> OpaquePointer? {
    createLiveWithOptions(handle, address, 0, info)
}

@_cdecl("neiro_live_create_ex")
public func createLiveWithOptions(_ handle: OpaquePointer?, _ address: UnsafePointer<NeiroPresetAddress>?,
                                  _ options: UInt32, _ info: UnsafeMutablePointer<NeiroErrorInfo>?) -> OpaquePointer? {
    attempt(info, nil) {
        let trim = NEIRO_LIVE_TRIM_DEFAULT_DELAY.rawValue
        guard options & ~trim == 0 else { throw Failure(NEIRO_ERROR_ARGUMENT, "Unknown live playback option") }
        guard let handle, Instrument(handle).pointee.bank.preparedBytes > 0 else {
            throw Failure(NEIRO_ERROR_ARGUMENT, "Live playback requires prepared presets")
        }
        let synth = Instrument(handle)
        var fixed: Tone?
        if let address {
            guard synth.pointee.preferred == Profile.auto else {
                throw Failure(NEIRO_ERROR_PROFILE, "A fixed preset requires the automatic profile")
            }
            fixed = synth.pointee.bank.find(Int(address.pointee.bank), Int(address.pointee.program))
            if fixed == nil { throw Failure(NEIRO_ERROR_MISSING_PRESET, "Preset not prepared") }
        }
        var base = mach_timebase_info_data_t()
        guard mach_timebase_info(&base) == KERN_SUCCESS, base.denom != 0 else {
            throw Failure(NEIRO_ERROR_INTERNAL, "Host clock unavailable")
        }
        let scale = synth.pointee.rate * Double(base.numer) / (1e9 * Double(base.denom))
        let storage = Storage()
        let live = try storage.uninitialized(Live.self, count: 1)
        let inbox = try storage.uninitialized(Slot.self, count: Live.capacity)
        let pending = try storage.allocate(Event.self, count: Live.capacity)
        pending.initialize(repeating: Event(), count: Live.capacity)
        let exclusive = try ExclusiveInput(storage, enabled: fixed == nil)
        let schedule = try storage.make(1) { Schedule(pending: pending, exclusive: exclusive) }
        live.initialize(to: Live(synth: synth, fixed: fixed, scale: scale, trim: options & trim != 0,
                                 storage: storage, inbox: inbox, schedule: schedule))
        _ = Unmanaged.passRetained(storage)
        return OpaquePointer(live)
    }
}

@_cdecl("neiro_live_retain")
public func retainLive(_ handle: OpaquePointer?) -> OpaquePointer? {
    if let handle { LiveHandle(handle).pointee.references.wrappingAdd(1, ordering: .relaxed) }
    return handle
}

@_cdecl("neiro_live_free")
public func freeLive(_ handle: OpaquePointer?) {
    guard let handle else { return }
    let live = LiveHandle(handle)
    if live.pointee.references.wrappingSubtract(1, ordering: .acquiringAndReleasing).oldValue == 1 {
        let storage = live.pointee.storage
        freeSynth(OpaquePointer(live.pointee.synth))
        live.pointee.inbox.deinitialize(count: Live.capacity)
        live.deinitialize(count: 1)
        storage.release()
    }
}

@_cdecl("neiro_live_send")
public func submitLive(_ handle: OpaquePointer?, _ port: UInt32, _ status: UInt8, _ a: UInt8, _ b: UInt8,
                       _ time: UInt64) -> Int32 {
    guard let handle, port < 2, status >= 0x80, a <= 127, b <= 127 else { return 0 }
    if status >= 0xf0 {
        guard a == 0 && b == 0 && (status == 0xfe || status == 0xf8 || (0xfa...0xfc).contains(status))
        else { return 0 }
    }
    let event = Event(time: time, route: UInt8(port), status: status, a: a, b: b)
    return LiveHandle(handle).pointee.submit(event) ? 1 : 0
}

@_cdecl("neiro_live_set_input_refresh")
public func setLiveRefresh(_ handle: OpaquePointer?, _ enabled: Int32) {
    guard let handle else { return }
    LiveHandle(handle).pointee.refresh.store(enabled != 0, ordering: .releasing)
}

@_cdecl("neiro_live_input_refresh")
public func liveRefresh(_ handle: OpaquePointer?) -> Int32 {
    guard let handle else { return 0 }
    return LiveHandle(handle).pointee.refresh.load(ordering: .acquiring) ? 1 : 0
}

@_cdecl("neiro_live_panic")
public func panicLive(_ handle: OpaquePointer?) {
    guard let handle else { return }
    LiveHandle(handle).pointee.generation.wrappingAdd(1, ordering: .acquiringAndReleasing)
}

@_cdecl("neiro_live_overruns")
public func liveOverruns(_ handle: OpaquePointer?) -> UInt64 {
    guard let handle else { return 0 }
    return LiveHandle(handle).pointee.overruns.load(ordering: .relaxed)
}

@_cdecl("neiro_live_last_frames")
public func liveFrames(_ handle: OpaquePointer?) -> Int {
    guard let handle else { return 0 }
    return LiveHandle(handle).pointee.lastFrames.load(ordering: .relaxed)
}

@_cdecl("neiro_live_render")
public func renderLive(_ handle: OpaquePointer?, _ pcm: UnsafeMutablePointer<Float>?,
                       _ frames: Int, _ time: UInt64) {
    guard let handle, let pcm, frames > 0 else { return }
    LiveHandle(handle).pointee.render(pcm, pcm + 1, frames, time, stride: 2)
}

@_cdecl("neiro_live_render_planar")
public func renderLivePlanar(_ handle: OpaquePointer?, _ left: UnsafeMutablePointer<Float>?,
                             _ right: UnsafeMutablePointer<Float>?, _ frames: Int, _ time: UInt64) {
    guard let handle, let left, let right, frames > 0 else { return }
    LiveHandle(handle).pointee.render(left, right, frames, time, stride: 1)
}
