#!/bin/sh
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Builds zhiyi-livekeys (main.swift, one file, no Xcode project) with swiftc:
#
#   mac/tools/livekeys/build.sh [OUT_DIR]      OUT_DIR default build-mac/tools (in the repository)
#
# Prints the path of the program. Nothing is installed or signed (ad-hoc, as swiftc links it).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
out=${1:-$root/build-mac/tools}
/bin/mkdir -p "$out"
out=$(cd "$out" && pwd)
/usr/bin/xcrun swiftc -O -module-cache-path "$out/.module-cache" \
    -o "$out/zhiyi-livekeys" "$here/main.swift"
echo "$out/zhiyi-livekeys"
