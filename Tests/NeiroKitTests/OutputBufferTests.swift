// SPDX-License-Identifier: MIT
#if os(macOS)
import CoreAudio
import Testing
#if !NEIRO_LIVE_EXAMPLE
@testable import NeiroLiveExample
#endif

@MainActor
private final class TestOutput: KeyboardOutputDevice {
    var uid = "initial"
    var isAlive = true
    var frames = 512
    var reads = 0
    var writes: [Int] = []
    var readError: OSStatus?
    var writeError: OSStatus?

    var bufferFrameSize: Int {
        get throws {
            reads += 1
            if let readError { throw AudioHardwareError(readError) }
            return frames
        }
    }

    func setBufferFrameSize(_ size: Int) throws {
        if let writeError { throw AudioHardwareError(writeError) }
        writes.append(size)
        frames = size
    }
}

@MainActor @Test func keyboardChangesTheBufferOnlyOnRequest() throws {
    let device = TestOutput()
    var buffer = OutputBuffer()
    try buffer.request(0) {
        Issue.record("Standard mode looked up an output")
        return device
    }
    #expect(throws: AudioHardwareError.self) { try buffer.request(128) { nil } }
    device.uid = ""
    #expect(throws: AudioHardwareError.self) { try buffer.request(128) { device } }
    device.uid = "initial"
    try buffer.request(512) { device }
    try buffer.restore()
    #expect(device.writes.isEmpty)
    try buffer.request(64) { device }
    try buffer.restore()
    try buffer.restore()
    #expect(device.writes == [64, 512])
    let second = TestOutput()
    second.uid = "second"
    try buffer.request(128) { device }
    try buffer.request(64) { second }
    #expect(device.writes == [64, 512, 128, 512])
    try buffer.restore()
    #expect(second.writes == [64, 512])
}

@MainActor @Test func keyboardPreservesOtherAppsAndReplacementOutputs() throws {
    let device = TestOutput()
    var buffer = OutputBuffer()
    try buffer.request(128) { device }
    device.frames = 256
    try buffer.restore()
    #expect(device.frames == 256)
    try buffer.request(64) { device }
    device.uid = "replacement"
    try buffer.restore()
    device.uid = "initial"
    try buffer.restore()
    #expect(device.writes == [128, 64])
    try buffer.request(128) { device }
    device.isAlive = false
    try buffer.restore()
    device.isAlive = true
    try buffer.restore()
    #expect(device.writes == [128, 64, 128])
}

@MainActor @Test func keyboardCanRestartAfterRemovingTheOutput() throws {
    for status in [kAudioHardwareBadObjectError, kAudioHardwareBadDeviceError] {
        for onRead in [true, false] {
            let removed = TestOutput()
            var buffer = OutputBuffer()
            try buffer.request(64) { removed }
            if onRead { removed.readError = status }
            else { removed.writeError = status }
            try buffer.restore()
            let count = removed.reads
            try buffer.restore()
            let next = TestOutput()
            next.uid = "next"
            try buffer.request(128) { next }
            try buffer.restore()
            #expect(removed.reads == count)
            #expect(removed.writes == [64])
            #expect(next.writes == [128, 512])
        }
    }
}

@MainActor @Test func keyboardReportsTransientBufferFailuresAndRetriesRestoration() throws {
    let device = TestOutput()
    var buffer = OutputBuffer()
    device.writeError = kAudioHardwareIllegalOperationError
    #expect(throws: AudioHardwareError.self) { try buffer.request(128) { device } }
    device.writeError = nil
    try buffer.restore()
    #expect(device.writes.isEmpty)
    try buffer.request(128) { device }
    device.writeError = kAudioHardwareIllegalOperationError
    #expect(throws: AudioHardwareError.self) { try buffer.restore() }
    device.writeError = nil
    try buffer.restore()
    #expect(device.writes == [128, 512])
}
#endif
