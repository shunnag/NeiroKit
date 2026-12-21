#!/bin/bash
# SPDX-License-Identifier: MIT
# Run two isolated clients so the reader never links against the writing library.
set -euo pipefail
umask 077
if [[ $# != 2 && $# != 3 ]];then
    echo 'Usage: Scripts/test-snapshots.sh OLD.xcframework CURRENT.xcframework [BANK.sf2]' >&2
    exit 2
fi
if [[ $# == 3 && ! -f "$3" ]];then echo 'Expected a readable SoundFont.' >&2;exit 2;fi
kit=$(cd "$(dirname "$0")/.." && pwd)
old=$(cd "$1/macos-arm64_x86_64" && pwd)
current=$(cd "$2/macos-arm64_x86_64" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/neiro-states.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir "$work/states"
unset DYLD_FRAMEWORK_PATH DYLD_LIBRARY_PATH
compile_client() {
    local fw=$1 bin=$2
    shift 2
    xcrun swiftc -swift-version 6 -O -target "$(uname -m)-apple-macos15.0" -parse-as-library \
        -F "$fw" -framework NeiroKit -Xlinker -rpath -Xlinker "$fw" "$@" \
        "$kit/Sources/NeiroTestSupport/TestSoundFont.swift" "$kit/Benchmarks/Snapshots.swift" -o "$bin"
}
compile_client "$old" "$work/save"
compile_client "$current" "$work/load" -DCHECK_HOST_INPUT
shift 2
"$work/save" write "$work/states" "$@" > "$work/saved.csv"
"$work/load" read "$work/states" "$@" > "$work/loaded.csv"
cat "$work/loaded.csv"
