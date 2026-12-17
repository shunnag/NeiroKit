// SPDX-License-Identifier: MIT
#pragma once
#include <CoreAudio/CoreAudio.h>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <unistd.h>
#include <vector>

// Only the explicitly requested built-in benchmark can set a buffer size.
// Never set the system default device, volume, sample rate or a driver setting
// on a different output, even if the default changes during a measurement.
namespace output {
inline volatile std::sig_atomic_t interrupted;
inline AudioObjectID device;
inline UInt32 initial, requested;

inline AudioObjectPropertyAddress property(AudioObjectPropertySelector selector) {
    return {selector, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
}

template<class T>
T read(AudioObjectID d, AudioObjectPropertySelector selector) {
    auto address = property(selector);
    T result{};
    UInt32 size = sizeof result;
    if (AudioObjectGetPropertyData(d, &address, 0, nullptr, &size, &result) || size != sizeof result)
        return {};
    return result;
}

inline AudioObjectID builtIn() {
    auto address = property(kAudioHardwarePropertyDevices);
    UInt32 bytes = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &address, 0, nullptr, &bytes)) return 0;
    std::vector<AudioObjectID> devices(bytes / sizeof(AudioObjectID));
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, 0, nullptr, &bytes, devices.data()))
        return 0;
    AudioObjectID found = 0;
    for (auto d : devices) {
        if (read<UInt32>(d, kAudioDevicePropertyTransportType) != kAudioDeviceTransportTypeBuiltIn)
            continue;
        auto streams = property(kAudioDevicePropertyStreams);
        streams.mScope = kAudioDevicePropertyScopeOutput;
        if (AudioObjectGetPropertyDataSize(d, &streams, 0, nullptr, &bytes) || !bytes) continue;
        if (found) return 0;
        found = d;
    }
    return found;
}

inline UInt32 frames() { return read<UInt32>(device, kAudioDevicePropertyBufferFrameSize); }
inline bool set(UInt32 value) {
    auto address = property(kAudioDevicePropertyBufferFrameSize);
    if (AudioObjectSetPropertyData(device, &address, 0, nullptr, sizeof value, &value)) return false;
    for (int i = 0; i < 100 && frames() != value; ++i) usleep(10000);
    return frames() == value;
}

inline bool restore() {
    if (!requested) return true;
    const auto current = frames();
    if (current != initial && current != requested) {
        std::fprintf(stderr, "Device changed elsewhere. Left it at %u frames.\n", current);
        return false;
    }
    if (current != initial && !set(initial)) {
        std::fprintf(stderr, "Failed to restore %u frames.\n", initial);
        return false;
    }
    std::fprintf(stderr, "Restored %u frames.\n", initial);
    requested = 0;
    return true;
}

inline bool configure(UInt32 size) {
    if (!size) return true;
    if (!device || builtIn() != device || (size != 64 && size != 128)) return false;
    initial = frames();
    if (initial == size) return true;
    const auto range = read<AudioValueRange>(device, kAudioDevicePropertyBufferFrameSizeRange);
    if (!initial || size < range.mMinimum || size > range.mMaximum) return false;
    if (std::atexit([] { restore(); })) return false;
    for (int signum : {SIGHUP, SIGINT, SIGTERM})
        std::signal(signum, [](int) { interrupted = 1; });
    std::fprintf(stderr, "Requesting %u frames on built-in output (original %u).\n", size, initial);
    requested = size;
    return set(size);
}
} // namespace output
