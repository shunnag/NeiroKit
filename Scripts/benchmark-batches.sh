#!/bin/bash
# SPDX-License-Identifier: MIT
# Match the installed XCFramework. No external MIDI or audio devices are used.
set -euo pipefail
umask 077
root=$(cd "$(dirname "$0")/.." && pwd -P)
fw="$root/.build/NeiroKit.xcframework/macos-arm64_x86_64"
if [[ $# == 1 && $1 == --help ]]; then
    echo 'Usage: Scripts/benchmark-batches.sh [--trials 100..100000] [--bank file.sf2]'
    echo 'Run Scripts/build-xcframework.sh first. The default bank is a generated sine.'
    exit 0
fi
if [[ ! -x "$fw/NeiroKit.framework/NeiroKit" ]] ||
   [[ "$(plutil -extract CFBundleShortVersionString raw "$fw/NeiroKit.framework/Resources/Info.plist")" != "$("$root/Scripts/bundle-version.sh")" ]]; then
    echo 'Build the current framework first with Scripts/build-xcframework.sh.' >&2
    exit 2
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/neiro-channel-batches.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
xcrun swiftc -O -whole-module-optimization -swift-version 6 -parse-as-library \
    -target "$(uname -m)-apple-macos15.0" -F "$fw" -framework NeiroKit \
    -Xlinker -rpath -Xlinker "$fw" \
    "$root/Benchmarks/ChannelTiming.swift" "$root/Benchmarks/ThreadTiming.swift" \
    "$root/Sources/NeiroTestSupport/TestSoundFont.swift" -o "$work/measure"
"$work/measure" "$@"
