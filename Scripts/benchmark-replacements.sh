#!/bin/bash
# SPDX-License-Identifier: MIT
# Build the driver once. Link it to one or two independent Swift engines.
set -euo pipefail
export LC_ALL=C
usage() {
    cat <<'USAGE'
Usage: Scripts/benchmark-replacements.sh [--compare [--rounds N]] FILE.sf2 [RATE FRAMES TRIALS wall|trace VOICES KEYS CASES]
Example: Scripts/benchmark-replacements.sh --compare piano.sf2 96000 64 500 trace 64,256,1024 1,8,32 held,tails,xg,gs,mixed
The default is 96000 64 500 wall 64,256 1,8 held,tails,mixed.
Rates are 48000 or 96000. Frames are 16, 32 or 64. Use 1..5000 trials.
Comma-separated lists select voice limits (1..1024), added keys (1..48)
and cases (held,tails,parts,split,xg,gs,mixed,layered,detuned,staggered).
Use bank 0 program 0.
--compare checks the workload and PCM hashes against the local tag 0.48.0.
--rounds takes an even N from 2 to 20, alternates build order, and adds
a leading round column. Each build must match the first run.
USAGE
}
if [[ $# == 1 && $1 == --help ]]; then usage; exit 0; fi
compare=0
if [[ ${1:-} == --compare ]]; then compare=1; shift; fi
rounds=1
if [[ ${1:-} == --rounds ]]; then
    if (( !compare )) || [[ ! ${2:-} =~ ^([2468]|1[02468]|20)$ ]]; then usage >&2; exit 2; fi
    rounds=$2
    shift 2
fi
if [[ $# != 1 && $# != 8 ]]; then usage >&2; exit 2; fi
if [[ ! -f "$1" ]]; then echo "Expected a readable SoundFont" >&2; exit 2; fi
if [[ $# == 1 ]]; then set -- "$1" 96000 64 500 wall 64,256 1,8 held,tails,mixed; fi
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/neiro-replacements.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
target="$(uname -m)-apple-macos15.0"
if (( compare )); then
    mkdir "$work/source"
    # Finish writing before bsdtar reads the end marker. With pipefail,
    # closing the pipe before Git finishes its padding can abort a valid run.
    git -C "$root" archive --format=tar --output="$work/reference.tar" refs/tags/0.48.0 \
        Sources/NeiroCore Sources/NeiroEngine Scripts/compile-engine.sh
    tar -xf "$work/reference.tar" -C "$work/source"
    unlink "$work/reference.tar"
fi
xcrun swiftc -O -swift-version 6 -whole-module-optimization -parse-as-library -target "$target" \
    -I "$root/Sources/NeiroCore/include" -module-name Replacement -emit-object \
    "$root/Benchmarks/Replacement.swift" "$root/Benchmarks/ThreadTiming.swift" -o "$work/Driver.o"
build() {
    "$1/Scripts/compile-engine.sh" "$work/$2.o"
    xcrun swiftc -target "$target" "$work/Driver.o" "$work/$2.o" -o "$work/$2"
}
build "$root" current
if (( compare )); then build "$work/source" previous; fi

# Keep the first run's workload and PCM as the reference for the whole
# series. Print only after every run matches. One round keeps the original CSV.
for ((round=1; round<=rounds; round++)); do
    order=(current)
    if (( compare )); then
        if (( round % 2 )); then order=(previous current); else order=(current previous); fi
    fi
    for version in "${order[@]}"; do
        "$work/$version" "$@" > "$work/run.csv"
        awk -F, '
            NF != 19 { exit 1 }
            { print $1 FS $2 FS $3 FS $4 FS $5 FS $6 FS $7 FS $8 FS $19 }
            END { if (NR <= 1) exit 1 }
        ' "$work/run.csv" > "$work/key"
        if [[ ! -f "$work/expected" ]]; then
            mv "$work/key" "$work/expected"
            header="build,$(head -n 1 "$work/run.csv")"
            if (( rounds > 1 )); then header="round,$header"; fi
            printf '%s\n' "$header" > "$work/results"
        elif ! cmp -s "$work/key" "$work/expected"; then
            echo "Workload, row count or output samples changed in round $round ($version)" >&2
            exit 1
        fi
        label=current
        if [[ $version == previous ]]; then label=0.48.0; fi
        if (( rounds > 1 )); then label="$round,$label"; fi
        sed "1d;s/^/$label,/" "$work/run.csv" >> "$work/results"
    done
done
cat "$work/results"
