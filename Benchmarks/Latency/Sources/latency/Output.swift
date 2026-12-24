// SPDX-License-Identifier: MIT
import AVFAudio
import CoreAudio
import AudioToolbox

struct Output: Equatable {
    let id: AudioDeviceID
    let rate: Int
    let frames: Int

    // Read the current route. Do not request any change to the system.
    static func current() throws -> Output {
        func address(_ selector: UInt32) -> AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                       mElement: kAudioObjectPropertyElementMain)
        }
        func read<T>(_ id: AudioObjectID, _ selector: UInt32, _ value: inout T) -> Bool {
            var key = address(selector)
            var size = UInt32(MemoryLayout<T>.size)
            return withUnsafeMutableBytes(of: &value) { bytes in
                AudioObjectGetPropertyData(id, &key, 0, nil, &size, bytes.baseAddress!) == noErr
                    && size == UInt32(bytes.count)
            }
        }
        var list = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        let unit = UInt32(MemoryLayout<AudioObjectID>.stride)
        try require(AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr
                    && size > 0 && size % unit == 0, "Cannot enumerate output devices")
        let initial = size
        var ids = [AudioObjectID](repeating: 0, count: Int(size/unit))
        let status = ids.withUnsafeMutableBytes { bytes in
            AudioObjectGetPropertyData(system, &list, 0, nil, &size, bytes.baseAddress!)
        }
        try require(status == noErr && size == initial, "Device list changed")
        let candidates = ids.filter { id in
            var kind: UInt32 = 0, streams = address(kAudioDevicePropertyStreams)
            guard read(id, kAudioDevicePropertyTransportType, &kind),
                  kind == kAudioDeviceTransportTypeBuiltIn else { return false }
            streams.mScope = kAudioDevicePropertyScopeOutput
            var n: UInt32 = 0
            return AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &n) == noErr && n > 0
        }
        try require(candidates.count == 1, "Expected exactly one built-in output")
        let id = candidates[0]
        var quantum: UInt32 = 0, rate: Float64 = 0
        try require(read(id, kAudioDevicePropertyBufferFrameSize, &quantum)
                    && read(id, kAudioDevicePropertyNominalSampleRate, &rate)
                    && (32...1024).contains(quantum) && (quantum == 32 || quantum % 64 == 0)
                    && (8000...192000).contains(rate) && rate.rounded() == rate,
                    "Need 32 frames or a multiple of 64 up to 1024, at 8–192 kHz. Found \(rate) Hz, \(quantum) frames.")
        return Output(id: id, rate: Int(rate), frames: Int(quantum))
    }

    func bind(_ engine: AVAudioEngine) throws {
        let unit = engine.outputNode.auAudioUnit
        if unit.deviceID != id { try unit.setDeviceID(id) }
        try require(unit.deviceID == id, "Could not attach the test engine to the built-in output")
    }

    func check(_ engine: AVAudioEngine) throws {
        let attached = try Self.current()
        try require(attached == self && engine.outputNode.auAudioUnit.deviceID == id &&
                    engine.outputNode.outputFormat(forBus: 0).sampleRate == Double(rate),
                    "Device or format changed during the test")
    }
}
