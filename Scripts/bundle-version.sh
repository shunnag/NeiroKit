#!/bin/sh
# SPDX-License-Identifier: MIT
# The player and every framework slice must report the C header version.
set -eu
cd "$(dirname "$0")/.."
awk '
    $1 == "#define" && $2 ~ /^NEIRO_VERSION_(MAJOR|MINOR|PATCH)$/ {
        if (++seen[$2] != 1 || NF != 3 || $3 !~ /^(0|[1-9][0-9]*)$/) invalid = 1
        value[$2] = $3
    }
    END {
        if (invalid || !seen["NEIRO_VERSION_MAJOR"] || !seen["NEIRO_VERSION_MINOR"] || !seen["NEIRO_VERSION_PATCH"]) {
            print "Expected one numeric definition of each version component in NeiroCore.h" > "/dev/stderr"
            exit 1
        }
        print value["NEIRO_VERSION_MAJOR"] "." value["NEIRO_VERSION_MINOR"] "." value["NEIRO_VERSION_PATCH"]
    }
' Sources/NeiroCore/include/NeiroCore.h
