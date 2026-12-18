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
# A 480-tick clip with GM On, Note On, Note Off and End of Track.
{
    printf 'MThd\x00\x00\x00\x06\x00\x00\x00\x01\x01\xe0'
    printf 'MTrk\x00\x00\x00\x16\x00\xf0\x05\x7e\x7f\x09\x01\xf7'
    printf '\x00\x90\x45\x7f\x81\x70\x80\x45\x00\x81\x70\xff\x2f\x00'
} > "$work/one.mid"
"$cli" verify-live "$work/sine.sf2" "$work/one.mid" |
    grep -E 'frames=24000 messages=3 sysex=1 .*diff=0 .*overruns=0'
# Two simultaneous pitches exercise stealing at a limit of one.
{
    printf 'MThd\x00\x00\x00\x06\x00\x00\x00\x01\x01\xe0'
    printf 'MTrk\x00\x00\x00\x0d\x00\x90\x3c\x64\x00\x90\x43\x64'
    printf '\x81\x70\xff\x2f\x00'
} > "$work/two.mid"
for limit in 1 2 1024; do
    "$cli" verify-live "$work/sine.sf2" "$work/two.mid" --profile xg --polyphony "$limit" |
        grep -E "frames=12000 .*diff=0 .*overruns=0 polyphony=$limit$" > "$work/verify-$limit.txt"
    "$cli" render "$work/sine.sf2" "$work/two.mid" "$work/out-$limit.wav" --profile xg --polyphony "$limit"
done
cmp "$work/out-2.wav" "$work/out-1024.wav"
if cmp -s "$work/out-1.wav" "$work/out-2.wav"; then
    echo "Voice limit did not change the chord" >&2
    exit 1
fi
for bad in 0 1025 1.5 --unknown; do
    if "$cli" verify-live "$work/sine.sf2" "$work/two.mid" --polyphony "$bad" 2>/dev/null; then
        echo "Unexpected polyphony $bad" >&2
        exit 1
    fi
done
if "$cli" probe "$work/sine.sf2" --polyphony 1 2>/dev/null; then
    echo "Unexpected voice limit accepted for probe" >&2
    exit 1
fi
target="$(uname -m)-apple-macos15.0"
xcrun swiftc -O -whole-module-optimization -target "$target" -swift-version 6 \
    -DNEIRO_ENGINE_TESTS -module-name NeiroEngine -parse-as-library -I Sources/NeiroCore/include \
    Sources/NeiroEngine/*.swift Tests/NeiroCoreChecks/*.swift -o "$work/HostChecks"
"$work/HostChecks" "$work/sine.sf2"

# Independently link external C++ and Objective-C++ clients against the
# production engine, without any allocation failure hooks.
Scripts/compile-engine.sh "$work/Engine.o"
# Keep the optional external comparator buildable without installing FluidSynth.
xcrun swiftc -O -swift-version 6 -parse-as-library -target "$target" -ISources/NeiroCore/include \
    "$work/Engine.o" Sources/NeiroTestSupport/TestSoundFont.swift Benchmarks/GMReference.swift -o "$work/compare"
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
