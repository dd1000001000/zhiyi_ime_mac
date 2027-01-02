#!/bin/bash
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Builds the macOS installer package with every optional part (recommendation model and n-grams,
# offline translation, voice input) and all of the Traditional Chinese data from the sources and the
# pinned public inputs. A person and
# the release workflow (.github/workflows/macos-release.yml) run exactly this.
#
#   mac/release/build_release.sh [--channel dev|release] [--work DIR] [--cache DIR]
#
#   --channel C   which product of mac/package/product.env is built: release (what is published:
#                 the release workflow asks for it) or dev. Default: the CHANNEL line of
#                 product.env, which stays dev. The environment does not choose.
#   --work DIR    everything is written here (default: build-mac/release under the repository).
#                 It must be new, empty, or a folder this script used before. Inside the
#                 repository it must be under build-mac/.
#   --cache DIR   the downloads (default: DIR of --work, /cache). fetch_inputs.sh checks them on
#                 every run, cached or not. The model files go to <repository>/models.
#
# Result, in <work>/dist (the files of a release):
#   <PRODUCT_NAME>-v<version>.pkg            the package (signed app, unsigned .pkg)
#   build-info.txt                           what it was built from and with
#   SHA256SUMS                               of the two files above
# and in <work>/symbols-dist (not a file of a release):
#   <PRODUCT_NAME>-v<version>-dSYMs.tar.gz          the debug symbols of its programs, by UUID
#   <PRODUCT_NAME>-v<version>-dSYMs.tar.gz.sha256   its checksum
# The package installs nothing here and nothing is registered or started as an input method.
#
# Steps: fetch (fetch_inputs.sh); llama-server b11480 with the patch of scripts/llama_server_pos;
# mac/package/build_app.sh (which runs its own checks, the menu tests and --selftest);
# mac/ime/Tests/headless/check.sh on the built app, with the Laya smoke set and the translator
# check against the stand-in server (neither needs a screen; no real translation model is run);
# mac/package/make_pkg.sh (which checks the licences and the debug symbols); the expanded package
# compared with the app; the symbols; checksums.
#
# The debug symbols hold the source paths of the machine that built them (build_app.sh maps none).
# Those of the release workflow name the runner's folders; those of a build of your own name yours.
#
# Needs macOS on Apple silicon, Xcode (the releases use 27.2), CMake and Python 3, and about 3 GB
# of disk. The product's names, source and update address are those of mac/package/product.env.
#
# Environment: variables that would change what goes into the package are cleared. Kept:
# ZHIYI_JOBS, ZHIYI_BUILD_NUMBER, PYTHON, DEVELOPER_DIR, and
#   SIGN_IDENTITY                a signing certificate of the keychain (build_app.sh); unset or
#                                empty: ad-hoc. The published releases are signed with the project's
#                                self-signed certificate by the release workflow.
#   ZHIYI_EXPECTED_CERT_SHA256   with SIGN_IDENTITY: the SHA-256 of that certificate; the app in the
#                                package is then checked to be signed with it (check_signature.sh).
set -euo pipefail
umask 022

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
die() { echo "build_release: $*" >&2; exit 1; }
step() { echo; echo "==== $*"; }

unset ZHIYI_CHANNEL ZHIYI_APP_DIR ZHIYI_BUILD_DIR ZHIYI_OVERLAY ZHIYI_PRODUCT_ENV_SH ZHIYI_VERSION
unset ZHIYI_PRODUCT_ENV
unset ZHIYI_SWIFT_WERROR SKIP_SELFTEST SKIP_MENU_TESTS REBUILD_DATA ZHIYI_VOICE
unset LAYA_ORT_DIR ZHIYI_LAYA_MODEL_DIR ZHIYI_NGRAM_PATH ZHIYI_NGRAM_HANT_PATH ZHIYI_NGRAM_YUE_PATH ZHIYI_TABLE_SOURCES ZHIYI_REQUIRE_HANT
unset ZHIYI_LLAMA_SERVER ZHIYI_LLAMA_DIR ZHIYI_GLOSSARY_DIR ZHIYI_GLOSSARY_MANIFEST ZHIYI_TEST_BUILD
unset ZHIYI_TRANSLATOR_SERVER ZHIYI_TRANSLATOR_MODEL LAYA_SMOKE_CASES ZHIYI_PINS ZHIYI_CURL
unset CFLAGS CXXFLAGS CPPFLAGS LDFLAGS OBJCFLAGS OBJCXXFLAGS SDKROOT DESTDIR BASH_ENV
export LC_ALL=en_US.UTF-8

work=
cache=
asked_channel=
while [ $# -gt 0 ]; do
    case $1 in
        --channel)
            [ $# -ge 2 ] || die "--channel needs dev or release"
            case $2 in dev | release) asked_channel=$2 ;; *) die "--channel is dev or release, not '$2'" ;; esac
            shift 2
            ;;
        --work) [ $# -ge 2 ] || die "--work needs a folder"; work=$2; shift 2 ;;
        --cache) [ $# -ge 2 ] || die "--cache needs a folder"; cache=$2; shift 2 ;;
        -h | --help) sed -n '4,/^set /{/^set /!p;}' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done
work=${work:-$root/build-mac/release}
case $work in /*) ;; *) work="$PWD/$work" ;; esac
work=${work%/}
cache=${cache:-$work/cache}
case $cache in /*) ;; *) cache="$PWD/$cache" ;; esac
case $work in
    "" | / | "$root" | "$HOME") die "not a work folder: $work" ;;
    */../* | */..) die "the work folder must not contain ..: $work" ;;
    "$root"/build-mac/*) ;;
    "$root"/*) die "a work folder inside the repository must be under build-mac/: $work" ;;
esac
marker="$work/.zhiyi-release-work"
if [ -d "$work" ] && [ ! -f "$marker" ] && [ -n "$(ls -A "$work")" ]; then
    # fetch_inputs.sh run by hand makes <default work folder>/cache.
    [ "$(ls -A "$work")" = cache ] || die "the work folder is not empty and not one of this script's: $work"
fi

# ---- the machine --------------------------------------------------------------------------------
[ "$(uname -s)" = Darwin ] && [ "$(uname -m)" = arm64 ] || die "macOS on Apple silicon is needed"
python=${PYTHON:-$(command -v python3 || true)}
[ -n "$python" ] || die "python3 was not found"
export PYTHON=$python
cmake=$(command -v cmake || true)
[ -n "$cmake" ] || die "cmake was not found"
xcode=$(xcodebuild -version 2>/dev/null | tr '\n' ' ' || true)
[ -n "$xcode" ] || xcode="command line tools only"
swift_version=$(xcrun --sdk macosx swiftc --version 2>/dev/null | head -n 1)
[ -n "$swift_version" ] || die "swiftc was not found (Xcode)"
case $xcode in
    "Xcode 27.2 "*) ;;
    *) echo "build_release: note: the releases are built with Xcode 27.2, this is: $xcode" ;;
esac

# The scripts that build and package read the channel from here.
[ -z "$asked_channel" ] || export ZHIYI_CHANNEL=$asked_channel
identity=${SIGN_IDENTITY:--}
expected_certificate=${ZHIYI_EXPECTED_CERT_SHA256:-}
if [ -n "$expected_certificate" ]; then
    [[ $expected_certificate =~ ^[0-9a-f]{64}$ ]] || die "ZHIYI_EXPECTED_CERT_SHA256 is not 64 lowercase hex digits"
    [ "$identity" != - ] || die "ZHIYI_EXPECTED_CERT_SHA256 is set but SIGN_IDENTITY is not: the app would be signed ad-hoc"
fi

product_env="$root/mac/package/product_env.sh"
name=$("$product_env" get PRODUCT_NAME) || die "product.env has no PRODUCT_NAME"
[[ $name =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "PRODUCT_NAME is not a plain name"
data_subdir=$("$product_env" get DATA_SUBDIR) || die "product.env has no DATA_SUBDIR"
[[ $data_subdir =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "DATA_SUBDIR is not a plain name"
channel=$("$product_env" channel) || die "product.env has no channel"
# make_pkg.sh refuses this too, but only after the whole build.
if [ "$channel" = release ] && ! "$product_env" get SOURCE_URL >/dev/null 2>&1; then
    die "the release channel needs release.SOURCE_URL in mac/package/product.env (where the matching source is published)"
fi
version=$(head -n 1 "$root/VERSION" | sed 's/[-+].*//' | tr -d '[:space:]')
[[ $version =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || die "VERSION is not numeric"
commit=$(git -C "$root" rev-parse HEAD 2>/dev/null || echo unknown)
if [ "$commit" != unknown ] &&
    [ -n "$(git -C "$root" --no-optional-locks status --porcelain --untracked-files=no 2>/dev/null)" ]; then
    commit="$commit with local changes"
fi

# ---- the work folder: only what this script made there is ever removed ----------------------------
mkdir -p "$work"
: >"$marker"
for part in app stage dist llama llama-build llama-server translator-fake pkgcheck symbols symbols-dist tmp; do
    rm -rf -- "${work:?}/${part:?}"
done
mkdir -p "$work/tmp" "$work/dist" "$work/symbols-dist"
export TMPDIR="$work/tmp"

echo "product    $name $version, channel $channel"
echo "commit     $commit"
echo "work       $work"
echo "toolchain  $xcode| $swift_version"
echo "signing    $([ "$identity" = - ] && echo ad-hoc || echo 'identity from SIGN_IDENTITY')"
update_url=$("$product_env" get UPDATE_BASE_URL 2>/dev/null || true)
update_key=$("$product_env" get UPDATE_PUBLIC_KEY 2>/dev/null || true)
if [ -n "$update_url" ] && [ -n "$update_key" ]; then
    updates="from $update_url"
else
    updates="none (product.env has no update address and key for this channel)"
fi
echo "updates    $updates"

step "1. inputs"
# All parts, the sources of the Traditional shape tables (hant) among them.
"$here/fetch_inputs.sh" "$cache"

step "2. llama-server (b11480 and the patch)"
mkdir -p "$work/llama" "$work/llama-server"
/usr/bin/tar -xzf "$cache/downloads/llama.cpp-b11480.tar.gz" -C "$work/llama"
llama_src="$work/llama/llama.cpp-b11480"
[ -f "$llama_src/CMakeLists.txt" ] || die "the llama.cpp archive has no llama.cpp-b11480 folder"
"$python" -I "$root/scripts/llama_server_pos/apply_patch.py" "$llama_src"
llama_server="$work/llama-server/llama-server"
BUILD_DIR="$work/llama-build" CMAKE="$cmake" JOBS="${ZHIYI_JOBS:-}" \
    "$root/scripts/llama_server_pos/build_macos.sh" "$llama_src" "$llama_server" >"$work/llama-server/build.log" 2>&1 ||
    { tail -n 40 "$work/llama-server/build.log" >&2; die "llama-server did not build (log: $work/llama-server/build.log)"; }
tail -n 2 "$work/llama-server/build.log"

step "3. the app (mac/package/build_app.sh)"
app="$work/stage/$name.app"
mkdir -p "$work/app"
LAYA_ORT_DIR="$cache/onnxruntime" \
    ZHIYI_LAYA_MODEL_DIR="$root/models/laya" \
    ZHIYI_NGRAM_PATH="$root/models/ngram/zh.ngram" \
    ZHIYI_NGRAM_HANT_PATH="$root/models/ngram/zh-Hant-free.ngram" \
    ZHIYI_NGRAM_YUE_PATH="$root/models/ngram/zh-yue.ngram" \
    ZHIYI_TABLE_SOURCES="$cache/tables" \
    ZHIYI_REQUIRE_HANT=1 \
    ZHIYI_LLAMA_SERVER="$llama_server" \
    ZHIYI_LLAMA_DIR="$llama_src" \
    ZHIYI_GLOSSARY_DIR="$cache/glossary" \
    ZHIYI_GLOSSARY_MANIFEST="$cache/glossary/glossary.json" \
    ZHIYI_VOICE=1 \
    ZHIYI_APP_DIR="$work/stage" \
    ZHIYI_BUILD_DIR="$work/app/build" \
    "$root/mac/package/build_app.sh"
[ -d "$app" ] || die "build_app.sh left no $app"
for part in Contents/Resources/laya/laya.feather.onnx Contents/Resources/ngram/zh.ngram \
    Contents/Resources/ngram/zh-Hant.ngram Contents/Resources/ngram/zh-yue.ngram \
    Contents/Resources/$data_subdir/pinyin-hant.dict.bin \
    Contents/Resources/$data_subdir/tables/cangjie5.dict.bin Contents/Resources/$data_subdir/jyutping.dict.bin \
    Contents/Resources/$data_subdir/zhuyin-tones.bin Contents/Resources/$data_subdir/opencc/STPhrases.txt \
    Contents/Frameworks/libonnxruntime.dylib Contents/Helpers/llama-server \
    Contents/Helpers/zhiyi-asr-worker Contents/Helpers/zhiyi-plugin-guard Contents/Helpers/zhiyi-skin \
    Contents/Helpers/zhiyi-scheme Contents/Helpers/zhiyi-table \
    Contents/Helpers/zhiyi-mcp Contents/Resources/$data_subdir/settings_catalog.json \
    Contents/Helpers/ZhiyiSettings.app; do
    [ -e "$app/$part" ] || die "the app lacks $part"
done
! plutil -extract ZhiyiTestBuild raw "$app/Contents/Info.plist" >/dev/null 2>&1 || die "the app is marked as a test build"

step "4. checks without a screen"
# The stand-in translation server of the translator's tests (no model).
"$cmake" -S "$root" -B "$work/translator-fake" -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_COMPILER=/usr/bin/cc -DCMAKE_CXX_COMPILER=/usr/bin/c++ \
    -DCMAKE_OSX_SYSROOT=macosx -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCXXIME_BUILD_TESTS=ON -DZHIYI_TRANSLATION=ON >"$work/translator-fake.configure.log" 2>&1 ||
    { tail -n 30 "$work/translator-fake.configure.log" >&2; die "cmake configure of the stand-in server failed"; }
"$cmake" --build "$work/translator-fake" --target mac_translation_fake_llama_server \
    -j "${ZHIYI_JOBS:-$(sysctl -n hw.ncpu)}" >"$work/translator-fake.build.log" 2>&1 ||
    { tail -n 30 "$work/translator-fake.build.log" >&2; die "the stand-in server did not build"; }
mkdir -p "$work/tmp/home"
# The real server starts at all (the check below uses the stand-in).
env -i PATH=/usr/bin:/bin HOME="$work/tmp/home" TMPDIR="$work/tmp" \
    "$app/Contents/Helpers/llama-server" --version >"$work/llama-server/version.log" 2>&1 ||
    { cat "$work/llama-server/version.log" >&2; die "the packaged llama-server does not run"; }
HOME="$work/tmp/home" ZHIYI_HOME="$work/tmp/home" \
    ZHIYI_TRANSLATOR_SERVER="$work/translator-fake/mac/core/tests/translation/mac_translation_fake_llama_server" \
    "$root/mac/ime/Tests/headless/check.sh" "$app" 2>&1 | tee "$work/headless.log"
# check.sh succeeds when a set is skipped; a release may not skip these two.
grep -q '^check.sh: laya smoke set passed' "$work/headless.log" || die "the Laya smoke set did not run"
grep -q '^check.sh: translator check passed' "$work/headless.log" || die "the translator check did not run"

step "5. the package (mac/package/make_pkg.sh)"
# With the folders the app's licences came from, which make_pkg.sh then compares them with.
LAYA_ORT_DIR="$cache/onnxruntime" ZHIYI_LLAMA_DIR="$llama_src" \
    "$root/mac/package/make_pkg.sh" --app "$app" --version "$version" --out-dir "$work/dist"
pkg="$work/dist/$name-v$version.pkg"
[ -f "$pkg" ] || die "make_pkg.sh left no $pkg"
pkgutil --expand-full "$pkg" "$work/pkgcheck"
packed="$work/pkgcheck/component.pkg/Payload/$name.app"
[ -d "$packed" ] || die "the package has no $name.app"
codesign --verify --deep --strict "$packed" || die "the signature of the app in the package does not verify"
diff -r "$app" "$packed" || die "the app in the package is not the app that was checked"
# With a certificate: all the code in the package is signed with that one and no other.
if [ "$identity" = - ]; then
    signing="ad-hoc; the .pkg is not signed"
else
    certificate=$expected_certificate
    [ -n "$certificate" ] || certificate=$("$here/check_signature.sh" --of "$packed") ||
        die "the app in the package is not signed with a certificate"
    "$here/check_signature.sh" "$packed" "$certificate" || die "the app in the package is not signed with the certificate"
    signing="certificate SHA-256 $certificate; the .pkg is not signed"
fi
rm -rf -- "${work:?}/pkgcheck"
echo "the package holds the checked app"

step "6. debug symbols"
# build_app.sh made one dSYM per program; make_pkg.sh matched their UUIDs against the programs it
# packaged and copied them next to the package. A package without them is no release.
dsyms="$work/dist/$name-v$version.dSYMs"
[ -d "$dsyms" ] || die "make_pkg.sh left no debug symbols ($dsyms)"
symbols="$work/symbols/$name-v$version-dSYMs"
mkdir -p "$work/symbols"
mv "$dsyms" "$symbols"
# dsymutil also writes maps of the files it read from; reading a crash report does not need them.
find "$symbols" -type d -name Relocations -prune -exec rm -rf {} +
: >"$symbols/uuids.txt"
for entry in "$symbols"/*.dSYM; do
    [ -d "$entry" ] || die "there is no .dSYM among the debug symbols"
    dwarfdump --uuid "$entry" | awk -v file="$(basename "$entry" .dSYM)" '{ print $2, $3, file }' >>"$symbols/uuids.txt"
done
[ -s "$symbols/uuids.txt" ] || die "the debug symbols have no UUID"
# Not in dist: what is there is attached to a release.
symbols_tar="$name-v$version-dSYMs.tar.gz"
COPYFILE_DISABLE=1 /usr/bin/tar -czf "$work/symbols-dist/$symbols_tar" \
    --uid 0 --gid 0 --uname root --gname wheel -C "$work/symbols" "$name-v$version-dSYMs"
cat "$symbols/uuids.txt"

step "7. build information and checksums"
{
    echo "product: $name $version ($channel channel)"
    echo "build number: $(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")"
    echo "commit: $commit"
    echo "macOS: $(sw_vers -productVersion) ($(sw_vers -buildVersion))"
    echo "Xcode: $xcode"
    echo "Swift: $swift_version"
    echo "CMake: $("$cmake" --version | head -n 1)"
    echo "Python: $("$python" --version 2>&1)"
    echo "signing: $signing"
    echo "updates: $updates"
    echo
    echo "inputs (SHA-256, name):"
    awk '!/^#/ && NF == 4 { print "  " $2 "  " $1 }' "$here/inputs.pins"
    for file in "$root"/models/laya/laya.feather.onnx "$root"/models/laya/next_rows.json \
        "$root"/models/laya/tokenizer.json "$root"/models/laya/unified_vocab.json "$root"/models/ngram/zh.ngram \
        "$root"/models/ngram/zh-Hant-free.ngram "$root"/models/ngram/zh-yue.ngram; do
        echo "  $(shasum -a 256 <"$file" | cut -d' ' -f1)  ${file#"$root"/}"
    done
    echo "built llama-server (before the app signs it):"
    echo "  $(shasum -a 256 <"$llama_server" | cut -d' ' -f1)  llama-server"
} >"$work/dist/build-info.txt"
(
    cd "$work/dist"
    shasum -a 256 "$name-v$version.pkg" build-info.txt >SHA256SUMS
    shasum -a 256 -c SHA256SUMS
)
(
    cd "$work/symbols-dist"
    shasum -a 256 "$symbols_tar" >"$symbols_tar.sha256"
    shasum -a 256 -c "$symbols_tar.sha256"
)

echo
cat "$work/dist/SHA256SUMS"
echo "release files in $work/dist (nothing was installed or published)"
echo "debug symbols in $work/symbols-dist/$symbols_tar"
echo "note: $symbols_tar holds the source paths of this machine"
