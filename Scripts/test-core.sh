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
root=$PWD
(
    cd "$work"
    flags=(-std=c++17 -O2 -Wall -Wextra -Wpedantic -I"$root/Sources/NeiroCore" -I"$root/Sources/NeiroCore/include")
    xcrun clang++ "${flags[@]}" -c "$root"/Sources/NeiroCore/*.cpp
    for name in HostChecks LiveChecks InterpolationChecks; do
        xcrun clang++ "${flags[@]}" ./*.o "$root/Tests/NeiroCoreChecks/$name.cpp" -o "$name"
        "./$name" "$work/sine.sf2"
    done
    xcrun clang++ "${flags[@]}" -fobjc-arc -I"$root/Sources/NeiroAudio" -I"$root/Sources/NeiroAudio/include" \
        "$root/Tests/NeiroCoreChecks/LimiterChecks.mm" -framework AVFAudio -framework Foundation -o LimiterChecks
    ./LimiterChecks
)
