#!/bin/bash
# SPDX-License-Identifier: MIT
# Build a common driver for the first two blocks of a live chord.
set -euo pipefail
umask 077
export LC_ALL=C
usage() {
    cat <<'USAGE'
Usage: Scripts/benchmark-burst.sh [--compare | --compare-with REV] [--rounds N] FILE.sf2 [RATE FRAMES TRIALS single|batch KEYS PROFILES]
Default parameters: 48000 64 500 single 1,8,64,256 gm2,varied
Use 8000..192000 Hz, 1..4096 frames, 1..50000 trials, 1..256 keys.
Separate keys and profiles (gm,gm2,gs,xg,varied) with commas.
Use bank 0 program 0. Increase frames if the attack takes over two blocks.
--compare uses the local 0.56.0 tag. --compare-with takes a trusted local
commit or tag. Require the same workload, first onset and PCM throughout.
--rounds alternates build order in 2..20 even rounds. Requires comparison.
USAGE
}
if [[ $# == 1 && $1 == --help ]]; then usage; exit 0; fi
compare=0
base=0.56.0
if [[ ${1:-} == --compare ]]; then
    compare=1
    shift
elif [[ ${1:-} == --compare-with ]]; then
    if [[ ! ${2:-} =~ ^[A-Za-z0-9][A-Za-z0-9_./-]*$ ]]; then usage >&2; exit 2; fi
    compare=1
    base=$2
    shift 2
fi
rounds=1
if [[ ${1:-} == --rounds ]]; then
    if (( !compare )) || [[ ! ${2:-} =~ ^([2468]|1[02468]|20)$ ]]; then usage >&2; exit 2; fi
    rounds=$2
    shift 2
fi
if [[ $# != 1 && $# != 7 ]]; then usage >&2; exit 2; fi
if [[ ! -f "$1" ]]; then echo "Expected a readable SoundFont" >&2; exit 2; fi
if [[ $# == 1 ]]; then set -- "$1" 48000 64 500 single 1,8,64,256 gm2,varied; fi
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/neiro-burst.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
target="$(uname -m)-apple-macos15.0"
if (( compare )); then
    ref=$(git -C "$root" rev-parse --verify --end-of-options "${base}^{commit}")
    mkdir "$work/source"
    # Finish writing before bsdtar reads the end marker. With pipefail,
    # closing the pipe before Git finishes its padding can abort a valid run.
    git -C "$root" archive --format=tar --output="$work/reference.tar" "$ref" \
        Sources/NeiroCore Sources/NeiroEngine
    tar -xf "$work/reference.tar" -C "$work/source"
    mkdir "$work/source/Scripts"
    cp "$root/Scripts/compile-engine.sh" "$work/source/Scripts/"
    unlink "$work/reference.tar"
fi
xcrun swiftc -O -swift-version 6 -whole-module-optimization -parse-as-library -target "$target" \
    -I "$root/Sources/NeiroCore/include" -module-name Burst -emit-object \
    "$root/Benchmarks/Burst.swift" "$root/Benchmarks/ThreadTiming.swift" -o "$work/Driver.o"
build() {
    "$1/Scripts/compile-engine.sh" "$work/$2.o"
    xcrun swiftc -target "$target" "$work/Driver.o" "$work/$2.o" -o "$work/$2"
}
build "$root" current
if (( compare )); then build "$work/source" previous; fi

# Keep the first run's workload and PCM as the reference for the whole
# series. Print only after every run matches. Keep the round column for multi-round runs.
for ((round=1; round<=rounds; round++)); do
    order=(current)
    if (( compare )); then
        if (( round % 2 )); then order=(previous current); else order=(current previous); fi
    fi
    for version in "${order[@]}"; do
        "$work/$version" "$@" > "$work/run.csv"
        awk -F, '
            NF != 20 { exit 1 }
            { print $1 FS $2 FS $3 FS $4 FS $5 FS $6 FS $7 FS $8 FS $9 }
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
        if [[ $version == previous ]]; then label=$base; fi
        if (( rounds > 1 )); then label="$round,$label"; fi
        awk -v label="$label" 'NR > 1 { print label "," $0 }' "$work/run.csv" >> "$work/results"
    done
done
cat "$work/results"
