#!/bin/sh
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# The key checklists of voice input and of 高级模型 (混输, 改错): builds a test program of the input method (its own sources, the
# real adapter, bridge and engine; a made-up microphone, permission, speech detector, recognizers and
# voice bar, a made-up 高级模型), checks what AppEnvironment wires (wiring.swift) and types
# ../headless/key_checklist_voice.txt and key_checklist_uni.txt through it.
#
#   mac/ime/Tests/voice/build_and_check.sh CMAKE-BUILD-DIR [OUT-DIR] [-- check.sh arguments]
#
# CMAKE-BUILD-DIR: configured with -DZHIYI_VOICE=ON -DCXXIME_BUILD_TESTS=ON, with the test
# dictionaries made (ctest -R mac_core_test_data). OUT-DIR: default CMAKE-BUILD-DIR/voice-typing.
# Needs only cmake, xcrun and the macOS SDK. Nothing is installed; no microphone is opened and no
# window shown: the program holds no code that could (checked below with no_devices_check.cmake).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../../.." && pwd)"
build="$(cd "${1:?usage: build_and_check.sh CMAKE-BUILD-DIR [OUT-DIR] [-- check.sh arguments]}" && pwd)"
shift
out="$build/voice-typing"
if [ $# -gt 0 ] && [ "$1" != "--" ]; then
    out="$1"
    shift
fi
if [ "${1:-}" = "--" ]; then shift; fi
mkdir -p "$out"
out="$(cd "$out" && pwd)"
data="$build/mac-core-test-data"
[ -f "$data/pinyin.dict.bin" ] || {
    echo "build_and_check.sh: no test dictionaries: run ctest -R mac_core_test_data in $build" >&2
    exit 1
}

cmake --build "$build" --target zhiyi-voice-test-bundle -j 8 >"$out/cmake.log" 2>&1 || {
    tail -n 30 "$out/cmake.log" >&2
    exit 1
}

app="$out/ZhiyiVoiceTest.app/Contents"
rm -rf "$out/ZhiyiVoiceTest.app"
mkdir -p "$app/MacOS" "$app/Resources" "$out/tmp"
cat >"$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>zhiyi-voice-typing</string>
    <key>CFBundleIdentifier</key><string>invalid.zhiyi.test.voice-typing</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSUIElement</key><true/>
    <key>InputMethodConnectionName</key><string>invalid.zhiyi.test.voice-typing_Connection</string>
    <key>ZhiyiAppSupportDir</key><string>ZhiyiVoiceTest</string>
    <key>ZhiyiDataSubdir</key><string>data</string>
</dict>
</plist>
PLIST
ln -s "$data" "$app/Resources/data"

sdk="$(xcrun --sdk macosx --show-sdk-path)"
sources=""
for file in "$root"/mac/ime/App/*.swift; do
    [ "$(basename "$file")" = main.swift ] || sources="$sources $file"
done
# The link line of build_app.sh, with the test's library in place of the product's.
# shellcheck disable=SC2086
TMPDIR="$out/tmp" xcrun --sdk macosx swiftc -swift-version 6 -warnings-as-errors \
    -target arm64-apple-macosx14.0 -sdk "$sdk" -module-name ZhiyiVoiceTyping \
    -module-cache-path "$out/module-cache" -I "$root/mac/bridge" \
    -import-objc-header "$here/voice_world.h" -Xcc -I"$root/mac/bridge" \
    "$root"/mac/ime/Adapter/*.swift $sources "$here/main.swift" "$here/wiring.swift" \
    "$root"/mac/candidate/Sources/Layout/*.swift "$root"/mac/candidate/Sources/AppKit/*.swift \
    "$build/libzhiyi-voice-test-bundle.a" -lc++ \
    -framework Cocoa -framework InputMethodKit -framework Carbon -framework Foundation -framework Security \
    -o "$app/MacOS/zhiyi-voice-typing"

cmake -DNM=/usr/bin/nm -DPROGRAM="$app/MacOS/zhiyi-voice-typing" \
    -P "$root/mac/bridge/tests/no_devices_check.cmake"

# The only place the input method's sources ask for the system's devices.
users="$(grep -l 'ZYBSystemVoiceDevices()' "$root"/mac/ime/App/*.swift "$root"/mac/ime/Adapter/*.swift)"
[ "$users" = "$root/mac/ime/App/main.swift" ] || {
    echo "build_and_check.sh: ZYBSystemVoiceDevices() is called outside App/main.swift: $users" >&2
    exit 1
}

# AppEnvironment's own wiring, with its settings: hold the right Control to speak. Its home is a
# folder of this run, as check.sh does for the cases.
home="$(mktemp -d "$out/tmp/wiring.XXXXXX")"
mkdir -p "$home/Library/Application Support/ZhiyiVoiceTest"
printf '%s\n' '{"laya":{"rank":false,"compose":false,"next_words":false},"voice":{"enable":true,"key_mode":"hold"},"ascii_composer":{"switch_key":{"Control_R":"toggle_voice"}}}' \
    >"$home/Library/Application Support/ZhiyiVoiceTest/default.json"
wired=0
env -i PATH=/usr/bin:/bin HOME="$home" TMPDIR="$home" ZHIYI_HOME="$home" \
    "$app/MacOS/zhiyi-voice-typing" --wiring-check || wired=$?
rm -rf "$home"
[ "$wired" -eq 0 ] || exit 1

/bin/sh "$here/../headless/check.sh" "$out/ZhiyiVoiceTest.app" --set voice "$@"
/bin/sh "$here/../headless/check.sh" "$out/ZhiyiVoiceTest.app" --set uni "$@"
