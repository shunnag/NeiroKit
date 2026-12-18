#!/bin/bash
# SPDX-License-Identifier: MIT
# Requires an independently installed FluidSynth. No audio device or network.
set -euo pipefail
umask 077
if [[ $# != 1 || $1 == --help || $1 == -h ]]; then
    echo "Usage: Scripts/compare-fluidsynth.sh (soundfont.sf2 | --sine) > notes.csv" >&2
    if [[ $# == 1 ]]; then exit 0; fi
    exit 2
fi
bank=$1
if [[ $bank != --sine ]]; then
    [[ -f "$bank" && -r "$bank" ]] || { echo "Cannot read input SF2" >&2; exit 2; }
    if [[ "$bank" != /* ]]; then bank="$PWD/$bank"; fi
fi
fluid=$(command -v "${FLUIDSYNTH:-fluidsynth}") || {
    echo "Install FluidSynth separately or set FLUIDSYNTH to the executable path." >&2
    exit 2
}
if [[ "$fluid" != /* ]]; then fluid="$PWD/$fluid"; fi
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/neiro-gm.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
Scripts/compile-engine.sh "$work/Engine.o"
xcrun swiftc -O -swift-version 6 -parse-as-library -target "$(uname -m)-apple-macos15.0" \
    -ISources/NeiroCore/include "$work/Engine.o" Sources/NeiroTestSupport/TestSoundFont.swift \
    Benchmarks/GMReference.swift -o "$work/compare"
"$work/compare" "$fluid" "$bank" "$work"
