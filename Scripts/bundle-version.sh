#!/bin/sh
# SPDX-License-Identifier: MIT
# The player and every framework slice must report the C header version.
set -eu
cd "$(dirname "$0")/.."
case "$#:${1-}" in
    0:) offset=0 ;;
    # The last manually assigned CFBundleVersion was 29. Keep builds ordered
    # after it, including patch releases and the transition to 1.0.0.
    1:--build) offset=29 ;;
    *) echo "Usage: $0 [--build]" >&2; exit 2 ;;
esac
awk -v offset="$offset" '
    $1 == "#define" && $2 ~ /^NEIRO_VERSION_(MAJOR|MINOR|PATCH)$/ {
        if (++seen[$2] != 1 || NF != 3 || $3 !~ /^(0|[1-9][0-9]*)$/) invalid = 1
        value[$2] = $3
    }
    END {
        if (invalid || !seen["NEIRO_VERSION_MAJOR"] || !seen["NEIRO_VERSION_MINOR"] || !seen["NEIRO_VERSION_PATCH"]) {
            print "Expected one numeric definition of each version component in NeiroCore.h" > "/dev/stderr"
            exit 1
        }
        major = value["NEIRO_VERSION_MAJOR"] + offset
        print major "." value["NEIRO_VERSION_MINOR"] "." value["NEIRO_VERSION_PATCH"]
    }
' Sources/NeiroCore/include/NeiroCore.h
