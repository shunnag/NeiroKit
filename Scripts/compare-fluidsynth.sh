#!/bin/bash
# SPDX-License-Identifier: MIT
# Requires an independently installed FluidSynth. No audio device or network.
set -euo pipefail
umask 077
usage() {
    cat >&2 <<'HELP'
Usage: Scripts/compare-fluidsynth.sh [--velocity | --pan | --pan-at LIST | --returns-at LIST] (soundfont.sf2 | --sine) > notes.csv
       Scripts/compare-fluidsynth.sh --master --sine > gain.csv
Default: four keys per GM program and 47 percussion keys.
--velocity checks six velocities on three keys, including 63 and 64.
--pan checks nine CC10 positions on key 60 and reports right-channel energy fractions.
--returns-at measures held and release levels with five return settings, one process per strike.
--pan-at and --returns-at take 1 to 128 comma-separated bank:program:key:velocity addresses.
Use SF2 banks 0...127 or bank 128 for drums. Example: --pan-at 0:0:60:100,128:0:42:100
--master checks Universal Master Volume and CC7 on a sustained tone in GM, GS and XG.
--sine uses generated tones to check the setup without an external bank.
HELP
}
mode=--notes
probes=
case ${1:-} in
    --help|-h) usage; exit 0 ;;
    --velocity|--pan) mode=$1; shift ;;
    --master) [[ $# == 2 && $2 == --sine ]] || { usage; exit 2; }; mode=$1; shift ;;
    --pan-at|--returns-at) [[ $# == 3 && -n $2 ]] || { usage; exit 2; }; mode=$1; probes=$2; shift 2 ;;
esac
if [[ $# != 1 ]]; then usage; exit 2; fi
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
"$work/compare" "$fluid" "$bank" "$work" "$mode" ${probes:+"$probes"}
