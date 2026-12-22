#!/bin/bash
# SPDX-License-Identifier: MIT
# Build the driver once. Link it to one or two independent Swift engines.
set -euo pipefail
export LC_ALL=C
usage() {
    cat <<'USAGE'
Usage: Scripts/benchmark-replacements.sh [--compare] FILE.sf2 [RATE FRAMES TRIALS wall|trace VOICES KEYS CASES]
Example: Scripts/benchmark-replacements.sh --compare piano.sf2 96000 64 500 trace 64,256,1024 1,8,32 held,tails,xg,gs,mixed
The default is 96000 64 500 wall 64,256 1,8 held,tails,mixed.
Rates are 48000 or 96000. Frames are 16, 32 or 64. Use 1..5000 trials.
Comma-separated lists select voice limits (1..1024), added keys (1..48)
and cases (held,tails,parts,split,xg,gs,mixed). Use bank 0 program 0.
--compare checks the workload and PCM hashes against the local tag 0.33.0.
USAGE
}
if [[ $# == 1 && $1 == --help ]]; then usage; exit 0; fi
compare=0
if [[ ${1:-} == --compare ]]; then compare=1; shift; fi
if [[ $# != 1 && $# != 8 ]]; then usage >&2; exit 2; fi
if [[ ! -f "$1" ]]; then echo "Expected a readable SoundFont" >&2; exit 2; fi
if [[ $# == 1 ]]; then set -- "$1" 96000 64 500 wall 64,256 1,8 held,tails,mixed; fi
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/neiro-replacements.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
target="$(uname -m)-apple-macos15.0"
if (( compare )); then
    mkdir "$work/source"
    git -C "$root" archive refs/tags/0.33.0 Sources/NeiroCore Sources/NeiroEngine Scripts/compile-engine.sh |
        tar -xf - -C "$work/source"
fi
xcrun swiftc -O -swift-version 6 -whole-module-optimization -parse-as-library -target "$target" \
    -I "$root/Sources/NeiroCore/include" -module-name Replacement -emit-object \
    "$root/Benchmarks/Replacement.swift" "$root/Benchmarks/ThreadTiming.swift" -o "$work/Driver.o"
build() {
    "$1/Scripts/compile-engine.sh" "$work/$2.o"
    xcrun swiftc -target "$target" "$work/Driver.o" "$work/$2.o" -o "$work/$2"
}
build "$root" current
if (( compare )); then
    build "$work/source" previous
    "$work/previous" "$@" > "$work/previous.csv"
fi
"$work/current" "$@" > "$work/current.csv"
if (( compare )); then
    awk -F, '
        function key() { return $1 FS $2 FS $3 FS $4 FS $5 FS $6 FS $7 FS $8 FS $19 }
        FNR == NR { expected[NR] = key(); n = NR; next }
        NF != 19 || key() != expected[FNR] { mismatch = 1 }
        END { if (mismatch || FNR != n || n <= 1) exit 1 }
    ' "$work/previous.csv" "$work/current.csv" || {
        echo "Workload, row count or output samples changed" >&2
        exit 1
    }
fi
echo "build,$(head -n 1 "$work/current.csv")"
if (( compare )); then sed '1d;s/^/0.33.0,/' "$work/previous.csv"; fi
sed '1d;s/^/current,/' "$work/current.csv"
