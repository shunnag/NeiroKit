#!/bin/bash
# Local fault injection uses a separate executable, outside the library or app.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/neiro-core.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
swift build -c release --product neiro
cli=$(swift build -c release --show-bin-path)/neiro
"$cli" make-test-bank "$work/sine.sf2"
"$cli" make-test-bank "$work/other.sf2" --name "Second Set"
"$cli" inspect "$work/other.sf2" | grep -F 'Second Set · 16-bit · 3 presets'
if "$cli" make-test-bank "$work/sine.sf2" --name "Overwrite" 2>/dev/null ||
   "$cli" make-test-bank "$work/invalid.sf2" --name 2>/dev/null; then
    echo "Unexpected success creating an existing file or using a missing name" >&2
    exit 1
fi
test ! -e "$work/invalid.sf2"
"$cli" inspect "$work/sine.sf2" | grep -F 'Neiro Sine · 16-bit · 3 presets'
target="$(uname -m)-apple-macos15.0"
xcrun swiftc -O -whole-module-optimization -target "$target" -swift-version 6 \
    -DNEIRO_ENGINE_TESTS -module-name NeiroEngine -parse-as-library -I Sources/NeiroCore/include \
    Sources/NeiroEngine/*.swift Tests/NeiroCoreChecks/*.swift -o "$work/HostChecks"
"$work/HostChecks" "$work/sine.sf2"

# Independently link external C++ and Objective-C++ clients against the
# production engine, without any allocation failure hooks.
Scripts/compile-engine.sh "$work/Engine.o"
flags=(-std=c++17 -O2 -mmacosx-version-min=15.0 -Wall -Wextra -Wpedantic -ISources/NeiroCore/include)
xcrun clang++ "${flags[@]}" -c Tests/NeiroCoreChecks/LiveChecks.cpp -o "$work/LiveChecks.o"
xcrun swiftc -target "$target" "$work/Engine.o" "$work/LiveChecks.o" -lc++ -o "$work/LiveChecks"
"$work/LiveChecks" "$work/sine.sf2"
xcrun clang++ "${flags[@]}" -fobjc-arc -ISources/NeiroAudio -ISources/NeiroAudio/include \
    -c Tests/NeiroCoreChecks/LimiterChecks.mm -o "$work/LimiterChecks.o"
xcrun swiftc -target "$target" "$work/Engine.o" "$work/LimiterChecks.o" -lc++ \
    -framework AVFAudio -framework Foundation -o "$work/LimiterChecks"
"$work/LimiterChecks"

# A target depending on the C header alone would compile and then fail at
# link time. Verify that the product also supplies its Swift implementation.
ln -s "$PWD" "$work/NeiroKit"
mkdir -p "$work/Sources/CHost"
cp Tests/NeiroCoreChecks/PackageClient.c "$work/Sources/CHost/main.c"
cat > "$work/Package.swift" <<'SWIFT'
// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "Consumer",
    platforms: [.macOS(.v15)],
    dependencies: [.package(path: "NeiroKit")],
    targets: [
        .executableTarget(name: "CHost", dependencies: [
            .product(name: "NeiroCore", package: "NeiroKit")
        ])
    ])
SWIFT
swift run --package-path "$work" -c release CHost "$work/sine.sf2"
