#!/bin/bash
# Local fault injection uses a separate executable, outside the library or app.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/neiro-core.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
swift build -c release --product neiro
cli=$(swift build -c release --show-bin-path)/neiro
"$cli" make-test-bank "$work/sine.sf2"
"$cli" make-test-bank "$work/other.sf2" --name "Second Set"
"$cli" inspect "$work/other.sf2" | grep -F 'Second Set · 16-bit · 3 presets'
if "$cli" make-test-bank "$work/sine.sf2" --name "Overwrite" 2>/dev/null ||
   "$cli" make-test-bank "$work/invalid.sf2" --name 2>/dev/null; then
    echo "Unexpected success creating an existing file or using a missing name" >&2
    exit 1
fi
test ! -e "$work/invalid.sf2"
"$cli" inspect "$work/sine.sf2" | grep -F 'Neiro Sine · 16-bit · 3 presets'
# The first operation creates a new slot. Only a full replacement can
# rename an existing slot. Both option orders must work as written.
"$cli" inspect "$work/sine.sf2" --overlay-keys "$work/other.sf2" 0:1=8:9 48=36,49=35 \
    --overlay "$work/other.sf2" 0:0=8:9 | grep -Fx $'8\t9\tOctave'
"$cli" inspect "$work/sine.sf2" --overlay "$work/other.sf2" 0:1=8:9 \
    --import "$work/other.sf2" 0:0=8:9 | grep -Fx $'8\t9\tSine'
if "$cli" inspect "$work/sine.sf2" --overlay-keys "$work/other.sf2" 0:0 48=36,49=36 2>/dev/null ||
   "$cli" inspect "$work/sine.sf2" --overlay-keys "$work/other.sf2" 0:0 2>/dev/null; then
    echo "Unexpected success with conflicting or missing key assignments" >&2
    exit 1
fi
# GM2 resolves the LSB as a variation, even when the same value
# identifies an SC-88 map in automatic mode.
"$cli" resolve "$work/sine.sf2" 121 2 0 --profile gm2 |
    grep -F 'gm2 · melodic · ch 1 · 121/2/0 → 0:0 Sine · fallback (missingPreset)'
"$cli" resolve "$work/sine.sf2" 120 0 0 --profile gm2 --channel 11 |
    grep -F 'gm2 · drum · ch 11 · 120/0/0 → 128:0 Drums · exact'
# A 480-tick clip with GM On, Note On, Note Off and End of Track.
{
    printf 'MThd\x00\x00\x00\x06\x00\x00\x00\x01\x01\xe0'
    printf 'MTrk\x00\x00\x00\x16\x00\xf0\x05\x7e\x7f\x09\x01\xf7'
    printf '\x00\x90\x45\x7f\x81\x70\x80\x45\x00\x81\x70\xff\x2f\x00'
} > "$work/one.mid"
"$cli" verify-live "$work/sine.sf2" "$work/one.mid" |
    grep -E 'frames=24000 messages=3 sysex=1 .*diff=0 .*overruns=0'
# Keep the variable-block check and both fixed-size timing passes on
# identical MIDI. Exercise a final partial block and a single-frame callback.
"$cli" verify-live "$work/sine.sf2" "$work/one.mid" --rate 44100 --measure 97 > "$work/timing.txt"
grep -E '^frames=22050 messages=3 sysex=1 .*diff=0 .*overruns=0' "$work/timing.txt"
grep -E '^rate=44100 quantum=97 blocks=228 budgetUs=[0-9.]+ cpuUs=[0-9.]+ corePercent=[0-9.]+ p50Us=[0-9.]+ p99Us=[0-9.]+ maxUs=[0-9.]+ worstFrame=[0-9]+ late=[0-9]+$' "$work/timing.txt"
"$cli" verify-live "$work/sine.sf2" "$work/one.mid" --measure 1 --rate 8000 |
    grep -F 'rate=8000 quantum=1 blocks=4000 '
"$cli" verify-live "$work/sine.sf2" "$work/one.mid" --measure 4096 --rate 384000 |
    grep -F 'rate=384000 quantum=4096 blocks=47 '
"$cli" verify-live "$work/sine.sf2" "$work/one.mid" --measure 64 --trace-cpu |
    grep -E '^rate=48000 quantum=64 blocks=375 .* worstCpuUs=[0-9.]+ lateBoth=[0-9]+ maxLateCpuUs=[0-9.]+$'
# Repeat the same validated performance. Keep interleaved timings in sync
# without preloading a second copy of the bank for each trial.
"$cli" verify-live "$work/sine.sf2" "$work/one.mid" --measure 97 --trials 3 > "$work/runs.txt"
test "$(wc -l < "$work/runs.txt")" -eq 4
head -n 1 "$work/runs.txt" | grep -q '^frames='
test "$(grep -c '^rate=48000 quantum=97 blocks=248 ' "$work/runs.txt")" = 3
printf '\n\n' | "$cli" verify-live "$work/sine.sf2" "$work/one.mid" --measure 64 --trials stdin --trace-cpu > "$work/runs.txt"
test "$(wc -l < "$work/runs.txt")" -eq 3
head -n 1 "$work/runs.txt" | grep -q '^frames='
test "$(grep -c '^rate=48000 quantum=64 blocks=375 .* lateBoth=' "$work/runs.txt")" = 2
# Compare two CLI processes and verify the alternating order and mismatch guard.
xcrun swiftc -swift-version 6 Benchmarks/CompareSong.swift -o "$work/compare-song"
"$work/compare-song" "$cli" "$cli" "$work/sine.sf2" "$work/one.mid" \
    --rate 44100 --pairs 2 --measure 97 --trace-cpu > "$work/pairs.txt"
test "$(grep -c 'rate=44100 quantum=97 blocks=228 .* lateBoth=' "$work/pairs.txt")" -eq 4
test "$(awk '/^pair=[12] / { print $2 }' "$work/pairs.txt" | paste -sd, -)" = build=old,build=new,build=new,build=old
grep -E '^pairs=2 oldCpuUs=.* newCpuUs=.* cpuChangePercent=.* oldP99Us=.* newP99Us=.* oldLate=[0-9]+ newLate=[0-9]+$' "$work/pairs.txt"
# Supply the same event counts with a different stereo checksum.
cat > "$work/mismatch" <<'SH'
#!/bin/sh
head -n 1 "$(dirname "$0")/runs.txt" | sed 's/hash=/hash=1/'
SH
chmod +x "$work/mismatch"
if "$work/compare-song" "$cli" "$work/mismatch" "$work/sine.sf2" "$work/one.mid" > "$work/mismatch.txt" 2>&1; then
    echo "Accepted a different waveform" >&2
    exit 1
fi
grep -q 'Check hash' "$work/mismatch.txt"
if printf 'x' | "$cli" verify-live "$work/sine.sf2" "$work/one.mid" --measure 64 --trials stdin > /dev/null 2>&1; then
    echo "Unexpected request on standard input" >&2
    exit 1
fi
for bad in '--trials 2' '--measure 64 --trials 0' '--measure 1 --trials 1001' '--measure 64 --trials invalid' \
           '--measure 2 --trials 2 --trials 1' '--trace-cpu' '--measure 64 --trace-cpu --trace-cpu' '--rate 7999' '--rate 384001' '--rate off' '--measure 0' '--measure 4097' '--measure 0.5'; do
    if "$cli" verify-live "$work/sine.sf2" "$work/one.mid" $bad > /dev/null 2>&1; then
        echo "Unexpected timing argument $bad" >&2
        exit 1
    fi
done
if "$cli" probe "$work/sine.sf2" --measure 64 > /dev/null 2>&1 ||
   "$cli" inspect "$work/sine.sf2" --rate 48000 > /dev/null 2>&1; then
    echo "Accepted verify-live options on another command" >&2
    exit 1
fi
# Two simultaneous pitches exercise stealing at a limit of one.
{
    printf 'MThd\x00\x00\x00\x06\x00\x00\x00\x01\x01\xe0'
    printf 'MTrk\x00\x00\x00\x0d\x00\x90\x3c\x64\x00\x90\x43\x64'
    printf '\x81\x70\xff\x2f\x00'
} > "$work/two.mid"
for limit in 1 2 1024; do
    "$cli" verify-live "$work/sine.sf2" "$work/two.mid" --profile xg --polyphony "$limit" |
        grep -E "frames=12000 .*diff=0 .*overruns=0 polyphony=$limit$" > "$work/verify-$limit.txt"
    "$cli" render "$work/sine.sf2" "$work/two.mid" "$work/out-$limit.wav" --profile xg --polyphony "$limit"
done
cmp "$work/out-2.wav" "$work/out-1024.wav"
if cmp -s "$work/out-1.wav" "$work/out-2.wav"; then
    echo "Voice limit did not change the chord" >&2
    exit 1
fi
for bad in 0 1025 1.5 --unknown; do
    if "$cli" verify-live "$work/sine.sf2" "$work/two.mid" --polyphony "$bad" 2>/dev/null; then
        echo "Unexpected polyphony $bad" >&2
        exit 1
    fi
done
if "$cli" probe "$work/sine.sf2" --polyphony 1 2>/dev/null; then
    echo "Unexpected voice limit accepted for probe" >&2
    exit 1
fi
target="$(uname -m)-apple-macos15.0"
xcrun swiftc -O -whole-module-optimization -target "$target" -swift-version 6 \
    -DNEIRO_ENGINE_TESTS -module-name NeiroEngine -parse-as-library -I Sources/NeiroCore/include \
    Sources/NeiroEngine/*.swift Tests/NeiroCoreChecks/*.swift -o "$work/HostChecks"
"$work/HostChecks" "$work/sine.sf2"

# Independently link external C++ and Objective-C++ clients against the
# production engine, without any allocation failure hooks.
Scripts/compile-engine.sh "$work/Engine.o"
# Check both input paths with a fully occupied instrument. Additional
# keys must change the signal relative to the undisturbed chord.
xcrun swiftc -O -swift-version 6 -parse-as-library -target "$target" -I Sources/NeiroCore/include \
    "$work/Engine.o" Benchmarks/Replacement.swift Benchmarks/ThreadTiming.swift -o "$work/replacements"
"$work/replacements" "$work/sine.sf2" 96000 64 3 trace 64,129,256,1024 1,8,32 \
    held,tails,parts,split,xg,gs,mixed > "$work/replacements.csv"
test "$(wc -l < "$work/replacements.csv")" -eq 169
for invalid in 0 1025 64, bad; do
    rc=0
    "$work/replacements" "$work/sine.sf2" 48000 32 3 wall "$invalid" 1 held > /dev/null 2>&1 || rc=$?
    test "$rc" -eq 2
done
echo "Verified 168 host and live workloads at the voice limit"

# Verify a silent-to-chord transition, including the boundaries between
# parts. Single messages and an atomic batch must yield the same PCM.
xcrun swiftc -O -swift-version 6 -parse-as-library -target "$target" -I Sources/NeiroCore/include \
    "$work/Engine.o" Benchmarks/Burst.swift Benchmarks/ThreadTiming.swift -o "$work/burst"
for path in single batch; do
    "$work/burst" "$work/sine.sf2" 48000 64 3 "$path" 1,8,31,32,33,64,65,255,256 gm,gm2,gs,xg,varied \
        > "$work/$path-burst.csv"
    awk -F, '
        NF != 20 { exit 1 }
        NR > 1 {
            if ($7 < 0 || $7 >= 128 || length($8) != 16 || $20 > $14 || $20 > $19) exit 1
            if ($9 != (NR % 2 == 0 ? "start" : "next")) exit 1
            print $1, $2, $3, $4, $5, $7, $8, $9
        }
        END { if (NR != 91) exit 1 }
    ' "$work/$path-burst.csv" > "$work/$path-burst.keys"
done
cmp "$work/single-burst.keys" "$work/batch-burst.keys"
for invalid in 0 257 1, bad; do
    rc=0
    "$work/burst" "$work/sine.sf2" 48000 64 3 batch "$invalid" gm2 > /dev/null 2>&1 || rc=$?
    test "$rc" -eq 1
done
echo "Verified 45 chords sent individually and as one batch"

# Keep the optional external comparator buildable without installing FluidSynth.
xcrun swiftc -O -swift-version 6 -parse-as-library -target "$target" -ISources/NeiroCore/include \
    "$work/Engine.o" Sources/NeiroTestSupport/TestSoundFont.swift Benchmarks/GMReference.swift -o "$work/compare"
xcrun swiftc -O -swift-version 6 -parse-as-library -target "$target" Benchmarks/AppleSampler.swift -o "$work/apple"
mkdir "$work/peer"
"$work/compare" --peer "$work/apple" --sine "$work/peer" --notes > "$work/peer.csv"
awk -F, 'NR == 1 { if ($1 != "bank" || $11 != "envelope") exit 1; next }
           { if ($5 != "paired" || $11 + 0 < 0.99) exit 1 }
           END { if (NR != 4) exit 1 }' "$work/peer.csv"
# Sending CC10 before the sampler has processed its first block can leave
# every patch centered. Exercise the two endpoints on the generated tone.
mkdir "$work/pan-peer"
"$work/compare" --peer "$work/apple" --sine "$work/pan-peer" --pan > "$work/peer-pan.csv"
awk -F, 'NR > 1 && $2 == 0 {
             if ($12 == 0 && $14 != "" && $14 + 0 < 0.01) left++
             if ($12 == 127 && $14 + 0 > 0.99) right++
         }
         END { if (NR != 19 || left != 1 || right != 1) exit 1 }' "$work/peer-pan.csv"
# A peer that exits successfully but returns a partial frame is still invalid.
cat > "$work/short-peer" <<'SH'
#!/bin/sh
printf 'short' > "$3"
SH
chmod +x "$work/short-peer"
mkdir "$work/short"
if "$work/compare" --peer "$work/short-peer" --sine "$work/short" --notes 2> "$work/short.log"; then
    echo "Accepted truncated peer output" >&2
    exit 1
fi
grep -q 'Expected 76800 stereo Float32 frames' "$work/short.log"
flags=(-std=c++17 -O2 -mmacosx-version-min=15.0 -Wall -Wextra -Wpedantic -ISources/NeiroCore/include)
xcrun clang++ "${flags[@]}" -c Tests/NeiroCoreChecks/LiveChecks.cpp -o "$work/LiveChecks.o"
xcrun swiftc -target "$target" "$work/Engine.o" "$work/LiveChecks.o" -lc++ -o "$work/LiveChecks"
"$work/LiveChecks" "$work/sine.sf2"
xcrun clang++ "${flags[@]}" -fobjc-arc -ISources/NeiroAudio -ISources/NeiroAudio/include \
    -c Tests/NeiroCoreChecks/LimiterChecks.mm -o "$work/LimiterChecks.o"
xcrun swiftc -target "$target" "$work/Engine.o" "$work/LimiterChecks.o" -lc++ \
    -framework AVFAudio -framework Foundation -o "$work/LimiterChecks"
"$work/LimiterChecks"

# A target depending on the C header alone would compile and then fail at
# link time. Verify that the product also supplies its Swift implementation.
ln -s "$PWD" "$work/NeiroKit"
mkdir -p "$work/Sources/CHost"
cp Tests/NeiroCoreChecks/PackageClient.c "$work/Sources/CHost/main.c"
cat > "$work/Package.swift" <<'SWIFT'
// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "Consumer",
    platforms: [.macOS(.v15)],
    dependencies: [.package(path: "NeiroKit")],
    targets: [
        .executableTarget(name: "CHost", dependencies: [
            .product(name: "NeiroCore", package: "NeiroKit")
        ])
    ])
SWIFT
swift run --package-path "$work" -c release CHost "$work/sine.sf2"
