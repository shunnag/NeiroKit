# NeiroKit (音色Kit)

[日本語](../README.md) · [SwiftUI for iOS](../Examples/iOS/) · [MIDI profile reference (Japanese)](MIDI.md) · [C header](../Sources/NeiroCore/include/NeiroCore.h) · [NP2A adapter](../Examples/NP2A/)

NeiroKit plays [live Core MIDI input](#live-performance) and Standard MIDI Files and turns MIDI byte streams into stereo PCM on macOS 15+ and iOS 18+. The [Swift engine](../Sources/NeiroEngine/) handles MIDI, SoundFont 2 loading, synthesis, effects and the live event queue. A small [Objective-C adapter](../Sources/NeiroAudio/) installs the Core MIDI and audio callbacks. `MIDIPlayer` uses AVAudioEngine. Apps with their own audio graphs can render directly to buffers. The package has no third-party dependencies.

Supply your own **uncompressed .sf2** file. The project includes no instrument bank, music or recordings. The library opens files locally. Extract any archives before selecting a bank.

**New in 0.57.0.** Starting a chord takes less CPU time. [Measure the first two blocks](#starting-a-chord) separately with a local SoundFont and compare the first audible frame and output hashes across builds.

**New in 0.56.0.** [GM2 sound effects](#gm2-tone-selection) can now use a matching XG preset in the same SoundFont. For example, a siren can play even when the file only provides it in an XG bank.

**New in 0.55.0.** [Check PCM size](#check-pcm-size) before preparing presets. The keyboard in NeiroPlayer and the iOS example can prepare a single preset of up to 128 MiB.

**New in 0.54.0.** [Delayed layers](#delayed-layers) follow the same sample clock as the other layers of the strike. This reduces unintended cancellation when two copies of a sample have different volume delays.

<details>
<summary>Changes in 0.9.0 through 0.53.0</summary>

**New in 0.53.0.** [GM2 percussion](#gm2-percussion) respects silent keys, kit-specific choke groups and the natural tails of unlooped hits. If the SFX kit is missing, NeiroKit also looks for individual effects.

**Added in 0.52.0.** NeiroKit recognizes XG sound effects such as Feed and Fireworks in SF2 bank 125. It also recognizes more descriptive GS effect names when selecting sounds for XG and GM2.

**Added in 0.51.0.** [GM2 tone selection](#gm2-tone-selection) uses CC32 for variations after GM2 System On. A missing variation falls back to its GM program. Select GM2 directly for live input or a file without a mode message.

**Added in 0.50.0.** [Compare two builds with your own MIDI file](#compare-two-builds-with-a-song). NeiroKit scales unfiltered voices as it reads them and copies continuous ranges at sample loop boundaries. On Apple silicon it can also compute early reflections for four XG reverb frames at a time.

**Added in 0.49.0.** When parts had different levels in the preceding block, Apple Silicon can now save filtered samples before applying gain on the first pass. Use [the offline test](#measure-chord-latency-on-a-mac) to check the CPU cost of a chord at a chosen rate and block size.

**Added in 0.48.0.** Apple Silicon can process two steady voices together when a MIDI event leaves fewer than 16 frames to render. [Time chord attacks from the app’s MIDI input](#measure-chord-latency-on-a-mac) with `--input-timing`.

**Added in 0.47.0.** [Measure stacked parts](#measuring-simultaneous-parts) with independent volume, pan and filter changes. Apple Silicon can reuse matching filter output within the current block.

**Added in 0.46.0.** Apple Silicon can mix two consecutive voices in one pass. [Measure chord latency on a Mac](#measure-chord-latency-on-a-mac) with your own SF2 and compare the time to the first sample over a sustained accompaniment.

**Added in 0.45.0.** [Breath and channel pressure](#breath-and-pressure-during-a-chord) can take less CPU time when you play a new note over a sustained VL chord. Measure the first block with either MIDI 1.0 or 2.0.

**Added in 0.44.0.** [Pedal and filter changes during a chord](#pedals-and-filter-changes-under-a-held-chord) can use less CPU in the block that plays your next note. A new benchmark measures MIDI 1.0 and 2.0 input with a backing chord.

**Added in 0.43.0.** XG now accepts [Variation sends](#vl-tuning-and-xg-effect-routing) only while the effect is connected as a system effect. GS and XG keep the glide time when you reset the controllers.

**Added in 0.42.0.** When a tuning packet arrives over a held chord, NeiroKit can apply consecutive edits together. [Measure the time to the next attack](#tuning-a-held-chord) with MIDI 1.0 and 2.0.

**Added in 0.41.0.** [Pitch bend range](#pitch-bend-range) now uses whole semitones in GS and XG. GM1 and an unspecified receiver still respond to cents.

**Added in 0.40.0.** On Apple Silicon, [parts playing in unison](Live.md#同じ鍵を複数パートで鳴らす) can share the cost of interpolation while keeping their own volume and filters.

**Added in 0.39.0.** [GS and XG detune](#part-tuning-in-hertz) now keeps its range in hertz when you transpose a melodic part. A 1 Hz offset stays at 1 Hz when you go up an octave.

**Added in 0.38.0.** NeiroPlayer can [resume a song after an output change](#resume-after-an-output-change). Check the new output, then press Space to continue.

**Added in 0.37.0.** Apple Silicon can process two prepared voices together during vibrato. [Measure CPU time and onset frames](#measuring-chords-with-vibrato) with a fixed or moving modulation wheel.

**Added in 0.36.0.** Play a single melodic line on each [XG SG part](MIDI.md#sg-パートの旋律) with a SoundFont you choose. MIDI Part Assign controls which parts can play it. The synth does not pronounce lyrics.

**Added in 0.35.0.** Apple Silicon can reuse interpolation and filter calculations across matching voices. [Compare CPU time](Live.md#短いバッファで同時発音の負荷を測る) with your SoundFont at the same buffer size.

**Added in 0.34.0.** [Receive input during a render](#receiving-input-during-a-render) in Swift or C. A note that arrives while the previous chord is playing can start in the unwritten part of a long buffer. This setting is off by default.

**Added in 0.33.0.** [Send a chord from an app](#sending-a-chord-from-an-app) on the same frame using Swift or C. The keyboard marks missing samples and keeps held notes sounding as fingers trade places on iOS.

**Added in 0.32.0.** The renderer can process [a chord from one Core MIDI packet](#keeping-a-chord-in-one-packet) together, even when MIDI input and the audio callback overlap.

**Added in 0.31.0.** [Native VL messages](#vl-tuning-and-xg-effect-routing) can adjust level and brightness by key. They can also set the lower bend limit and filter envelope depth across VL parts.

**Added in 0.30.0.** When a chord exceeds the voice limit, successive layers can reuse [voice allocation choices](Live.md#上限で和音を追加したとき). The engine keeps the same priority rules, mixing order and audio buffer length.

**Added in 0.29.0.** GS Gate Reverb processes groups of frames within the current audio block. Use [the new benchmark](Live.md#gate-reverb-を単音と和音で測る) to check CPU time and playback with single notes and chords.

**Added in 0.28.0.** Electronic and Analog kits now play the [scratch pair](MIDI.md#電子ドラムのスクラッチ) on XG and XGlite keys 78 and 79 when using a GS fallback. In full XG mode the four scratch keys can cut each other off. [Host input](Host.md#受信中のデータを保ったまま鍵を鳴らす) can also play notes during SysEx reception.

**Added in 0.27.0.** Apple Silicon can process pairs of active voices across empty slots in the voice pool. The engine also reduces repeated work when vibrato and tremolo overlap or a sample reaches a [loop edge](#timing-loop-edges). No host changes are required.

**Added in 0.26.0.** Forward a [MIDI 2.0 event list](#receiving-midi-20-input) to a live instrument. Supported messages keep their timestamps and play at MIDI 1.0 precision.

**Added in 0.25.0.** The engine finds the sounding voices on each MIDI part directly. Controller changes, SF2 exclusive classes and VL chord limits share that index. [Measure pan, pitch bend, pedals and simultaneous key presses](#measuring-simultaneous-parts) across both MIDI ports.

**Added in 0.24.0.** Enable [breath control for VL voices](#breath-control-for-vl-voices) in XG and [measure its cost](#measuring-breath-control) using timestamped CC2 messages.

**Added in 0.23.0.** The engine skips unused slots between voices at opposite ends of the pool. Measure the effect with the [hi-hat and piano test](#hi-hats-and-piano). XG playback now responds to [VL tuning, pitch envelopes and external input routing](#vl-tuning-and-xg-effect-routing).

**Added in 0.22.0.** XG VL parts honor [board assignments and mono key order](#vl-polyphony-and-mono-key-return). A mode change with the pedal down now silences notes according to the selected MIDI profile.

**Added in 0.21.0.** GS sequences can define [user instruments, drum sets and insertion effects](#gs-user-settings). SoundFont updates cover controller range, tremolo, modulation after key release and the placement of samples in large files.

**Added in 0.20.0.** [Combine individual presets](#combine-soundfonts) from multiple SF2 files, extend a melodic preset’s range, or assign an instrument to an XG singing part. GS drum and XG Sakura kit routing have also changed.

**Added in 0.19.0.** XG now reads selected VL controller and MU100 utility messages. Enable `useGMForMissingVL` or `--vl-gm` to approximate absent factory VL voices in XG and XGlite. The setting defaults to off. Active Sensing can now stop stuck notes after a lost MIDI connection.

**Added in 0.18.0.** GS and XG handle master volume and tuning by profile, including fades that should reach silence. This version also changes repeated GS notes, portamento, XG legato and the resolution of low XG drum keys in some combined SoundFonts.

**Added in 0.17.0.** Apple silicon can filter two voices at a time. Note Off looks up the voices for the requested key. The output limiter can take its fast path again after a peak. These changes preserve the audio buffer size and lookahead. The Swift [release benchmark](Live.md#鍵を離したとき) covers pedals, repeated pitches across parts and unmatched keys. [Compare a local SoundFont](Comparison.md) with the macOS sampler or a separate reference renderer.

**Added in 0.16.0.** XG modulation effects read their delay lines in place. Use `neiro verify-live bank.sf2 song.mid --measure 64` to measure a local performance, or `Scripts/benchmark.sh --xg-motion --swiftpm` to test six programs with the Swift package build.

**Added in 0.15.0.** The SF2 velocity filter respects the 2.01 switch, and explicit pan modulators use their full range. Held notes can update pan and effect sends without recomputing unrelated parameters. Measure this with `--mixer-cpu` or compare the sound with [FluidSynth](#comparing-gm-output-with-fluidsynth) and [a SoundFont hardware recording](#comparing-a-soundfont-hardware-recording).

**Added in 0.14.0.** A reset and the following notes take less time to process in one callback. GS adds [pre-delay, input filters, echo programs and cross-sends](MIDI.md#gs-のリバーブとコーラスとディレイ). Drum choke groups now follow the selected GS kit and map. Some percussion combinations and default chorus and delay settings sound different.

**Added in 0.13.0.** [GS part controllers](MIDI.md#gs-のパートごとのコントローラー), XG pitch envelopes, part and drum EQ, VL edits and [voice reservations](MIDI.md#同時発音数と予約) for XG and the original SC-55. These can change the timbre, mix peaks and which voices remain at full polyphony. Snapshots that use the new settings need 0.13.0 or later. Try `neiro verify-live` with `--polyphony 64` and the [saturated voice benchmark](Live.md#発音数の上限に達したとき).

**Added in 0.12.0.** The [first callback after a key press](Live.md#打鍵時の処理時間を測る) takes less work at the same onset frame. XG drums and effects can use matching keys from some GS SoundFonts. One-shot tails and rolls can change the sound and mix peaks. Inspect individual notes with `Synthesizer.noteTarget` and prepare a file with `SoundFont.preparing(for:configuration:maximumSampleBytes:)`. Explicit XG drum Note Off enables need 0.12 or later to restore.

**Added in 0.11.0.** The [SC-88Pro insert](MIDI.md#gs-の挿入エフェクト) now covers all 64 program numbers. GS and XG pitch effects use waveform alignment. Some missing XG effects can use GS patches. The SF2 modulation envelope has a curved attack. These changes can affect timbre, level and previously silent notes.

**Added in 0.10.0.** Two XG insertions, Variation, system reverb and chorus, live controller routing, and faster interpolation near short SF2 loops. Songs that select these effects may sound different and their peak levels may change.

**Added in 0.9.0.** Timestamped live SysEx, Core MIDI SysEx7, XGlite and VL-XG program selection, GS and XG equalizers, SC-88Pro Gate Reverb and selected XG bulk messages. Run `neiro check-gm` to check bank coverage and `neiro verify-live` to compare live and file rendering.

</details>

**Upgrading.** Set deployment targets to macOS 15 or iOS 18 or later, as in 0.8.0. Existing snapshots are readable. Some new settings need version 2 snapshots that older libraries cannot read. When upgrading from 0.8 or earlier, update exhaustive switches over MIDI profiles and tone kinds. C hosts can link the `NeiroCore` product through SwiftPM or embed the XCFramework. Use an optimized Release build for live playback.

**Level change in 0.7.0.** SoundFont generator 48 now attenuates by 2 dB per 50 stored units across playback, live input and offline rendering. Earlier releases applied 5 dB. This brings preset balance closer to [Sound Blaster recordings](https://github.com/mrbumpy409/SoundFont-Spec-Test#test-11-attenuation-amount). This scaling applies only to the stored generator value. It leaves attenuation from velocity, CC7, CC11 and custom modulators in centibels. Some instruments can sound louder, so check peak levels after mixing. See the [measurements](Host.md#sf2-の初期減衰).

## Try the iOS example

Link the Swift library below, add [SoundFontPlayerView.swift](../Examples/iOS/SoundFontPlayerView.swift) to an iPhone or iPad SwiftUI app, and use `WindowGroup { SoundFontPlayerView() }`. Select a bank and a song in Files. The view saves the bank reference in local app storage. It reads both files off the main actor.

The host controls the audio session category, activation and background behavior. The player stops on an interruption or media service loss. Decide when to start a new playback request in your app. See Apple's [audio interruption guide](https://developer.apple.com/documentation/avfaudio/handling-audio-interruptions). For continuous transport across interruptions, keep a `MIDIRenderer` and manage the playback queue in your app.

## Try the Mac player

Use macOS 15 or later, Swift 6.2 or later and Xcode.

```sh
git clone https://github.com/shunnag/NeiroKit.git
cd NeiroKit
Scripts/build-player.sh
open .build/NeiroPlayer.app
```

1. Press ⇧⌘O to add one or more SF2 files. Click a bank in the sidebar.
2. Search presets by name, bank or program. Double-click a preset to audition it.
3. Open MIDI settings with the sliders button to choose a starting profile or change individual assignments. Click 試聴 to preview a destination and 適用 to apply the settings.
4. Press ⌘O to load a MIDI file, then Space to play or pause. The song's program changes control instrument selection during playback.

NeiroPlayer stores local file bookmarks, the selected bank ID and per-bank MIDI settings. Switching banks stops playback. Removing a bank from the list discards its settings and leaves the original file in place. To replace a bank on disk, export any settings you need as JSON, stop playback and remove the bank from the list first.

The command-line tool can inspect presets, synthesize a test chord without speakers, play a song, or export 48 kHz stereo PCM WAV. The exporter checks for an existing destination before rendering. Including the tail, the WAV file takes `44 + 4 * renderer.totalFrames` bytes, about 11 MiB per minute at 48 kHz.

```sh
swift run -c release neiro inspect /path/to/bank.sf2
swift run -c release neiro check-gm /path/to/bank.sf2
swift run -c release neiro probe /path/to/bank.sf2
swift run -c release neiro resolve /path/to/bank.sf2 0 64 33 --profile xg
swift run -c release neiro resolve /path/to/bank.sf2 64 0 33 --profile xg
swift run -c release neiro verify-live /path/to/bank.sf2 /path/to/song.mid --profile xg --polyphony 64 --measure 64
swift run -c release neiro play /path/to/bank.sf2 /path/to/song.mid
swift run -c release neiro render /path/to/bank.sf2 /path/to/song.mid /path/to/new.wav
```

`verify-live` compares the raw stereo Float32 output of the file renderer with the prepared live instrument receiving timestamped messages. It defaults to 48 kHz and varying block lengths, with up to 512 MiB for decoded PCM. Use `--polyphony` on `verify-live`, `play` or `render` to limit the number of SF2 layers to 1–1,024 (default 256). Use 64 to check the default `LiveInstrument` voice count. It supports complete channel voice and SysEx events. The comparison stops at End of Track, before the player's extra note releases and tail. Look for `diff=0` and `overruns=0`. A zero peak indicates silence. This check neither opens an audio device nor saves audio.

Use `--measure 64 --trials 5` to repeat the timed passes (1–1,000 trials). The
variable-block comparison runs once. Each trial shares the prepared samples,
creates fresh instruments, checks the fixed-block hash and prints one timing
line. To alternate between two builds, run each with `--trials stdin`. Read
the validation line first. Send a single LF byte to one process and read one
result line. Repeat with the other process. Waiting for input is outside the
timed section. Close standard input to finish.

Add `--rate 96000 --measure 64` to `verify-live` to repeat a song at a fixed block size. The sample rate accepts 8,000–384,000 Hz. After comparing variable blocks, two fresh performances measure timestamped input and rendering with 1–4,096 frames per call. The first checks the output hash outside the timed section. It reports wall time in microseconds (`p50Us`, `p99Us`, `maxUs`), the first frame of the slowest block (`worstFrame`) and the count over the nominal block duration (`late`). The final partial block uses the same budget. The second measures mean thread CPU time (`cpuUs`) and percent of one core over the duration (`corePercent`) without taking per-block timestamps. This offline measurement excludes setup, device scheduling and acoustic latency.

Add `--trace-cpu` to sample thread time immediately outside each wall-time interval in the first timing pass. `worstCpuUs` reports CPU time for the longest wall interval. `lateBoth` counts blocks over budget on both clocks. `maxLateCpuUs` is the highest CPU cost among late blocks, or zero when none ran late. Clock sampling adds overhead. Compare traced runs separately. The second pass for mean CPU time stays unchanged.

### Compare two builds with a song

Build the CLI in each checkout with `swift build -c release --product neiro`.
Use the `neiro` executable in the directory returned by
`swift build -c release --show-bin-path`. Run the [comparison](../Benchmarks/CompareSong.swift)
from a checkout containing this script. Both executables must support `verify-live --trials stdin`.

```sh
swift Benchmarks/CompareSong.swift /path/to/old/neiro /path/to/new/neiro \
    "/path/to/bank.sf2" "/path/to/song.mid" --profile xg --rate 48000 --measure 64 --pairs 4
```

Both processes hold a prepared bank in memory. The script checks that the PCM hashes, frame and event counts match before comparing timings. It runs one process at a time and alternates which starts each pair. Defaults are 48 kHz, 64 frames and 4 pairs. Use `--pairs` for 1–1,000 pairs. No audio device or MIDI port is opened.

The final line gives the median per-block CPU cost and the median p99 elapsed time across runs in microseconds. `cpuChangePercent` is the median of the paired changes. Negative values mean lower CPU time. `oldLate` and `newLate` count all blocks over the time budget. These offline results exclude device latency.

## Add the package

Add this dependency to your Swift package.

```swift
.package(url: "https://github.com/shunnag/NeiroKit.git", from: "0.57.0")
```

Choose a product in your target's dependencies.

| Target | Product |
| --- | --- |
| Swift | `.product(name: "NeiroKit", package: "NeiroKit")` |
| C or C++ | `.product(name: "NeiroCore", package: "NeiroKit")` |
| Swift test target | `.product(name: "NeiroTestSupport", package: "NeiroKit")` |

All three library products support macOS and iOS with Swift 6.2+. The desktop player and CLI are Mac applications. For a dynamic framework, run `Scripts/build-xcframework.sh` and add `.build/NeiroKit.xcframework` to the app target with **Embed & Sign**. It contains macOS (arm64 and x86_64), iOS (arm64) and iOS Simulator (arm64 and x86_64) variants. Use `import NeiroKit` in Swift or `#include <NeiroKit/NeiroCore.h>` in C. Link only one copy of the library.

For tests, `import NeiroTestSupport` and call `TestSoundFont.data()` or `try TestSoundFont.write(to: url)`. On a Mac you can also run `swift run -c release neiro make-test-bank /path/to/new.sf2`. Both generate the same small bank of sine waves. At note 69, bank 0 programs 0 and 1 play 440 Hz and 880 Hz. Bank 128 program 0 plays 440 Hz. The generator requires a new destination and is separate from the playback libraries and XCFramework.

To verify bank replacement with `neiro_bank_name`, give two banks distinct names using `TestSoundFont.data(name: "Bank A")`, `try TestSoundFont.write(to: url, name: "Bank B")` or the CLI option `--name "Bank B"`. The default is `Neiro Sine`. The [SF2 INAM field](https://www.polyphone.io/doc/files/sf_specifications_v2.04.pdf#page=17) holds up to 255 printable ASCII bytes plus one or two NULs for even length. The generator escapes other scalars as `\u{...}`, stops before exceeding the byte limit, removes trailing spaces and uses the default for an empty result.

Both library products include the engine’s [privacy manifest](../Sources/NeiroEngine/PrivacyInfo.xcprivacy) as a SwiftPM resource. Each XCFramework slice contains the same manifest. The SF2 loader uses `fstat` to check file type and size for user-selected files and files in the app container. The libraries send no audio or file metadata off device. If you package the libraries yourself, check [Apple’s placement guide](https://developer.apple.com/documentation/bundleresources/adding-a-privacy-manifest-to-your-app-or-third-party-sdk).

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

File synthesis and queue refills run independently of UI updates. The player [refills after rendering](https://developer.apple.com/documentation/avfaudio/avaudioplayernodecompletioncallbacktype/datarendered) so that downstream latency on routes such as Bluetooth cannot delay the next refill. Only the last buffer waits for [device playback to finish](https://developer.apple.com/documentation/avfaudio/avaudioplayernodecompletioncallbacktype/dataplayedback). The display position (`currentTime`) estimates audible progress using the output presentation latency. Live instruments use their own render path.

To keep a bank available across launches, create a `SoundFontReference` from the file URL the user selects. Save the Codable reference in local settings. Restore it into a variable, call `try entry.open()`, then save it again if it changed. On iOS pass the picker URL directly to `SoundFontReference(url:)`. Ask the user to reselect the file if access has been revoked. On sandboxed macOS pass `securityScoped: true` and configure [file and bookmark access](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox).

The default `SoundFont(url:)` maps the source file read-only until the last user releases it. For small files that the provider may replace, use `try SoundFont(url: url, storage: .copy)` or `try entry.open(storage: .copy)`. This reads the entire bank into memory and releases file access after loading. Consider the device's memory budget before choosing this option.

### Check PCM size

On a loading thread, call `try font.requiredSampleBytes(for: addresses)` or `neiro_bank_required_sample_bytes` before preparing a selection. The result counts each shared range once, including partial overlaps. For file playback, get the selection from `requiredPresets(for:configuration:)` after applying any imports. The C query returns zero on error.

The query uses temporary metadata and reserves no PCM. Allow room for banks already in memory, metadata and synth working space. Preparation can still fail, so handle errors and pass an explicit `maximumSampleBytes` to enforce the host budget. Swift defaults to 64 MiB. The keyboard example allows up to 128 MiB for a single preset and reports oversized selections before changing the output settings.

### Delayed layers

[SF2 generator 33](https://www.synthfont.com/sfspec24.pdf#page=34) delays the volume attack. Since 0.54.0, NeiroKit advances the sample position, pitch and loop while a layer waits for that attack. A short one-shot can finish before its volume rises.

NeiroKit preserves the shared default lead-in of 1/1,024 second to retain short transients. An immediate layer in the same strike sets the common start to zero. At 48 kHz, two layers with delays of 47 and 480 frames are 433 frames apart. The second sample has already advanced through those 433 frames when it becomes audible. Enabling `trimDefaultDelay` moves both attacks 47 frames earlier and retains that interval.

### Resume after an output change

Keep the player in a view model and set the option before starting the song.

```swift
player.pausesOnOutputChange = true
try await player.play(song, soundFont: bank)
```

When the output changes, `play` stays suspended. A paused player with `isWaitingForOutput == true` has released its old graph. Call `resume()` when the user chooses to continue. Stopping, cancelling the task or starting another song ends the wait.

The player handles [engine configuration changes](https://developer.apple.com/documentation/foundation/nsnotification/name-swift.struct/avaudioengineconfigurationchange), a change of the Mac’s default output, and [device removal on iOS](https://developer.apple.com/documentation/avfaudio/responding-to-audio-route-changes). Sound may already be playing on the new route before notification. iOS session interruptions and media service loss still end playback.

The player keeps the synthesis and effect state, up to two seconds of audio for device latency, and up to about 0.43 seconds for scheduling and clock checks. It estimates the last presented frame from render completions and the output latency. You may hear a brief repeat. The option defaults to `false`, so existing clients still receive an error if a change stops the engine. The player leaves the system route and buffer size unchanged.

### Pitch bend range

For RPN 0, 0, an unspecified receiver and GM1 use CC6 in semitones and CC38 in cents, up to 99 cents. After a GS or XG reset, the receiving module uses whole semitones. This also applies to a MIDI 2.0 Registered Controller after translation. The low byte still works for fine tuning and can independently drive an assignable part control.

- GS accepts 0–24 semitones for pitch bend and −24 to +24 semitones for coarse tuning. NeiroKit keeps the previous setting on out-of-range CC6 values. This edge case is unverified on hardware.
- XG follows the [XG specification](https://jp.yamaha.com/files/download/other_assets/1/321741/spec.pdf#page=14) for bend ranges through 127 semitones. Individual instruments can have lower limits. Both XGlite profiles follow XG here because their receiver charts list RPN support without specifying fractional values.
- To select a one-octave bend on channel 1, send `B0 65 00 64 00 06 0C 26 00` in hex. Send `B0 65 7F 64 7F` to deselect the parameter. The result also depends on the SoundFont's pitch modulators and any separate downward bend range in VL mode. Previous snapshots keep their stored settings until the next bend range edit.

#### Fine tuning

RPN 0, 1 uses [14-bit tuning](https://midi.org/midi-1-0-control-change-messages) at 100/8192 cent per step. CC6 set to 96 and CC38 set to 0 raise the pitch by 50 cents. Sending the same LSB twice leaves the pitch unchanged. After an NRPN edit, send both RPN selectors again. As in the [MU100 MIDI data format](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=32), CC121 centers the pitch wheel and clears the selection while retaining the bend range and tuning.

### Part tuning in hertz

GS [Pitch Offset Fine](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=199) and XG [Detune](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=45) use steps of 0.1 Hz. For melodic notes the reference frequency includes master and part transposition, scale tuning, and coarse and fine tuning from RPNs. For example, if you transpose a 440 Hz note up an octave and add 1 Hz, a sine preset at concert pitch plays at 881 Hz. Sample tuning, pitch bend and modulation can affect the final pitch. Drum keys keep their original reference. See the [messages for part 1](MIDI.md#gs-と-xg-の音程を-hz-単位でずらす).

### Combine SoundFonts

Choose a base SF2 in the Mac app. Open **音色の組み合わせ** in the toolbar and select another file from the library. Check each preset to add or replace, or use **番号で選択** for a list like `0:0,0:4`. Press **適用** to save. Uncheck it to restore the original. The app remembers the selection locally for each base file. If a source disappears, the player uses the original bank and lets you retry or update the selection. Exported MIDI settings omit the file references and preset imports.

```swift
func useAlternatePiano(_ base: SoundFont, from other: SoundFont) throws -> SoundFont {
    try base.importing([.init(bank: 0, program: 0)], from: other)
}
```

The new bank keeps the base alive and copies only the requested presets from the other bank. Same-numbered presets are replaced. GS and XG substitutions can change as the loader infers the layout again. Both files stay untouched. In the CLI, use e.g. `neiro verify-live base.sf2 song.mid --import other.sf2 0:0,0:4`. Repeat the flag to select presets from a third bank. Later selections take priority.

Call `importing` on a loading thread before choosing a live subset. The default Swift limit of 64 MiB covers all retained decoded PCM, including earlier imports. Check `decodedSampleBytes` for the total and use `preparing` to compact a subset. A zero `preparedSampleBytes` means the bank still needs its original SF2 pool. The corresponding C calls are `neiro_bank_import_presets`, `neiro_bank_decoded_bytes` and `neiro_bank_prepare`.

## Live performance

Use `LiveInstrument` for keyboards or other interactive MIDI input on both macOS and iOS. The host owns the engine, session and device selection. For an example with MIDI device discovery, hot unplugging and an on-screen keyboard, see [Examples/Live](../Examples/Live/). Add these Swift files to the iOS example and define `NEIRO_LIVE_EXAMPLE` in the app target to enable the performance sheet. On the Mac, select a preset and click **演奏**.

```swift
import AVFAudio
import CoreMIDI
import NeiroKit

func prepare(_ font: SoundFont, sampleRate: Double) throws -> LiveInstrument {
    try LiveInstrument(soundFont: font, preset: .init(bank: 0, program: 0),
                       sampleRate: sampleRate, trimDefaultDelay: true)
}

func attach(_ live: LiveInstrument, to engine: AVAudioEngine) throws {
    let node = live.makeSourceNode(limiting: true)
    engine.attach(node)
    engine.connect(node, to: engine.mainMixerNode, format: live.audioFormat)
    engine.prepare()
    try engine.start()
}
```

Activate the host's audio session before checking the output rate. Use the actual rate from `engine.outputNode.outputFormat(forBus: 0).sampleRate`. Prepare the preset off the audio and UI threads, then attach it. Keep the engine and instrument alive. On a route change or an interruption, stop the graph and check the new format before restarting. The sample checks that the engine is still running after registering for configuration changes. Check the output and volume before resuming. On macOS, the [keyboard](../Examples/Live/OutputBuffer.swift) restores a shorter buffer setting to its original size only if the device is available and its UID and requested frame count still match. It drops invalid device handles so that disconnecting an output cannot block subsequent starts.

- Send complete MIDI 1.0 channel voice messages with `live.send(0x90, 60, 106)` and `live.send(0x80, 60)`. Pass a Core MIDI host timestamp in `at:` to schedule an event. Zero requests the next input check. Late events move to the first unwritten frame, and future events use the nearest sample offset. Timestamps are host ticks.
- Use `try live.makeMIDIInputPort(client: client)` to create an input on your Core MIDI client. Use `MIDIPortConnectSource` to connect a selected endpoint. Disconnect the source, dispose the port and call `live.panic()` on teardown. Share the client across windows and keep it for the lifetime of the app. [Disposing the last client](https://developer.apple.com/documentation/coremidi/midiclientdispose%28_%3A%29) can stop the MIDI server and prevent reconnection. If you already receive MIDI 1.0 packets, forward the borrowed list with `live.receive(events)`. A group filter can select one UMP group from 0 through 15. The return value counts accepted channel messages, Active Sensing and SysEx7 packets. Completion takes effect at the final packet's timestamp. Groups and ports have independent assembly buffers.
- Active Sensing starts separately on each port upon receiving FE. Forward every FE with `live.send(0xfe, 0, port: .a, at: hostTime)` or use Core MIDI. After 300 ms of audio without traffic (420 ms in GS), the receiver stops that port's notes, resets its controllers and discards incomplete input. It preserves programs and waits for the next FE to rearm. F8 and FA–FC renew the link. All UMP groups routed to one port share a timer. Audio frames and silent advances drive the timeout. Snapshots omit it.
- For instruments with program changes enabled, send one framed message with `live.sendSystemExclusive(bytes, port: .a, at: time)` or `neiro_live_send_sysex`. Include F0 and F7 around 1–2,048 seven-bit bytes. Each six payload bytes use one queue slot, up to 342. The synth ignores unsupported device data such as VL70-m physical modeling parameters. The call reserves all required slots together and copies the data before returning. Use preallocated buffers in realtime callbacks. Fixed presets reject SysEx.
- Multiple threads can submit events. Use one output consumer per instrument. Hosts providing their own buffers can call `live.render(left:right:at:)` with the first frame's output time. Zero drains pending events without applying their timestamps. The input and pending queues hold 1,024 events each. An overflow increments `overruns` and triggers a reset to avoid stuck notes. A panic resets controllers, programs, notes, pending events and tails on the next nonempty render.
- The initializer above fixes the selected preset on all channels and ignores program changes. To switch programs, call `font.preparing(_:maximumSampleBytes:)` with all required presets and pass the resulting bank to `LiveInstrument(prepared:sampleRate:)`. Prepare the resolved destinations reported by `Synthesizer.selection(channel:)`. A subset retains the original GS/XG layout hints, including when a second subset is made. Only the selected presets are playable. The default 64 MiB allowance covers shared decoded PCM. Metadata, voice state and effects require additional memory.
- The default is to preserve SF2 timing. `trimDefaultDelay: true` skips the common envelope delay if the earliest layer starts at the normal SF2 minimum of 1/1,024 s. It retains relative layer offsets, attacks and any actual silence in the PCM. `limiting: true` uses a linked stereo limiter with no lookahead. Raw float output may exceed ±1.

`lastRenderFrameCount` shows the most recent render size. Try 128 or 64 frames when the route supports them. A 64-frame block lasts 1.33 ms at 48 kHz. The total input-to-output time also depends on event delivery, callback timing, the attack and the output device. The library never changes the system output settings.

When the MIDI file is known, call `font.preparing(for: file, configuration: config, maximumSampleBytes: limit)` on a loading thread. The scan covers initial patches, manual destinations, Program Change, SysEx, and per-note substitutions across both ports. To add sounds for live input, extend `font.requiredPresets(for: file, configuration: config)` before preparing the bank. C hosts can use `neiro_synth_scan_presets` with a separate analysis synth. Send the actual performance events to the live instrument with the same configuration.

During setup the engine decodes selected samples, builds filter tables and allocates the voice pool. The live callbacks then use fixed storage and atomic queues. Run `Scripts/check-realtime.sh` to inspect optimized LLVM IR for each supported slice. The check follows direct calls from the audio and MIDI callbacks and rejects unexpected external calls, indirect calls and Swift runtime operations such as reference counting. It cannot predict OS scheduling or the cost of a host's own callbacks.

### Receiving input during a render

A device might request 512 frames at a time. If another key arrives while the previous chord is still being synthesized, the instrument can include it in the rest of that buffer. Enable this after preparing the instrument.

```swift
live.refreshesInputDuringRender = true
```

The default is `false`. The bundled keyboard opts in. A C host can call `neiro_live_set_input_refresh(live, 1)` and read the setting with `neiro_live_input_refresh(live)`. Each render samples the setting on entry.

- For requests longer than 64 frames, the consumer checks for new input at synthesis boundaries. These normally occur every 64 frames while audio is playing and at scheduled events. Silent intervals may be filled in one step. Shorter requests and requests for exactly 64 frames still take a single input snapshot.
- Immediate and late events can start on the first unwritten frame. Future timestamps stay relative to the original request. Earlier PCM is never rewritten. For example, accepting an immediate note 128 frames into a 512-frame request can save 384 frames, or 4 ms at 96 kHz, compared with waiting until the next request. Device settings stay unchanged. Sample attacks and output latency still apply.
- The renderer never waits for a sender. It consumes at most 1,024 input slots per request, including any slots used by SysEx. If the new range exceeds the remaining budget, that range waits until the next request. Use one channel batch or one packet for simultaneous strikes. Separate sends may land on opposite sides of a check.

After `Scripts/build-xcframework.sh`, run `Scripts/benchmark-refresh.sh --trials 300` on macOS. It uses a generated sine by default. Supply `--bank file.sf2` for a sustained preset at bank 0, program 0. The test races a sender against a 512-frame render at 96 kHz and checks three complete stereo blocks against 25 scheduled controls. It stops on ambiguous or unmatched output. It never opens an audio device.

`first` counts changes at the earliest requested frame, 0 for immediate or late input and 192 for scheduled input. `middle` counts changes later in the same request and `next` counts those at the start of the next request. The sender deliberately targets the start of rendering. Thread scheduling affects the counts. Use this test to check frame placement. Measuring end-to-end latency requires a separate device test.

### Sending a chord from an app

For an app that generates MIDI 1.0 bytes, submit a change of chord in one call. This example moves from C major to D minor on channel 1 of port B. Pass a host timestamp or use zero to play at the next opportunity.

```swift
func changeChord(_ live: LiveInstrument, at time: MIDITimeStamp = 0) -> Bool {
    let change: [UInt8] = [
        0x80, 60, 0,  0x80, 64, 0,  0x80, 67, 0,
        0x90, 62, 96, 0x90, 65, 96, 0x90, 69, 96
    ]
    return live.sendChannelMessages(change, port: .b, at: time)
}
```

The renderer handles every message in order on the same frame. A concurrent render can defer the entire group to the next callback. There is no extra scheduling delay or output buffer. Separate calls remain independent. For Core MIDI, [pass the original list](#keeping-a-chord-in-one-packet).

Send 1 to 1,024 complete channel voice messages on one port. Include a status byte from `0x80` to `0xEF` and two seven-bit data bytes for each message. Program Change and Channel Pressure take just one data byte. Empty, oversized, truncated or invalid input, including running status or system messages, returns `false` without sending anything. If a valid batch does not fit in the queue, the call returns `false`, increments `overruns` once and triggers a panic. Monitor `overruns` as well. Future events can fill the scheduler after a successful submission.

Use the array form in app controls. In realtime code, pass a prepared `UnsafeBufferPointer<UInt8>` or call `neiro_live_send_channels` in C with a byte count. The buffer only needs to remain valid for the call.

The [on-screen keyboard](../Examples/Live/Keys.swift) marks keys with no sample at velocity 106. If every visible key lacks a sample, a button offers a playable range when available. This leaves incoming MIDI and SF2 mappings unchanged. When several fingers move together on iOS, a key that stays covered keeps sounding.

Run `swift run --package-path Benchmarks/UMP -c release ump --channel-boundary 10000` to race individual calls and batches against rendering. Only a split batch or an unknown waveform fails the test. After building the XCFramework, use `Scripts/benchmark-batches.sh --trials 4000` with an optional `--bank file.sf2` to [measure both paths](../Benchmarks/ChannelTiming.swift) in microseconds at 96 kHz. The benchmark compares onset frames and stereo hashes over the first 64 frames.

### Keeping a chord in one packet

Pass the original event list to the live instrument. Starting with 0.32.0, one `MIDIEventPacket` of up to 1,024 channel voice messages can reach the renderer as a unit. The selected messages must all be supported, use the list's protocol and fit in the input queue. The receiver preserves their order, including program changes and pedals. The renderer can defer the entire packet to its next callback without waiting for the sender. Sample attacks and preset delays still apply.

Separate packets stay independent, even at equal timestamps. Packets with SysEx7 or system messages, unsupported selected messages and packets that do not fit use the existing per-message handling. Check `live.overruns` for queue overflow.

Run `swift run --package-path Benchmarks/UMP -c release ump --boundary 10000` on a Mac. The [test](../Benchmarks/UMP/Sources/ump/Boundary.swift) races delivery against rendering at 96 kHz, using two consecutive 64-frame blocks of stereo samples to identify any prefix that arrived early. A split chord causes a nonzero exit status. Both blocks are valid destinations for an entire chord. This stress test deliberately concentrates on the boundary. It cannot estimate the frequency of splits during normal playing.

### Receiving MIDI 2.0 input

Call `live.receiveTranslatingMIDI2(events, port: .a, group: 0)` from a Core MIDI receive block to play group 0 on port A. Omit `group:` for all groups. This method accepts either protocol and borrows the list for the duration of the call. It preserves the original packet timestamps. See the [Swift connection example](Live.md#midi-20-の入力を変換する). Use one input path per source. The existing `makeMIDIInputPort` and `receive` methods continue to use MIDI 1.0.

The engine translates supported messages to MIDI 1.0 precision following [M2-104-UM v1.1.1, Appendix D.2](https://amei.or.jp/midistandardcommittee/MIDI2.0/MIDI2.0-DOCS/M2-104-UM_v1-1-1_UMP_and_MIDI_2-0_Protocol_Specification.pdf#page=98). Velocity, pressure and ordinary CCs use the top 7 bits. A Note On always has velocity 1 or greater. Channel pitch bend and absolute RPN and NRPN values use the top 14 bits. Use a banked Program Change or a parameter message to send the bank or parameter fields. Direct MIDI 2.0 CCs 0, 6, 32, 38 and 98–101 are ignored.

A banked program or an absolute RPN or NRPN uses one queue slot. The renderer applies all of its changes together at the scheduled frame. The return value counts accepted input channel messages, Active Sensing and SysEx7 packets. Note attributes, per-note bend and controllers, relative parameter messages and SysEx8 are ignored. SysEx7 assembly continues across groupless UMP Stream packets.

### Benchmarks

Use `Scripts/benchmark.sh --suite --compare --all-presets --seconds 1 --notes 32` to run the CI comparison locally. Each engine is built once. CI requires identical input counts, reported onsets and PCM hashes on the generated sine bank. The suite checks VL chords, key returns, breath control and simultaneous gestures across 32 parts. Without an external bank, it also tests an exclusive hi-hat group for block sizes from 16 to 256 frames. Mapped and prepared output must also match on the current build. See [the first-block measurements](Live.md#0110-と-0120-の比較) for an earlier comparison on an M4 Max.

See [measurements by version](Measurements.md) for the 99th percentile from enqueueing MIDI to finishing the first audio block, CPU time over full songs, and counts of missed block deadlines on an M4 Max.

To check CPU cost without changing the output buffer, run the same timestamped performance through two builds on a Mac. In 0.50.0, `--compare` defaults to the local Git tag `0.50.0` for both your SoundFont and the generated sine bank. Omit the comparison flag to test the current build alone. Omit `--bank` to generate the test bank.

```sh
Scripts/benchmark.sh --live-cpu --compare-timing --frames 64 --seconds 8 --bank "/path/to/bank.sf2"
```

The test covers idle, a single key, chords with sustain, continuous controllers, effects and a 64-key chord at 48 and 96 kHz. Both builds use the same preset, voice limit, buffer size and delay trimming. A change to the first audible frame fails the comparison. Use `--compare` to require identical PCM as well. The first pass records elapsed block times and the second measures the rendering thread's CPU time. `cpu_us` is mean CPU time per block, and `core_pct` is the corresponding percentage of one core at the chosen sample rate. These include MIDI submission and synthesis. They exclude audio drivers, the source node and its limiter. The library adds no lookahead or extra buffer for these optimizations.

Use `--compare-timing` to compare workloads and available onset frames against the same revision while counting changed PCM hashes. Mapped and prepared output must still match within the current build. The corrected SF2 2.01 filter and explicit pan response can change PCM and sometimes move the threshold crossing. An onset mismatch fails either comparison.

To isolate optimizations, add `--against COMMIT` to either mode. Use a trusted local commit ID (7–40 hexadecimal digits) with the same audio behavior. The script builds and runs code from the selected revision. For 0.15.0, use `Scripts/benchmark.sh --mixer-cpu --compare-timing --against dee3ea802f80 --bank /path/to/bank.sf2` to check the mixer changes against the [corrected engine](https://github.com/shunnag/NeiroKit/commit/dee3ea802f8079e35d7f5c2c40acc968ceb33219).

Run `Scripts/benchmark.sh --note-on --compare-timing --frames 64 --notes 500 --bank /path/to/bank.sf2` to time [the first callback after a key press](../Benchmarks/Attacks.swift). Single notes and 8- and 32-key chords start from silence. Two more cases add eight notes over 64 held or released keys. The callback times exclude preparation and MIDI enqueue. `send_render_p99_us` includes enqueue. The times include scheduling stalls. The onset is `-1` for the two cases with existing notes. This command checks the onset frames against 0.36.0 and reports any changes in first-block PCM hashes. It runs without device I/O.

Use `Scripts/benchmark.sh --note-off --compare-timing --frames 64 --notes 500 --bank /path/to/bank.sf2` to measure [key releases](../Benchmarks/Attacks.swift). One or four parts first hold keys 36 through 99, with 64 or 256 available voices. The timed callback releases one key, eight keys or all 64 keys on the last part. Two further cases release all 64 with sustain held or send Note Off to an idle channel. Each runs at 48 and 96 kHz. The benchmark checks the block's PCM including release tails. All onset values are `-1`. Envelope duration and pedal state determine when the sound ends.

A key index takes 1 KiB per 64 voice slots. Note Off filters the matches by part and releases all gated layers of the oldest held strike. On Apple silicon the renderer can filter two adjacent voices together at fixed pitch. Both filters may be constant, or their cutoffs may follow envelopes at the same control ticks. This works with prepared samples and with 16-bit and 24-bit samples read directly from a file. Events, envelope boundaries and loop edges still use the individual paths. The mixer receives voices in the original order. The renderer never waits for a second note.

Run `Scripts/benchmark.sh --vl-keys --compare-timing --bank /path/to/bank.sf2` separately to test [VL polyphony and key return](#vl-polyphony-and-mono-key-return). Each case selects the same prepared piano through MSB 97. Compare `vl-free`, `vl-one` and `vl-eight` for an eight-key chord over eight held notes. In mono mode `vl-recall` releases the upper key and `vl-replay` explicitly strikes the lower one again. `vl-slide` enables portamento and `vl-run` releases eight keys in reverse order. Only `vl-single` begins in silence and reports an onset.

Use `Scripts/benchmark.sh --reset --compare-timing --bank /path/to/bank.sf2` to include the reset in the first attack callback. The driver plays an eight-key chord with both effects sends, then submits a panic, GM System On, GS Reset (SC-55 and SC-88Pro) or XG System On (XG and XGlite) immediately followed by one or eight new keys. Four additional `xg-edited` cases change the level, Note Off, EQ and high-pass settings for two keys in each of the four drum setups before timing. The suite checks both onset and the first block's PCM hash in all 28 cases at 48 and 96 kHz.

To test the [voice allocation policy](MIDI.md#同時発音数と予約), run `Scripts/benchmark.sh --saturation --compare-timing --frames 64 --notes 500 --bank /path/to/bank.sf2`. The XG and original SC-55 workloads time eight more notes on part 1 after 64 held or released keys. `spread` distributes the first 64 across 15 melodic parts. `protected` starts one note on each of the other 14 melodic parts before 50 on part 1. Each SF2 layer occupies one slot. The test checks the workloads against 0.36.0 and reports changed hashes. The onset field is always `-1`. Both `--saturation --compare` and `--suite --compare` check the hashes against 0.36.0.

At limits of 128 voices or more, the third replacement before the next render saves one candidate per group of 16 voices and one per group of eight candidates. Both levels break ties by slot order. Later replacements can skip groups whose choices still apply. The default 64-voice live instrument and the first two replacements still use a full scan.

On Apple Silicon, two voices at the same sample position, step and filter band can share interpolation weights. If they read the same prepared PCM, they can also share the interpolated sample. Each voice retains its own gain, envelope and filter history. In 0.35.0 this path also covers 16-frame blocks during the last control period of a filter envelope.

To check the difference under load, run `Scripts/benchmark-replacements.sh --compare --rounds 6 "/path/to/bank.sf2" 96000 16 160 trace 1024 1,32 held,tails,mixed`. Repeat with 32 and 64 frames. Choose an even number of rounds from 2 to 20. Each round reverses the order of the two builds. The first CSV column identifies the round. Match each workload within a round to compare CPU time, p99 and missed deadlines. The script requires matching events and PCM hashes across all runs. It measures the time to submit and render a block. Output hardware adds latency.

**Short spans between MIDI events.** A MIDI event 12 frames into a 512-frame output buffer splits the work. NeiroKit renders those 12 frames first. On Apple Silicon, two voices with stable pitch and filter settings can run together even for a one-frame span. If either voice needs to wrap a loop or cross an envelope boundary, it can still run on its own. When no samples are being cached or reused, NeiroKit can interpolate two frames before filtering them in order. Both frames belong to the current span. Each voice advances its sample position one frame at a time.

To measure the short spans offline, run `Scripts/benchmark.sh --xg-cpu --bank "$SF2" --frames 12 --seconds 2 --compare`. This setting affects only the test. It leaves the audio device alone.

#### Starting a chord

On macOS, run this from a trusted checkout with a local `0.56.0` tag. A single build needs only the SF2 argument.

```sh
Scripts/benchmark-burst.sh "/path/to/bank.sf2"
Scripts/benchmark-burst.sh --compare --rounds 4 "/path/to/bank.sf2" 48000 64 180 single 1,8,64,256 gm,gm2,gs,xg,varied
```

The [driver](../Benchmarks/Burst.swift) prepares bank 0 program 0 up to 256 MiB, enables the default delay trim and queues a chord on up to eight melodic parts. The synth has 1,024 voice slots. Each SF2 layer can occupy one slot. The `gs` case uses SC-88Pro. The `varied` case uses GM2 with different brightness settings and wheel modulation on the first playing part. Replace `single` with `batch` to enqueue the chord in one call.

After 16 warm-up trials, each `start` row measures the block that consumes the new events. The `next` row measures the following block. Both show thread CPU time and elapsed time in microseconds. The two clocks include slightly different measurement overhead. A `late` count uses one block as the budget. Sender time, the control block that silences the previous notes, analysis and physical output latency are outside the measurement.

Each pair shares the first trial’s zero-based `onset` (first absolute sample of at least 10⁻⁷ on either channel) and a single hash of both blocks across all measured trials. Slow attacks may need larger blocks. The script requires matching inputs, onset and hashes for every run, alternating which build runs first. Use `--compare-with REV` in place of `--compare` for a trusted compatible revision.

#### Adding notes at full polyphony

To time new notes at full polyphony, run `Scripts/benchmark-replacements.sh --compare /path/to/bank.sf2 96000 64 500 trace 64,256,1024 1,8,32 held,tails,xg,gs,mixed` on a Mac. The [driver](../Benchmarks/Replacement.swift) checks the number of active layers on the immediate host and repeats the MIDI sequence with queued input. It requires a repeatable control chord and checks that the additional notes change its output. `p99` covers sending through the end of the first render in microseconds. Use `wall` for elapsed time alone or `trace` to sample thread CPU time as well. The script links the same driver against both engines and compares PCM hashes against the local tag `0.50.0` within each input mode. See [the full list of cases](Live.md#上限で和音を追加したとき).

For layered parts, compare `layered,detuned,staggered` as the last argument. All three cases use the same prepared piano and different volume, pan and brightness settings on each part. They start at the same pitch and time, with independent pitch bends, or in three groups a block apart, respectively. Compare `cpuMean`, `p99`, `late` and `lateCPU` for matching workloads. The benefit depends on how often the same samples occur at the same playback position and speed.

On Apple Silicon a prepared instrument with at least 192 voice slots reserves about 83.5 KiB at setup for block-local sample reuse. Two additional 64-bit masks guide how to store each pair. The masks cannot validate samples. Each block checks the current sample positions and filter states again. The default 64-voice instrument needs none of this storage. MIDI timing and output buffering are unchanged.

Reuse is limited to synthesis spans of at least 32 frames, when the two occupied slot ranges span at least 192 positions in total. Each lane of a voice pair must match its PCM, position, step and resampling filter. With fixed pitch and a steady filter, NeiroKit also checks the filter coefficients and history. Matching output can then be reused before individual gains or after them when both gains and volume envelopes agree. Every voice advances its own state. Pan and effects sends are still applied separately. The shared data expires at the next synthesis boundary, at most 64 frames later.

The `pcm` hash for these three cases also includes a pass with the backing chord alone. For example, a 32-key attack on a two-layer piano can replace all 64 voices, leaving no trace of the earlier chord in the output that follows.

Use `--mixer-cpu` for five GS tests of held keys and continuous pan or effect sends, with the insertion bypassed. The 32-key cases hold a chord, automate CC10, automate CC91/93/94 together, or spread all four across each millisecond. The lighter eight-key case sends all four at 200 Hz. The engine checks primary inputs, secondary inputs and destinations when loading each SF2 region. Independent controllers can update only their own mix settings. The MIDI timestamps and audio buffer length are unchanged.

Across the eight settings with continuous edits at 48 and 96 kHz, CPU time per 64-frame block fell by 15.45% and 16.62% for two banks on an M4 Max compared with 0.14.0. With the same SF2 response in both builds, it fell by 19.63% and 20.37%. These are medians of changes across settings. Chords with no additional edits saw little change. See the [per-case measurements](Live.md#パンと送りを動かしたときの負荷).

For GS, run `Scripts/benchmark.sh --gs-cpu --compare-timing --seconds 4 --bank /path/to/bank.sf2`. The [Swift benchmark](../Benchmarks/Instrument.swift) plays chords, sustain and continuous controls through bypass (`gs-0000`) and all 64 inserts. The four digits identify the hexadecimal effect type. Both versions use CC2 as the first insert controller to keep the GS modulation wheel depth out of this comparison. The driver sets the same chorus and delay parameters in both engines. Setup is outside the timed loop. The onset threshold includes the effect of filters, sample quantization and program delays. It excludes hardware latency.

Use `Scripts/benchmark.sh --gate-cpu --compare --frames 64 --seconds 4 --bank /path/to/bank.sf2` to compare onset and PCM for GS Gate Reverb (`01 56`) and bypass. Each run covers one note and an eight-key chord at 48 and 96 kHz. It exercises all four shapes and an extended gate with a long pre-delay. See the [GS parameter values](Live.md#gate-reverb-を単音と和音で測る). The engine evaluates consecutive frames in parallel while adding the 32 reflections in order. It never waits for another block.

Use `--xg-cpu` in place of `--live-cpu` for the XG instrument. It tests the default piano, isolated reverb and chorus returns, both returns, and a series of compressor, overdrive and auto-pan feeding both returns. It also tests a pedal performance with and without channel pressure. `--compare` checks event counts, onset frames and PCM hashes against 0.36.0 in all cases including the effect chain. The dry cases disable both system effects because a SoundFont can set its own sends even at CC91 and CC93 zero.

Use `--xg-motion` to compare six XG chorus programs with reverb off and CC93 at 64. The [Swift driver](../Benchmarks/Instrument.swift) plays A4 once per second, then a separate performance of eight-key chords with pedal and continuous controls. Both run at 48 and 96 kHz. Add `--swiftpm` to any offline audio benchmark to build the same Release engine target as NeiroPlayer. The default build uses the compiler settings of the XCFramework. Swift inlining and temporary copies can differ between these builds. For a version comparison, the script builds both engines the same way.

On an M4 Max at 64 frames, the median change in CPU time per block from 0.15.0 to 0.16.0 for the two SoundFonts was -7.86% and -9.40% for single notes through XG chorus and -0.43% and -1.39% for chords using the XCFramework. With the Swift package, the single-note changes were -29.19% and -33.17% and the chord changes were -3.47% and -5.92%. Each figure covers six programs at two sample rates. Across seven full performances at 96 kHz the median changes were -1.41% and -0.58%. The [measurements](Live.md#コーラスの種類と音数による負荷の変化) include the 99th percentile and missed block deadlines. Both versions produced matching hashes. The offline runs included more late blocks in 0.16.0 on some songs. In a separate 96 kHz output check on one song with a muted mixer, both versions met all 54,128 callback deadlines at 512 frames. This check cannot measure acoustic latency or Bluetooth dropouts.

For a second diagnostic run, add `--trace-cpu` to `--live-cpu`, `--xg-cpu`, `--xg-motion`, `--gs-cpu`, `--gate-cpu`, `--mixer-cpu` or `--controllers`. The four extra columns report the first frame and thread time of the slowest block (`worst_frame`, `worst_cpu_us`), the number that exceeded the budget in both wall and CPU time (`late_both`), and the maximum thread time among late blocks (`max_late_cpu_us`, zero if none were late). Thread time includes the wall-clock reads. The separate average CPU pass remains unchanged.

Run `Scripts/benchmark-limiter.sh` for the final output stage. To compare
with another local revision that has both limiters, append
`--against "$(git rev-parse '0.16.0^{commit}')"`. Use a trusted revision.
For 64, 128 and 1,024 frames, `quiet` stays below threshold, `rested` starts
three seconds after a peak, and `loud` triggers limiting on every block.
`cpu_ns` is mean thread CPU time per block including an input copy and
sampling the output for a checksum. The script alternates build order
and reports eight trials after one warm-up. It opens no audio device.
The limiter keeps its full double-precision state when recovery stops
advancing and the multiplier rounds to unity in single precision.

Use `Scripts/benchmark.sh --controllers --compare-timing --trace-cpu --bank /path/to/bank.sf2` for the controller test alone. It measures 3,000 blocks per case. The worst frame includes the initial 64-frame setup block. The [offline, preset and controller tests](../Benchmarks/Offline.swift) now run in Swift.

Run `Scripts/benchmark.sh` on a Mac to measure offline rendering and timestamped controller traffic. Use `--compare-timing --all-presets --bank /path/to/bank.sf2` with the local `0.50.0` tag to list the presets whose output changed under the same compiler. This comparison also checks controller traffic at 96 kHz and 64 frames, including 256 simultaneous messages per block. The optional `--metal` test measures 32-tap interpolation and synchronous GPU dispatch separately from the synthesizer.

`Scripts/benchmark.sh --device --compare-trim --bank /path/to/bank.sf2` sends 500 private virtual MIDI notes per setting through the actual output callback. It silences every buffer before output. The onset estimate uses the host timestamp and the first sample with magnitude at least 0.000001. No microphone, physical keyboard or speaker latency is measured. Adding **`--built-in --quantum 64` or `--built-in --quantum 128` temporarily changes the shared built-in output buffer** and can interrupt other apps. Restoration is attempted on exit. Omit `--quantum` to leave it unchanged. See the [measurement guide](Live.md#測定を再現する).

Add `--midi2` to the device test to feed MIDI 2.0 notes to NeiroKit directly. With `--system-midi2`, Core MIDI delivers the same notes to a MIDI 1.0 input. By default the source and receiver both use MIDI 1.0. Keep the output device, buffer size and trim policy the same for all three runs.

### Comparing Core MIDI event lists

Run `swift run -c release --package-path Benchmarks/UMP ump --rounds 6` on a Mac. The test uses a generated sine. To use your own SF2, append `--bank /path/to/bank.sf2`. The piano at bank 0, program 0 must play within the first 64 frames after trimming the default SF2 delay. No audio device or MIDI endpoint is opened.

For each input, the [benchmark](../Benchmarks/UMP/Sources/ump/Benchmark.swift) checks PCM hashes and the earliest and latest onset frames across the original MIDI 1.0 receiver (mode 0) and the translating receiver with MIDI 1.0 and 2.0 packets (modes 1 and 2). The seven inputs cover single notes, chords, repeated expression changes, bank and program selection, absolute parameters and pitch bend. At 48 and 96 kHz each row measures 4,096 trials after 64 warm-ups. The `send99` column measures the receive call and `total99` includes rendering the first 64 frames. Both are 99th percentiles in microseconds. The [device test](Live.md#出力機器での測定) also includes Core MIDI transport and the wait for an audio callback.

### Timing loop edges

Run `Scripts/benchmark.sh --loop-edges --compare > loop-edges.csv` to compare the [32-tap interpolator](../Benchmarks/LoopEdges.swift) with the previous release. The command makes its own sine wave and does not open an audio device. It covers seven positions, four playback speeds and three storage formats, including a generated low byte for 24-bit PCM.

For each of the 84 cases, the program checks every output sample and the final cursor against one-sample interpolation at 512 starting phases. With `--compare`, it alternates the order of execution across ten pairs of trials and checks the sample hashes. The `cpuNs` and `wallNs` columns give the average nanoseconds per call for `frames` output frames. Use the full performance tests to measure attack latency or CPU cost for a song.

### Other SoundFont renderers

Run `Scripts/compare-sf2.sh --apple --sine` for an offline comparison using the macOS sampler. Replace `--sine` with the path to a local SF2 for a full sweep. The [external renderer interface](Comparison.md#comparing-a-local-renderer) also accepts output from a separate process via `--peer`.

### Hi-hats and piano

Run `Scripts/benchmark.sh --drums --compare --frames 64 --notes 500` for the [Swift percussion benchmark](../Benchmarks/Slots.swift). At 48 and 96 kHz, it repeats the same notes with limits of 64, 256 and 1,024 voices. The generated drum kit gives notes 42, 44 and 46 the same SF2 exclusive class. Pedal note 44 also plays an independent layer. Supply `--bank /path/to/bank.sf2` to use your own piano and drum kit at program 0 in banks 0 and 128. The results depend on the layers and exclusive classes in your bank.

Compare the open hat (`open`) with a closed hat or pedal played over it (`close`, `pedal`). The `band` case adds an eight-note piano chord before the closed hat. These three overlapping cases start over sounding notes and report -1 as the onset. First-block wall times exclude MIDI enqueue. `incl_send99_us` includes it. `sustain_cpu_us` averages the thread time per block over the next 16 blocks. The driver hashes the first and last block of each trial and a final untimed pass. Run the test at 16 to 256 frames per block.

### Measure chord latency on a Mac

To time synthesis without opening an output device or a MIDI port, use the offline mode. This example adds an eight-key chord over eight parts, each holding 32 keys with independent pan and volume.

```sh
swift run -c release --package-path Benchmarks/Latency latency --offline \
    --bank "$SF2" --rate 96000 --frames 512 --trials 256 --held 256 --backing volume
```

The command compares the attack and next block against single-key messages at the same timestamp. It reports mean and p99 thread CPU time for the attack block in `cpuUs` and `cpu99Us`. Use `--raw` for per-packet costs and sample offsets. The offline test has no device presentation timestamp. Use the built-in test below for latency.

With `--held 64` or `--held 256`, add `--backing pan` to vary only panning across parts. Use `--backing volume` to vary both panning and level. The default `varied` setup also changes filter and pitch. Match the backing settings when comparing versions.

Measure how long a new chord takes to start over an accompaniment. The [Swift benchmark](../Benchmarks/Latency) compares both settings of `refreshesInputDuringRender` at the built-in output’s current sample rate and buffer size. It keeps the samples in memory for comparison, sends silence to the device and leaves the system output, volume and buffer size unchanged.

```sh
swift run -c release --package-path Benchmarks/Latency latency --self-test
swift run -c release --package-path Benchmarks/Latency latency --built-in \
    --bank "$SF2" --held 64 --keys 8 --midi 2 --trials 250 --input-timing
```

The first command runs offline. In the second, set `SF2` to a local bank with a fast attack on program 0, or omit `--bank "$SF2"` to use a generated sine. Before timing, the benchmark omits each key in turn. It reports the MIDI note number if dropping that key makes no difference in the first 64 frames (32 for a 32-frame buffer). A private Core MIDI source sends one timestamped packet per chord. The benchmark checks two successive stereo blocks against a reference with all keys starting together. A split chord or an input queue overflow fails the run.

Times are in microseconds. Read `onset99Us` for the 99th percentile from actual send time to the scheduled output time of the first frame that differs from the backing track. This excludes the physical keyboard and acoustic path. `widthUs` is p99 minus p1. `cpuUs` and `heldCpuUs` give mean render thread CPU time for the attack block and for the backing blocks. Check `late` and `gaps` for budget overruns and discontinuities in the output clock. `midBlock` counts attacks admitted during a render. It can be zero when synthesis finishes before the next packet arrives. Requests of 64 frames or fewer have no mid-block input check. Use `--raw` for one CSV row per packet.

Add `--input-timing` to measure from the moment the app receives a packet. `inputOnset99Us` is the 99th percentile of the wait until the first changed output sample is due. `inputReady99Us` measures the wait until rendering finishes. Both include time waiting for a render callback. To investigate a slow attack, use `--raw --input-timing` and compare `midiUs`, `inputReadyUs` and `inputOnsetUs` in that row. NeiroKit subtracts the delivery time for each packet before computing percentiles. These extra columns use the original timestamps and add no work to the callbacks.

### Breath and pressure during a chord

Set `useBreathForVLPressure` on an XG `MIDIConfiguration` before passing it to `LiveInstrument`. On channel 1, send Bank Select 97/112, Program Change 0 and CC2. This bank can fall back to program 0 of the basic bank. Breath controls the level, pitch and brightness of the SF2 approximation. The same API works on macOS and iOS.

On macOS, measure a gesture on channel 1 and a new key on channel 2 in the same UMP packet. Omit `--bank` for a generated sine wave. Otherwise use an SF2 with bank 0, program 0.

```sh
swift run -c release --package-path Benchmarks/UMP ump --held-wind \
    --bank "$SF2" --rate 96000 --frames 64 --trials 200 --rounds 2
```

The test covers CC2, expression, brightness, expression routed to breath, the wheel, two combinations of controls and channel pressure during a Touch EG attack. A ninth case uses expression on an ordinary XG piano. The benchmark compares onset frames and PCM hashes across MIDI 1.0 and 2.0. Times in microseconds cover input and synthesis of the first block. Audio device latency is outside this interval.

### Pedals and filter changes under a held chord

You can keep your existing buffer size and input path. Sustain (CC64) and sostenuto (CC66) preserve note order. A pedal assigned to another destination, a VL voice or a custom SF2 modulator still gets a full voice update. For soft pedal (CC67), resonance (CC71) and brightness (CC74), the engine can reuse a stable pitch. A subsequent bend still takes effect at its scheduled frame.

On macOS, measure a single packet containing the controller changes on channel 1 and a new note on channel 2. Use the generated sine fixture or add `--bank "$SF2"` for a bank with preset 0 in bank 0.

```sh
swift run -c release --package-path Benchmarks/UMP ump --held-controls \
    --rate 96000 --frames 64 --trials 200 --rounds 2
```

The test uses XG with 0, 1, 8, 32 or 96 backing keys. The nine cases cover pressing and lifting each of the two holding pedals, soft pedal, brightness, resonance, a combined filter and expression edit, and expression alone. When measuring a pedal lift, the backing notes have already received Note Off. Each round reverses the MIDI 1.0 and 2.0 order.

`cpu` is the mean thread time in microseconds for input and the first render. `p99` measures elapsed time over that interval. `onset` is the first zero-based frame that differs from the backing chord with the same controller edits. Compare `hash` using identical banks, settings and trial counts. This benchmark runs without an audio device.

### Tuning a held chord

`LiveInstrument` applies consecutive RPN edits to a channel’s bend range, fine tuning and coarse tuning in the order received. When the input is already ordered and the timestamp, port, group and channel match, NeiroKit can update the sounding voices once for the entire run. It completes that work before the next note, pedal or program change. It keeps individual updates for custom SoundFont routes that read pitch wheel sensitivity and for part controls assigned to the RPN selector or data bytes. Other assignments, such as an XG wheel controlling tremolo, can stay active during the grouped update. MIDI 1.0 CC sequences and MIDI 2.0 Registered Controllers use the same path.

```sh
swift run -c release --package-path Benchmarks/UMP ump --held-tuning \
  --rate 96000 --frames 64 --trials 200 --rounds 2
```

[The benchmark](../Benchmarks/UMP/Sources/ump/HeldChord.swift) holds up to 96 keys, then sends 1, 3 or 48 pitch parameter edits and a new note in one packet. It cycles through bend sensitivity, fine tuning and coarse tuning. The 48-edit burst is a stress test. Add `--bank "/path/to/piano.sf2"` to replace the generated sine. Use a bank whose preset 0 in bank 0 has an audible attack within the first block. Choose 48000 or 96000 Hz and a power of two from 16 to 512 frames.

Times are in microseconds from packet submission through the first render. Compare elapsed time (`mean`, `p99`, `max`) and thread CPU time (`cpu`, `cpu99`, `cpuMax`) on native arm64. The latter includes reading the clocks. Counts of trials over one block are `late`, `lateCPU` and `both`. The first sample that differs from the retuned backing alone gives the zero-based `onset` frame. The command checks that MIDI 1.0 and 2.0 match in onset and PCM hash. It opens no ports or audio devices.

### Measuring breath control

Run `Scripts/benchmark.sh --breath-cpu --compare --seconds 4` at 48 and 96 kHz. The five cases use the same prepared 0:0 piano. Compare XG with and without CC2 (`ordinary` and `held`), then VL with no new assignment (`unassigned`), pressure alone (`pressure`) and pressure plus breath noise (`texture`). One key receives 200 CC2 messages per second. Chords of 8 or 32 keys receive 1,000. Both builds receive identical SysEx edits for the [VL controls](#breath-control-for-vl-voices). Use `--trace-cpu` for a separate pass with per-block thread timing.

### Measuring chords with vibrato

Run `Scripts/benchmark.sh --vibrato-cpu --bank /path/to/bank.sf2 --compare --frames 64 --seconds 4` on a Mac. The test prepares bank 0, program 0 in XG mode with a limit of 64 voices. It strikes one, eight or 32 keys every second and releases each key after 900 ms. The 28 cases cover 48 and 96 kHz. The comparison checks onset frames, block and event counts and stereo PCM hashes against the local tag `0.50.0`. Add `--trace-cpu` for a separate run that reads the thread clock for each block.

- `plain` sets the wheel to zero. The SoundFont can still add its own modulation.
- `pitch` raises CC1 to 96. `level` adds XG amplitude modulation at depth 32.
- `offset` uses the same modulation as `level` and staggers the eight or 32 keys by five frames each.
- `sweep` moves CC1 between 32 and 96 with 200 updates per second.

On Apple Silicon, prepared voices can run in pairs when their vibrato control ticks coincide. Each voice keeps its own filter history and volume modulation. The engine checks the sample window at every pitch change. If either voice would cross a loop boundary it can retry both voices individually from their original state. Pairing adds no buffering or delay to MIDI events.

### Measuring simultaneous parts

Run `Scripts/benchmark.sh --parts-cpu --compare --frames 64 --seconds 4`. The first 68 cases cover 48 and 96 kHz, one or eight parts with eight keys each and 32 parts with two or eight keys each. Both ports share one prepared preset at bank 0, program 0. The limit is 1,024 sample voices. Each chord lasts 800 ms and repeats once a second.

Compare an unmodified chord (`held`) with rotating expression changes (`single`), simultaneous pan, bend and pedal gestures (`pan`, `bend`, `pedals`), or repeated 4 ms notes (`repeatKey`). Controllers run every 8 ms. In `keyboard`, one part also plays a 24 ms note every 64 ms at the same timestamp as the pan messages. With multiple parts, try spreading pan across the interval (`staggered`) or silencing three quarters of the parts while continuing to pan all of them (`gaps`).

An additional 16 cases exercise 32 melodic XG parts with eight keys per part at both rates. The names start with `layers-`. Compare `held` and `pan` with changes to volume (`level`), velocity (`strength`), CC74 (`brightness`), reverb and chorus (`sends`), or Note Off timing (`releaseOrder`). In `history`, CC74 diverges and returns to a common value after 8 ms. The filters may still have different histories after that point.

Each timed block includes MIDI submission and rendering. The first onset is relative to the start of the performance. Run `--trace-cpu` separately to examine the CPU time of the slowest block. The engine allocates one bit per voice slot per part before playback. This uses an extra 1 KiB for 256 voices or 4 KiB for 1,024 voices.

Only this test appends statistics by incoming message type. Read `attack_p99_us` alongside `attack_blocks` to isolate blocks that contain a key press after the first block. With fewer than 100 observations, the 99th percentile is the maximum. Empty categories have blank timing fields.

Each block is classified once after measurement. In order of precedence the categories are the first block (`initial`), any nonzero-velocity Note On (`attack`), Note Off, zero-velocity Note On, CC120 or CC123 (`release`), other messages including pedals (`control`) and no input (`plain`). A pan change and a key press in the same block contribute their combined cost to `attack`. Each category reports `blocks`, `events`, `p50_us`, `p99_us`, `max_us` and `late`.

A strike with an SF2 exclusive class checks the same preset on its own part for notes to stop. The allocator looks for a free voice from the end of the pool and keeps the existing reservation and replacement rules when the pool is full. VL chord limits also use the part index. A [two-port test](../Tests/NeiroKitTests/PartUpdateTests.swift) checks that a note can reuse a slot across a block boundary even when the other port uses the same channel number and messages arrive out of order.

### Comparing GM output with FluidSynth

On a Mac, use `Scripts/compare-fluidsynth.sh --sine` to check the setup and `Scripts/compare-fluidsynth.sh /path/to/bank.sf2 > notes.csv` to compare 512 melodic notes and 47 drum keys. Install [FluidSynth](https://www.fluidsynth.org/) separately, with raw stereo Float32 file output. Set `FLUIDSYNTH` to the executable path if needed. The [Swift tool](../Benchmarks/GMReference.swift) runs it as a separate process and removes its temporary MIDI and PCM on exit. The library and apps have no dependency on it.

At 48 kHz both engines render the same 800 ms notes with effect returns muted. `delta_db` is the NeiroKit RMS level minus the reference level after a sine calibration. Silence and missing presets are counted separately. The two frame offsets use the higher of 1% of peak and 0.00005 as the threshold. These describe file playback, including the sample attack and scheduling. `envelope` compares consecutive 10 ms levels by cosine similarity. [Differences in SoundFont interpretation](https://github.com/FluidSynth/fluidsynth/blob/v2.6.4/doc/wiki/SoundFont.md) such as the default velocity filter affect the results.

Use `--velocity` before the path to test keys 48, 60 and 84 at velocities 31, 62, 63, 64, 65 and 96. Use `--pan` to test every GM program with key 60 at velocity 100 and nine CC10 positions. `delta_right` is the difference between the two right-channel energy fractions, NeiroKit minus FluidSynth. Silent pairs have no balance measurement.

For variations and kits use `Scripts/compare-fluidsynth.sh --pan-at 0:0:60:100,128:0:42:100 /path/to/bank.sf2`. Supply up to 128 comma-separated `bank:program:key:velocity` addresses. The bank and program are zero-based. NeiroKit selects the preset directly. The external process uses GS bank selection for banks 0–127 and MIDI channel 10 for bank 128. Check its warnings for fallback.

As of 0.15.0 the implicit velocity-to-filter route on [SF2 2.01](https://www.suonoelettronico.com/downloads/soundfont_specifications_2_1.pdf#page=53) banks uses a negative unipolar switch. Only velocities 1–63 activate it. Other supported versions retain the continuous [2.04](https://www.synthfont.com/sfspec24.pdf#page=42) response. An instrument overrides a default modulator only when its identity matches, including the secondary source. The built-in CC10 pan range is unchanged. Explicit CC10-to-pan modulators use their full amount, allowing both layers of a stereo instrument to reach the same side. These changes affect live and file playback in all profiles.

Run `Scripts/compare-fluidsynth.sh --master --sine` to compare Universal Master Volume on held notes in GM, SC-88Pro and XG modes. CC7 changes provide a separate check of the control path. This measures command handling by two synthesizers. See each device's MIDI implementation for profile-specific behavior.

For a controlled effects comparison, run
`Scripts/compare-fluidsynth.sh --returns-at 0:0:60:100,128:0:38:100 bank.sf2`.
Each address gives the SF2 bank, zero-based program, key and velocity. Each
strike starts fresh. The five settings disable both effects, allow the
preset's own sends at zero CCs, enable reverb alone (CC91 = 80), enable
chorus alone (CC93 = 64), then enable both. The 800 ms held-level difference
is calibrated against a generated sine. Compare the last two columns with
each engine's own dry row. These raw RMS levels cover 100–600 ms after
note-off and include the instrument's release.

### Comparing a SoundFont hardware recording

Set `TEST` to a local copy of [SoundFont Spec Implementation Test v3.1 by S. Christian Collins](https://github.com/mrbumpy409/SoundFont-Spec-Test/tree/07e9de77db6f4c9fdfeacdf69b9c576e1f5f481b). The [macOS utility](../Benchmarks/Response) verifies the MIDI and bank checksums, renders in memory and reads a time-aligned 48 kHz stereo reference. Audio never goes to the device or disk. The first command tests the math with a generated sine and needs no files.

```sh
swift run --package-path Benchmarks/Response -c release response --self-test
swift run --package-path Benchmarks/Response -c release response \
  "$TEST/sf_spec_test.sf2" "$TEST/sf_spec_test.mid" \
  "$TEST/recordings/Sound Blaster Audigy2 ZS, custom fx.flac" > response.csv
```

Test 14 compares power-weighted spectral centroids relative to velocity 127 in each group. Test 22 compares normalized left and right RMS at nine pan positions. Its summary gives the largest internal-pan versus CC10 difference for each renderer separately. The mean absolute difference from the Audigy 2 ZS recording across the 40 normalized centroids in test 14 fell from 18.86 percentage points in 0.14.0 to 0.34 in 0.15.0. Disabling only the default velocity-to-cutoff modulator increased that difference to 18.60 points and left test 22 unchanged. Both tests isolate specific behaviors. The recording cannot establish full GS or XG fidelity.

#### Effect sends

Add `--effects` immediately after `response` in the second command to get
96 rows for reverb (test 17) and chorus (test 18). A sweeps the instrument
send, B sweeps CC91 or CC93 and C sweeps both. With [default modulators](https://www.suonoelettronico.com/downloads/soundfont_specifications_2_1.pdf#page=56),
the highest CC value contributes about 20% of full send.
Levels in dB are relative to the first strike's stereo power in each
group. Stereo and side (half the left minus right difference) cover
45–590 ms. The later stereo windows cover 870–1,040 and 1,150–1,400 ms
from the strike. Values stop at −140 dB. The recording includes noise
and uses customized effects. It does not establish factory decay times.

## MIDI profiles and mappings

The default `automatic` profile follows GM1, GM2, GS and XG mode messages. A GS Reset selects the preferred GS model, defaulting to `sc88Pro`. Use `sc55` for original SC-55 substitution behavior. The later `sc55Map`, `sc88` and `sc88Pro` profiles keep the previous tone for undefined requests. In later GS maps, CC32 selects the part default (0) or one of these three maps (1, 2, 3). In XG, CC0 selects a melodic voice (0), sound effect (64), effects kit (126) or drum kit (127). CC32 selects melodic variations.

Use `neiro check-gm` or `bank.generalMIDICoverage` to check 128 programs in bank 0 and keys 35–81 in 128:0. Inspect individual layers with `bank.hasRegion(at: address, key: 38, velocity: 100)` or `neiro_bank_has_region(bank, 128, 0, 38, 100)`. Omit either key or velocity in Swift, or use -1 in C, for any matching value. These checks use the raw preset ranges. They cannot verify the sounds, names or the user's mappings.

[GM1](https://midi.org/general-midi-level-1) System On initializes the channels. In GM1 and GM2 modes, System Off stops notes and restores the configured profile. A host configured for GM1 or GM2 returns to `automatic`, and a GS dual module returns only the addressed group to GS. The host configuration is unchanged. GM1 supplies separate hi-hat (42, 44, 46) and triangle (80, 81) choke groups for MIDI-selected kits, including kits with no SF2 exclusive classes. An unsupported NRPN cancels any pending RPN selection. See the [developer guidelines](https://midi.org/general-midi-level-1-developer-guidelines).

### GM2 tone selection

[GM2 System On](https://midi.org/general-midi-level-2-2) (`F0 7E id 09 03 F7`) enters GM2 even in automatic mode. For a file without that message, choose `MIDIConfiguration(profile: .gm2)`, `NEIRO_GM2` or `--profile gm2`. Channel 10 starts on the standard kit. All other channels start on melodic program 0. Send CC0 = 121 for an instrument or 120 for a kit, CC32 for the variation, then Program Change. Each channel can have its own kit. Notes already sounding keep their voices. See the [SC-D70 example](https://static.roland.com/assets/media/pdf/SC-D70_OM.pdf#page=48).

For example, run `neiro resolve /path/to/bank.sf2 121 1 0 --profile gm2`. NeiroKit checks a user rule first, then the same program at SF2 bank `CC0 × 128 + CC32` (15489 here). These bank numbers are a NeiroKit convention. If the packed preset is missing, a small set of [alternate layouts](../Sources/NeiroEngine/GM2Aliases.swift) is recognized by both address and full normalized name at load time. For example, 121/2/25 may resolve to a mandolin at 16:25, and 121/1/122 to rain at 1:122. Check for `alias` in `selection()`.

For the [33 GM2 effect variations](https://amei.or.jp/midistandardcommittee/Recommended_Practice/GM2_japanese.pdf#page=35), NeiroKit can also use the [corresponding XG sound](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=88). Run `neiro resolve /path/to/bank.sf2 121 5 125 --profile gm2` to check the siren. After the explicit GM2 rule, the packed GM2 preset 15493:125 and the GS alias 5:125, the search checks 8192:84, a marked SFX at 64:84 and 125:84. The XG candidates must also match the name. User mappings for the XG profile stay independent. To keep the previous helicopter sound, map GM2 variation 5 of program 125 directly to its basic preset, such as 0:125. All addresses use zero-based numbers.

If no matching variation exists, NeiroKit falls back to the same program's variation-zero rule, then bank 15488 or 0. If none exists, it stays silent. To use a specific preset such as 1:0 for 121/1/0, add an explicit `MIDIMapping(map: .gm2, variation: 1, program: 0, target: .init(bank: 1, program: 0))`.

For kits, NeiroKit tries banks 15360 and 128 at the requested program, then the standard kit. It skips bank 15360 if all 128 entries duplicate the melodic bank's names, samples and regions. Use `selection()` to see the requested and selected addresses. These [tests](../Tests/NeiroKitTests/GM2Tests.swift) cover tone selection. Full GM2 controller and effect support remains unverified.

### GM2 percussion

Use CC0 = 120, CC32 = 0 and a zero-based Program Change. For the [nine GM2 kits](https://amei.or.jp/midistandardcommittee/Recommended_Practice/GM2_japanese.pdf#page=36), NeiroKit observes the silent slots in the published range of keys 27–88. Kits 0, 8, 16, 24, 25, 32 and 40 use 27–87, Orchestra (48) uses 27–88 and SFX (56) uses 39–84.

[Choke groups and Note Off](https://amei.or.jp/midistandardcommittee/Recommended_Practice/GM2_japanese.pdf#page=8) follow the input key. For example, 42 closes 46 on Standard, while both timpani can ring on Orchestra. Unlooped hits decay naturally except Orchestra key 88 and SFX keys 47–84. Looped layers still accept Note Off to prevent stuck voices. SF2 exclusive classes also apply.

With a standard kit but no dedicated SFX kit, NeiroKit substitutes the corresponding percussion and individual effects. Missing effects remain silent. Orchestra can use the GM timpani and applause. For [recognized XG kits](../Sources/NeiroEngine/GM2Percussion.swift) in bank 128, NeiroKit also adapts the low keys, castanets and surdos. Both the label and discrete range are checked during loading. These are approximations. Direct SF2 selections and explicit mappings keep their own keys.

Use `selection(channel: 9)` for the kit and `noteTarget(key: 79, velocity: 100, channel: 9)` for the actual destination of the rain effect in the SFX kit on channel 10. [Percussion tests](../Tests/NeiroKitTests/GM2PercussionTests.swift) use only synthetic inputs.

### GS and XG sound selection

GS drum maps have [kit-specific exclusive groups](../Sources/NeiroEngine/GSDrumGroups.swift). The orchestral kit puts hi-hats at 27–29 and leaves the timpani at 42, 44 and 46 independent. The original SC-55 and the later SC-55 map also differ on guiros. Assign or clear a group with DT1 `41 m3 rr`. Each part chokes its own notes. Direct preset selection uses only SF2 exclusive classes.

Some SF2 files store sound effects in bank 125 with no SFX prefix. For MSB 64, LSB 0, program 37, a preset named Feed at 125:37 can now be an `alias`. NeiroKit checks each program and the [entire normalized name](../Sources/NeiroEngine/EffectAliases.swift) when opening the bank. It skips unmarked candidates with the same name at the same program in bank 0. If **both** names identify a reversal of Wind and Stream at programs 34 and 35, NeiroKit follows the [MU100 order](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=74). It keeps this decision when only the chosen preset is prepared. Bank 64 can have unrelated melodic sounds, so the check for unmarked names applies only to bank 125.

For XG effects in bank 64, LSB 0, explicit mappings, native presets and XG aliases have priority. A missing preset can use a [matching GS effect](../Sources/NeiroEngine/EffectAliases.swift) when the GS address and the normalized preset name both match. For example, program 85 can use Train at 6:125. Scratch Split (68) prefers Scratch 2 at 7:124 and can use Scratch at 4:124 if the original bank lacks the second variant. The selection reports `fallback` with reason `missingPreset`. The bank is inspected only when opened. XGlite still checks its program list first.

For XG SFX kits 1 and 2, a missing dedicated kit can use the [GS kit at 128:56](../Sources/NeiroEngine/PercussionMap.swift) after a label and key-range check. Unmapped notes stay silent. For example, kit 2 routes key 37 to key 59. Note Off and drum edits still use key 37. When that kit lacks a matching key, the individual MSB 64 effect can fill the gap. For instance, key 60 (Burst) can use program 88 or GS Burst Noise at 9:125. The kit stays selected and `noteTarget(key:velocity:)` returns the preset that will play. XG follows the MU100 list and XGlite uses the PSR-E373 and PSR-E473 lists. Direct selections and user mappings keep their own key layout.

XG, XGlite and the GS profiles for the SC-88 family (including the SC-55 map) take the high seven bits of Universal Master Volume. A zero high byte mutes sounding voices even if the low byte is nonzero. Other profiles keep the full 14-bit response. In XG mode, MIDI Master Tuning (Yamaha model 27h) sets the reference restored by XG System On. Selecting `.xg` as the initial profile keeps XG defaults on GM System On. With `.automatic` that message selects GM1.

GS Assign Mode can replace a strike, allow partial overlap or leave repeated strikes independent. The [limited mode](MIDI.md#gs-で同じ鍵を弾き直したとき) keeps the two most recent strikes as an approximation. A strike can have multiple SF2 layers. CC84 can transfer a held note to a new key without restarting the sample. GS uses CC5 for the slide, while XG and XGlite use zero time. XG mono legato with CC65 on and no CC84 uses CC5. See [the control details](MIDI.md#ポルタメントとノートの引き継ぎ).

For MSB 127, a recognized GS drum layout can serve as a fallback when a dedicated XG kit is absent. The loader checks both the label and the key ranges. For example, XG key 33 can play GS key 35 and a brush hit can use another preset. Key 19 can use the individual Finger Snaps patch or the Ethnic kit. Keys 23 and 24 can use GS sequencer beeps. These substitutions cover keys 13–84 and require matching voices. Key 29 prefers a sampled roll. Otherwise the same snare layer repeats with alternating accents while held, using a single voice per layer. Disabling Note Off prevents repeated strokes. These are approximations. See the [mapping and source tables](MIDI.md#xg). Native XG patches, direct selections and explicit mappings keep their own keys. For file playback, `preparing(for:configuration:maximumSampleBytes:)` includes the extra sounds when needed.

In combined banks with a recognized XG standard kit at 128:100, missing low keys in select variants can come from the same key of that kit. The engine checks labels and key ranges and leaves velocity gaps, dedicated banks and explicit mappings intact.

In XG and XGlite, Electronic and Analog (MSB 127, zero-based programs 24 and 25) use scratches on keys 78 and 79. The GS fallback uses 29 and 30 for these hits. Dedicated XG presets, explicit rules and direct selections retain their original keys. In full XG mode, recognized kits of these two types put 17, 18, 78 and 79 in alternate group 4. The source key still controls Note Off and drum edits. SFX kits 1 and 2 receive Note Off by default, following the separate SFX tables in XG Format 1.26, pp. 49–50.

In XG mode the four default alternate groups are hi-hats, triangles, surdos and scratches. Recognized regular XG kits and GS substitutes let non-looping hits on keys 13–84 decay after key-up. Brushes 26 and 28, roll 29, whistles 71 and 72 and long guiro 74 respond to Note Off. Looped samples also take Note Off by default. The original key's `3n rr 09` switch overrides this behavior. Direct preset selections, user mappings and XGlite keep their own Note Off behavior. A snapshot with explicit Note Off reception on a one-shot key requires 0.12 or later.

[Voice reservations](MIDI.md#同時発音数と予約) are measured in SF2 layers. XG `08 nn 00` sets a minimum for each part, with a total of up to 64. The initial value is 2 except on A10 and B10, which start at 0. The original SC-55 accepts a 16-byte block at `40 01 10` in order 10, 1–9, 11–16, up to 24 per group. All parts can use free slots. When the pool fills, the engine prefers releasing layers, then lower-priority SC-55 parts, then older notes. A small host pool can only honor the reservations that fit.

Parts using the same editable setup share the kit across ports. An accepted program change resets its key edits even if it selects the same kit again. An ignored kit request or another part joining the setup leaves the edits in place. Mixer settings and pending bank selections remain local to each part.

The [MU100 drum setup](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=50) messages `3n rr 60` and `3n rr 61` set the pitch and low-pass cutoff sensitivity to velocity for each drum key. Both accept `30` through `50`, with `40` neutral. The sampler uses the part velocity before an SF2 fixed velocity override. It approximates the response with a linear offset of up to one semitone for pitch and four octaves for cutoff. Positive values raise the pitch or cutoff as velocity increases. Negative values lower it.

Use `synth.noteTarget(key: 37, velocity: 100)` or `neiro_synth_note_target` on a destination part to inspect the actual preset and the lookup key and velocity after kit mapping and part edits. The call checks for a matching region without playing a note. A match can still produce silence because of gain, sample content or voice limits.

For [VL-XG](https://data.yamaha.com/files/download/other_assets/7/321047/PLG100VLE.pdf#page=10), use a `.vl` mapping with the requested LSB or a SoundFont bank at `128 × MSB + LSB`. MSB 97, LSB 112–119 also permits the same program in bank 0. MSB 81 uses a dedicated variation at LSB 112 for empty cells in the [VL voice list](https://data.yamaha.com/files/download/other_assets/7/321047/PLG100VLE.pdf#page=30). If the device lists the requested variation but the SoundFont omits it, the engine skips that step. MSB 33 selects Preset 1, Preset 2, Custom or Internal according to LSB 0–3. A checked [Internal voice bulk message](https://data.yamaha.com/files/download/other_assets/7/321047/PLG100VLE.pdf#page=45) in XG mode can refer to a factory or Custom source.

Use `config.useGMForMissingVL = true` for [approximate GM substitutes](../Sources/NeiroEngine/VLPrograms.swift) when a factory VL voice is missing. Use the same configuration for preset preparation and playback. The option defaults to off and works in XG and both XGlite profiles. It preserves explicit rules and mutes. Custom slots and unassigned Internal slots still need a mapping or dedicated preset. C clients pass `NEIRO_VL_GM_FALLBACK` to `neiro_synth_configure_options`. The CLI accepts `--vl-gm`, for example `neiro resolve /path/to/bank.sf2 33 1 4 --profile xg --vl-gm`. NeiroPlayer has a checkbox in the MIDI settings.

In XG mode, [VL part edits](https://data.yamaha.com/files/download/other_assets/7/321047/PLG100VLE.pdf#page=40) may precede program selection. `08 nn 70` sets the lower pitch bend limit (−24 to +24 semitones, default −2). Until an explicit low limit arrives, RPN 0 governs both directions. Reversing the upper limit at `08 nn 23` also reverses the lower limit's polarity. `08 nn 71` and NRPN 1/34 (decimal) adjust the SF2 modulation envelope's filter depth by roughly 100 cents per step from 64. Positive values start below the preset cutoff and open up to it. These edits follow notes selected as VL at note-on.

XG also accepts the ten [VL controller and depth pairs](https://data.yamaha.com/files/download/other_assets/7/321047/PLG100VLE.pdf#page=41) at `09 pp 03` through `09 pp 16` and the corresponding 23-byte bulk block. MIDI CCs, channel pressure, velocity or pitch bend can change the level, pitch and timbre of sounding VL voices. These effects approximate wind instrument controls using the SF2 signal. NeiroKit does not implement Yamaha's physical model.

Full XG accepts native [model 57 system parameters](https://data.yamaha.com/files/download/other_assets/7/321047/PLG100VLE.pdf#page=38) at `00 00 0B` through `00 00 17`. For a VL control assigned to CC2, choose CC2 or CC11, velocity, or Touch EG to transition from attack velocity to channel pressure. WX lip expansion maps −16…+32 to the full bend range on VL voices. The curves, gain and timing are approximations. The two locks can preserve settings across XG System On.

### VL tuning and XG effect routing

Send CC94 *after* selecting the System connection (`F0 43 10 4C 02 01 5A 01 F7`). Insertion ignores CC94 and leaves the last accepted send level in place. A direct part edit (`08 nn 14`) can still set that level. Events at one timestamp follow their input order.

In full XG, a drum part ignores Portamento Time (CC5) and the portamento switch (CC65). On a melodic part, Reset All Controllers (CC121) turns the switch off. The next time you turn it on, both GS and XG reuse the previous time. Hold 1 (CC64) sustains a VL note. Sostenuto (CC66) leaves it free to release, even if the part has switched to a different program since Note On.

In XG mode, [VL70-m native messages](https://data.yamaha.com/files/download/other_assets/7/314687/VL70mG2.pdf#page=35) of the form `F0 43 1n 57 08 0p aa dd … F7` edit VL tuning. Use the device number for `n`. All valid part numbers in `p` select the same VL settings. Addresses `41` through `4C` set the offsets for C through B in cents, centered at `40`. A held VL note also responds. Addresses `69` through `6C` specify the attack and release pitches and times. A message may carry consecutive values in one group. The 63-byte common part block at `08 0p 30` also loads those two groups. A standard XG part edit writes the same field for ordinary and VL sounds on that part only. These envelopes use the XG approximation. A GM instrument selected to cover a missing VL voice follows the VL edits.

In full XG, [native VL messages](https://data.yamaha.com/files/download/other_assets/7/314687/VL70mG2.pdf#page=36) at `08 0p 70` and `08 0p 71` set the lower pitch bend limit and filter envelope depth for VL sounds across parts 1–16. The four-byte bulk block at `08 0p 70` applies the first two values. An XG message using model ID `4C` can then change either value for one part.

Use `synth.send([0xF0, 0x43, 0x10, 0x57, 9, 0, 0x17, 60, 127, 60, 0, 0xF7])` to soften notes below middle C and darken notes above it. The four bytes starting at [`09 00 17`](https://data.yamaha.com/files/download/other_assets/7/321047/PLG100VLE.pdf#page=41) set a breakpoint and depth each for level and filter cutoff. Each breakpoint defaults to 60. Depth 64 leaves the sound unchanged. Higher values attenuate lower keys, and smaller values attenuate higher keys. At maximum depth, the estimated slopes are 6 dB per octave for level and one octave per octave for cutoff. Scaling follows the played key and also affects held VL notes. These controls use model ID `57`. In a six-byte bulk block only the first four bytes apply.

For VL input, use model ID `57` as in the [English VL70-m List Book](https://data.yamaha.com/files/download/other_assets/7/314687/VL70mG2.pdf#page=31) and the [PLG100-VL manual](https://data.yamaha.com/files/download/other_assets/7/321047/PLG100VLE.pdf#page=36). NeiroKit ignores model ID `55` in the [Japanese VL70-m List Book](https://jp.yamaha.com/files/download/other_assets/5/316535/VL70mJ2.pdf#page=33). The device number belongs in the low nibble of `1n`.

[MU100 Variation and insertions](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=41) can select an external input. Selecting AD1 or AD2 releases the previous MIDI destination. NeiroKit stores the routing and does not capture audio. System Variation still accepts CC94 sends.

### Breath control for VL voices

For wind controllers and files that send CC2 without assigning it to pressure, set `config.useBreathForVLPressure = true` or pass `--vl-breath` to `neiro play`, `render` or `verify-live`. This option defaults to off. Each full XG initialization, including XG System On in automatic mode, assigns breath (source 2) and depth +63 to pressure for VL tones on A1–A16. Ordinary instruments, port B and the two XGlite profiles keep their original behavior.

Later part edits take priority. Depending on the VL system settings, expression (CC11), velocity or aftertouch can take the place of CC2. A received zero can silence a pressure-controlled note. This option changes how a sounding VL instrument responds. Use a preset mapping or `--vl-gm` separately when a SoundFont lacks the requested instrument.

A C host can pass `NEIRO_VL_BREATH_PRESSURE` to `neiro_synth_configure_options`. A snapshot stores the current VL part settings. The host chooses the defaults for future resets.

### VL polyphony and mono key return

In full XG, send `F0 43 1n 4C 70 00 ss pp F7` to [assign a VL board](https://data.yamaha.com/files/download/other_assets/7/321047/PLG100VLE.pdf#page=37). Use board `00`–`07`, part `00`–`0F` or `7F` to detach, and your device number in `n`. For example, `F0 43 10 4C 70 00 00 01 F7` attaches the first board to part 2. Multiple boards on a part allow one simultaneous VL note per board, even with a layered SF2 preset. Regular XG instruments and VL parts without assignments retain ordinary SoundFont polyphony. The host’s sample voice limit still applies.

For [mono VL parts](https://jp.yamaha.com/files/download/other_assets/4/316804/VL70mJ1.pdf#page=127), hold A3, play A4 and release A4. A3 returns with its original velocity. With portamento enabled the notes can share a continuous envelope. A single board in poly mode does not perform this return. Notes that lose an assigned board fade over at most 5 ms. The number of boards, allocation across boards and fade time are software approximations. Synthesis still uses your SoundFont.

[CC126 and CC127](MIDI.md#ペダルとモノポリの切り替え) silence the part immediately in XG and SC-88 family modes. The original SC-55 respects held pedals. XGlite interprets both messages as All Sound Off without changing mono mode.

In XG mode, [MU100 utility messages](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=51) with model ID `49` can lock multi EQ, control reception of GM and XG System On and Bank Select, or select a voice map. For melodic `0 / 0 / PC`, an explicit variation 0 rule wins. After a map selection, Basic can use a rule at variation 127 and Native at 126. A SoundFont bank with the same number has no special meaning on its own.

For XGlite, choose `.xgLite` (PSR-E373 voice list) or `.xgLiteExtended` (PSR-E473 voice list). Both implement the receive controls in the MIDI charts of both keyboards, approximate reverb and chorus and preserve Master Tuning across GM System On. Each has its own drum and SFX-kit addresses. Select the profile explicitly, since a normal XG reset does not identify the keyboard. Both profiles retain all 128 GM base programs. The 339/458 voice lists describe MIDI addresses, and the supplied SoundFont determines the sounds. Use a mapping with the same profile to override a choice.

For MT-32 or CM-32L sequences use `.mt32`, `NEIRO_MT32` or `--profile mt32`. This also covers the LA section of the CM-64. Channels 2–9 start with a 12-semitone bend range and channel 10 receives rhythm. Other channels start disabled. Query slots 1–9 on A and 17–25 on B even after channel reassignment. Bank 127 and kit 128:127 take priority over GM substitutions. Model 16h system messages support tuning, reverb, channel assignment, master volume and reset. Uploaded timbres are ignored. Custom instruments, LA synthesis and the CM-64 PCM section are outside this approximation.

With an initial profile of `.automatic` or `.mt32`, an MT-32 reset selects MT-32 even after a GM, GS or XG song. In dual mode it resets only the receiving module. Other supported system writes can select MT-32 while the current mode is still automatic. They leave active GM, GS and XG songs alone.

Use `neiro resolve` with zero-based decimal CC0, CC32 and program numbers. It prints the actual SF2 address, resolution and any substitution reason. `--channel 1...16` defaults to 2 for MT-32 and 1 otherwise. The player, renderer, probe and resolver accept `--profile` and `--map` with the latter pointing to a [JSON configuration](../Examples/Mappings/Custom.json). A command-line profile overrides the starting mode. Each rule matches the effective map, kind, variation and program. Variation is CC0 in GS, CC32 for GM2 melodic and XG voices, and zero for GM1, MT-32 and kits. A null target mutes an address. Targets must exist in the loaded bank.

```swift
let settings = try MIDIConfiguration(contentsOf: settingsURL)
let synth = try Synthesizer(soundFont: bank, configuration: settings)
synth.send([0xB0, 0, 8, 32, 1, 0xC0, 3], port: .b)
if let s = synth.selection(channel: 0, port: .b) {
    print(s.map, s.kind, s.resolution, s.reason as Any, s.target as Any)
}
```

Pass the same configuration to `MIDIPlayer.play` or `MIDIRenderer`. A successful `configure(_:)` replaces the rules and resets playback. Invalid configurations preserve the existing rules and active voices. The C equivalents are `neiro_synth_configure`, `neiro_synth_send_port` and `neiro_synth_selection`. Use part indices 0–15 for A and 16–31 for B. Default calls send to A. Render the combined signal once per block.

### Keyboard ranges and missing instruments

Enable `MIDIConfiguration.extendMelodicRange`, `--extend-range` or `NEIRO_EXTEND_MELODIC_RANGE` to play beyond the recorded edges of a pitched preset. The default is off. The edge supplies the samples. Pitch and Note Off follow the original key. Gaps within a preset, fixed keys, velocity limits and percussion mappings stay in place. Check the actual lookup key with `noteTarget`.

Full XG accepts MSB 126 and 127 on protected rhythm parts. A missing Sakura kit can draw on recognized Asian or standard percussion for keys 36 through 58. An XG singing part at MSB 82, LSB 0 can play the melody using a matching preset in bank 10496 or a `.sg` mapping for its program. It stays silent without one. Lyrics and singing synthesis are outside the sampled implementation. XGlite keeps its own kit lists.

Each SG part plays [a single melodic line](https://jp.yamaha.com/files/download/other_assets/5/321735/read_sg.pdf#page=10). A playable attack keeps all its SF2 layers and fades the previous SG note over at most 5 ms, even with the pedal down. A key or velocity outside the preset leaves the current note alone. Releasing a newer key does not retrigger an older one.

For [SG Part Assign](https://www.manualowl.com/m/Yamaha/MU128/Manual/521279?page=49), send `F0 43 1n 4C 70 01 ss pp F7` in hex. NeiroKit accepts board slots `00` through `07` independently of VL, parts `00` through `0F`, and `7F` to detach. Assignments follow the destination part if its receive channel changes. Any part can use SG until the first valid assignment. After that, only parts with a board accept SG strikes, with one melody per part. Detaching the last board from a part fades its SG notes. An unassigned part may still report an SG selection, while `noteTarget` returns `nil`. An XG reset restores implicit routing. Note Filter (`71`) is unsupported.

In GS, a recognized kit without High Q or Slap can borrow those keys from a standard kit. When Dance is absent in SC-88 and SC-88Pro mode, NeiroKit can combine Electronic and TR-808 sounds. Dedicated kits and explicit assignments keep priority.

## GS user settings

A GS song can set up a new instrument, kit or effect and recall it by number. NeiroKit accepts the individual DT1 messages in the [SC-88Pro MIDI implementation](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=202). Send them before the program change or effect selection. Both MIDI inputs share the user settings within a single synthesizer. The selected SoundFont remains unchanged.

| Setting | DT1 addresses in hex | Selection in MIDI numbers |
| --- | --- | --- |
| 256 instruments | `20 b0 pp` to `20 bA pp` | CC0 64 or 65, program 0–127, SC-88 or SC-88Pro map |
| Two kits | `21 d0 00` and `21 d1 rr` to `21 dC rr` | Rhythm part, CC0 0, program 64 or 65 on either map |
| 64 insertions | `22 00 ss` and `22 03 ss` to `22 16 ss` | Write type `40 ss` to `40 03 00` on the SC-88Pro |

Here `b` and `d` are 0 or 1. The other digits identify a program (`pp`), input key (`rr`) or effect slot (`ss`, 00–3F). The source map, variation and program determine the base instrument. The eight offsets add to the part's vibrato, filter and envelope controls. An explicit mapping for the user number takes precedence. A kit can select a different source preset and note for each key. Use `noteTarget` to inspect an individual strike. Recall a stored insertion to apply its edits while keeping the part assignments and routing.

GS Reset preserves this memory. The host's `reset()` clears it. Full parameter dumps at `28`–`2B`, user patches and replies to dump requests remain unsupported. See the [Swift example](MIDI.md#音色を作って選ぶ).

## Streaming and offline audio

```swift
let synth = try Synthesizer(soundFont: bank, sampleRate: 48_000)
synth.send([0xC0, 0, 0x90, 60, 100])
let attack = synth.render(frames: 24_000)
synth.send([0x80, 60, 0])
let tail = synth.render(frames: 48_000)
```

Each array frame contains two Float32 samples in left, right order. Use `render(into:)` for interleaved PCM or `render(left:right:)` for separate channels. The corresponding `Synthesizer.mix` overloads add audio to an existing mix. For a sequence, `MIDIRenderer` schedules events at their sample positions and provides `writeWave(to:)` for offline export. The native player and WAV writer use a linked stereo limiter. The raw render API preserves mix headroom and can exceed ±1.

For either channel layout, pass a stereo Float32 `AVAudioPCMBuffer` at the same rate as the synth or renderer. `try renderer.render(into: buffer)` fills up to the buffer's capacity, sets `frameLength` and returns the valid frame count. A short final block is normal. Stop scheduling when the count is zero. `try synth.mix(into: buffer)` adds to the current `frameLength`. Reuse each buffer after its consumer has finished with it.

`synth.advance(frames:)` advances voice positions, envelopes and modulation without reading samples or producing PCM. Apply incoming MIDI at the same boundaries as for rendered audio. `renderer.advance(frames:)` also processes scheduled events and returns the actual distance advanced. A nonzero skip discards effect tails and filter history. Surviving voices fade in over 2 ms. For continuous effect tails, render the skipped interval into a scratch buffer.

## Saving MIDI state

Call `let saved = try synth.snapshot()` and `try synth.restore(saved)` on a serialized control path. Save your transport position separately. A snapshot preserves both input parsers, modes, routing, tone requests, controllers, tuning, drum edits and effects parameters. It includes any incomplete SysEx message. Keep this data local to the user.

Restoring stops sounding voices and clears effect tails. The target keeps its SoundFont, mapping rules, preferred reset mode, device number, sample rate, polyphony and output gain. MIDI addresses resolve again against this configuration. An unavailable direct preset becomes silent. If restoration fails, playback continues unchanged.

In C, allocate the byte count returned by `neiro_synth_snapshot_size(synth)`. Store exactly the number of bytes returned by `neiro_synth_snapshot(synth, buffer, capacity)`. Pass that size to `neiro_synth_restore(synth, buffer, size)`, which returns 1 on success. All three return 0 on failure. Version 1 is a fixed length, little-endian format with a payload CRC. The engine continues to read and write version 1 for earlier settings. GM2 and XGlite profiles, SG or VL selections and assignments, VL edits, non-default GS insertion settings, equalizer edits, additional XG effects, voice reservations or controller settings and incomplete SysEx payloads longer than 1,024 bytes require version 2. Restoring an active GM2 receiver on either port requires NeiroKit 0.51 or later. Recheck the required buffer size before saving. Versions before 0.9 reject version 2. Version 0.9 rejects snapshots with new optional XG sections. The 16-byte GS return section (bit 13) needs 0.14 or later. Restoring non-default VL level or cutoff scaling (bit 24, four bytes) requires NeiroKit 0.31 or later. Restoring a separate VL scale or pitch envelope (bit 23, 256 bytes) or an AD1/AD2 effect destination requires NeiroKit 0.23 or later. Older snapshots use the regular XG part settings for VL pitch. A snapshot with VL part assignments requires NeiroKit 0.22 or later. The order of currently held keys is transient. GS user settings in snapshots require 0.21 or later. Restoring an SG selection requires 0.20 or later. Explicit SG assignments (bit 25, eight bytes) require 0.36 or later. An all-off assignment is preserved. Older snapshots keep implicit SG routing. Save your import list and range option in your own settings. Restoring VL controls, MU settings or Internal voice references requires 0.19 or later. Preserve your local mappings and VL substitution option separately. Use 0.18 or later to restore GS Limited Multi and the optional XG master tuning reference (bit 14, one byte). Saved kits keep their per-key groups when restored. Resetting the synth loads the current factory groups. The APIs may allocate temporary memory.

For a keyboard layered over an incoming MIDI byte stream, call `synth.sendChannelMessage(0x90, 69, 100, port: .a)` or `neiro_synth_send_channel(synth, 0, 0x90, 69, 100)`. This applies a complete MIDI 1.0 channel message immediately and preserves the receiver's running status, pending data and partial SysEx. After restoring settings, use the same call to strike keys tracked by the host. For a note held by the sustain pedal, send Note On followed by Note Off with CC64 still down. Each note starts from its attack. Host messages do not renew Active Sensing. Serialize calls with rendering. See the [host example](Host.md#受信中のデータを保ったまま鍵を鳴らす) and [snapshot compatibility check](../Scripts/test-snapshots.sh).

## C host integration

Use `#include <NeiroCore.h>` with the SwiftPM product. Open a bank with `neiro_bank_open`, pass it to `neiro_synth_create` and release the bank handle with `neiro_bank_free`. The synth retains the mapping. Before sending an event, render the elapsed time under the previous MIDI state.

```c
#include <NeiroCore.h>

void mix_then_send(NeiroSynth *synth, int32_t *stereo, size_t elapsed_frames, uint8_t byte) {
    neiro_synth_mix_i32(synth, stereo, elapsed_frames);
    neiro_synth_write(synth, byte);
}
```

This mixer adds a signal at 16-bit PCM scale to a signed 32-bit stereo buffer. The Float32 equivalents are `neiro_synth_mix_f32` for interleaved PCM and `neiro_synth_mix_planar` for separate channels. To overwrite the destination, use `neiro_synth_render` or `neiro_synth_render_planar`. Release the synth with `neiro_synth_free`. See [NeiroPort.c](../Examples/NP2A/NeiroPort.c) for an adapter with guest-clock synchronization, reset and disconnect handling.

A bank can be shared by independent synths. Serialize calls to each synth and renderer. Keep the mapped SF2 file unchanged while it is open. Reading samples can cause page faults. Use a producer or emulation thread for ordinary synths. For real-time rendering prepare presets with `neiro_bank_prepare` and create a `NeiroLive` that takes ownership of the synth on success.

Use `neiro_bank_open_ex` or `neiro_bank_open_fd` with `NEIRO_BANK_MAPPED` or `NEIRO_BANK_COPY`. The file descriptor stays open at its original offset. `neiro_bank_open_memory` copies the data. These calls, `neiro_synth_create_ex` and `neiro_synth_configure_ex` accept an optional `NeiroErrorInfo *`. Use the stable code for localization. The zero-based rule index is `SIZE_MAX` when no rule applies. See the [host guide](Host.md) for details.

Use `neiro_synth_advance` to skip audio. To set a mix level, start with a full-scale mono voice at velocity 127, CC7 and CC11 at 127, centered pan, maximum master volume and no extra attenuation or effects. Each channel peaks at gain divided by √2. The default gain of 0.5 gives −9.03 dBFS. The generated test bank has half-scale samples, giving −15.05 dBFS or about 5,793 at PCM16 scale. `neiro_synth_mix_i32` adds zero for NaN and saturates infinities at the Int32 limits. Limit the final sum before converting to PCM16.

## SoundFont playback in 0.21

**SF2 controller range.** Linear unipolar CC and pressure sources now use `n / 128` or `(127 - n) / 128`, including when they scale another source. At 127 the default CC91 and CC93 routes contribute 19.84375% to the respective effect sends, as specified in [SF2 2.04 §§8.4.8–9](https://musescore.org/sites/musescore.org/files/2023-01/sfspec24.pdf#page=44). The built-in pan, volume, pitch bend and profile-specific GS and XG wheel depths are unchanged. See the [held-note test](../Tests/NeiroKitTests/LinearSourceTests.swift).

**SoundFont tremolo.** [Generator 13](https://musescore.org/sites/musescore.org/files/2023-01/sfspec24.pdf#page=32) sets a depth in centibels. Following the Sound Blaster behavior in [test 5](https://github.com/mrbumpy409/SoundFont-Spec-Test#test-5-modulation-lfo), a 6 dB tremolo can recover up to 6 dB of attenuation. At full level only the downward excursion remains. This limit applies separately to each SF2 layer. A mix can still exceed full scale. The [tests](../Tests/NeiroKitTests/VolumeLFOTests.swift) exercise attack, expression edits, seek fades and the separate XG AMOD control.

**SF2 sample placement.** Each layer now advances from its own first sample. This prevents a large file offset from reducing the precision of the playback cursor during sustained notes. Moving identical samples within the file preserves the waveform. Hashes from earlier versions can change. The [placement test](../Tests/NeiroKitTests/SamplePositionTests.swift) compares mapped and prepared samples at both bit depths.

**SF2 modulation release.** [Generator 30](https://musescore.org/sites/musescore.org/files/2023-01/sfspec24.pdf#page=33) sets the time to go from full modulation to zero. A one-second setting at half depth returns pitch and cutoff to their base values in half a second. Earlier versions took the full second. This can change note tails and mix peaks. The volume envelope and onset frame stay the same. The [tests](../Tests/NeiroKitTests/ModulationEnvelopeTests.swift) use a generated bank.

[Volume envelope sustain](https://musescore.org/sites/musescore.org/files/2023-01/sfspec24.pdf#page=34) is bounded after adding the signed preset offset. A negative result can restore the peak level but cannot amplify the sound or cancel a separate initial attenuation. The [live and offline test](../Tests/NeiroKitTests/AttenuationTests.swift) checks both paths.

## Compatibility

- SMF formats 0 and 1, tempo changes, PPQ and SMPTE timing, split SysEx events and up to two MIDI ports per file (FF 21).
- Two independent 16-channel input streams, 32 parts, running status, percussion, pitch bend, RPN, NRPN, pressure, modulation, portamento, volume, expression, pan, sustain and sostenuto.
- GM1, selected GS and XG messages, receive switches, master and part parameters, shared drum setups, per-key edits, GS two-band part EQ and XG five-band master EQ, GS delay, the shared SC-88Pro insertion and the five XG effect blocks described below. Instrument aliases and effects are approximations. See the [MIDI support table](MIDI.md) for limitations and the device manuals used for testing.
- [GS part controllers](MIDI.md#gs-のパートごとのコントローラー) for the wheel, bend, channel pressure, poly pressure and two assignable CCs. Each has eleven destinations including two LFOs. The initial GS vibrato range is 10 cents on the wheel and zero on pressure. LFO curves and depths approximate the [SC-88Pro ranges](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=200). Custom SoundFont routes continue to work. Snapshots with changed assignments or depths require 0.13 or newer. Bend range continues to use RPN 0. Original SC-55 and undetermined automatic mode also accept a contiguous run in one row, as in [Roland’s layer example](https://cdn.roland.com/assets/media/pdf/SoundCanvas_MIDI_Depths.pdf#page=5), or the pair of CC numbers from `40 1x 1F`. Invalid rows are skipped in full. For later GS profiles send individual parameters.
- [GS system effects](../Tests/NeiroKitTests/GSSystemTests.swift). In `40 01 xx`, send `30` to recall a full reverb program or `31` to change its character while keeping the level and time. The echo and panning echo programs use CC91 independently of CC94. Addresses `32`, `39` and `51` darken the inputs to reverb, chorus and delay. Address `37` adds up to 127 ms before reverb. The original SC-55 and dual mode omit pre-delay and the CC94 delay. SC-55 and automatic mode allow `36` to send reverb into chorus. Feedback is bounded when also sending chorus back into reverb.
- [SC-88Pro](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=178) insertion. Send GS DT1 to `40 4x 22` to assign parts and `40 03 00` to select the two-byte type. The [tests](../Tests/NeiroKitTests/GSProgramsTests.swift) exercise all 64 selections, including series, parallel and multi effects. Rotary Multi accepts `03 00` and `02 0C`. Controller assignments at `40 03 1B` and `1D` accept CC1–95, channel pressure and pitch bend. Version 2 snapshots containing the new types or control settings require NeiroKit 0.11 or later. Spatial cues, distortion, dynamics, noise and time effects are approximations. Delay and pitch shifter returns have a soft ceiling above full scale in their feedback loops. The first tap and direct path remain linear. The raw mix can exceed full scale.
- Standalone GS pitch shifters, Keyboard Multi and XG Variation Pitch Change align overlapping windows using past audio. They separate new attacks during sustained notes without lookahead. Chaining other XG inserts before Pitch Change disables the attack separation. Programmed pre-delay still applies. See the [timing and frequency tests](../Tests/NeiroKitTests/PitchShifterTests.swift).
- XG reverb (12 programs), chorus (14), Variation (70) and two insertions (43 each), based on the [MU100 program tables](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=4). Counts exclude bypass and off. [The selection test](../Tests/NeiroKitTests/XGProgramsTests.swift) checks that each of the 182 selections processes a synthetic input. It does not measure similarity to hardware. Analog models, modulation depths, filters and reflections are approximate. Microphone harmony is unsupported.
- Assign both insertions and Variation to the same part to chain them in that order. In system mode, Variation uses CC94. CC91 and CC93 feed the reverb and chorus and add to the SF2 sends. For layered voices sharing a nonlinear insert, the send uses a gain-weighted average across the active layers. You can map the wheel, bend, channel and poly pressure, AC1 and AC2 to pitch, filter, amplitude and LFO depths. The XG default channel pressure route no longer adds vibrato.
- [XG pitch envelopes](MIDI.md#xg-のピッチエンベロープ). Multi Part `08 nn 69` through `6C` set the initial pitch, attack time, release pitch and release time. The SF2 approximation uses 37.5 cents per step and a 40 ms center time that doubles every ten steps. The release follows the pedals. Drums and XGlite ignore this envelope.
- [XG part and drum EQ](MIDI.md#xg-のパートとドラムの音質調整) with two shelves and a high-pass filter. Parameter changes, NRPN and bulk dumps share the same values. Each SoundFont layer has separate filter history before panning and sends.
- XG Native Bulk Dump input in XG mode. The engine checks the device, block address, byte count and checksum. It applies supported fields of the system, reverb, chorus, Variation, both insertions, multi EQ, multi part settings, drum keys and their EQ and filter blocks. See the [Yamaha MU100 data format](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=36). XGlite ignores these messages. There is no outbound dump service.
- Uncompressed SF2 with 16-bit or 24-bit samples, layered zones, loops, envelopes, LFOs, filters, common modulators, exclusive classes, 32-tap resampling, chorus and reverb. The default limit is 64 sample voices for live instruments and 256 for ordinary synths, configurable up to 1,024. Layers use separate voices.
- SF3, DLS and SMF format 2 are unsupported.

## Verification

`swift test` and `swift test -c release` use mathematically generated samples and MIDI data. `Scripts/test-ios.sh --build-only` compiles the libraries, SwiftUI example and tests for iOS and iOS Simulator. With an iPhone runtime installed, `Scripts/test-ios.sh --simulator` runs the suite in a simulator. Set `NEIRO_SIMULATOR_ID` to select a specific simulator. The following optional settings enable local Mac tests individually.

```sh
NEIRO_SF2="/path/to/bank.sf2" \
NEIRO_NP2_ROOT="$HOME/Github/NP2_mac" \
NEIRO_AUDIO_TEST=1 \
swift test -c release
```

For a GM bank, `NEIRO_GM_SF2="/path/to/bank.sf2" swift test -c release --filter externalGeneralMIDISoundSet` also renders the 128 programs and 47 percussion keys at velocities 40, 100 and 127. Check unusual key ranges or intentionally silent layers separately.

To test output loss alone, run `NEIRO_AUDIO_TEST=1 swift test -c release --filter PlaybackRouteTests`. The tests stop their own muted engine, resume across two changes, handle a notification after engine restart, stop, cancel or replace a waiting song and check the default error behavior. They leave the system output unchanged.

The external bank test looks for finite, nonzero PCM from each preset at several velocities. It can flag intentionally silent patches. The audio test uses a muted player node on a real output device. The NP2A test compiles the checked-out MPU-98II and mixer sources in a temporary directory. To exercise the adapter with your own bank, run `Examples/NP2A/check.sh "$HOME/Github/NP2_mac" /path/to/bank.sf2`. Pass `.build/NeiroKit.xcframework` as the third argument to test the packaged framework.

The [MIT license](../LICENSE) covers NeiroKit. SoundFonts, songs and host applications remain under their respective terms.
