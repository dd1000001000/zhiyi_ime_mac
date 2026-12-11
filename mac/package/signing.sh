# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# How the code of the app is signed. Every program, library and bundle gets the hardened runtime
# (model plugins stay off without it, platform/include/zhiyi/plugin.h), and each one only the
# entitlements it needs:
#
#   the input method   com.apple.security.device.audio-input when it records (it has
#                      NSMicrophoneUsageDescription): the hardened runtime refuses the microphone
#                      without it
#   the input method and zhiyi-asr-worker
#                      com.apple.security.cs.disable-library-validation when the app holds ONNX
#                      Runtime, which they open, and its signature names no team (ad-hoc, or a
#                      certificate Apple did not issue): library validation then refuses it
#   everything else    none
#
# Sourced by build_app.sh and make_pkg.sh, which set zy_codesign when it is not codesign of PATH.
# zy_check_signing needs zy_native_binaries (dsyms.sh).
# shellcheck shell=bash

ZY_ENT_MICROPHONE=com.apple.security.device.audio-input
ZY_ENT_LIBRARIES=com.apple.security.cs.disable-library-validation

# Whether the signature of FILE names a team.
zy_has_team() { # file
    local team
    team=$(/usr/bin/codesign -dv "$1" 2>&1 | /usr/bin/sed -n 's/^TeamIdentifier=//p')
    [ -n "$team" ] && [ "$team" != "not set" ]
}

# The entitlements PART of APP needs, one a line, in byte order. PART: app (the input method),
# worker (zhiyi-asr-worker) or other. ONNX Runtime must have been signed before this is asked.
zy_entitlements_wanted() { # app, part
    local runtime="$1/Contents/Frameworks/libonnxruntime.dylib"
    case $2 in app | worker) ;; *) return 0 ;; esac
    if [ -e "$runtime" ] && ! zy_has_team "$runtime"; then echo "$ZY_ENT_LIBRARIES"; fi
    if [ "$2" = app ] && /usr/bin/plutil -extract NSMicrophoneUsageDescription raw "$1/Contents/Info.plist" >/dev/null 2>&1; then
        echo "$ZY_ENT_MICROPHONE"
    fi
}

# The entitlements FILE is signed with, one a line, in byte order.
zy_entitlements_of() { # file
    /usr/bin/codesign -d --entitlements - --xml "$1" 2>/dev/null |
        /usr/bin/grep -o '<key>[^<]*</key>' | /usr/bin/sed 's/<[^>]*>//g' | LC_ALL=C /usr/bin/sort
}

# zy_sign IDENTITY IDENTIFIER PATH [APP PART]: signs PATH with the hardened runtime, under
# IDENTIFIER ("": the one codesign takes from it), with the entitlements PART of APP needs (none
# without APP).
zy_sign() {
    local identity=$1 identifier=$2 path=$3 wanted= file= key status=0
    local words=(--force --sign "$identity" --options runtime)
    [ -z "$identifier" ] || words+=(--identifier "$identifier")
    if [ $# -ge 5 ]; then wanted=$(zy_entitlements_wanted "$4" "$5"); fi
    if [ -n "$wanted" ]; then
        file=$(/usr/bin/mktemp "${TMPDIR:-/private/tmp}/zhiyi-entitlements.XXXXXX") || return 1
        {
            printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict>\n'
            for key in $wanted; do printf '<key>%s</key><true/>\n' "$key"; done
            printf '</dict></plist>\n'
        } >"$file"
        words+=(--entitlements "$file")
    fi
    "${zy_codesign:-codesign}" "${words[@]}" "$path" || status=$?
    [ -z "$file" ] || /bin/rm -f "$file"
    return "$status"
}

# Whether FILE is signed with the hardened runtime.
zy_is_hardened() { # file
    /usr/bin/codesign -dv "$1" 2>&1 |
        /usr/bin/grep -E '^CodeDirectory .* flags=0x[0-9a-f]+\(([^)]*,)?runtime(,[^)]*)?\)' >/dev/null
}

# Says what is wrong and returns 1 unless APP, the bundles in Contents/Helpers and every program and
# library of it have the hardened runtime and exactly the entitlements of the table above.
zy_check_signing() { # app
    local app=$1 file part got want problem=0
    while IFS= read -r file; do
        [ -n "$file" ] || continue
        case ${file#"$app"} in
            "" | /Contents/MacOS/*) part=app ;;
            /Contents/Helpers/zhiyi-asr-worker) part=worker ;;
            *) part=other ;;
        esac
        if ! zy_is_hardened "$file"; then
            echo "no hardened runtime: ${file#"$app"/}"
            problem=1
        fi
        want=$(zy_entitlements_wanted "$app" "$part")
        got=$(zy_entitlements_of "$file")
        if [ "$got" != "$want" ]; then
            echo "entitlements of ${file#"$app"/}: has [$(echo $got)], needs [$(echo $want)]"
            problem=1
        fi
    done <<EOT
$app
$(/usr/bin/find "$app/Contents" -type d -name '*.app' -print)
$(zy_native_binaries "$app/Contents")
EOT
    return "$problem"
}
