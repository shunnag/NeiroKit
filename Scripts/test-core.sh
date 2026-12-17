#!/bin/bash
# Local fault injection uses a separate executable, outside the library or app.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/neiro-core.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
swift run -c release neiro make-test-bank "$work/sine.sf2"
xcrun clang++ -std=c++17 -O2 -Wall -Wextra -Wpedantic -ISources/NeiroCore -ISources/NeiroCore/include \
    Sources/NeiroCore/*.cpp Tests/NeiroCoreChecks/HostChecks.cpp -o "$work/check"
"$work/check" "$work/sine.sf2"
