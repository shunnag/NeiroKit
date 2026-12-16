# NeiroKit

[日本語](../README.md) · [C header](../Sources/NeiroCore/include/NeiroCore.h) · [NP2A adapter](../Examples/NP2A/)

NeiroKit plays Standard MIDI Files and turns a stream of MIDI bytes into stereo PCM on macOS. The Swift and C++17 implementation includes a MIDI decoder, a tempo map, a SoundFont 2 reader, a sample synthesizer and effects. AVAudioEngine handles output to the Mac's audio device. The package has no third-party dependencies.

Supply your own **uncompressed .sf2** file. The project includes no instrument bank, music or recordings. The library opens files locally. Extract any archives before selecting a bank.

## Try the player

Use macOS 13 or later, Swift 6.2 or later and Xcode.

```sh
git clone https://github.com/shunnag/NeiroKit.git
cd NeiroKit
Scripts/build-player.sh
open .build/NeiroPlayer.app
```

1. Press ⇧⌘O to add one or more SF2 files. Click a bank in the sidebar.
2. Search presets by name, bank or program. Double-click a preset to audition it.
3. Press ⌘O to load a MIDI file, then Space to play or pause. The song's program changes control instrument selection during playback.

NeiroPlayer stores local file bookmarks and the selected bank ID. Switching banks stops playback. Removing a bank from the list leaves the original file in place. To replace a bank on disk, stop playback and remove it from the list first.

The command-line tool can inspect presets, synthesize a test chord without speakers, play a song, or export 48 kHz stereo PCM WAV. Export requires a new destination file.

```sh
swift run -c release neiro inspect /path/to/bank.sf2
swift run -c release neiro probe /path/to/bank.sf2
swift run -c release neiro play /path/to/bank.sf2 /path/to/song.mid
swift run -c release neiro render /path/to/bank.sf2 /path/to/song.mid /path/to/new.wav
```

## Add the package

Add this dependency to your Swift package.

```swift
.package(url: "https://github.com/shunnag/NeiroKit.git", from: "0.1.0")
```

Choose a product in your target's dependencies.

| Target | Product |
| --- | --- |
| Swift | `.product(name: "NeiroKit", package: "NeiroKit")` |
| C or C++ | `.product(name: "NeiroCore", package: "NeiroKit")` |

For a prebuilt dynamic framework, run `Scripts/build-xcframework.sh` and add `.build/NeiroKit.xcframework` to the app target with **Embed & Sign**. It contains arm64 and x86_64 macOS slices. Use `import NeiroKit` in Swift or `#include <NeiroKit/NeiroCore.h>` in C. Link only one copy of the library.

## Swift playback

```swift
import Foundation
import NeiroKit

@MainActor
func play(songURL: URL, bankURL: URL) async throws {
    let bank = try SoundFont(url: bankURL)
    let song = try MIDIFile(contentsOf: songURL)
    let player = MIDIPlayer()
    try await player.play(song, soundFont: bank)
}
```

For interactive playback, keep the player on your view model. The async call returns when the song finishes or stops. Observe `state`, `currentTime` and `duration`, set `volume`, and call `pause()`, `resume()` or `stop()`. Parse large files off the main actor as in the [sample app](../Sources/NeiroPlayer/Library.swift).

To keep a bank available across launches, create a `SoundFontReference` from the file URL the user selects. Save the Codable reference in local settings. Restore it into a variable, call `try entry.open()`, then save it again if it changed. Sandboxed apps should pass `securityScoped: true` when creating the reference and configure [file and bookmark access](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox).

## Streaming and offline audio

```swift
let synth = try Synthesizer(soundFont: bank, sampleRate: 48_000)
synth.send([0xC0, 0, 0x90, 60, 100])
let attack = synth.render(frames: 24_000)
synth.send([0x80, 60, 0])
let tail = synth.render(frames: 48_000)
```

Each frame contains two Float32 samples in left, right order. Use `render(into:)` to reuse a buffer. For a sequence, `MIDIRenderer` schedules events at their sample positions and provides `writeWave(to:)` for offline export. The native player and WAV writer use a linked stereo limiter. The raw render API preserves mix headroom and can exceed ±1.

## C host integration

Use `#include <NeiroCore.h>` with the SwiftPM product. Open a bank with `neiro_bank_open`, pass it to `neiro_synth_create` and release the bank handle with `neiro_bank_free`. The synth retains the mapping. Before sending an event, render the elapsed time under the previous MIDI state.

```c
#include <NeiroCore.h>

void mix_then_send(NeiroSynth *synth, int32_t *stereo, size_t elapsed_frames, uint8_t byte) {
    neiro_synth_mix_i32(synth, stereo, elapsed_frames);
    neiro_synth_write(synth, byte);
}
```

The mixer adds a signal at 16-bit PCM scale to a signed 32-bit stereo buffer. Release the synth with `neiro_synth_free`. See [NeiroPort.c](../Examples/NP2A/NeiroPort.c) for a complete adapter with guest-clock synchronization, reset and disconnect handling.

A bank can be shared by independent synths. Serialize calls to each synth and renderer. Keep the mapped SF2 file unchanged while it is open. Reading samples can cause page faults. Synthesize on a producer or emulation thread, outside the hardware audio callback.

## Compatibility

- SMF formats 0 and 1, tempo changes, PPQ and SMPTE timing, and split SysEx events.
- Sixteen MIDI channels, running status, percussion, pitch bend, RPN tuning, pressure, modulation, volume, expression, pan, sustain and sostenuto.
- GM, GS and XG resets, master volume and selected GS rhythm controls. Hardware-specific effects and the full GS/XG parameter sets are outside the current scope.
- Uncompressed SF2 with 16-bit or 24-bit samples, layered zones, loops, envelopes, LFOs, filters, common modulators, exclusive classes, 32-tap resampling, chorus and reverb. The default limit is 256 sample voices, configurable up to 1,024. Layers use separate voices.
- SF3, DLS, SMF format 2, and discovery or capture of external MIDI devices are unsupported.

## Verification

`swift test` and `swift test -c release` use mathematically generated samples and MIDI data. The following optional settings enable local tests individually.

```sh
NEIRO_SF2="/path/to/bank.sf2" \
NEIRO_NP2_ROOT="$HOME/Github/NP2_mac" \
NEIRO_AUDIO_TEST=1 \
swift test -c release
```

The external bank test looks for finite, nonzero PCM from each preset at several velocities. It can flag intentionally silent patches. The audio test uses a muted player node on a real output device. The NP2A test compiles the checked-out MPU-98II and mixer sources in a temporary directory. To exercise the adapter with your own bank, run `Examples/NP2A/check.sh "$HOME/Github/NP2_mac" /path/to/bank.sf2`. Pass `.build/NeiroKit.xcframework` as the third argument to test the packaged framework.

The [MIT license](../LICENSE) covers NeiroKit. SoundFonts, songs and host applications remain under their respective terms.
