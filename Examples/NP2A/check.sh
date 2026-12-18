#!/bin/sh
# The host checkout and SoundFont are read-only inputs. No NP2A files are copied.
set -eu
if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
    echo "Usage: $0 /path/to/NP2A /path/to/bank.sf2 [/path/to/NeiroKit.xcframework]" >&2
    exit 2
fi
here=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
bank=$2
src="$here/../../Sources/NeiroCore"
search=
if [ "$#" -eq 3 ]; then
    search=$(CDPATH= cd -- "$3/macos-arm64_x86_64" && pwd)
    headers="-F$search"
else
    headers="-I$src/include"
fi
out=$(mktemp -d "${TMPDIR:-/tmp}/neiro-port.XXXXXXXX")
trap 'rm -rf "$out"' EXIT
if [ -z "$search" ]; then
    # The synthesizer is identical for both guest CPU configurations.
    "$here/../../Scripts/compile-engine.sh" "$out/Engine.o"
fi

check_core() {
    dir="$out/$1"
    host=$2
    up="$host/upstream"
    mkdir "$dir"
    echo "Testing MPU-98II and mixer ($1)"
    case "$1" in
        ia32) set -- -I"$up/i386c" -I"$up/i386c/ia32" -DCPUCORE_IA32 ;;
        i286) set -- -I"$up/i286c" ;;
    esac
    for file in "$here/NeiroPort.c" "$here/Check.c" "$up/cbus/mpu98ii.c" "$up/sound/sound.c"; do
        xcrun clang -std=gnu11 -O2 -mmacosx-version-min=15.0 -I"$host/port/include" -I"$up" "$@" \
            "$headers" -DSUPPORT_SOUND_SB16 -DSUPPORT_SMPU98 -DVAEG_FIX \
            -DOSLANG_UTF8 -DOSLINEBREAK_LF -c "$file" -o "$dir/$(basename "$file").o"
    done
    if [ -n "$search" ]; then
        xcrun clang -F"$search" -framework NeiroKit -Xlinker -rpath -Xlinker "$search" "$dir"/*.o -o "$dir/check"
    else
        xcrun swiftc -target "$(uname -m)-apple-macos15.0" "$out/Engine.o" "$dir"/*.o -o "$dir/check"
    fi
    "$dir/check" "$bank" > "$dir/result"
    cat "$dir/result"
}

check_core ia32 "$1/Sources/NP2Core"
if [ -d "$1/Sources/NP2Core98" ]; then
    check_core i286 "$1/Sources/NP2Core98"
    diff -u "$out/ia32/result" "$out/i286/result"
    echo "IA-32 and i286 results match"
fi
