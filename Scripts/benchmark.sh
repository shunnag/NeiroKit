#!/bin/bash
# SPDX-License-Identifier: MIT
# No audio device is opened by the default benchmarks.
set -euo pipefail

usage() {
    cat <<'HELP'
Usage: Scripts/benchmark.sh [--bank FILE] [--frames N] [--seconds N] [--compare | --compare-timing] [--all-presets]
       Scripts/benchmark.sh (--live-cpu | --xg-cpu | --xg-motion | --breath-cpu | --parts-cpu | --vibrato-cpu) [--bank FILE] [--frames N] [--seconds N]
                             [--compare | --compare-timing]
       Scripts/benchmark.sh --controllers [--bank FILE] [--trace-cpu] [--compare | --compare-timing]
       Scripts/benchmark.sh (--note-on | --note-off | --reset | --vl-keys | --drums) [--bank FILE] [--frames N] [--notes N] [--compare | --compare-timing]
       Scripts/benchmark.sh --saturation [--bank FILE] [--frames N] [--notes N] [--compare | --compare-timing]
       Scripts/benchmark.sh (--gs-cpu | --gate-cpu | --mixer-cpu) [--bank FILE] [--frames N] [--seconds N] [--compare | --compare-timing]
       Scripts/benchmark.sh [--bank FILE] --device [--notes N] [--trim | --compare-trim]
                             [--midi2 | --system-midi2] [--built-in [--quantum 64|128]]
       Scripts/benchmark.sh --suite [--bank FILE] [--frames N] [--seconds N] [--notes N] [--compare | --compare-timing] [--all-presets]
       Scripts/benchmark.sh --loop-edges [--compare [--against COMMIT]]
       Scripts/benchmark.sh --metal

Default: generated sine bank, offline, 64 frames, 4 s per case.
Add --against COMMIT to either comparison to build a trusted local revision
instead of the default tag. Use a hexadecimal commit ID (7 to 40 digits).
--suite includes VL key, breath, multi-part, vibrato and Gate Reverb tests.
With the generated bank at 16 to 256 frames, it also runs the separate drum fixture. Each engine is built once.
Add --swiftpm to an offline run to build the engine using Swift Package Manager
as in NeiroPlayer. By default the script uses the XCFramework compiler settings.
--metal compares synthetic 32-tap CPU SIMD and synchronous Metal dispatch on Apple silicon.
--live-cpu measures thread CPU time, block costs and onset for a timestamped MIDI instrument.
Add --trace-cpu to --live-cpu, --xg-cpu, --xg-motion, --breath-cpu,
--parts-cpu, --vibrato-cpu, --gs-cpu, --gate-cpu, --mixer-cpu or --controllers
to sample the thread clock around each block and show the worst frame.
--note-on times just the callback receiving one or more piano notes, with
and without older voices. --notes is the number of trials (default 500).
--reset times one or eight new notes immediately following a panic, GM On,
GS Reset (SC-55 and SC-88Pro) or XG On (XG and XGlite) in the same callback.
The xg-edited cases also change all four drum setups before each reset.
--saturation times eight new notes after sending 64 held or released notes
to one or more XG and SC-55 parts.
--vibrato-cpu compares notes with a fixed or moving wheel, with and without
amplitude modulation. It includes a zero-wheel reference and staggered chords.
--parts-cpu compares 1, 8 and 32 parts across two MIDI ports, with 1,024 voice slots.
It also measures 32 XG parts with independent controls, velocity and release timing.
--controllers sends up to 256 messages per 64-frame callback at 96 kHz.
--note-off releases 1, 8 or 64 keys with 64- and 256-voice budgets.
--vl-keys measures XG VL chords and mono key returns with the same piano.
Use --compare-timing to include a revision without Part Assign or key return.
--drums compares the piano, snare and hi-hats at 64, 256 and 1024 voices.
        Use 16 to 256 frames. Without --bank the kit uses a generated SF2
        with an exclusive class for notes 42, 44 and 46. An external SF2
        must have bank 0 and 128 program 0, including keys 38, 42, 44, 46
        in the kit. Results depend on its SF2 exclusive class settings.
--mixer-cpu moves CC10 and the GS effect sends on 8 and 32 held keys.
--gate-cpu measures Gate Reverb and bypass on a single note and an eight-key chord.
--gs-cpu plays an eight-key chord with sustain and controllers through each
of the 64 GS insertions and a bypass reference.
--xg-cpu measures XG dry, system returns and a chain of five effects.
--xg-motion tests single notes and sustained chords through six XG chorus programs.
--breath-cpu compares dry XG and VL notes with CC2 at 200 or 1000 Hz.
It sends the same VL pressure and noise edits to each build.
--compare requires identical PCM with the local Git tag 0.47.0, including effects.
--compare-timing checks the workload and available onset frames against 0.47.0
and lists the workloads whose PCM changed. Changes in SF2 response can also move an
amplitude threshold. Any onset difference fails this check. Mapped and
prepared output must still match on the current build.
--loop-edges checks the 32-tap interpolator at loop and sample edges.
It uses a generated fixture, 512 phases and 10 trials per condition.
--all-presets also verifies a sequence across every preset (256 MiB PCM per preset).
--device times 500 virtual notes with a silent output. No audio is saved.
--trim skips eligible SF2 default delays. --compare-trim measures both policies.
--midi2 sends MIDI 2.0 to a MIDI 2.0 input and translates in NeiroKit.
--system-midi2 sends the same notes to a MIDI 1.0 input for Core MIDI to translate.
--built-in targets the built-in output for this process only.
--quantum temporarily changes the shared built-in buffer until normal exit.
It can interrupt other audio. Omit this option to leave device settings alone.
Use a local SF2 with bank 0 / program 0 and a playable note 69.
HELP
}

edges=no edgeOptions=yes
frames=64 seconds=4 compare=no device=no builtin=no protocol='' quantum='' notes=500 trim=no bank=''
controls=no trace='' against='' swiftpm=no motion=no breath=no parts=no vibrato=no offline=no hardware=no sweep=no metal=no live=no xg=no timing=no gs=no gate=no mixer=no attack=no release=no vl=no drums=no reset=no saturation=no trialCount=no duration=no suite=no
if [[ $# == 1 && $1 == --metal ]]; then metal=yes; shift; fi
while (($#)); do
    case "$1" in
        --loop-edges|--compare|--against) ;;
        *) edgeOptions=no ;;
    esac
    case "$1" in
        --loop-edges)
            if [[ $edges == yes ]]; then usage >&2; exit 2; fi
            edges=yes; offline=yes ;;
        --controllers) controls=yes; offline=yes ;;
        --trace-cpu) trace=--trace-cpu; offline=yes ;;
        --swiftpm) swiftpm=yes; offline=yes ;;
        --suite) offline=yes; suite=yes ;;
        --bank) bank=${2:?Missing bank}; shift ;;
        --frames) offline=yes; frames=${2:?Missing render length}; shift ;;
        --note-on) offline=yes; attack=yes ;;
        --note-off) offline=yes; release=yes ;;
        --vl-keys) offline=yes; vl=yes ;;
        --drums) offline=yes; drums=yes ;;
        --reset) offline=yes; reset=yes ;;
        --saturation) offline=yes; saturation=yes ;;
        --seconds) offline=yes; duration=yes; seconds=${2:?Missing duration}; shift ;;
        --live-cpu|--xg-cpu|--xg-motion|--breath-cpu|--parts-cpu|--vibrato-cpu)
            if [[ $live == yes ]]; then usage >&2; exit 2; fi
            offline=yes; live=yes
            if [[ $1 == --xg-cpu ]]; then xg=yes; fi
            if [[ $1 == --xg-motion ]]; then motion=yes; fi
            if [[ $1 == --breath-cpu ]]; then breath=yes; fi
            if [[ $1 == --parts-cpu ]]; then parts=yes; fi
            if [[ $1 == --vibrato-cpu ]]; then vibrato=yes; fi ;;
        --gs-cpu|--gate-cpu|--mixer-cpu)
            if [[ $gs == yes ]]; then usage >&2; exit 2; fi
            offline=yes; gs=yes
            if [[ $1 == --gate-cpu ]]; then gate=yes; fi
            if [[ $1 == --mixer-cpu ]]; then mixer=yes; fi ;;
        --against)
            [[ -z $against && ${2:-} =~ ^[0-9a-fA-F]{7,40}$ ]] || { usage >&2; exit 2; }
            against=$2; shift ;;
        --compare) offline=yes; compare=yes ;;
        --compare-timing) offline=yes; timing=yes ;;
        --all-presets) offline=yes; sweep=yes ;;
        --device) device=yes ;;
        --midi2|--system-midi2)
            if [[ -n $protocol ]]; then usage >&2; exit 2; fi
            hardware=yes; protocol=$1 ;;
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
if [[ $edges == yes && $edgeOptions == no ]]; then usage >&2; exit 2; fi
if [[ $release == yes || $vl == yes ]]; then
    if [[ $attack == yes || ( $vl == yes && $release == yes ) ]]; then usage >&2; exit 2; fi
    attack=yes
fi
if [[ $drums == yes ]]; then
    if [[ $attack == yes ]]; then usage >&2; exit 2; fi
    attack=yes
fi
if [[ -n $trace && $live == no && $gs == no && $controls == no ||
      $controls == yes && ( $live == yes || $gs == yes || $attack == yes || $reset == yes ||
                            $saturation == yes || $suite == yes || $sweep == yes ||
                            $duration == yes || $frames != 64 ) ||
      $device == no && $hardware == yes || $device == yes && $offline == yes ||
      $trialCount == yes && $device == no && $attack == no && $reset == no && $saturation == no && $suite == no ||
      $suite == yes && ( $live == yes || $gs == yes || $attack == yes || $reset == yes ) ||
      $saturation == yes && ( $suite == yes || $attack == yes || $reset == yes || $duration == yes ||
                              $live == yes || $gs == yes || $sweep == yes ) ||
      $attack == yes && $reset == yes ||
      ( $attack == yes || $reset == yes ) && ( $live == yes || $sweep == yes || $gs == yes || $duration == yes ) ||
      $live == yes && $sweep == yes ||
      -n $against && $timing == no && $compare == no ||
      $timing == yes && $compare == yes ||
      $gs == yes && ( $live == yes || $sweep == yes ) ||
      -n $quantum && ( $builtin != yes || ! $quantum =~ ^(64|128)$ ) ]]; then
    usage >&2
    exit 2
fi
for value in "$frames" "$seconds" "$notes"; do
    [[ $value =~ ^[1-9][0-9]{0,4}$ ]] || { usage >&2; exit 2; }
done
if [[ $drums == yes ]] && ((frames < 16 || frames > 256)); then usage >&2; exit 2; fi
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
    tag=0.47.0
    revision=refs/tags/$tag
    if [[ -n $against ]]; then
        revision=$(git rev-parse --verify "$against^{commit}")
        tag=${revision:0:12}
        echo "# Reference commit $revision"
    fi
    # bsdtar may stop at the end marker while git is still writing
    # padding. With pipefail that can report SIGPIPE on a valid archive.
    sources=(Sources/NeiroCore Sources/NeiroEngine Scripts/compile-engine.sh)
    if [[ $swiftpm == yes ]]; then sources=(.); fi
    git archive --format=tar --output="$work/reference.tar" "$revision" "${sources[@]}"
    tar -xf "$work/reference.tar" -C "$work"
    rm -f "$work/reference.tar"
fi
addKit=no
if [[ -z $bank && $drums == no ]]; then
    if [[ $suite == yes ]] && ((frames >= 16 && frames <= 256)); then addKit=yes; fi
    swift build -c release --product neiro >&2
    bank="$work/generated.sf2"
    "$(swift build -c release --show-bin-path)/neiro" make-test-bank "$bank" >&2
fi
[[ -r $bank || ( $drums == yes && -z $bank ) ]] || { echo 'Cannot read the supplied SF2.' >&2; exit 2; }
if [[ $edges == yes ]]; then
    build_edges() {
        local root=$1 name=$2
        xcrun swiftc -O -whole-module-optimization -target "$(uname -m)-apple-macos15.0" \
            -swift-version 6 -module-name NeiroEngine -parse-as-library -I "$root/Sources/NeiroCore/include" \
            "$root"/Sources/NeiroEngine/*.swift Benchmarks/{ThreadTiming,LoopEdges}.swift -o "$work/$name"
    }
    build_edges . current
    if [[ $compare == yes ]]; then build_edges "$work" reference; fi
    echo 'trial,version,source,segment,stride,frames,calls,hash,cpuNs,wallNs'
    for ((trial=0;trial<10;trial++)); do
        order=(current)
        if [[ $compare == yes ]]; then
            if ((trial % 2)); then order=(current reference); else order=(reference current); fi
        fi
        for name in "${order[@]}"; do
            "$work/$name" "$bank" "$trial" "$name" > "$work/$name.csv"
            [[ $(wc -l < "$work/$name.csv") -eq 84 ]]
        done
        if [[ $compare == yes ]]; then
            cmp <(cut -d, -f1,3-8 "$work/current.csv") <(cut -d, -f1,3-8 "$work/reference.csv")
        fi
        for name in "${order[@]}"; do cat "$work/$name.csv"; done
    done
    exit
fi
cxx=$(xcrun -f clang++)
flags=(-std=c++17 -mmacosx-version-min=15.0 -isysroot "$(xcrun --sdk macosx --show-sdk-path)" -O3)
# Build the same target as a Swift package client. Xcode can produce
# one linked object while native SwiftPM emits per-source objects.
build_engine() {
    local root=$1 output=$2 bin
    mkdir -p "$output"
    if [[ $swiftpm == no ]]; then
        "$root/Scripts/compile-engine.sh" "$output/Engine.o"
        return
    fi
    local -a build=(swift build -c release --package-path "$root" --scratch-path "$output/build")
    "${build[@]}" --target NeiroEngine >&2
    bin=$("${build[@]}" --show-bin-path)
    if [[ -r "$bin/NeiroEngine.o" ]]; then
        cp "$bin/NeiroEngine.o" "$output/"
    elif [[ -d "$bin/NeiroEngine.build" ]]; then
        cp "$bin"/NeiroEngine.build/*.o "$output/"
    else
        echo 'No SwiftPM engine objects found.' >&2
        exit 1
    fi
    # Only the copied engine objects are needed by the drivers below.
    # Release the temporary SwiftPM cache before building the next engine.
    rm -rf "$output/build"
}
if [[ $compare == yes ]]; then
    build_engine "$work" "$work/baseline"
    baseline=(-I"$work/Sources/NeiroCore/include" "$work"/baseline/*.o)
fi
build_engine "$PWD" "$work/current-engine"
current=(-ISources/NeiroCore/include "$work"/current-engine/*.o)
# Keep the full hashes for comparisons between two current builds, including
# mapped vs prepared and the combined all-preset output. Only strip the final
# hash field when timing different versions with intentional sound changes.
compare_versions() {
    local a="$work/$1.hashes" b="$work/$2.hashes"
    if [[ $timing == no ]]; then
        diff -u "$a" "$b"
        return
    fi
    local file
    for file in "$a" "$b"; do
        sed -E 's/(,|combined PCM hash )[0-9a-f]{16}$/\1-/' "$file" > "$file.events"
    done
    diff -u "$a.events" "$b.events" || return 1
    awk 'NR==FNR {before[FNR]=$0;next} before[FNR]!=$0 {
             sub(/[0-9a-f]+$/, "", $0)
             sub(/[, ]$/, "", $0)
             print "# Changed PCM: " group "," $0
             changed++
         }
         END {printf "# Matched workloads, %d PCM hashes differ (%s vs %s)\n", changed, a, b}' \
        group="${3:-$2}" a="$1" b="$2" "$a" "$b"
}
run_swift() {
    local name=$1 benchmark=$2 workload=$3 flag
    shift 3
    if [[ $benchmark == Instrument && $name == v* ]] &&
       ! grep -q 'neiro_live_send_sysex' "$work/Sources/NeiroCore/include/NeiroCore.h"; then
        set -- -DNEIRO_NO_LIVE_SYSEX "$@"
    fi
    if [[ $benchmark == Instrument || $benchmark == Slots ]]; then set -- "$@" Benchmarks/ThreadTiming.swift; fi
    if [[ $benchmark == Slots ]]; then set -- "$@" Sources/NeiroTestSupport/TestSoundFont.swift; fi
    xcrun swiftc -O -swift-version 6 -parse-as-library -target "$(uname -m)-apple-macos15.0" \
        "$@" "Benchmarks/$benchmark.swift" -o "$work/$name"
    echo "# $name, $benchmark (SF2 default delay trimmed when eligible)"
    : > "$work/$name.csv"
    local -a modes=()
    if [[ $benchmark == Slots ]]; then
        modes+=("")
    elif [[ $benchmark == Attacks ]]; then
        if [[ $reset == no && $saturation == no && $release == no && $vl == no ]]; then modes+=(""); fi
        if [[ $vl == yes || $suite == yes ]]; then modes+=(--vl-keys); fi
        if [[ $release == yes || $suite == yes ]]; then modes+=(--note-off); fi
        if [[ $reset == yes || $suite == yes ]]; then modes+=(--reset); fi
        if [[ $saturation == yes || $suite == yes ]]; then modes+=(--saturation); fi
    else
        if [[ $suite == yes || ( $live == yes && $xg == no && $motion == no && $breath == no && $parts == no && $vibrato == no ) ]]; then modes+=(""); fi
        if [[ $suite == yes || $xg == yes ]]; then modes+=(--xg); fi
        if [[ $suite == yes || $motion == yes ]]; then modes+=(--motion); fi
        if [[ $suite == yes || $breath == yes ]]; then modes+=(--breath); fi
        if [[ $suite == yes || $parts == yes ]]; then modes+=(--parts --layers); fi
        if [[ $suite == yes || $vibrato == yes ]]; then modes+=(--vibrato); fi
        if [[ $suite == yes || ( $gs == yes && $mixer == no && $gate == no ) ]]; then modes+=(--gs); fi
        if [[ $suite == yes || $gate == yes ]]; then modes+=(--gate); fi
        if [[ $suite == yes || $mixer == yes ]]; then modes+=(--mixer); fi
    fi
    for flag in "${modes[@]}"; do
        "$work/$name" "$bank" "$frames" "$workload" ${flag:+"$flag"} ${trace:+"$trace"} | tee -a "$work/$name.csv"
    done
    cut -d, -f1-6,13 "$work/$name.csv" > "$work/$name.hashes"
}
swift_case() {
    if [[ $compare == yes ]]; then run_swift "v$tag" "$@" "${baseline[@]}"; fi
    run_swift current "$@" "${current[@]}"
    if [[ $compare == yes ]]; then compare_versions "v$tag" current "$1"; fi
}
if [[ $drums == yes ]]; then swift_case Slots "$notes"; exit 0; fi
# Test the synthetic kit with both builds. A user's melodic-only SF2
# remains sufficient for --suite.
if [[ $addKit == yes ]]; then (bank=''; swift_case Slots "$notes"); fi
if [[ $attack == yes || $reset == yes || $saturation == yes || $suite == yes ]]; then swift_case Attacks "$notes"; fi
if [[ $live == yes || $gs == yes || $suite == yes ]]; then swift_case Instrument "$seconds"; fi
if [[ $attack == yes || $reset == yes || $saturation == yes || $gs == yes || $live == yes ]]; then exit 0; fi
if [[ $device == yes ]]; then
    audio=(-fobjc-arc -ISources/NeiroCore/include -ISources/NeiroAudio/include)
    xcrun clang -O3 -mmacosx-version-min=15.0 "${audio[@]}" -c Sources/NeiroAudio/Audio.m -o "$work/Audio.o"
    "$cxx" "${flags[@]}" "${audio[@]}" -c Benchmarks/LiveLatency.mm -o "$work/Latency.o"
    xcrun swiftc -target "$(uname -m)-apple-macos15.0" "$work/current-engine/Engine.o" "$work/Audio.o" "$work/Latency.o" -lc++ \
        -framework CoreMIDI -framework AVFAudio -framework CoreAudio -framework Foundation -o "$work/device"
    args=(--notes "$notes")
    if [[ -n $protocol ]]; then args+=("$protocol"); fi
    if [[ $builtin == yes ]]; then args+=(--built-in); fi
    if [[ $trim != no ]]; then args+=("$trim"); fi
    if [[ -n $quantum ]]; then args+=(--quantum "$quantum"); fi
    "$work/device" "$bank" "${args[@]}"
    exit
fi

# Each library version uses the same offline Swift driver. Only the
# current one also measures a separate, prepared bank.
build_offline() {
    local out=$1
    shift
    xcrun swiftc -O -swift-version 6 -parse-as-library -target "$(uname -m)-apple-macos15.0" \
        "$@" Benchmarks/ThreadTiming.swift Benchmarks/Offline.swift -o "$work/$out"
}
run_render() {
    local name=$1 driver=$2 mode=$3 presets=presets
    if [[ $mode == prepared ]]; then presets=prepared-presets; fi
    echo "# $name, 48000 Hz"
    "$work/$driver" "$bank" "$mode" "$frames" "$seconds" | tee "$work/$name.csv"
    cut -d, -f1-4,13 "$work/$name.csv" > "$work/$name.hashes"
    if [[ $sweep == yes ]]; then
        "$work/$driver" "$bank" "$presets" | tee -a "$work/$name.hashes"
    fi
}
if [[ $compare == yes ]]; then
    build_offline previous-offline "${baseline[@]}"
fi
build_offline offline "${current[@]}"
if [[ $controls == no ]]; then
    if [[ $compare == yes ]]; then run_render "v$tag" previous-offline mapped; fi
    run_render mapped offline mapped
    run_render prepared offline prepared
    diff -u "$work/mapped.hashes" "$work/prepared.hashes"
    if [[ $compare == yes ]]; then compare_versions "v$tag" mapped; fi
fi
run_controllers() {
    local name=$1 driver=$2
    echo "# $name, 96000 Hz, 64 frames"
    "$work/$driver" "$bank" controllers ${trace:+"$trace"} | tee "$work/$name.csv"
    cut -d, -f1,2,8,9 "$work/$name.csv" > "$work/$name.hashes"
}
if [[ $compare == yes ]]; then run_controllers "controllers-v$tag" previous-offline; fi
run_controllers controllers offline
if [[ $compare == yes ]]; then compare_versions "controllers-v$tag" controllers; fi
