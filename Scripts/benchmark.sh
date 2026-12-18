#!/bin/bash
# SPDX-License-Identifier: MIT
# No audio device is opened by the default benchmarks.
set -euo pipefail

usage() {
    cat <<'HELP'
Usage: Scripts/benchmark.sh [--bank FILE] [--frames N] [--seconds N] [--compare] [--all-presets]
       Scripts/benchmark.sh (--live-cpu | --xg-cpu) [--bank FILE] [--frames N] [--seconds N]
                             [--compare | --compare-timing]
       Scripts/benchmark.sh --note-on [--bank FILE] [--frames N] [--notes N] [--compare]
       Scripts/benchmark.sh --gs-cpu [--bank FILE] [--frames N] [--seconds N]
       Scripts/benchmark.sh [--bank FILE] --device [--notes N] [--trim | --compare-trim]
                             [--built-in [--quantum 64|128]]
       Scripts/benchmark.sh --metal

Default: generated sine bank, offline, 64 frames, 4 s per case.
--metal compares synthetic 32-tap CPU SIMD and synchronous Metal dispatch on Apple silicon.
--live-cpu measures thread CPU time, block costs and onset for a timestamped MIDI instrument.
--note-on times just the callback receiving one or more piano notes, with
and without older voices. --notes is the number of trials (default 500).
--compare checks each onset and PCM hash against 0.11.0 for this benchmark.
--gs-cpu plays an eight-key chord with sustain and controllers through each
of the 64 GS insertions and a bypass reference. It requires no previous tag.
--xg-cpu measures XG dry, system returns and a chain of five effects. With --compare
it compares onset, event counts and dry PCM against 0.9.0. Pressure mapping and
wet signals changed. The chain also has a different attack envelope.
For the offline and live tests --compare verifies matching PCM against a local tag.
User banks use 0.9.0 in those tests.
The generated bank still compares against 0.5.2 (0.6.0 for --live-cpu).
--compare-timing requires --live-cpu or --xg-cpu. Check the workload and every
onset against 0.10.0. Show both PCM hashes, allowing differences such as
the SF2 modulation envelope correction in 0.11.0.
--all-presets also verifies a sequence across every preset (256 MiB PCM per preset).
--device times 500 virtual notes with a silent output. No audio is saved.
--trim skips eligible SF2 default delays. --compare-trim measures both policies.
--built-in targets the built-in output for this process only.
--quantum temporarily changes the shared built-in buffer until normal exit.
It can interrupt other audio. Omit this option to leave device settings alone.
Use a local SF2 with bank 0 / program 0 and a playable note 69.
HELP
}

frames=64 seconds=4 compare=no device=no builtin=no quantum='' notes=500 trim=no bank=''
offline=no hardware=no sweep=no metal=no live=no xg=no timing=no gs=no attack=no trialCount=no duration=no
if [[ $# == 1 && $1 == --metal ]]; then metal=yes; shift; fi
while (($#)); do
    case "$1" in
        --bank) bank=${2:?Missing bank}; shift ;;
        --frames) offline=yes; frames=${2:?Missing render length}; shift ;;
        --note-on) offline=yes; attack=yes ;;
        --seconds) offline=yes; duration=yes; seconds=${2:?Missing duration}; shift ;;
        --live-cpu) offline=yes; live=yes ;;
        --xg-cpu) offline=yes; live=yes; xg=yes ;;
        --gs-cpu) offline=yes; gs=yes ;;
        --compare) offline=yes; compare=yes ;;
        --compare-timing) offline=yes; timing=yes ;;
        --all-presets) offline=yes; sweep=yes ;;
        --device) device=yes ;;
        --built-in) hardware=yes; builtin=yes ;;
        --quantum) hardware=yes; quantum=${2:?Missing I/O quantum}; shift ;;
        --notes) trialCount=yes; notes=${2:?Missing note count}; shift ;;
        --trim|--compare-trim)
            if [[ $trim != no ]]; then usage >&2; exit 2; fi
            hardware=yes; trim=$1 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
    shift
done
if [[ $device == no && $hardware == yes || $device == yes && $offline == yes ||
      $trialCount == yes && $device == no && $attack == no ||
      $attack == yes && ( $live == yes || $sweep == yes || $gs == yes || $duration == yes ) ||
      $live == yes && $sweep == yes ||
      $timing == yes && ( $live != yes || $compare == yes ) ||
      $gs == yes && ( $live == yes || $compare == yes || $sweep == yes ) ||
      -n $quantum && ( $builtin != yes || ! $quantum =~ ^(64|128)$ ) ]]; then
    usage >&2
    exit 2
fi
for value in "$frames" "$seconds" "$notes"; do
    [[ $value =~ ^[1-9][0-9]{0,4}$ ]] || { usage >&2; exit 2; }
done
if ((frames > 4096 || seconds > 60 || notes > 10000)); then usage >&2; exit 2; fi
if [[ -n $bank && $bank != /* ]]; then bank="$PWD/$bank"; fi
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/neiro-bench.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
if [[ $metal == yes ]]; then
    xcrun clang++ -std=c++17 -O3 -fobjc-arc -mmacosx-version-min=15.0 Benchmarks/Dispatch.mm \
        -framework Metal -framework Foundation -o "$work/dispatch"
    "$work/dispatch"
    exit
fi
if [[ $timing == yes ]]; then compare=yes; fi
if [[ $compare == yes ]]; then
    bankTag=0.9.0
    if [[ $timing == yes ]]; then bankTag=0.10.0; fi
    if [[ $attack == yes ]]; then bankTag=0.11.0; fi
    tag=0.5.2
    if [[ $live == yes ]]; then tag=0.6.0; fi
    # Older releases use a different level for SF2 generator 48. The
    # generated bank has none, so its historical CPU comparison still works.
    sources=(Sources/NeiroCore)
    if [[ -n $bank || $xg == yes || $timing == yes || $attack == yes ]]; then
        tag=$bankTag
        sources+=(Sources/NeiroEngine Scripts/compile-engine.sh)
    fi
    git archive "refs/tags/$tag" "${sources[@]}" | tar -x -C "$work"
fi
if [[ -z $bank ]]; then
    swift build -c release --product neiro >&2
    bank="$work/generated.sf2"
    "$(swift build -c release --show-bin-path)/neiro" make-test-bank "$bank" >&2
fi
[[ -r $bank ]] || { echo 'Cannot read the supplied SF2.' >&2; exit 2; }
cxx=$(xcrun -f clang++)
flags=(-std=c++17 -mmacosx-version-min=15.0 -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -O3)
compile_baseline() {
    local core="$work/Sources/NeiroCore" dest="$work/baseline"
    mkdir "$dest"
    if [[ -d $work/Sources/NeiroEngine ]]; then
        "$work/Scripts/compile-engine.sh" "$dest/Engine.o"
        return
    fi
    (cd "$dest" && printf '%s\0' "$core"/*.cpp |
        xargs -0 -n 1 -P 4 "$cxx" "${flags[@]}" -I"$core/include" -c)
}
Scripts/compile-engine.sh "$work/Engine.o"
current=(-ISources/NeiroCore/include "$work/Engine.o")
if [[ $attack == yes ]]; then
    run_attacks() {
        local name=$1
        shift
        xcrun swiftc -O -swift-version 6 -parse-as-library -target "$(uname -m)-apple-macos15.0" \
            "$@" Benchmarks/Attacks.swift -o "$work/$name"
        echo "# $name, piano Note On callback (SF2 default delay trimmed when eligible)"
        "$work/$name" "$bank" "$frames" "$notes" | tee "$work/$name.csv"
        cut -d, -f1-6,13 "$work/$name.csv" > "$work/$name.hashes"
    }
    if [[ $compare == yes ]]; then
        compile_baseline
        run_attacks "v$tag" -I"$work/Sources/NeiroCore/include" "$work"/baseline/*.o
    fi
    run_attacks attacks "${current[@]}"
    if [[ $compare == yes ]]; then diff -u "$work/v$tag.hashes" "$work/attacks.hashes"; fi
    exit
fi
if [[ $gs == yes ]]; then
    xcrun swiftc -O -swift-version 6 -parse-as-library -target "$(uname -m)-apple-macos15.0" \
        "${current[@]}" Benchmarks/GS.swift -o "$work/gs"
    "$work/gs" "$bank" "$frames" "$seconds"
    exit
fi
# Compile only the benchmark driver with Clang. Let Swift link the engine
# and its system runtime, including when comparing an older C++ tag.
link_client() {
    local output=$1 client=$2
    shift 2
    local -a includes=() objects=()
    for arg in "$@"; do
        case "$arg" in
            -I*|-D*) includes+=("$arg");;
            *) objects+=("$arg");;
        esac
    done
    "$cxx" "${flags[@]}" "${includes[@]}" -c "$client" -o "$output.o"
    xcrun swiftc -target "$(uname -m)-apple-macos15.0" "$output.o" "${objects[@]}" -lc++ -o "$output"
}
if [[ $live == yes ]]; then
    run_live() {
        local name=$1
        shift
        link_client "$work/$name" Benchmarks/Instrument.cpp "$@"
        echo "# $name, timestamped live input (SF2 default delay trimmed when eligible)"
        if [[ $xg == yes ]]; then
            "$work/$name" "$bank" "$frames" "$seconds" --xg | tee "$work/$name.csv"
            # Check all event counts and note onsets except for the
            # drive/compression attack. Compare PCM for the unmodified
            # dry routes only. Pressure used to add unintended vibrato.
            awk -F, 'BEGIN {OFS=","} {
                print $1,$2,$3,$4,$5,($3 ~ /-chain$/ ? "-" : $6),($3 ~ /^xg-(idle|dry|pedal)$/ ? $13 : "-")
            }' "$work/$name.csv" > "$work/$name.hashes"
        else
            "$work/$name" "$bank" "$frames" "$seconds" | tee "$work/$name.csv"
            cut -d, -f1-6,13 "$work/$name.csv" > "$work/$name.hashes"
        fi
        if [[ $timing == yes ]]; then
            cut -d, -f1-6 "$work/$name.csv" > "$work/$name.hashes"
        fi
    }
    if [[ $compare == yes ]]; then
        compile_baseline
        run_live "v$tag" -I"$work/Sources/NeiroCore/include" "$work"/baseline/*.o
    fi
    run_live instrument "${current[@]}"
    if [[ $compare == yes ]]; then diff -u "$work/v$tag.hashes" "$work/instrument.hashes"; fi
    exit
fi
if [[ $device == yes ]]; then
    audio=(-fobjc-arc -ISources/NeiroCore/include -ISources/NeiroAudio/include)
    xcrun clang -O3 -mmacosx-version-min=15.0 "${audio[@]}" -c Sources/NeiroAudio/Audio.m -o "$work/Audio.o"
    "$cxx" "${flags[@]}" "${audio[@]}" -c Benchmarks/LiveLatency.mm -o "$work/Latency.o"
    xcrun swiftc -target "$(uname -m)-apple-macos15.0" "$work/Engine.o" "$work/Audio.o" "$work/Latency.o" -lc++ \
        -framework CoreMIDI -framework AVFAudio -framework CoreAudio -framework Foundation -o "$work/device"
    args=(--notes "$notes")
    if [[ $builtin == yes ]]; then args+=(--built-in); fi
    if [[ $trim != no ]]; then args+=("$trim"); fi
    if [[ -n $quantum ]]; then args+=(--quantum "$quantum"); fi
    "$work/device" "$bank" "${args[@]}"
    exit
fi

run_render() {
    local name=$1
    shift
    link_client "$work/$name" Benchmarks/Render.cpp "$@"
    echo "# $name, 48000 Hz"
    "$work/$name" "$bank" "$frames" "$seconds" | tee "$work/$name.csv"
    cut -d, -f1-4,13 "$work/$name.csv" > "$work/$name.hashes"
    if [[ $sweep == yes ]]; then
        link_client "$work/sweep" Benchmarks/Presets.cpp "$@"
        "$work/sweep" "$bank" | tee -a "$work/$name.hashes"
    fi
}
if [[ $compare == yes ]]; then
    compile_baseline
    run_render "v$tag" -I"$work/Sources/NeiroCore/include" "$work"/baseline/*.o
fi
run_render mapped "${current[@]}"
run_render prepared -DNEIRO_BENCH_PREPARE "${current[@]}"
diff -u "$work/mapped.hashes" "$work/prepared.hashes"
if [[ $compare == yes ]]; then diff -u "$work/v$tag.hashes" "$work/mapped.hashes"; fi
run_controllers() {
    local name=$1
    shift
    link_client "$work/$name" Benchmarks/Controllers.cpp "$@"
    echo "# $name, 96000 Hz, 64 frames"
    "$work/$name" "$bank" | tee "$work/$name.csv"
    cut -d, -f1,2,8,9 "$work/$name.csv" > "$work/$name.hashes"
}
# The historical sine baseline predates live MIDI input.
if [[ $compare == yes && $tag == "$bankTag" ]]; then
    run_controllers "controllers-v$tag" -I"$work/Sources/NeiroCore/include" "$work"/baseline/*.o
fi
run_controllers controllers "${current[@]}"
if [[ $compare == yes && $tag == "$bankTag" ]]; then
    diff -u "$work/controllers-v$tag.hashes" "$work/controllers.hashes"
fi
