#!/bin/bash
# Build a self-contained dynamic framework for macOS, iOS and iOS Simulator.
set -euo pipefail
cd "$(dirname "$0")/.."
release=$(Scripts/bundle-version.sh)
build=$(Scripts/bundle-version.sh --build)
mkdir -p .build
work=$(mktemp -d "$PWD/.build/framework.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
bundle="$work/NeiroKit.xcframework"

# Only the public C ABI header is installed in each framework slice.
mkdir "$work/core"
cp Sources/NeiroCore/include/NeiroCore.h "$work/core"
cp Sources/NeiroAudio/include/NeiroAudio.h "$work/core"
cat > "$work/core/module.modulemap" <<'MAP'
module NeiroCore {
    header "NeiroCore.h"
    export *
}
module NeiroAudio {
    header "NeiroAudio.h"
    export *
}
MAP

build_variant() {
    local sdk_name=$1 platform=$2 triple=$3 module=$4 minimum=$5
    shift 5
    local sdk root framework version resources modules info_key arch dir
    local -a binaries=()
    sdk=$(xcrun --sdk "$sdk_name" --show-sdk-path)
    root="$work/$sdk_name"
    framework="$root/NeiroKit.framework"
    if [[ $sdk_name == macosx ]]; then
        version="$framework/Versions/A"
        resources="$version/Resources"
        info_key=LSMinimumSystemVersion
        mkdir -p "$resources"
        ln -s A "$framework/Versions/Current"
        for name in Headers Modules Resources NeiroKit; do
            ln -s "Versions/Current/$name" "$framework/$name"
        done
    else
        version="$framework"
        resources="$framework"
        info_key=MinimumOSVersion
    fi
    modules="$version/Modules/NeiroKit.swiftmodule"
    mkdir -p "$version/Headers" "$modules"
    cp "$work/core/NeiroCore.h" "$version/Headers/"
    cp LICENSE "$resources/LICENSE"
    cp Sources/NeiroEngine/PrivacyInfo.xcprivacy "$resources/"
    cat > "$version/Modules/module.modulemap" <<'MAP'
framework module NeiroKit {
    umbrella header "NeiroCore.h"
    export *
}
MAP
    cat > "$resources/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>io.github.shunnag.NeiroKit</string>
    <key>CFBundleName</key><string>NeiroKit</string>
    <key>CFBundleExecutable</key><string>NeiroKit</string>
    <key>CFBundlePackageType</key><string>FMWK</string>
    <key>CFBundleVersion</key><string>$build</string>
    <key>CFBundleShortVersionString</key><string>$release</string>
    <key>CFBundleSupportedPlatforms</key><array><string>$platform</string></array>
    <key>$info_key</key><string>$minimum</string>
</dict></plist>
PLIST
    plutil -lint "$resources/Info.plist"
    for arch in "$@"; do
        echo "Building $sdk_name $arch"
        dir="$root/$arch"
        mkdir "$dir"
        Scripts/compile-engine.sh "$dir/Engine.o" "$sdk_name" "$arch-apple-$triple"
        xcrun --sdk "$sdk_name" clang -target "$arch-apple-$triple" -isysroot "$sdk" -O3 \
            -fobjc-arc -I"$work/core" -c Sources/NeiroAudio/Audio.m -o "$dir/Audio.m.o"
        xcrun --sdk "$sdk_name" swiftc -target "$arch-apple-$triple" -sdk "$sdk" -I "$work/core" -swift-version 6 -O \
            -parse-as-library -whole-module-optimization -enable-library-evolution \
            -module-name NeiroKit -emit-module -emit-module-path "$dir/NeiroKit.swiftmodule" \
            -emit-module-interface-path "$modules/$arch-apple-$module.swiftinterface" \
            -emit-library -Xlinker -install_name -Xlinker "@rpath/${version#"$root/"}"/NeiroKit \
            -Xlinker -unexported_symbol -Xlinker '_$s11NeiroEngine*' \
            -Xlinker -unexported_symbol -Xlinker '_nk_*' \
            Sources/NeiroKit/*.swift "$dir"/*.o -framework AVFAudio -framework CoreMIDI -o "$dir/NeiroKit"
        binaries+=("$dir/NeiroKit")
    done
    xcrun lipo -create "${binaries[@]}" -output "$version/NeiroKit"
    codesign --force --sign - --timestamp=none "$framework"
}

# Never combine device and simulator binaries with lipo, even on Apple silicon.
build_variant macosx MacOSX macosx15.0 macos 15.0 arm64 x86_64
build_variant iphoneos iPhoneOS ios18.0 ios 18.0 arm64
build_variant iphonesimulator iPhoneSimulator ios18.0-simulator ios-simulator 18.0 arm64 x86_64
xcodebuild -create-xcframework \
    -framework "$work/macosx/NeiroKit.framework" \
    -framework "$work/iphoneos/NeiroKit.framework" \
    -framework "$work/iphonesimulator/NeiroKit.framework" \
    -output "$bundle"

# Check public interfaces from the packaged slices, without our build module map.
cat > "$work/client.swift" <<'SWIFT'
import AVFAudio
import Foundation
import NeiroKit
let song = try MIDIFile(events: [.init(time: 0, bytes: [0x90, 60, 100], port: 1)], duration: 1)
precondition(song.events.first?.port == MIDIPort.b.rawValue)
let options = MIDIConfiguration(profile: .sc88Pro, mappings: [
    .init(map: .xg, kind: .sfx, program: 2, target: nil)
])
let saved = try JSONEncoder().encode(options)
let restored = try JSONDecoder().decode(MIDIConfiguration.self, from: saved)
precondition(restored == options)
@MainActor func play(_ player: MIDIPlayer, _ file: MIDIFile, _ font: SoundFont) async throws {
    if player.isWaitingForOutput {
        player.resume()
    } else {
        player.pausesOnOutputChange = true
        try await player.play(file, soundFont: font)
    }
}
func render(_ reference: inout SoundFontReference, _ buffer: AVAudioPCMBuffer) throws {
    let font = try reference.open(storage: .copy)
    let patches = try SoundFontImport.parseList("0:0=8:107,0:0=96:107")
    _ = try font.importing(presets: patches, from: font)
    let keys = try SoundFontKeyMapping.parseList("48=36,50=38")
    _ = try font.overlaying(presets: patches, from: font, keys: keys)
    _ = try font.requiredPresets(for: song, configuration: options)
    let ready = try font.preparing(for: song, configuration: options)
    let renderer = try MIDIRenderer(file: song, soundFont: ready, configuration: options)
    _ = renderer.synthesizer.noteTarget(key: 60, velocity: 100, port: .b)
    _ = renderer.advance(frames: 10)
    renderer.synthesizer.advance(frames: 100)
    let saved = try renderer.synthesizer.snapshot()
    try renderer.synthesizer.restore(saved)
    precondition(renderer.synthesizer.sendChannelMessage(0x90, 69, 110, port: .a))
    try renderer.synthesizer.configure(.init(profile: .mt32))
    try renderer.render(into: buffer)
    try renderer.synthesizer.mix(into: buffer)
}
func live(_ font: SoundFont) throws -> AVAudioSourceNode {
    let instrument = try LiveInstrument(soundFont: font, preset: .init(bank: 0, program: 0), sampleRate: 48_000)
    precondition(!instrument.refreshesInputDuringRender)
    instrument.refreshesInputDuringRender = true
    precondition(instrument.refreshesInputDuringRender)
    instrument.send(0x90, 69, 100)
    let chord: [UInt8] = [0xc0, 1, 0x90, 60, 100, 0x90, 64, 100]
    precondition(instrument.sendChannelMessages(chord, port: .b))
    precondition(chord.withUnsafeBufferPointer { instrument.sendChannelMessages($0) })
    return instrument.makeSourceNode()
}
SWIFT
cat > "$work/client.c" <<'C'
#include <NeiroKit/NeiroCore.h>
int main(void) {
    char error[128] = {0};
    NeiroSelection out = {0};
    NeiroErrorInfo info = {0};
    if (neiro_bank_open_fd(-1, NEIRO_BANK_COPY, &info) || info.code == NEIRO_OK) return 1;
    if (neiro_bank_open_memory(NULL, 0, &info) || info.code == NEIRO_OK) return 1;
    if (neiro_bank_required_sample_bytes(NULL, NULL, 0, &info) || info.code == NEIRO_OK) return 1;
    if (neiro_bank_prepare(NULL, NULL, 0, 0, &info) || info.code == NEIRO_OK) return 1;
    if (neiro_bank_import_presets(NULL, NULL, NULL, 0, 0, &info) || info.code == NEIRO_OK) return 1;
    NeiroPresetImport patch = {{0, 0}, {8, 107}};
    if (neiro_bank_import_mapped_presets(NULL, NULL, &patch, 1, 400, &info) || info.code != NEIRO_ERROR_ARGUMENT) return 1;
    NeiroKeyMapping key = {48, 36};
    if (neiro_bank_overlay_presets(NULL, NULL, &patch, 1, &key, 1, 400, &info) || info.code != NEIRO_ERROR_ARGUMENT) return 1;
    if (neiro_bank_decoded_bytes(NULL)) return 1;
    if (neiro_live_create(NULL, NULL, &info) || info.code == NEIRO_OK) return 1;
    if (neiro_live_send(NULL, 0, 0x90, 69, 100, 0)) return 1;
    neiro_live_set_input_refresh(NULL, 1);
    if (neiro_live_input_refresh(NULL)) return 1;
    const uint8_t chord[] = {0x90, 60, 100, 0x90, 64, 100};
    if (neiro_live_send_channels(NULL, 0, chord, sizeof(chord), 0)) return 1;
    neiro_live_render_planar(NULL, NULL, NULL, 0, 0);
    if (neiro_synth_create_ex(NULL, 48000, 64, &info) || info.code == NEIRO_OK) return 1;
    if (neiro_synth_configure_ex(NULL, NEIRO_XG, 0, NULL, 0, &info)) return 1;
    neiro_synth_advance(NULL, 1);
    if (NEIRO_MT32 != 7 || neiro_synth_snapshot_size(NULL)) return 1;
    if (neiro_synth_snapshot(NULL, NULL, 0) || neiro_synth_restore(NULL, NULL, 0)) return 1;
    if (neiro_synth_configure(NULL, NEIRO_SC55, 0, NULL, 0)) return 1;
    if (neiro_synth_selection(NULL, 16, &out)) return 1;
    NeiroNoteTarget note;
    if (neiro_synth_note_target(NULL, 16, 60, 100, &note)) return 1;
    if (neiro_synth_scan_presets(NULL, 0, NULL, 0, NULL, 0)) return 1;
    if (neiro_synth_send_channel(NULL, 1, 0x92, 69, 110)) return 1;
    neiro_synth_write_port(NULL, 1, 0xff);
    neiro_synth_render_planar(NULL, NULL, NULL, 0);
    neiro_synth_mix_planar(NULL, NULL, NULL, 0);
    neiro_synth_mix_f32(NULL, NULL, 0);
    return neiro_bank_open(NULL, error, sizeof error) != NULL || error[0] == 0;
}
C
check_variant() {
    local search="$bundle/$1" sdk_name=$2 sdk triple=$3 arch target
    sdk=$(xcrun --sdk "$sdk_name" --show-sdk-path)
    shift 3
    codesign --verify --strict "$search/NeiroKit.framework"
    local manifest="$search/NeiroKit.framework/PrivacyInfo.xcprivacy"
    if [[ $sdk_name == macosx ]]; then
        manifest="$search/NeiroKit.framework/Versions/A/Resources/PrivacyInfo.xcprivacy"
    fi
    local plist="${manifest%/*}/Info.plist"
    test "$(plutil -extract CFBundleVersion raw "$plist")" = "$build"
    test "$(plutil -extract CFBundleShortVersionString raw "$plist")" = "$release"
    plutil -lint "$manifest"
    cmp Sources/NeiroEngine/PrivacyInfo.xcprivacy "$manifest"
    for arch in "$@"; do
        target="$arch-apple-$triple"
        echo "Linking clients for $target"
        xcrun --sdk "$sdk_name" swiftc -target "$target" -sdk "$sdk" -F "$search" -framework NeiroKit \
            -Xlinker -rpath -Xlinker "$search" "$work/client.swift" -o "$work/swift-client"
        xcrun --sdk "$sdk_name" clang -target "$target" -isysroot "$sdk" -F "$search" -framework NeiroKit \
            -Xlinker -rpath -Xlinker "$search" "$work/client.c" -o "$work/c-client"
        if [[ $target == "$(uname -m)-apple-macosx"* ]]; then
            "$work/swift-client"
            "$work/c-client"
        elif [[ $sdk_name == iphoneos ]]; then
            xcrun --sdk "$sdk_name" swiftc -target "$target" -sdk "$sdk" -F "$search" -swift-version 6 \
                -DNEIRO_LIVE_EXAMPLE -typecheck Examples/iOS/SoundFontPlayerView.swift Examples/Live/*.swift
        fi
    done
}
check_variant macos-arm64_x86_64 macosx macosx15.0 arm64 x86_64
check_variant ios-arm64 iphoneos ios18.0 arm64
check_variant ios-arm64_x86_64-simulator iphonesimulator ios18.0-simulator arm64 x86_64
rm -rf .build/NeiroKit.xcframework
mv "$bundle" .build/
echo "$PWD/.build/NeiroKit.xcframework"
