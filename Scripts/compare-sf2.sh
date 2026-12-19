#!/bin/bash
# SPDX-License-Identifier: MIT
# Compare against the macOS sampler or a separate offline renderer.
set -euo pipefail
umask 077
usage() {
    cat >&2 <<'HELP'
Usage: Scripts/compare-sf2.sh (--apple | --peer EXECUTABLE) [--velocity | --pan | --pan-at LIST] (bank.sf2 | --sine) > results.csv
--apple uses AVAudioUnitSampler in offline mode.
--peer passes a bank path, a timeline path and an output path to a local executable.
Default: four strikes per GM program and 47 percussion keys.
--velocity uses six velocities on each of three keys.
--pan uses nine CC10 positions. --pan-at accepts up to 128 bank:program:key:velocity entries separated by commas.
--sine uses a small generated bank. See Docs/Comparison.md for the file formats and limits.
HELP
}
peer=
case ${1:-} in
    -h|--help) usage; exit 0 ;;
    --apple) shift ;;
    --peer)
        [[ $# -ge 3 && -n $2 ]] || { usage; exit 2; }
        peer=$2
        [[ $peer == /* ]] || peer="$PWD/$peer"
        [[ -f "$peer" && -x "$peer" ]] || { echo "Expected an executable file." >&2; exit 2; }
        shift 2 ;;
    *) usage; exit 2 ;;
esac
mode=--notes
probes=
case ${1:-} in
    --velocity|--pan) mode=$1; shift ;;
    --pan-at) [[ $# == 3 && -n $2 ]] || { usage; exit 2; }; mode=$1; probes=$2; shift 2 ;;
esac
[[ $# == 1 ]] || { usage; exit 2; }
bank=$1
if [[ $bank != --sine ]]; then
    [[ -f "$bank" && -r "$bank" ]] || { echo "Cannot read input SF2." >&2; exit 2; }
    [[ $bank == /* ]] || bank="$PWD/$bank"
fi
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/neiro-peer.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
compile=(xcrun swiftc -O -parse-as-library -swift-version 6 -target "$(uname -m)-apple-macos15.0")
if [[ -z $peer ]]; then
    peer="$work/apple"
    "${compile[@]}" Benchmarks/AppleSampler.swift -o "$peer"
fi
Scripts/compile-engine.sh "$work/Engine.o"
"${compile[@]}" -ISources/NeiroCore/include "$work/Engine.o" \
    Sources/NeiroTestSupport/TestSoundFont.swift Benchmarks/GMReference.swift -o "$work/compare"
"$work/compare" --peer "$peer" "$bank" "$work" "$mode" ${probes:+"$probes"}
