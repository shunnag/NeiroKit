#!/bin/bash
# Build a self-contained universal dynamic framework without an Xcode project.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
work=$(mktemp -d "$PWD/.build/framework.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
sdk=$(xcrun --sdk macosx --show-sdk-path)
framework="$work/NeiroKit.framework"
version="$framework/Versions/A"
modules="$version/Modules/NeiroKit.swiftmodule"
mkdir -p "$version/Headers" "$version/Resources" "$modules"
cp Sources/NeiroCore/include/NeiroCore.h "$version/Headers/"
cp LICENSE "$version/Resources/LICENSE"
ln -s A "$framework/Versions/Current"
for name in Headers Modules Resources NeiroKit; do
    ln -s "Versions/Current/$name" "$framework/$name"
done
cat > "$version/Modules/module.modulemap" <<'MAP'
framework module NeiroKit {
    umbrella header "NeiroCore.h"
    export *
}
MAP
# The C++ implementation is private. Only the public C ABI goes into the framework.
cp Sources/NeiroCore/include/NeiroCore.h "$work"
cat > "$work/module.modulemap" <<'MAP'
module NeiroCore {
    header "NeiroCore.h"
    export *
}
MAP
cat > "$version/Resources/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>io.github.shunnag.NeiroKit</string>
    <key>CFBundleName</key><string>NeiroKit</string>
    <key>CFBundleExecutable</key><string>NeiroKit</string>
    <key>CFBundlePackageType</key><string>FMWK</string>
    <key>CFBundleVersion</key><string>2</string>
    <key>CFBundleShortVersionString</key><string>0.2.0</string>
    <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
</dict></plist>
PLIST
for arch in arm64 x86_64; do
    echo "Building $arch"
    target="$arch-apple-macosx13.0"
    dir="$work/$arch"
    mkdir "$dir"
    for src in Sources/NeiroCore/*.cpp; do
        xcrun clang++ -target "$target" -isysroot "$sdk" -O3 -std=c++17 \
            -ISources/NeiroCore/include -c "$src" -o "$dir/$(basename "$src").o"
    done
    xcrun swiftc -target "$target" -sdk "$sdk" -I "$work" -swift-version 6 -O \
        -parse-as-library -whole-module-optimization -enable-library-evolution \
        -module-name NeiroKit -emit-module -emit-module-path "$dir/NeiroKit.swiftmodule" \
        -emit-module-interface-path "$modules/$arch-apple-macos.swiftinterface" \
        -emit-library -Xlinker -install_name -Xlinker '@rpath/NeiroKit.framework/Versions/A/NeiroKit' \
        Sources/NeiroKit/*.swift "$dir"/*.o -lc++ -o "$dir/NeiroKit"
done
xcrun lipo -create "$work/arm64/NeiroKit" "$work/x86_64/NeiroKit" -output "$version/NeiroKit"
codesign --force --sign - --timestamp=none "$framework"
xcodebuild -create-xcframework -framework "$framework" -output "$work/NeiroKit.xcframework"
# Verify both APIs from the packaged files before replacing the previous build.
slice=$(find "$work/NeiroKit.xcframework" -name NeiroKit.framework -type d -print -quit)
search=$(dirname "$slice")
cat > "$work/client.swift" <<'SWIFT'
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
SWIFT
cat > "$work/client.c" <<'C'
#include <NeiroKit/NeiroCore.h>
int main(void) {
    char error[128] = {0};
    NeiroSelection out = {0};
    if (neiro_synth_configure(NULL, NEIRO_SC55, 0, NULL, 0)) return 1;
    if (neiro_synth_selection(NULL, 16, &out)) return 1;
    neiro_synth_write_port(NULL, 1, 0xff);
    return neiro_bank_open(NULL, error, sizeof error) != NULL || error[0] == 0;
}
C
xcrun swiftc -F "$search" -framework NeiroKit -Xlinker -rpath -Xlinker "$search" \
    "$work/client.swift" -o "$work/swift-client"
xcrun clang -F "$search" -framework NeiroKit -Wl,-rpath,"$search" \
    "$work/client.c" -o "$work/c-client"
"$work/swift-client"
"$work/c-client"
rm -rf .build/NeiroKit.xcframework
mv "$work/NeiroKit.xcframework" .build/
echo "$PWD/.build/NeiroKit.xcframework"
