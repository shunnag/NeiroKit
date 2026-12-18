#!/bin/sh
# SPDX-License-Identifier: MIT
# Compile the same Swift engine for standalone C clients and framework slices.
set -eu
if [ "$#" -ne 1 ] && [ "$#" -ne 3 ]; then
    echo "Usage: $0 OUTPUT.{o,ll} [SDK TARGET]" >&2
    exit 2
fi
root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
sdk=${2:-macosx}
target=${3:-$(uname -m)-apple-macos15.0}
case $1 in
    *.ll) emit=-emit-ir ;;
    *) emit=-emit-object ;;
esac
xcrun --sdk "$sdk" swiftc -module-name NeiroEngine -swift-version 6 -parse-as-library \
    -O -whole-module-optimization -target "$target" -sdk "$(xcrun --sdk "$sdk" --show-sdk-path)" \
    -I "$root/Sources/NeiroCore/include" "$emit" "$root"/Sources/NeiroEngine/*.swift -o "$1"
