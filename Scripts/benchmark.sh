#!/bin/bash
# SPDX-License-Identifier: MIT
# No audio device is opened by the default benchmarks.
set -euo pipefail

usage() {
    cat <<'HELP'
Usage: Scripts/benchmark.sh [--bank FILE] [--frames N] [--seconds N] [--compare] [--all-presets]
       Scripts/benchmark.sh (--live-cpu | --xg-cpu) [--bank FILE] [--frames N] [--seconds N]
                             [--compare | --compare-timing]
       Scripts/benchmark.sh (--note-on | --reset) [--bank FILE] [--frames N] [--notes N] [--compare]
       Scripts/benchmark.sh --saturation [--bank FILE] [--frames N] [--notes N] [--compare-timing]
       Scripts/benchmark.sh --gs-cpu [--bank FILE] [--frames N] [--seconds N] [--compare]
       Scripts/benchmark.sh [--bank FILE] --device [--notes N] [--trim | --compare-trim]
                             [--built-in [--quantum 64|128]]
       Scripts/benchmark.sh --suite [--bank FILE] [--frames N] [--seconds N] [--notes N] [--compare] [--all-presets]
       Scripts/benchmark.sh --metal

Default: generated sine bank, offline, 64 frames, 4 s per case.
--suite runs the offline audio cases with one engine build per version.
Its saturation tests use only the current engine.
--metal compares synthetic 32-tap CPU SIMD and synchronous Metal dispatch on Apple silicon.
--live-cpu measures thread CPU time, block costs and onset for a timestamped MIDI instrument.
--note-on times just the callback receiving one or more piano notes, with
and without older voices. --notes is the number of trials (default 500).
--reset times one or eight new notes immediately following a panic, GM On,
GS Reset (SC-55 and SC-88Pro) or XG On (XG and XGlite) in the same callback.
--saturation times eight new notes after sending 64 held or released notes
to one or more XG and SC-55 parts. --compare-timing repeats the workloads
on 0.12.0. Which parts retain their voices can change the PCM hashes.
--gs-cpu plays an eight-key chord with sustain and controllers through each
of the 64 GS insertions and a bypass reference.
--xg-cpu measures XG dry, system returns and a chain of five effects.
--compare checks PCM against the local Git tag 0.12.0, including effects.
With --live-cpu or --xg-cpu, --compare-timing checks the workload and every
onset against 0.10.0. It shows both PCM hashes, allowing differences such as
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
offline=no hardware=no sweep=no metal=no live=no xg=no timing=no gs=no attack=no reset=no saturation=no trialCount=no duration=no suite=no
if [[ $# == 1 && $1 == --metal ]]; then metal=yes; shift; fi
while (($#)); do
    case "$1" in
        --suite) offline=yes; suite=yes ;;
        --bank) bank=${2:?Missing bank}; shift ;;
        --frames) offline=yes; frames=${2:?Missing render length}; shift ;;
        --note-on) offline=yes; attack=yes ;;
        --reset) offline=yes; reset=yes ;;
        --saturation) offline=yes; saturation=yes ;;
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
      $trialCount == yes && $device == no && $attack == no && $reset == no && $saturation == no && $suite == no ||
      $suite == yes && ( $live == yes || $gs == yes || $attack == yes || $reset == yes ) ||
      $saturation == yes && ( $suite == yes || $attack == yes || $reset == yes || $compare == yes || $duration == yes ||
                              $live == yes || $gs == yes || $sweep == yes ) ||
      $attack == yes && $reset == yes ||
      ( $attack == yes || $reset == yes ) && ( $live == yes || $sweep == yes || $gs == yes || $duration == yes ) ||
      $live == yes && $sweep == yes ||
      $timing == yes && ( ( $live != yes && $saturation != yes ) || $compare == yes ) ||
      $gs == yes && ( $live == yes || $sweep == yes ) ||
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
    tag=0.12.0
    if [[ $timing == yes && $saturation == no ]]; then tag=0.10.0; fi
    git archive "refs/tags/$tag" Sources/NeiroCore Sources/NeiroEngine Scripts/compile-engine.sh | tar -x -C "$work"
fi
if [[ -z $bank ]]; then
    swift build -c release --product neiro >&2
    bank="$work/generated.sf2"
    "$(swift build -c release --show-bin-path)/neiro" make-test-bank "$bank" >&2
fi
[[ -r $bank ]] || { echo 'Cannot read the supplied SF2.' >&2; exit 2; }
cxx=$(xcrun -f clang++)
flags=(-std=c++17 -mmacosx-version-min=15.0 -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -O3)
if [[ $compare == yes ]]; then
    mkdir "$work/baseline"
    "$work/Scripts/compile-engine.sh" "$work/baseline/Engine.o"
    baseline=(-I"$work/Sources/NeiroCore/include" "$work"/baseline/*.o)
fi
Scripts/compile-engine.sh "$work/Engine.o"
current=(-ISources/NeiroCore/include "$work/Engine.o")
run_swift() {
    local name=$1 benchmark=$2 workload=$3
    shift 3
    xcrun swiftc -O -swift-version 6 -parse-as-library -target "$(uname -m)-apple-macos15.0" \
        "$@" "Benchmarks/$benchmark.swift" -o "$work/$name"
    echo "# $name, $benchmark (SF2 default delay trimmed when eligible)"
    if [[ $saturation == yes ]]; then
        "$work/$name" "$bank" "$frames" "$workload" --saturation | tee "$work/$name.csv"
        cut -d, -f1-6 "$work/$name.csv" > "$work/$name.hashes"
    else
        if [[ $reset == yes ]]; then
            "$work/$name" "$bank" "$frames" "$workload" --reset | tee "$work/$name.csv"
        else
            "$work/$name" "$bank" "$frames" "$workload" | tee "$work/$name.csv"
        fi
        if [[ $suite == yes && $benchmark == Attacks ]]; then
            "$work/$name" "$bank" "$frames" "$workload" --reset | tee -a "$work/$name.csv"
        fi
        cut -d, -f1-6,13 "$work/$name.csv" > "$work/$name.hashes"
    fi
}
swift_case() {
    if [[ $compare == yes ]]; then run_swift "v$tag" "$@" "${baseline[@]}"; fi
    run_swift current "$@" "${current[@]}"
    if [[ $compare == yes ]]; then diff -u "$work/v$tag.hashes" "$work/current.hashes"; fi
}
if [[ $attack == yes || $reset == yes || $saturation == yes || $suite == yes ]]; then swift_case Attacks "$notes"; fi
if [[ $suite == yes ]]; then
    echo "# current, XG and SC-55 voice limits"
    "$work/current" "$bank" "$frames" "$notes" --saturation
fi
if [[ $gs == yes || $suite == yes ]]; then swift_case GS "$seconds"; fi
if [[ $attack == yes || $reset == yes || $saturation == yes || $gs == yes ]]; then exit 0; fi
# Compile C++ drivers with Clang and link the Swift runtime with swiftc.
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
if [[ $live == yes || $suite == yes ]]; then
    run_live() {
        local name=$1 fields=1-6,13
        shift
        link_client "$work/$name" Benchmarks/Instrument.cpp "$@"
        echo "# $name, timestamped live input (SF2 default delay trimmed when eligible)"
        if [[ $timing == yes ]]; then fields=1-6; fi
        if [[ $xg == no ]]; then
            "$work/$name" "$bank" "$frames" "$seconds" | tee "$work/$name.csv"
        fi
        if [[ $xg == yes || $suite == yes ]]; then
            "$work/$name" "$bank" "$frames" "$seconds" --xg | tee -a "$work/$name.csv"
        fi
        cut -d, -f"$fields" "$work/$name.csv" > "$work/$name.hashes"
    }
    if [[ $compare == yes ]]; then run_live "v$tag" "${baseline[@]}"; fi
    run_live instrument "${current[@]}"
    if [[ $compare == yes ]]; then diff -u "$work/v$tag.hashes" "$work/instrument.hashes"; fi
    if [[ $suite == no ]]; then exit 0; fi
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
    run_render "v$tag" "${baseline[@]}"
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
if [[ $compare == yes ]]; then
    run_controllers "controllers-v$tag" "${baseline[@]}"
fi
run_controllers controllers "${current[@]}"
if [[ $compare == yes ]]; then
    diff -u "$work/controllers-v$tag.hashes" "$work/controllers.hashes"
fi
