#!/bin/bash
# SPDX-License-Identifier: MIT
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/neiro-realtime.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

# Use exactly the production optimization and deployment settings. Check
# every architecture shipped in the XCFramework, including the simulator.
xcrun swiftc -swift-version 6 Scripts/CheckRenderIR.swift -o "$work/check"
check() {
    Scripts/compile-engine.sh "$work/$2.ll" "$1" "$2"
    # Match the XCFramework's ARC build and a client without ARC. In
    # particular a block must not send messages or retain its owner in use.
    for arc in -fobjc-arc -fno-objc-arc; do
        xcrun --sdk "$1" clang -target "$2" -isysroot "$(xcrun --sdk "$1" --show-sdk-path)" \
            -O3 "$arc" -ISources/NeiroCore/include -ISources/NeiroAudio/include \
            -S -emit-llvm Sources/NeiroAudio/Audio.m -o "$work/Audio.ll"
        cat "$work/$2.ll" "$work/Audio.ll" > "$work/$2$arc.ll"
        "$work/check" "$work/$2$arc.ll"
    done
}
check macosx arm64-apple-macosx15.0
check macosx x86_64-apple-macosx15.0
check iphoneos arm64-apple-ios18.0
check iphonesimulator arm64-apple-ios18.0-simulator
check iphonesimulator x86_64-apple-ios18.0-simulator

# Clang's function effects analysis checks the Apple block adapters up to
# the annotated C ABI boundary. The checks above follow the Swift bodies.
if ! printf '#if !__has_attribute(nonblocking)\n#error needs nonblocking\n#endif\n' |
    xcrun clang -x c -fsyntax-only - 2>/dev/null; then
    echo "Skipping callback attribute checks. Clang lacks the nonblocking attribute."
    exit 0
fi
flags=(-fobjc-arc -mmacosx-version-min=15.0 -ISources/NeiroCore/include -ISources/NeiroAudio/include
       -Werror=function-effects -fsyntax-only)
xcrun clang "${flags[@]}" Sources/NeiroAudio/Audio.m
if printf '#include <CoreAudio/HostTime.h>\n#ifndef CA_REALTIME_API\n#error missing\n#endif\n' |
    xcrun clang++ -x c++ -fsyntax-only - 2>/dev/null; then
    xcrun clang++ -std=c++17 "${flags[@]}" Benchmarks/LiveLatency.mm
fi
echo "Verified the nonblocking MIDI input and audio callbacks."
