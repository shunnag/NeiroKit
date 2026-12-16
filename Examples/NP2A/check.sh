#!/bin/sh
# The host checkout and SoundFont are read-only inputs. No NP2A files are copied.
set -eu
if [ "$#" != 2 ]; then
    echo "Usage: $0 /path/to/NP2A /path/to/bank.sf2" >&2
    exit 2
fi
here=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
host="$1/Sources/NP2Core"
up="$host/upstream"
src="$here/../../Sources/NeiroCore"
out=$(mktemp -d "${TMPDIR:-/tmp}/neiro-port.XXXXXXXX")
trap 'rm -rf "$out"' EXIT
for file in "$here/NeiroPort.c" "$here/Check.c" "$up/cbus/mpu98ii.c" "$up/sound/sound.c"; do
    xcrun clang -std=gnu11 -O2 -I"$host/port/include" -I"$up" -I"$up/i386c" -I"$up/i386c/ia32" \
        -I"$src/include" -DSUPPORT_SOUND_SB16 -DSUPPORT_SMPU98 -DCPUCORE_IA32 -DVAEG_FIX \
        -DOSLANG_UTF8 -DOSLINEBREAK_LF -c "$file" -o "$out/$(basename "$file").o"
done
xcrun clang++ -std=c++17 -O2 -I"$src/include" "$src"/*.cpp "$out"/*.o -o "$out/check"
"$out/check" "$2"
