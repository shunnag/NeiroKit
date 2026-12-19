#!/bin/bash
# SPDX-License-Identifier: MIT
# No SF2, audio hardware or permission prompts.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/neiro-limits.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

compile() {
    local root=$1 output=$2
    xcrun swiftc -O -whole-module-optimization -swift-version 6 -parse-as-library \
        -target "$(uname -m)-apple-macos15.0" -I "$root/Sources/NeiroCore/include" \
        "$root"/Sources/NeiroEngine/*.swift "$root/Sources/NeiroKit/StereoLimiter.swift" \
        Benchmarks/ThreadTiming.swift Benchmarks/Limiter.swift -o "$output"
}

if [[ $# == 2 && $1 == --against && $2 =~ ^[0-9a-fA-F]{7,40}$ ]]; then
    ref=$(git rev-parse --verify "$2^{commit}")
    echo "# Reference commit $ref"
    git archive --format=tar --output="$work/src.tar" "$ref" Sources/NeiroCore \
        Sources/NeiroEngine Sources/NeiroKit/StereoLimiter.swift
    tar -xf "$work/src.tar" -C "$work"
    compile "$work" "$work/reference"
elif [[ $# != 0 ]]; then
    echo "Usage: $0 [--against COMMIT]" >&2
    exit 2
fi
compile "$PWD" "$work/current"
echo "trial,version,frames,layout,input,checksum,planar_gain_bits,cpu_ns"
for trial in {0..8}; do
    versions=(current)
    if [[ -x "$work/reference" ]]; then
        if ((trial % 2)); then versions=(reference current)
        else versions=(current reference)
        fi
    fi
    for version in "${versions[@]}"; do
        "$work/$version" > "$work/$version.csv"
        if ((trial)); then sed "s/^/$trial,$version,/" "$work/$version.csv"; fi
    done
    if [[ -x "$work/reference" ]]; then
        for version in reference current; do
            cut -d, -f1-5 "$work/$version.csv" > "$work/$version.checks"
        done
        diff -u "$work/reference.checks" "$work/current.checks"
    fi
done
