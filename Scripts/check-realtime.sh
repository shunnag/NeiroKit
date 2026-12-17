#!/bin/bash
# Inspect the entire live render and MIDI call graphs with Clang's function
# effects analysis. Normal release builds keep separate object files.
set -euo pipefail
cd "$(dirname "$0")/.."
if ! printf '#if !__has_attribute(nonblocking)\n#error needs nonblocking\n#endif\n' |
    xcrun clang++ -x c++ -fsyntax-only - 2>/dev/null; then
    echo "Skipping static realtime checks. Clang lacks the nonblocking attribute."
    exit 0
fi
{
    for file in Sources/NeiroCore/*.cpp Sources/NeiroAudio/Audio.mm; do
        printf '#include "%s"\n' "$file"
    done
} | xcrun clang++ -x objective-c++ -std=c++17 -fobjc-arc -mmacosx-version-min=13.0 \
    -I. -ISources/NeiroCore/include -ISources/NeiroAudio/include \
    -Werror=function-effects -fsyntax-only -
echo "Verified the nonblocking MIDI input and audio callbacks."
