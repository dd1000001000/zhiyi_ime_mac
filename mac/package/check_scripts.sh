#!/bin/bash
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Checks dev_install.sh, uninstall.sh and make_pkg.sh WITHOUT touching the system:
#
#   mac/package/check_scripts.sh
#
# Everything happens in a scratch folder (made under $TMPDIR; HOME, TMPDIR and ZHIYI_HOME are
# pointed into it), on a copy of this folder and a fake app (a shell script with a plist, signed
# ad-hoc). The install scripts only ever run with --dry-run or DESTDIR=<scratch>, so nothing is
# installed, registered, killed or reset, and /Library, ~/Library, the keychain, TCC and launchd
# are not touched. make_pkg.sh builds a .pkg, which is expanded and read, never installed.
#
# It also runs build_app.sh --nest-settings on a fake app (section 7): the settings program is
# compiled (mac/settings/build_settings.sh --build-only) and placed in the app, both are signed, and
# the result is checked (identifiers, the control channel, the signature, no input method keys, no
# write outside the stage and build folders, an old nested app removed, extended attributes
# cleared, SIGN_IDENTITY on every codesign call, the compile cache following sources, flags and
# SDK), with a mutant of build_app.sh for each defense. Section 8 runs build_app.sh --embed-laya
# (the Laya model, step 3b) on fake apps with a fake ONNX Runtime dylib and fake model files: the
# layout, the laya switches (laya.rank, laya.compose, laya.next_words), the rpath, dlopen only, the signature, the refusals, each with mutants.
# Section 8b runs build_app.sh --embed-translation (offline translation, step 3c) on fake apps with
# fake llama-server programs, llama.cpp licence texts and language packs: the layout, the licences,
# what is refused, llama-server signed and checked in --nest-settings, --embed-laya and make_pkg.sh
# (with and without --resign), the comparison with the given server when the signature is as large as
# a certificate's, mutants.
# Section 8c puts voice input together on fake apps (a stand-in worker and runtime, the microphone
# texts) and runs --embed-laya, --nest-settings and make_pkg.sh on them, with mutants.
# Section 8d runs --nest-settings and make_pkg.sh on fake apps for the hardened runtime, the
# entitlements (signing.sh) and the guard of the model plugins, with mutants.
# Section 9 ends stand-ins of the processes of an app in the scratch folder (the input method, the
# settings program, llama-server, zhiyi-asr-worker) with the code that does it for the installed
# app (app_processes.sh: by the path of the app, never by name; processes of the same names in
# another folder, a process that has a file of the app open and one that has it mapped must survive;
# processes of an app that was replaced must be found). The lookup is first checked alone, with no
# signal sent, with the mutants that narrow or widen it; every real stop runs behind a guard: first
# a copy of the very code that is about to run, with its kill replaced by writing the pids to a log
# (it is not run when any other kill is left in it), and the real run is refused when that copy
# names anything but the stand-ins. A widened lookup written into zy_stop_app itself is one of the
# mutants the guard must refuse. Mutants take the stop and its wait out.
#
# THE FENCE (a second line, under every check): every bash this check starts, the scripts under test
# and their mutants included, has kill, pkill and killall as shell functions (BASH_ENV). They pass
# on only SIGTERM to the pid of a stand-in this check started and put on the list for that moment;
# everything else (every pkill and killall) is refused, logged, and fails the check. Before anything
# runs, every line of the scripts that mentions kill must be a comment, a message, or one of the few
# command forms the fence covers; otherwise the check stops there.
#
# What it cannot show: that the system commands (register, launchctl, tccutil, pkgutil) do what
# they should on a real machine; they are only printed. Two scripts DO run for real: the preinstall
# and the postinstall of the package, up to the point where they would register something for a
# user (they act on the processes of an app inside the scratch folder, which are probes of this
# check; the root registration is a stub there). The probes that play the
# input method catch the SIGBUS some scenarios provoke and exit 43, so nothing here crashes (no
# crash report, no dialog). It also runs tests/run_in_fresh_tmp_test.sh (the wrapper of the
# laya_model tests). No disk image is mounted
# and nothing else is changed outside the scratch folder: the two-volume guard of dev_install.sh
# is checked on device numbers (stat -f %d) of paths that exist anyway.
#
# It also checks the stamp of the prepared dictionaries (dictionary_inputs.sh) on a tree of small
# files in the scratch folder: a change of any input gives another stamp, with mutants; the checks of
# the data folder (data_checks.sh: no languages/methods/shape_tables in the bundled default.json,
# the word lists of mixed typing, nothing of rime-cantonese's ODbL place-name files, what the
# Traditional data needs) on small trees,
# with mutants; and that the full build asks for the Traditional data's sources before CMake runs
# (stopping for the release channel, going on without it for a dev build), with a stand-in cmake.
# And what an AI app needs to change settings (mcp_checks.sh): the files of the data folder, zhiyi-mcp's
# signature in fake apps and packages, and that no program of the tests ships, with mutants.

set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
here=$(cd "$(dirname "$0")" && pwd)

scratch=$(/usr/bin/mktemp -d "${TMPDIR:-/private/tmp}/zhiyi-package-check.XXXXXX") || exit 1
trap '/bin/rm -rf -- "$scratch"' EXIT
export HOME="$scratch/home" TMPDIR="$scratch/tmp" ZHIYI_HOME="$scratch/zhome"
/bin/mkdir -p "$HOME" "$TMPDIR"
unset SUDO_USER DESTDIR USER_HOME ZHIYI_INSTALL_USER_HOME ZHIYI_CHANNEL CHANNEL ZHIYI_CODESIGN ZHIYI_PKG_TEST_ROOT
unset ZHIYI_LLAMA_SERVER ZHIYI_LLAMA_DIR ZHIYI_GLOSSARY_DIR ZHIYI_GLOSSARY_MANIFEST ZHIYI_TEST_BUILD LAYA_ORT_DIR

# A copy of the scripts, so that the tests can edit product.env.
pkg="$scratch/mac/package"
/bin/mkdir -p "$pkg"
/usr/bin/ditto "$here" "$pkg"
[ -x "$pkg/product_env.sh" ] || { echo "no product_env.sh next to the scripts"; exit 1; }
# The files of the repository that the licences of an app come from (license_files.sh), and VERSION
# (the full build reads it first): the copy of the scripts takes $scratch for the repository.
src_root=$(cd "$here/../.." && pwd)
# data_files.h: uninstall.sh --purge reads the names of Zhiyi's files from it.
# scripts/ and data/tools/: what the full build reads to know whether the Traditional data can be made.
for f in VERSION LICENSE NOTICE THIRD_PARTY_NOTICES.txt data/licenses third_party/nlohmann/LICENSE third_party/nlohmann/json.hpp \
    third_party/darts-clone/LICENSE third_party/miniz/LICENSE third_party/sqlite3/PUBLIC-DOMAIN.md cmake/ZhiyiMacos.cmake \
    scripts data/tools shared/include/cxxime/data_files.h; do
    /bin/mkdir -p "$scratch/$(/usr/bin/dirname "$f")"
    /usr/bin/ditto "$src_root/$f" "$scratch/$f"
done

failures=0
checks=0
ok() { checks=$((checks + 1)); echo "ok   $1"; }
bad() { checks=$((checks + 1)); failures=$((failures + 1)); echo "FAIL $1"; }
expect() { # description, command...
    local description=$1
    shift
    if "$@" >/dev/null 2>&1; then ok "$description"; else bad "$description"; fi
}
expect_fail() { # description, command...  (must exit non-zero)
    local description=$1
    shift
    if "$@" >/dev/null 2>&1; then bad "$description"; else ok "$description"; fi
}

# ---------------------------------------------------------------------------------------------
# Before anything of the scripts under test runs: the lines that can send a signal, and the fence.
# ---------------------------------------------------------------------------------------------
# mentions_kill FILE: its lines that mention kill (pkill and killall too) and are neither a comment
# nor a message. A message is a line that is only echo or warn with one double-quoted string that
# runs no command (no $(...), no backquote); "echo x; /bin/kill ..." is not one.
mentions_kill() {
    /usr/bin/grep -v -E '^[[:space:]]*#' "$1" |
        /usr/bin/grep -v -E '^[[:space:]]*(echo|warn) "([^"`$\\]|\$[A-Za-z_])*";?[[:space:]]*$' |
        /usr/bin/grep kill
}
# unfenced_kills FILE: of those, the lines that are not one of the command forms the fence covers.
unfenced_kills() {
    mentions_kill "$1" | /usr/bin/sed -e 's/^[[:space:]]*//' | /usr/bin/grep -v -x -F \
        -e 'run /usr/bin/pkill -u "$TARGET_UID" -x cfprefsd || true' \
        -e '/bin/kill -TERM $pids 2>/dev/null || true'
}
for f in "$pkg"/*.sh "$pkg/pkg/preinstall" "$pkg/pkg/postinstall"; do
    [ "$(/usr/bin/basename "$f")" = check_scripts.sh ] && continue
    unfenced=$(unfenced_kills "$f")
    [ -z "$unfenced" ] || {
        echo "UNSAFE: $(/usr/bin/basename "$f") has a line with kill that the fence of this check does not know:"
        printf '%s\n' "$unfenced"
        echo "Nothing was run. Teach unfenced_kills and the fence the new form first."
        exit 1
    }
done

probe_name="zyprobe$$" # the product name the package scripts are rendered with (section 3)
fence="$scratch/fence"
/bin/mkdir -p "$fence"
: >"$fence/allowed"; : >"$fence/sent"; : >"$fence/refused"
printf 'ZY_FENCE=%q\n' "$fence" >"$fence/env.sh"
/bin/cat >>"$fence/env.sh" <<'EOF_FENCE'
# Sourced (BASH_ENV) by every bash the check starts. $ZY_FENCE/allowed: the pids that may get SIGTERM.
zy_fence_refuse() { echo "$*" >>"$ZY_FENCE/refused"; return 1; }
zy_fence_kill() {
    local pid
    if [ "${1:-}" = -0 ]; then command /bin/kill "$@"; return; fi # asks, sends nothing
    [ "${1:-}" = -TERM ] && [ $# -ge 2 ] || { zy_fence_refuse "kill $*"; return 1; }
    for pid in "${@:2}"; do
        /usr/bin/grep -q -x -F -- "$pid" "$ZY_FENCE/allowed" || { zy_fence_refuse "kill $*"; return 1; }
    done
    echo "kill $*" >>"$ZY_FENCE/sent"
    command /bin/kill "$@"
}
zy_fence_pkill() { zy_fence_refuse "pkill $*"; } # no script under test may end a process by name
function kill { zy_fence_kill "$@"; }
function /bin/kill { zy_fence_kill "$@"; }
function pkill { zy_fence_pkill "$@"; }
function /usr/bin/pkill { zy_fence_pkill "$@"; }
function killall { zy_fence_refuse "killall $*"; }
function /usr/bin/killall { zy_fence_refuse "killall $*"; }
EOF_FENCE
export BASH_ENV="$fence/env.sh"
# The fence itself, before it is relied on. Only a process of our own and names that match nothing
# are used, so that a fence that does not hold harms nothing.
/bin/sleep 60 &
fence_probe=$!
nobody="zy-no-such-process-$$"
printf '#!/bin/bash\n/bin/kill -TERM "$1"\nkill -TERM "$1"\nrun() { "$@"; }; run /bin/kill "$1"\nbash -c %s _ "$1"\n/usr/bin/pkill -TERM -x %s\npkill -x %s\n/usr/bin/killall %s\n' \
    "'/bin/kill -TERM \"\$1\"'" "$nobody" "$nobody" "$nobody" >"$fence/self.sh"
/bin/chmod 755 "$fence/self.sh"
"$fence/self.sh" "$fence_probe" >/dev/null 2>&1
if /bin/kill -0 "$fence_probe" 2>/dev/null && [ "$(/usr/bin/grep -c . "$fence/refused")" -eq 7 ] && [ ! -s "$fence/sent" ]; then
    ok "the fence: a script's kill, pkill and killall of anything that is not the check's own stand-in send nothing"
else
    bad "the fence does not hold (refused: $(/usr/bin/grep -c . "$fence/refused") of 7); nothing else is run"
    /bin/kill -TERM "$fence_probe" 2>/dev/null
    exit 1
fi
echo "$fence_probe" >"$fence/allowed"
# (the braces: the shell's own "Terminated" line about our sleep is dropped)
{ bash -c '/bin/kill -TERM "$1"' _ "$fence_probe"; wait "$fence_probe"; fence_status=$?; } 2>/dev/null
expect "the fence: SIGTERM to an allowed stand-in goes through" test "$fence_status" -eq 143 -a -s "$fence/sent"
: >"$fence/allowed"; : >"$fence/sent"; : >"$fence/refused"

# A copy of a script of the package folder with its defense taken out (sed arguments); the change
# must have happened, or the mutant would prove nothing.
make_mutant() { # source script, mutant name, sed arguments...
    local source=$1 mutant=$2
    shift 2
    local made=0
    /usr/bin/sed "$@" "$pkg/$source" >"$pkg/$mutant" && [ -s "$pkg/$mutant" ] && made=1
    /bin/chmod +x "$pkg/$mutant"
    if [ "$made" = 0 ] || /usr/bin/cmp -s "$pkg/$source" "$pkg/$mutant"; then bad "the mutant $mutant differs from $source"; else ok "the mutant $mutant differs from $source"; fi
}

# A folder listing that is compared as one line is made in byte order: the order of names with
# capitals differs between locales, and this check runs under whatever its caller has.
expect "every folder listing compared as one line is made in byte order" test \
    -z "$(/usr/bin/grep -E '/bin/ls [^|]*\| /usr/bin/tr' "$here/check_scripts.sh" | /usr/bin/grep -v -E 'LC_ALL=C /bin/ls [^|]*\| /usr/bin/tr')"

get() { "$pkg/product_env.sh" get "$1"; }
name=$(get PRODUCT_NAME)
bundle=$(get BUNDLE_ID)
support=$(get APP_SUPPORT_DIR)
install_dir=$(get INSTALL_DIR)

# The fixtures stand for built apps, so they are signed as those are (signing.sh): the hardened
# runtime and, by what the app holds, its entitlements.
# sign_as IDENTIFIER PATH [APP PART]: zy_sign, ad-hoc.
sign_as() { bash -c '. "$1"; shift; zy_sign - "$@"' _ "$pkg/signing.sh" "$@" >/dev/null 2>&1; }
# seal APP [IDENTIFIER]: the app signed (again), its nested code left as it is.
seal() { sign_as "${2:-$bundle}" "$1" "$1" app; }
# A fake app of the channel (or of another one), signed ad-hoc with its bundle id as identifier.
make_app() { # folder, bundle id, executable, version
    local app="$1/$3.app"
    /bin/rm -rf "$app"
    /bin/mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    printf '#!/bin/sh\nexit 0\n' >"$app/Contents/MacOS/$3"
    /bin/chmod +x "$app/Contents/MacOS/$3"
    bash -c '. "$1"; zy_write_licenses "$2" "$3"' _ "$pkg/license_files.sh" "$scratch" "$app/Contents/Resources/licenses"
    cat >"$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>$3</string>
<key>CFBundleIdentifier</key><string>$2</string>
<key>CFBundleShortVersionString</key><string>$4</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>InputMethodConnectionName</key><string>$2_Connection</string>
<key>TISInputSourceID</key><string>$2</string>
</dict></plist>
PLIST
    # An optional fifth argument: a data/dict.bin of that many bytes (a stand-in for a dictionary).
    if [ -n "${5:-}" ]; then
        /bin/mkdir -p "$app/Contents/Resources/data"
        /usr/bin/head -c "$5" /dev/zero | /usr/bin/tr '\0' 'x' >"$app/Contents/Resources/data/dict.bin"
    fi
    seal "$app" "$2"
}

make_app "$scratch/app1" "$bundle" "$name" 0.1.0
make_app "$scratch/app2" "$bundle" "$name" 0.2.0
make_app "$scratch/other" "$bundle.other" "$name" 0.1.0
/bin/mkdir -p "$scratch/unsigned"
/usr/bin/ditto "$scratch/app1/$name.app" "$scratch/unsigned/$name.app"
/bin/rm -rf "$scratch/unsigned/$name.app/Contents/_CodeSignature"

dev_install() { "$pkg/dev_install.sh" "$@"; }
uninstall() { "$pkg/uninstall.sh" "$@"; }
installed="$scratch/root$install_dir/$name.app"
user=$(id -un)
home_in_root="$scratch/root/Users/$user/Library"

echo "== dev_install.sh: dry run"
/bin/mkdir -p "$scratch/root"
dev_install --dry-run --app "$scratch/app1/$name.app" >"$scratch/dry.txt" 2>&1
expect "dry run exits 0" test $? -eq 0
replace_line=$(/usr/bin/grep -n "/bin/mv .*$install_dir.*$name.app\$\|/bin/mv .*/new/$name.app /Library" "$scratch/dry.txt" | /usr/bin/tail -1 | /usr/bin/cut -d: -f1)
whole_stop="    # not run (dry run or DESTDIR): end the processes of $install_dir/$name.app"
stop_line=$(/usr/bin/grep -n -x -F "$whole_stop" "$scratch/dry.txt" | /usr/bin/head -1 | /usr/bin/cut -d: -f1)
root_line=$(/usr/bin/grep -n -- "--register" "$scratch/dry.txt" | /usr/bin/head -1 | /usr/bin/cut -d: -f1)
user_line=$(/usr/bin/grep -n "launchctl asuser" "$scratch/dry.txt" | /usr/bin/head -1 | /usr/bin/cut -d: -f1)
if [ -n "$replace_line" ] && [ -n "$stop_line" ] && [ -n "$root_line" ] && [ -n "$user_line" ] &&
    [ "$replace_line" -lt "$root_line" ] && [ "$root_line" -lt "$stop_line" ] && [ "$stop_line" -lt "$user_line" ]; then
    ok "order: replace the app, then root register, then end every process of the old app, then user register"
else
    bad "order of steps (replace=$replace_line root=$root_line stop=$stop_line user=$user_line)"
fi
expect "dry run installed nothing in the scratch root" test -z "$(/bin/ls -A "$scratch/root")"

# Under sudo with --build: every optional variable build_app.sh reads reaches it (sudo drops the
# environment). A made-up id says root; --dry-run only prints the build command.
expect_passed() (
    id() { if [ "$1" = -u ] && [ $# -eq 1 ]; then echo 0; else command id "$@"; fi; }
    export -f id
    for variable in $optional; do export "$variable=given"; done
    export ZHIYI_CHANNEL=dev SUDO_USER="$user" ZHIYI_APP_DIR="$scratch/app1"
    "$1" --build --dry-run >"$scratch/dry-build.txt" 2>&1 || exit 1
    line=$(/usr/bin/grep -F "/build_app.sh" "$scratch/dry-build.txt" | /usr/bin/grep -F "/usr/bin/env" | /usr/bin/head -1)
    [ -n "$line" ] || exit 1
    for variable in $optional ZHIYI_CHANNEL DEVELOPER_DIR; do
        case $line in *" $variable="*) ;; *) echo "not passed on: $variable" >&2; exit 1 ;; esac
    done
)
# Not the ones of the checks themselves (stand-in product data, the compiler's strictness, menu tests).
optional=$(/usr/bin/grep -ohE '\$\{(ZHIYI_[A-Z_]+|LAYA_[A-Z_]+|SIGN_IDENTITY|PYTHON|REBUILD_DATA|SKIP_SELFTEST):-' "$pkg/build_app.sh" |
    /usr/bin/tr -d '${:-' | /usr/bin/sort -u | /usr/bin/grep -v -x -e ZHIYI_PRODUCT_ENV_SH -e ZHIYI_OVERLAY -e ZHIYI_SWIFT_WERROR)
expect "dev_install.sh --build under sudo passes on $(echo $optional | /usr/bin/wc -w | /usr/bin/tr -d ' ') variables, the channel and DEVELOPER_DIR" \
    env DEVELOPER_DIR=/given bash -c "$(declare -f expect_passed); optional='$optional' user='$user' scratch='$scratch'; expect_passed '$pkg/dev_install.sh'"

echo "== dev_install.sh: refusals"
expect_fail "needs root without --dry-run and DESTDIR" dev_install --app "$scratch/app1/$name.app"
expect_fail "an app of another bundle id" env DESTDIR="$scratch/root" "$pkg/dev_install.sh" --app "$scratch/other/$name.app"
expect_fail "an unsigned app" env DESTDIR="$scratch/root" "$pkg/dev_install.sh" --app "$scratch/unsigned/$name.app"
expect_fail "a missing app" env DESTDIR="$scratch/root" "$pkg/dev_install.sh" --app "$scratch/nothing/$name.app"
expect_fail "DESTDIR=/" env DESTDIR=/ "$pkg/dev_install.sh" --dry-run --app "$scratch/app1/$name.app"
expect_fail "DESTDIR=/Library" env DESTDIR=/Library "$pkg/dev_install.sh" --dry-run --app "$scratch/app1/$name.app"
expect_fail "relative DESTDIR" env DESTDIR=relative "$pkg/dev_install.sh" --dry-run --app "$scratch/app1/$name.app"
expect_fail "unknown option" dev_install --bogus
# Root without SUDO_USER: the function is tried with a fake id that answers 0.
if bash -c '. "$1"; id() { if [ "$1" = -u ] && [ $# -eq 1 ]; then echo 0; else command id "$@"; fi; }; unset SUDO_USER; resolve_target_user' _ "$pkg/package_common.sh" >/dev/null 2>&1; then
    bad "refuses root without SUDO_USER"
else
    ok "refuses root without SUDO_USER"
fi
if bash -c '. "$1"; id() { if [ "$1" = -u ] && [ $# -eq 1 ]; then echo 0; else command id "$@"; fi; }; SUDO_USER='"$user"'; resolve_target_user' _ "$pkg/package_common.sh" >/dev/null 2>&1; then
    ok "accepts root with SUDO_USER"
else
    bad "accepts root with SUDO_USER"
fi

# DESTDIR must not put the install folder at the real ~/Library/Input Methods (nothing is installed:
# the guard refuses before any step, and these are dry runs besides).
real_home=$(/usr/bin/dscl . -read "/Users/$user" NFSHomeDirectory 2>/dev/null | /usr/bin/sed -e 's/^NFSHomeDirectory://' | /usr/bin/tr -d '\n' | /usr/bin/sed 's/^ *//')
if [ -n "$real_home" ] && [ -d "$real_home" ]; then
    expect_fail "DESTDIR=<the real home folder>" env DESTDIR="$real_home" "$pkg/dev_install.sh" --dry-run --app "$scratch/app1/$name.app"
    expect_fail "DESTDIR=<a folder that holds the real home folder>" env DESTDIR="$(dirname "$real_home")" "$pkg/dev_install.sh" --dry-run --app "$scratch/app1/$name.app"
    expect_fail "DESTDIR=<the real home folder> (uninstall)" env DESTDIR="$real_home" "$pkg/uninstall.sh" --dry-run --purge
else
    bad "could not find the home folder of $user to test DESTDIR against"
fi
expect_fail "DESTDIR=/private/var/db" env DESTDIR=/private/var/db "$pkg/dev_install.sh" --dry-run --app "$scratch/app1/$name.app"
expect_fail "DESTDIR=/Volumes" env DESTDIR=/Volumes "$pkg/dev_install.sh" --dry-run --app "$scratch/app1/$name.app"
expect "a scratch DESTDIR is still accepted" env DESTDIR="$scratch/root" "$pkg/dev_install.sh" --dry-run --app "$scratch/app1/$name.app"

echo "== the home folder: dscl output, USER_HOME"
dscl_value() { bash -c '. "$1"; parse_dscl_value "$2" "$3"' _ "$pkg/package_common.sh" "$@"; }
expect "dscl: a plain value on the same line" test "$(dscl_value NFSHomeDirectory 'NFSHomeDirectory: /Users/plain')" = "/Users/plain"
expect "dscl: a value with a space is on the next line" test "$(dscl_value NFSHomeDirectory "$(printf 'NFSHomeDirectory:\n /Users/John Smith')")" = "/Users/John Smith"
expect "dscl: a volume path with a space" test "$(dscl_value NFSHomeDirectory "$(printf 'NFSHomeDirectory:\n /Volumes/My Disk/me')")" = "/Volumes/My Disk/me"
expect "dscl: no value" test -z "$(dscl_value NFSHomeDirectory 'NFSHomeDirectory:')"
other_home=/Users/zz-not-a-real-user
root_p=$(cd "$scratch/root" && pwd -P)
DESTDIR="$scratch/root" USER_HOME="$other_home" "$pkg/uninstall.sh" --dry-run --purge >"$scratch/uh.txt" 2>&1
expect "a generic USER_HOME is not read" test -z "$(/usr/bin/grep -F "$other_home" "$scratch/uh.txt")"
expect "the home folder is under DESTDIR" /usr/bin/grep -q "$root_p/Users/$user/Library" "$scratch/uh.txt"
DESTDIR="$scratch/root" ZHIYI_INSTALL_USER_HOME="$root_p/Users/other" "$pkg/uninstall.sh" --dry-run >"$scratch/uh2.txt" 2>&1
expect "ZHIYI_INSTALL_USER_HOME inside DESTDIR is used" /usr/bin/grep -q "home $root_p/Users/other" "$scratch/uh2.txt"
expect_fail "ZHIYI_INSTALL_USER_HOME outside DESTDIR" env DESTDIR="$scratch/root" ZHIYI_INSTALL_USER_HOME="$other_home" "$pkg/uninstall.sh" --dry-run
expect_fail "ZHIYI_INSTALL_USER_HOME with .." env DESTDIR="$scratch/root" ZHIYI_INSTALL_USER_HOME="$root_p/../x" "$pkg/uninstall.sh" --dry-run

echo "== the identity is not printed"
shown=$(bash -c '. "$1"; show_command env SIGN_IDENTITY="Apple Development: Somebody (ABCDE12345)" build.sh' _ "$pkg/package_common.sh" 2>&1)
expect "a SIGN_IDENTITY value is hidden in a printed command" test -z "$(printf '%s' "$shown" | /usr/bin/grep -i 'Somebody\|ABCDE')"
expect "the printed command still shows the variable" /usr/bin/grep -q 'SIGN_IDENTITY=hidden' <<<"$shown"

echo "== product_env.sh"
expect "CHANNEL in the environment is not read" test "$(CHANNEL=stable "$pkg/product_env.sh" get PRODUCT_NAME)" = "$name"
expect "ZHIYI_CHANNEL switches to the release identity" test "$(ZHIYI_CHANNEL=release "$pkg/product_env.sh" get BUNDLE_ID)" = "$(get BUNDLE_ID | /usr/bin/sed 's/zhiyidev$/zhiyi/')"
printf 'CHANNEL=dev\nCOMMON.X=common\ndev.X=dev\ndev.Y=a\ndev.Y=b\ndev.Z=it'"'"'s\n' >"$scratch/t.env"
exported=$(ZHIYI_PRODUCT_ENV="$scratch/t.env" "$pkg/product_env.sh" export)
agree=1
for key in X Y Z; do
    expected=$(ZHIYI_PRODUCT_ENV="$scratch/t.env" "$pkg/product_env.sh" get "$key")
    got=$(printf '%s\n' "$exported" | /usr/bin/sed -n "s/^$key='\(.*\)'\$/\1/p" | /usr/bin/sed "s/'\\\\''/'/g")
    [ "$got" = "$expected" ] || agree=0
done
expect "export and get give the same value for every key" test "$agree" = 1
expect "no unused PLIST_KEY lines in product.env" test -z "$(/usr/bin/grep -c '^COMMON.PLIST_KEY' "$pkg/product.env" | /usr/bin/grep -v '^0$')"
expect "the controller class of product.env is the @objc name in the source" /usr/bin/grep -q "@objc($(get INPUT_METHOD_CLASS))" "$here/../ime/App/ZhiyiInputController.swift"

echo "== dev_install.sh: a failure puts things back"
/bin/rm -rf "$scratch/root2"
/bin/mkdir -p "$scratch/root2"
printf '#!/bin/sh\nexit 1\n' >"$scratch/fake_codesign"
/bin/chmod +x "$scratch/fake_codesign"
installed2="$scratch/root2$install_dir/$name.app"
DESTDIR="$scratch/root2" dev_install --app "$scratch/app1/$name.app" >/dev/null 2>&1
expect "setup: version 0.1.0 installed" test "$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$installed2/Contents/Info.plist")" = 0.1.0
DESTDIR="$scratch/root2" ZHIYI_CODESIGN="$scratch/fake_codesign" dev_install --app "$scratch/app2/$name.app" >"$scratch/f1.txt" 2>&1
status=$?
expect "a verification that fails after the swap exits 2" test "$status" -eq 2
expect "the old app (0.1.0) is back" test "$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$installed2/Contents/Info.plist" 2>/dev/null)" = 0.1.0
expect "the restored app verifies" /usr/bin/codesign --verify --deep --strict "$installed2"
expect "nothing is left in the scratch folder" test -z "$(/bin/ls -A "$scratch/root2/private/var/tmp")"
expect "nothing but the app in the install folder" test "$(/bin/ls -A "$scratch/root2$install_dir")" = "$name.app"
/bin/rm -rf "$scratch/root3"
/bin/mkdir -p "$scratch/root3"
DESTDIR="$scratch/root3" ZHIYI_CODESIGN="$scratch/fake_codesign" dev_install --app "$scratch/app2/$name.app" >"$scratch/f2.txt" 2>&1
expect "a fresh install that fails verification exits 2" test $? -eq 2
expect "and leaves no broken app behind" test ! -e "$scratch/root3$install_dir/$name.app"
expect "the hook is for a staging root only: a real run does not read it" /usr/bin/grep -q 'codesign_cmd=${ZHIYI_CODESIGN' "$pkg/dev_install.sh"
# A command that fails under set -e says so and ends with status 2.
/bin/chmod 555 "$scratch/root2$install_dir"
DESTDIR="$scratch/root2" dev_install --app "$scratch/app2/$name.app" >"$scratch/f3.txt" 2>&1
status=$?
/bin/chmod 755 "$scratch/root2$install_dir"
expect "a failing mv exits 2" test "$status" -eq 2
expect "and says which command failed" /usr/bin/grep -q "^error: the last command above failed" "$scratch/f3.txt"
expect "the old app is still there and verifies" /usr/bin/codesign --verify --deep --strict "$installed2"
expect "no scratch folder left" test -z "$(/bin/ls -A "$scratch/root2/private/var/tmp")"
expect "--help of uninstall ends with the header" test "$("$pkg/uninstall.sh" --help | /usr/bin/tail -n 1)" = "set SUDO_USER."

echo "== dev_install.sh: install, upgrade, again"
DESTDIR="$scratch/root" dev_install --app "$scratch/app1/$name.app" >"$scratch/i1.txt" 2>&1
expect "fresh install exits 0" test $? -eq 0
expect "app is in the install folder" test -x "$installed/Contents/MacOS/$name"
expect "the installed app verifies" /usr/bin/codesign --verify --deep --strict "$installed"
DESTDIR="$scratch/root" dev_install --app "$scratch/app2/$name.app" >"$scratch/i2.txt" 2>&1
expect "upgrade exits 0" test $? -eq 0
expect "upgrade replaced the version" test "$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$installed/Contents/Info.plist")" = 0.2.0
DESTDIR="$scratch/root" dev_install --app "$scratch/app2/$name.app" >"$scratch/i3.txt" 2>&1
expect "running again exits 0" test $? -eq 0
expect "no scratch folders left behind" test -z "$(/bin/ls -A "$scratch/root/private/var/tmp")"
expect "nothing but the app in the install folder" test "$(/bin/ls -A "$scratch/root$install_dir")" = "$name.app"
expect "system commands were only printed" /usr/bin/grep -q "not run, DESTDIR is set" "$scratch/i1.txt"

echo "== uninstall.sh"
/bin/mkdir -p "$home_in_root/Application Support/$support" "$home_in_root/Application Support/Other" \
    "$home_in_root/Caches/$support" "$home_in_root/Logs/$support" "$home_in_root/Preferences"
: >"$home_in_root/Application Support/$support/default.json"
: >"$home_in_root/Application Support/Other/keep.json"
: >"$home_in_root/Preferences/$bundle.plist"
: >"$home_in_root/Preferences/$bundle.other.plist"
shared=$(get PREFERENCES_DOMAIN)
# What the settings program keeps for itself, the engine's early log folder, and look-alikes.
settings_own=("$home_in_root/Application Support/$bundle.settings" "$home_in_root/Caches/$bundle.settings/updates"
    "$home_in_root/Logs/ZhiyiIME")
look_alikes=("$home_in_root/Application Support/$bundle.settings.other" "$home_in_root/Caches/$bundle.setting"
    "$home_in_root/Logs/ZhiyiIME.other" "$home_in_root/Application Support/ZhiyiIME-other")
for d in "${settings_own[@]}" "${look_alikes[@]}"; do /bin/mkdir -p "$d"; : >"$d/file"; done
: >"$home_in_root/Preferences/$bundle.settings.plist"
: >"$home_in_root/Preferences/$shared.plist"
: >"$home_in_root/Preferences/$shared.other.plist"
/bin/mkdir -p "$home_in_root/Preferences/ByHost"
: >"$home_in_root/Preferences/ByHost/$shared.0000.plist"
DESTDIR="$scratch/root" uninstall --dry-run --purge >"$scratch/u0.txt" 2>&1
expect "dry run exits 0" test $? -eq 0
expect "dev channel dry run: the shared domain is not on the purge list, and the banner says it is kept" test -z "$(/usr/bin/grep "rm -f -- .*Preferences/$shared.plist" "$scratch/u0.txt")" -a -n "$(/usr/bin/grep "kept: preferences domain $shared" "$scratch/u0.txt")"
DESTDIR="$scratch/root" uninstall --dry-run --purge --purge-shared >"$scratch/u0s.txt" 2>&1
expect "dev channel dry run with --purge-shared prints the removal of both plists" test "$(/usr/bin/grep -c "rm -f -- .*Preferences/\($bundle\|$shared\).plist" "$scratch/u0s.txt")" = 2
expect_fail "--purge-shared without --purge" env DESTDIR="$scratch/root" "$pkg/uninstall.sh" --dry-run --purge-shared
expect "dry run deleted nothing" test -x "$installed/Contents/MacOS/$name"
expect "the dry-run purge prints the removal of the settings program's folders, its preferences and the engine's early logs" \
    test "$(/usr/bin/grep -c -E "rm (-rf|-f) -- .*(Support/$bundle.settings|Caches/$bundle.settings|Logs/ZhiyiIME|Preferences/$bundle.settings.plist)'?\$" "$scratch/u0.txt")" = 4
expect "the banner of the dev channel says whose logs Logs/ZhiyiIME may be" /usr/bin/grep -q "written by both channels" "$scratch/u0.txt"
tcc_line=$(/usr/bin/grep -n "tccutil reset" "$scratch/u0.txt" | /usr/bin/head -1 | /usr/bin/cut -d: -f1)
rm_line=$(/usr/bin/grep -n "/bin/rm -rf -- .*$name.app" "$scratch/u0.txt" | /usr/bin/head -1 | /usr/bin/cut -d: -f1)
refresh_line=$(/usr/bin/grep -n "refresh_input_sources\$" "$scratch/u0.txt" | /usr/bin/head -1 | /usr/bin/cut -d: -f1)
if [ -n "$tcc_line" ] && [ -n "$rm_line" ] && [ -n "$refresh_line" ] && [ "$tcc_line" -lt "$rm_line" ] && [ "$rm_line" -lt "$refresh_line" ]; then
    ok "order: reset permissions, delete the app, refresh the cache"
else
    bad "order of uninstall steps (tcc=$tcc_line rm=$rm_line refresh=$refresh_line)"
fi
whole_stop="    # not run (dry run or DESTDIR): end the processes of $root_p$install_dir/$name.app"
stops=$(/usr/bin/grep -n -x -F "$whole_stop" "$scratch/u0.txt" | /usr/bin/cut -d: -f1 | /usr/bin/tr '\n' ' ')
first_stop=${stops%% *}
after_rm=
for line in $stops; do [ "$line" -gt "${rm_line:-0}" ] && after_rm=$line; done
expect "uninstall: every process of the installed app is ended before the app is deleted, and again after it (lines $stops, delete $rm_line)" \
    test -n "$first_stop" -a "${first_stop:-0}" -lt "${rm_line:-0}" -a -n "$after_rm"
expect "the dry-run purge prints the removal of the bundle plist" test "$(/usr/bin/grep -c "rm -f -- .*Preferences/$bundle.plist" "$scratch/u0.txt")" = 1
expect "the dry run left both plists" test -f "$home_in_root/Preferences/$bundle.plist" -a -f "$home_in_root/Preferences/$shared.plist"
expect_fail "--purge without --yes and without a terminal" env DESTDIR="$scratch/root" "$pkg/uninstall.sh" --purge </dev/null
expect "that refusal changed nothing" test -x "$installed/Contents/MacOS/$name"
DESTDIR="$scratch/root" uninstall >"$scratch/u1.txt" 2>&1
expect "uninstall exits 0" test $? -eq 0
expect "the app is gone" test ! -e "$installed"
expect "user data is kept without --purge" test -f "$home_in_root/Application Support/$support/default.json"
DESTDIR="$scratch/root" uninstall >/dev/null 2>&1
expect "uninstall again exits 0" test $? -eq 0
DESTDIR="$scratch/root" uninstall --purge --yes >"$scratch/u2.txt" 2>&1
expect "purge exits 0" test $? -eq 0
expect "purge removed this product's support, caches and logs" test ! -e "$home_in_root/Application Support/$support" -a ! -e "$home_in_root/Caches/$support" -a ! -e "$home_in_root/Logs/$support"
expect "purge removed this product's preferences" test ! -e "$home_in_root/Preferences/$bundle.plist"
expect "purge removed what the settings program keeps (Application Support and Caches/$bundle.settings, its downloads) and Logs/ZhiyiIME" \
    test ! -e "$home_in_root/Application Support/$bundle.settings" -a ! -e "$home_in_root/Caches/$bundle.settings" -a ! -e "$home_in_root/Logs/ZhiyiIME"
expect "purge removed the settings program's preferences ($bundle.settings)" test ! -e "$home_in_root/Preferences/$bundle.settings.plist"
for d in "${look_alikes[@]}"; do
    expect "purge kept the look-alike ${d#"$home_in_root"/}" test -f "$d/file"
done
expect "the dev channel's purge keeps the engine's shared preference domain (the release build uses it too)" test -f "$home_in_root/Preferences/$shared.plist"
expect "purge kept other folders and other products' preferences" test -f "$home_in_root/Application Support/Other/keep.json" -a -f "$home_in_root/Preferences/$bundle.other.plist"
expect "the purge banner says the shared domain is kept" /usr/bin/grep -q "kept: preferences domain $shared" "$scratch/u2.txt"
DESTDIR="$scratch/root" uninstall --purge --purge-shared --yes >"$scratch/u2s.txt" 2>&1
expect "purge --purge-shared exits 0" test $? -eq 0
expect "--purge-shared removed the shared domain" test ! -e "$home_in_root/Preferences/$shared.plist"
expect "purge kept look-alike domains and ByHost files" test -f "$home_in_root/Preferences/$shared.other.plist" -a -f "$home_in_root/Preferences/ByHost/$shared.0000.plist"
expect "the --purge-shared banner names both preference domains" test -n "$(/usr/bin/grep "preferences domain $bundle" "$scratch/u2s.txt")" -a -n "$(/usr/bin/grep "preferences domain $shared (the engine" "$scratch/u2s.txt")"
DESTDIR="$scratch/root" uninstall --purge --yes >/dev/null 2>&1
expect "purge twice exits 0" test $? -eq 0
# The release channel owns the shared domain: its --purge deletes both, and leaves the dev bundle's.
rel_bundle=$(ZHIYI_CHANNEL=release "$pkg/product_env.sh" get BUNDLE_ID)
rel_support=$(ZHIYI_CHANNEL=release "$pkg/product_env.sh" get APP_SUPPORT_DIR)
/bin/mkdir -p "$home_in_root/Application Support/$rel_support"
: >"$home_in_root/Preferences/$rel_bundle.plist"
: >"$home_in_root/Preferences/$bundle.plist"
: >"$home_in_root/Preferences/$shared.plist"
env ZHIYI_CHANNEL=release DESTDIR="$scratch/root" "$pkg/uninstall.sh" --purge --yes >"$scratch/u2r.txt" 2>&1
expect "release channel: purge exits 0" test $? -eq 0
expect "release channel: purge removed its bundle domain and the shared domain" test ! -e "$home_in_root/Preferences/$rel_bundle.plist" -a ! -e "$home_in_root/Preferences/$shared.plist"
expect "release channel: purge kept the dev build's bundle domain and data" test -f "$home_in_root/Preferences/$bundle.plist"
expect "release channel: the banner names the shared domain" /usr/bin/grep -q "preferences domain $shared (the engine" "$scratch/u2r.txt"
expect "the product.env preference domain is the one the engine uses (platform/include/zhiyi/paths.h)" /usr/bin/grep -q "kPreferencesDomain\[\] = \"$shared\"" "$here/../../platform/include/zhiyi/paths.h"
expect "uninstall.sh names the engine's early log folder as platform/macos/paths.cc does (kAppDirectory)" \
    test "$(/usr/bin/sed -n 's/^constexpr char kAppDirectory\[\] = "\(.*\)";$/\1/p' "$here/../../platform/macos/paths.cc")" = "$(/usr/bin/sed -n 's/^ENGINE_LOG_DIR=//p' "$pkg/uninstall.sh")"
# The guard of the deletions: without the new exact paths in it, the purge refuses them.
/bin/mkdir -p "$home_in_root/Application Support/$bundle.settings"
make_mutant uninstall.sh uninstall.oldguard.sh -e '/^            "\$USER_HOME\/Library\/Application Support\/\$SETTINGS_ID" | /d' -e '/^            "\$USER_HOME\/Library\/Logs\/\$ENGINE_LOG_DIR") ;;$/d'
DESTDIR="$scratch/root" "$pkg/uninstall.oldguard.sh" --purge --yes >"$scratch/u2g.txt" 2>&1
expect "mutant (the guard not extended): the purge stops with 'refusing to delete', so the guard is what lets them go" \
    test $? -ne 0 -a -n "$(/usr/bin/grep -F 'refusing to delete' "$scratch/u2g.txt")" -a -d "$home_in_root/Application Support/$bundle.settings"
/bin/rm -rf "$home_in_root/Application Support/$bundle.settings" "$pkg/uninstall.oldguard.sh"
expect "no scratch folders left behind" test -z "$(/bin/ls -A "$scratch/root/private/var/tmp")"
# What an installation that did not finish left beside the install folder (the preinstall's folders).
beside="$scratch/root$(/usr/bin/dirname "$install_dir")"
mine=("$beside/.zhiyi-$name.old.AAAAAA" "$beside/.zhiyi-$name.old.b1B2c3")
others=("$beside/.zhiyi-${name}2.old.AAAAAA" "$beside/.zhiyi-$name.old.TOOLONG" "$beside/.zhiyi-$name.older" "$scratch/root/their folder")
/bin/mkdir -p "${mine[0]}/previous.app/Contents" "${mine[1]}/copy"
for d in "${others[@]}"; do /bin/mkdir -p "$d"; : >"$d/file"; done
/bin/ln -s "$scratch/root/their folder" "$beside/.zhiyi-$name.old.LINKED"
: >"$beside/.zhiyi-$name.old.AFILE1"
DESTDIR="$scratch/root" uninstall --dry-run >"$scratch/u3.txt" 2>&1
expect "uninstall --dry-run names the folders an unfinished installation left, and removes none" \
    test "$(/usr/bin/grep -c -E "rm -rf -- .*/\.zhiyi-$name\.old\.(AAAAAA|b1B2c3)'?\$" "$scratch/u3.txt")" = 2 -a -d "${mine[0]}" -a -d "${mine[1]}"
DESTDIR="$scratch/root" uninstall >"$scratch/u4.txt" 2>&1
expect "uninstall exits 0 and removes them" test $? -eq 0 -a ! -e "${mine[0]}" -a ! -e "${mine[1]}"
expect "... after ending what runs from an app set aside there" /usr/bin/grep -q -F "end the processes of $(cd "$beside" && pwd -P)/.zhiyi-$name.old.AAAAAA/previous.app" "$scratch/u4.txt"
expect "... and leaves another product's folder and other names" test -f "${others[0]}/file" -a -f "${others[1]}/file" -a -f "${others[2]}/file"
expect "... and a link or a file of that name, and what the link points to, with a warning" \
    test -L "$beside/.zhiyi-$name.old.LINKED" -a -f "$beside/.zhiyi-$name.old.AFILE1" -a -f "$scratch/root/their folder/file" -a "$(/usr/bin/grep -c -F 'is not a folder the installer made here' "$scratch/u4.txt")" = 2
/bin/rm -rf "${others[@]}" "$beside/.zhiyi-$name.old.LINKED" "$beside/.zhiyi-$name.old.AFILE1"

echo "== uninstall.sh --purge: only what is Zhiyi's, in the data folder and in a folder the data was moved to"
# What is Zhiyi's in a data folder is the list of shared/include/cxxime/data_files.h (a check of the
# sources, mac/bridge/tests/data_files_check.py, keeps it whole). The input method keeps the path of a
# moved data folder in its own preference domain (mac/bridge/ZYBDataMove.mm); the key is checked
# against the source, then the purge is run on a staging root.
expect "the pointer of a moved data folder is the key the bridge writes (UserDataFolder.<name>)" \
    /usr/bin/grep -q 'return "UserDataFolder." + name;' "$here/../bridge/ZYBDataMove.mm"
data_files_h="$here/../../shared/include/cxxime/data_files.h"
# The functions of uninstall.sh that tell whose a name is, alone (nothing of the script's own steps).
/usr/bin/sed -n '/^OWN_FOLDERS=/,/^KEPT=/p' "$pkg/uninstall.sh" >"$scratch/own.sh"
own_shell() { # the commands to run after the functions are there
    bash -c 'die() { echo "$1" >&2; exit 1; }; DATA_FILES_H=$1; . "$2"; read_data_names; eval "$3"' _ "$data_files_h" "$scratch/own.sh" "$1"
}
/bin/cat >"$scratch/own.cc" <<'EOF_OWN'
#include <cstdio>
#include <iterator>
#include <cxxime/data_files.h>
static void show(const char* list, const wchar_t* const* names, std::size_t count) {
    for (std::size_t i = 0; i < count; ++i) std::printf("%s %ls\n", list, names[i]);
}
int main(int argc, char** argv) {
    if (argc == 1) {
        show("folder", cxxime::kDataFolders, std::size(cxxime::kDataFolders));
        show("file", cxxime::kDataFiles, std::size(cxxime::kDataFiles));
        show("exact", cxxime::kMacDataFiles, std::size(cxxime::kMacDataFiles));
        show("numbered", cxxime::kMacNumberedDataFiles, std::size(cxxime::kMacNumberedDataFiles));
    }
    for (int i = 1; i < argc; ++i) {
        std::printf("%s %d %d\n", argv[i], cxxime::is_data_entry(argv[i], true), cxxime::is_data_entry(argv[i], false));
    }
}
EOF_OWN
expect "data_files.h compiles by itself on macOS" /usr/bin/xcrun --sdk macosx c++ -std=c++17 -Wall -Wextra -Werror \
    -I "$here/../../shared/include" -o "$scratch/own" "$scratch/own.cc"
own_shell 'printf "folder %s\n" "${OWN_FOLDERS[@]}"; printf "file %s\n" "${OWN_FILES[@]}"; printf "exact %s\n" "${OWN_EXACT[@]}"; printf "numbered %s\n" "${OWN_NUMBERED[@]}"' >"$scratch/own.script"
"$scratch/own" >"$scratch/own.header"
expect "uninstall.sh reads the names of data_files.h that the compiler sees ($(/usr/bin/grep -c . "$scratch/own.header"))" \
    test -s "$scratch/own.header" -a -z "$(/usr/bin/diff "$scratch/own.header" "$scratch/own.script" 2>&1)"
probes=(skins SKINS Voice local notes.txt default.json Default.JSON default.json.bak default.json.tmp default.json.TMP
    default.json.tmp77 user_wubi.tsv.tmp.12.3 user_wubi.tsv.tmp.old user_wubi.tsv.tmp-1 skin_loading skin_loading2
    .zhiyi-incomplete .zhiyi-incomplete.tmp .zhiyi-write-test .zhiyi-write-test- .zhiyi-write-test-12
    .zhiyi-write-test-1a .DS_Store ._skins 'default*json' '*' skinſ 'sKins' "知意")
"$scratch/own" "${probes[@]}" >"$scratch/probe.header"
own_shell "probes=($(printf '%q ' "${probes[@]}")); "'LC_ALL=C; shopt -s nocasematch
    for p in "${probes[@]}"; do is_own_folder "$p" && a=1 || a=0; is_own_file "$p" && b=1 || b=0; echo "$p $a $b"; done' >"$scratch/probe.script"
expect "uninstall.sh takes the same names for Zhiyi's as is_data_entry does (${#probes[@]} names)" \
    test "$(/usr/bin/grep -c . "$scratch/probe.script")" -eq "${#probes[@]}" -a -z "$(/usr/bin/diff "$scratch/probe.header" "$scratch/probe.script" 2>&1)"

own_of() { printf '%s\n' "$1/default.json" "$1/User_Pinyin.tsv" "$1/user_pinyin.tsv.tmp.12.3" "$1/.zhiyi-write-test-77" "$1/skins/blue/skin.json" \
    "$1/plugins/.incoming/a.zip" "$1/translator/model.gguf" "$1/local/voice/model.int8.onnx" "$1/local/voice-qwen3-asr/tokens.json" "$1/local/plugin_consent.json" \
    "$1/uni/uni.json" "$1/uni-1.7b/v1/base.gguf" "$1/local/uni-1.7b/uni.json" "$1/voice-own/voice.json" "$1/local/voice-own/v1/model_quantized.onnx_data" \
    "$1/own-voice-sample.wav" "$1/local/own-voice-sample.wav"; }
users_of() { printf '%s\n' "$1/notes.txt" "$1/default.json.bak" "$1/.hidden" "$1/..odd" "$1/照片 1/a b.jpg" "$1/translator.json" "$1/backup-state.json/deep" \
    "$1/local/other.db" "$1/local/voice-notes/keep" "$1/local/local/voice/keep" "$1/local/uni-1.7b-mine/keep" "$1/local/my-own-voice-sample.wav"; }
fill() { # function that prints paths, data folder
    local f
    "$1" "$2" | while IFS= read -r f; do /bin/mkdir -p "$(/usr/bin/dirname "$f")"; : >"$f"; done
}
fill_data() { fill own_of "$1"; fill users_of "$1"; }
all_of() { local f; while IFS= read -r f; do [ -e "$f" ] || return 1; done < <("$@"); }
none_of() { local f; while IFS= read -r f; do [ ! -e "$f" ] || return 1; done < <("$@"); }
set_pointer() { # value
    /bin/rm -f "$home_in_root/Preferences/$bundle.plist"
    /bin/mkdir -p "$home_in_root/Preferences"
    /usr/bin/plutil -create xml1 "$home_in_root/Preferences/$bundle.plist"
    /usr/libexec/PlistBuddy -c "Add :UserDataFolder.$support string $1" "$home_in_root/Preferences/$bundle.plist"
}
purge_moved() { # script, output file
    DESTDIR="$scratch/root" "$pkg/$1" --purge --yes >"$2" 2>&1
}
# clear FOLDER...: removes folders this check made; only inside its scratch folder.
scratch_p=$(cd "$scratch" && pwd -P)
clear() {
    local d
    for d in "$@"; do
        case $d in
            "${scratch:?}"/?* | "${scratch_p:?}"/?*) /bin/rm -rf -- "${d:?}" ;;
            *) echo "not in the scratch folder: $d" >&2; exit 1 ;;
        esac
    done
}
# The chosen folder has a name with characters that are not ASCII, and a space.
chosen="$root_p/Users/$user/Documents/数据 folder"
moved="$chosen/$support"
default_data="$home_in_root/Application Support/$support"
clear "$default_data"
fill_data "$default_data"; fill_data "$moved"
set_pointer "$moved/"
DESTDIR="$scratch/root" uninstall --purge --dry-run >"$scratch/mv0.txt" 2>&1
expect "moved data, dry run: the banner names both data folders, and that only Zhiyi's own goes" \
    test "$(/usr/bin/grep -c -F "only what is Zhiyi's in it)" "$scratch/mv0.txt")" = 2 -a -n "$(/usr/bin/grep -F "                 $moved (" "$scratch/mv0.txt")"
expect "moved data, dry run: the banner lists what stays, in both (7 entries, and 5 in local)" \
    test "$(/usr/bin/grep -c "(kept, not Zhiyi's" "$scratch/mv0.txt")" = 24
expect "moved data, dry run: nothing is deleted" all_of own_of "$moved"
expect "... in the default folder either" all_of own_of "$default_data"
DESTDIR="$scratch/root" uninstall >/dev/null 2>&1
expect "moved data: without --purge it is all kept" all_of own_of "$moved"
purge_moved uninstall.sh "$scratch/mv1.txt"
expect "moved data: purge exits 0" test $? -eq 0
for d in "$moved" "$default_data"; do
    where=moved; [ "$d" != "$default_data" ] || where=default
    expect "the $where data folder: all of Zhiyi's is deleted" none_of own_of "$d"
    expect "the $where data folder: the user's own files stay, in local/ too" all_of users_of "$d"
    expect "the $where data folder: nothing else is left" test "$(/usr/bin/find "$d" -type f | /usr/bin/grep -c .)" -eq "$(users_of "$d" | /usr/bin/grep -c .)"
    expect "the $where data folder: the script names what stays" \
        test -n "$(/usr/bin/grep -x -F "      $d/notes.txt" "$scratch/mv1.txt")" -a -n "$(/usr/bin/grep -x -F "      $d/local/voice-notes" "$scratch/mv1.txt")"
done
# Only Zhiyi's, and Finder's files: the folders go.
clear "$moved" "$default_data"
fill own_of "$moved"; fill own_of "$default_data"
: >"$moved/.DS_Store"; : >"$moved/._default.json"; : >"$moved/local/.DS_Store"
set_pointer "$moved/"
purge_moved uninstall.sh "$scratch/mv2.txt"
expect "with nothing of the user's both data folders go (Finder's .DS_Store and ._ files do not count), the chosen folder stays" \
    test ! -e "$moved" -a ! -e "$default_data" -a -d "$chosen" -a -z "$(/usr/bin/grep 'These stay' "$scratch/mv2.txt")"
# The mutant: every name counts as Zhiyi's.
make_mutant uninstall.sh uninstall.all.sh -e 's#^is_own_file() {$#is_own_file() { return 0#'
fill_data "$moved"; set_pointer "$moved/"
purge_moved uninstall.all.sh "$scratch/mv2a.txt"
expect "mutant: without the list the user's files go, so the check above can fail" test ! -e "$moved/notes.txt"
/bin/rm -f "$pkg/uninstall.all.sh"
clear "$moved" "$default_data"
# Without the list, or with one that cannot be read, nothing is changed.
/bin/mv "$scratch/shared/include/cxxime/data_files.h" "$scratch/data_files.h.away"
fill_data "$moved"; set_pointer "$moved/"
expect_fail "--purge without data_files.h is refused" purge_moved uninstall.sh "$scratch/mv2b.txt"
expect "... and changed nothing" all_of own_of "$moved"
/usr/bin/sed 's/kDataFiles\[\]/kOtherFiles[]/' "$scratch/data_files.h.away" >"$scratch/shared/include/cxxime/data_files.h"
expect_fail "--purge with a data_files.h whose lists cannot be read is refused" purge_moved uninstall.sh "$scratch/mv2c.txt"
expect "... and changed nothing" all_of own_of "$moved"
/bin/mv -f "$scratch/data_files.h.away" "$scratch/shared/include/cxxime/data_files.h"
# What must not be touched.
refused_pointer() { # description, pointer value, folder whose files must stay, reason
    fill_data "$3"; set_pointer "$2"
    purge_moved uninstall.sh "$scratch/mv3.txt"
    local status=$?
    if [ "$status" -eq 0 ] && all_of own_of "$3" && /usr/bin/grep -q -F "$4" "$scratch/mv3.txt"; then
        ok "$1"
    else
        bad "$1 (status $status)"
    fi
}
refused_pointer "a pointer to a folder of another name is left alone, with the reason" "$chosen/Documents/" "$chosen/Documents" "its name is not $support"
refused_pointer "a pointer with .. is left alone" "$chosen/x/../$support/" "$moved" "not a plain path"
/bin/ln -sfn "$chosen" "$root_p/Users/$user/linked"
refused_pointer "a pointer through a symbolic link is left alone" "$root_p/Users/$user/linked/$support/" "$moved" "through a symbolic link"
outside="$scratch_p/outside" # a plain path: TMPDIR may end in / or be reached through a link
refused_pointer "under DESTDIR a pointer outside it is left alone" "$outside/$support/" "$outside/$support" "outside DESTDIR"
set_pointer "$chosen/gone/$support/"
purge_moved uninstall.sh "$scratch/mv4.txt"
expect "a moved folder that is not there: said, and the purge succeeds" test $? -eq 0 -a -n "$(/usr/bin/grep 'it is not there' "$scratch/mv4.txt")"
make_mutant uninstall.sh uninstall.anyname.sh -e 's#^        \*) MOVED_WHY="its name is not \$APP_SUPPORT_DIR"; return 0 ;;$#        *) ;;#'
fill_data "$chosen/Documents"; set_pointer "$chosen/Documents/"
purge_moved uninstall.anyname.sh "$scratch/mv5.txt"
expect "mutant: without the name check the folder of another name loses its translator data, so the check above can fail" test ! -e "$chosen/Documents/translator"
/bin/rm -f "$pkg/uninstall.anyname.sh"
# Links: one under a name of the list goes as a link, "local" and the user's own links stay; what they
# point at is never deleted.
clear "$moved"; fill own_of "$moved"
/bin/mkdir -p "$scratch/elsewhere/voice"; : >"$scratch/elsewhere/voice/keep"
clear "$moved/local" "$moved/plugins"
for l in local plugins my-link skins/linked; do /bin/ln -s "$scratch/elsewhere" "$moved/$l"; done
set_pointer "$moved/"
purge_moved uninstall.sh "$scratch/mv6.txt"
expect "links in a moved folder: what they point at is kept, Zhiyi's go, 'local' and the user's stay and are named" \
    test -f "$scratch/elsewhere/voice/keep" -a ! -e "$moved/translator" -a ! -L "$moved/plugins" -a ! -e "$moved/skins" \
    -a -L "$moved/local" -a -L "$moved/my-link" -a -n "$(/usr/bin/grep -x -F "      $moved/local" "$scratch/mv6.txt")"
clear "$moved" "$default_data"
fill own_of "$moved"; /bin/ln -s "$moved" "$default_data"
/bin/rm -f "$home_in_root/Preferences/$bundle.plist"
purge_moved uninstall.sh "$scratch/mv7.txt"
expect "a data folder that is itself a link: nothing behind it is deleted, and it is named" \
    test $? -eq 0 -a -L "$default_data" -a -e "$moved/default.json" -a -n "$(/usr/bin/grep -x -F "      $default_data" "$scratch/mv7.txt")"
/bin/rm -f "$default_data"
# What cannot be deleted is said, and the script goes on.
fill own_of "$default_data"; /bin/chmod 555 "$default_data/skins/blue"
purge_moved uninstall.sh "$scratch/mv8.txt"
expect "what cannot be deleted is named, and the rest goes" \
    test $? -eq 0 -a -e "$default_data/skins/blue/skin.json" -a ! -e "$default_data/default.json" -a -n "$(/usr/bin/grep -x -F "      $default_data/skins" "$scratch/mv8.txt")"
/bin/chmod 755 "$default_data/skins/blue"
clear "$chosen" "$default_data" "$root_p/Users/$user/linked"
expect "a real-system dry run does not read the preference of a moved folder" \
    test -n "$("$pkg/uninstall.sh" --dry-run --purge 2>&1 | /usr/bin/grep 'does not read whether the data was moved')"

echo "== uninstall.sh --purge: the real-system branch, dry run and stubs"
# A dry run without DESTDIR prints the commands of the real system and runs none of them.
"$pkg/uninstall.sh" --dry-run --purge >"$scratch/u3.txt" 2>&1
expect "real-system dry run exits 0" test $? -eq 0
"$pkg/uninstall.sh" --dry-run --purge --purge-shared >"$scratch/u3s.txt" 2>&1
expect "real-system dry run of the dev channel without --purge-shared never names the shared domain in a command" test -z "$(/usr/bin/grep -E "defaults delete $shared|Preferences/$shared.plist" "$scratch/u3.txt")"
expect "real-system dry run of the dev channel does delete the bundle domain" /usr/bin/grep -q "/usr/bin/defaults delete $bundle\$" "$scratch/u3.txt"
expect "real-system dry run deletes the settings program's domain through cfprefsd as the user" /usr/bin/grep -q "sudo -u $user -H /usr/bin/defaults delete $bundle.settings\$" "$scratch/u3.txt"
for dom in "$bundle" "$shared"; do
    expect "dry run (--purge-shared) prints defaults delete $dom" /usr/bin/grep -q "/usr/bin/defaults delete $dom\$" "$scratch/u3s.txt"
    expect "dry run (--purge-shared) prints the plist removal of $dom" /usr/bin/grep -q "/bin/rm -f -- .*Library/Preferences/$dom.plist\$" "$scratch/u3s.txt"
done
expect "dry run says the cfprefsd kill is conditional" /usr/bin/grep -q "only if it is still there" "$scratch/u3s.txt"
expect "dry run never prints a cfprefsd kill as a step" test -z "$(/usr/bin/grep '^    \$ .*pkill' "$scratch/u3s.txt" | /usr/bin/grep cfprefsd)"
expect "no script line runs sudo directly (only /usr/bin/sudo -u USER, as the user)" test -z "$(/usr/bin/grep -nE '^[[:space:]]*(run|run_system|run_status)?[[:space:]]*sudo ' "$pkg/uninstall.sh" "$pkg/package_common.sh" "$pkg/dev_install.sh" "$pkg/pkg/preinstall" "$pkg/pkg/postinstall")"
# The decision logic with stubs: run and run_status log, the state of the domain is a counter.
purge_case() { # description, still-readable-reads (how many reads still succeed), running(0/1), expected kills, expected warning(0/1)
    local reads=$2 running=$3 kills=$4 warned=$5 log="$scratch/purge-case.log"
    : >"$log"
    echo "$reads" >"$scratch/reads"
    bash -c '
        . "$1"; log=$2; running=$3; counter=$5
        PRODUCT_NAME=Prod; TARGET_UID=501; TARGET_USER=me; USER_HOME="$4/nohome"; DESTDIR=; DRY_RUN=0
        run() { echo "run $*" >>"$log"; }
        run_status() { echo "status $*" >>"$log"; case "$*" in *"defaults read"*)
            n=$(cat "$counter"); if [ "$n" -gt 0 ]; then echo $((n - 1)) >"$counter"; return 0; fi; return 1 ;; *) return 0 ;; esac; }
        product_running() { [ "$running" = 1 ]; }
        purge_preference_domain com.example.test
    ' _ "$pkg/package_common.sh" "$log" "$running" "$scratch" "$scratch/reads" >"$scratch/purge-case.out" 2>&1
    local got_kills got_warn
    got_kills=$(/usr/bin/grep -c 'pkill -u 501 -x cfprefsd' "$log")
    got_warn=$(/usr/bin/grep -c '^warning:' "$scratch/purge-case.out")
    if [ "$got_kills" = "$kills" ] && [ "$got_warn" = "$warned" ] && /usr/bin/grep -q 'defaults delete com.example.test' "$log"; then
        ok "$1"
    else
        bad "$1 (kills=$got_kills wanted $kills, warnings=$got_warn wanted $warned)"
    fi
}
purge_case "stub: the domain is gone after the delete: cfprefsd is not touched" 0 0 0 0
purge_case "stub: still readable and no process: cfprefsd of the user is ended once" 1 0 1 0
purge_case "stub: still readable while the product runs: cfprefsd is left alone, with a warning" 1 1 0 1
purge_case "stub: still readable after the kill: one kill only, with a warning" 99 0 1 1
# by_name_lines: the lines of the scripts that end processes by name, comments left out.
by_name_lines() {
    /usr/bin/grep -h -E 'pkill|killall' "$pkg/package_common.sh" "$pkg/app_processes.sh" "$pkg/dev_install.sh" \
        "$pkg/uninstall.sh" "$pkg/make_pkg.sh" "$pkg/pkg/preinstall" "$pkg/pkg/postinstall" |
        /usr/bin/grep -v -E '^[[:space:]]*#' | /usr/bin/sed 's/^[[:space:]]*//'
}
expect "nothing of the package ends a process by name, but cfprefsd of the one user (--purge)" test "$(by_name_lines)" = 'run /usr/bin/pkill -u "$TARGET_UID" -x cfprefsd || true'

echo "== product.env values that must be refused"
/bin/cp "$pkg/product.env" "$pkg/product.env.orig"
/usr/bin/sed -i '' 's#^COMMON.INSTALL_DIR=.*#COMMON.INSTALL_DIR=/Library/../etc#' "$pkg/product.env"
expect_fail "INSTALL_DIR with .." dev_install --dry-run --app "$scratch/app1/$name.app"
/bin/cp "$pkg/product.env.orig" "$pkg/product.env"
/usr/bin/sed -i '' "s#^dev.PRODUCT_NAME=.*#dev.PRODUCT_NAME=../x#" "$pkg/product.env"
expect_fail "PRODUCT_NAME with a slash" dev_install --dry-run --app "$scratch/app1/$name.app"
expect_fail "PRODUCT_NAME with a slash (uninstall)" uninstall --dry-run
/bin/cp "$pkg/product.env.orig" "$pkg/product.env"
/usr/bin/sed -i '' 's#^dev.APP_SUPPORT_DIR=.*#dev.APP_SUPPORT_DIR=..#' "$pkg/product.env"
expect_fail "APP_SUPPORT_DIR that is .." uninstall --dry-run --purge
/bin/cp "$pkg/product.env.orig" "$pkg/product.env"
/usr/bin/sed -i '' 's#^dev.DISPLAY_NAME_EN=.*#dev.DISPLAY_NAME_EN=a"b#' "$pkg/product.env"
expect_fail "a quote in a display name" "$pkg/make_pkg.sh" --app "$scratch/app1/$name.app" --out-dir "$scratch/out"
/bin/cp "$pkg/product.env.orig" "$pkg/product.env"

echo "== make_pkg.sh"
"$pkg/make_pkg.sh" --app "$scratch/app2/$name.app" --out-dir "$scratch/out" >"$scratch/p1.txt" 2>&1
expect "make_pkg exits 0" test $? -eq 0
out_pkg="$scratch/out/$name-v0.2.0.pkg"
expect "the package is there" test -f "$out_pkg"
expect "work folder removed" test -z "$(/bin/ls -A "$TMPDIR" | /usr/bin/grep '^zhiyi-pkg\.')"
/usr/sbin/pkgutil --expand "$out_pkg" "$scratch/expanded" >/dev/null 2>&1
expect "pkgutil expands it" test -f "$scratch/expanded/Distribution"
expect "package identifier from product.env" /usr/bin/grep -q "id=\"$(get PKG_IDENTIFIER)\"" "$scratch/expanded/Distribution"
expect "allowed OS version from product.env" /usr/bin/grep -q "os-version min=\"$(get MIN_MACOS)\"" "$scratch/expanded/Distribution"
expect "install location from product.env" /usr/bin/grep -q "install-location=\"$install_dir\"" "$scratch/expanded/component.pkg/PackageInfo"
expect "the bundle is upgraded" /usr/bin/grep -q "<upgrade-bundle>" "$scratch/expanded/component.pkg/PackageInfo"
expect "a postinstall is in the package" test -x "$scratch/expanded/component.pkg/Scripts/postinstall"
expect "a preinstall is in the package (sets the old app's files aside)" test -x "$scratch/expanded/component.pkg/Scripts/preinstall"
expect "the preinstall names the product and has no marker left" bash -c '/usr/bin/grep -q "^NAME=\"$2\"\$" "$1" && /usr/bin/grep -q -F "INSTALL_DIR=\"$3\"" "$1" && ! /usr/bin/grep -q -E "@[A-Z][A-Z0-9_]*@" "$1"' _ "$scratch/expanded/component.pkg/Scripts/preinstall" "$name" "$install_dir"
expect "the preinstall never uses SIGKILL" test -z "$(/usr/bin/grep -E 'pkill -(9|KILL)|kill -9' "$scratch/expanded/component.pkg/Scripts/preinstall")"
expect "the preinstall is valid bash" /bin/bash -n "$scratch/expanded/component.pkg/Scripts/preinstall"
expect "the postinstall names the product" /usr/bin/grep -q "^NAME=\"$name\"\$" "$scratch/expanded/component.pkg/Scripts/postinstall"
expect "the postinstall has no marker left" test -z "$(/usr/bin/grep -E '@[A-Z][A-Z0-9_]*@' "$scratch/expanded/component.pkg/Scripts/postinstall")"
expect "the postinstall is valid bash" /bin/bash -n "$scratch/expanded/component.pkg/Scripts/postinstall"
expect "the postinstall never enables" test -z "$(/usr/bin/grep -i -E 'TISEnableInputSource|--enable' "$scratch/expanded/component.pkg/Scripts/postinstall")"
expect "conclusion pages in the three languages" test -f "$scratch/expanded/Resources/zh-Hans.lproj/conclusion.html" -a -f "$scratch/expanded/Resources/en.lproj/conclusion.html" -a -f "$scratch/expanded/Resources/zh-Hant.lproj/conclusion.html"
# This stand-in app has no data folder: a developer package is made without the Traditional data, and says so.
expect "a developer package without the Traditional Chinese data: made, with a warning naming what is missing" test -n "$(/usr/bin/grep -F 'warning: this developer package has NO Traditional Chinese data' "$scratch/p1.txt")" -a -n "$(/usr/bin/grep -F 'pinyin-hant.dict.bin' "$scratch/p1.txt")"
expect_fail "make_pkg refuses an app of another channel" "$pkg/make_pkg.sh" --app "$scratch/other/$name.app" --out-dir "$scratch/out"
expect_fail "make_pkg refuses an unsigned app" "$pkg/make_pkg.sh" --app "$scratch/unsigned/$name.app" --out-dir "$scratch/out"
"$pkg/make_pkg.sh" --app "$scratch/unsigned/$name.app" --out-dir "$scratch/out" --resign --version 9.9.9 >/dev/null 2>&1
expect "--resign makes a package from an unsigned app" test -f "$scratch/out/$name-v9.9.9.pkg"

echo "== licences: in the app, on the installer's pages; where the source is"
lic_fn() { bash -c '. "$1"; shift; "$@"' _ "$pkg/license_files.sh" "$@"; }
expect "the sources of the licences are all there" lic_fn zy_check_license_sources "$scratch"
lic="$scratch/app2/$name.app/Contents/Resources/licenses"
for f in LICENSE NOTICE THIRD_PARTY_NOTICES.txt; do
    expect "the licences of an app hold $f of the repository root, byte for byte" /usr/bin/cmp -s "$src_root/$f" "$lic/$f"
done
expect "... every file of data/licenses" bash -c 'for f in "$1"/data/licenses/*; do /usr/bin/cmp -s "$f" "$2/${f##*/}" || exit 1; done' _ "$src_root" "$lic"
expect "... nlohmann/json: its MIT text and the copyright lines of every author json.hpp names" \
    test -n "$(/usr/bin/grep 'Permission is hereby granted' "$lic/nlohmann-json-LICENSE.txt")" \
    -a "$(/usr/bin/grep -c '^Copyright (c) ' "$lic/nlohmann-json-LICENSE.txt")" -ge "$(/usr/bin/sed -n 's#^// SPDX-FileCopyrightText: ##p' "$src_root/third_party/nlohmann/json.hpp" | /usr/bin/sort -u | /usr/bin/grep -c .)" \
    -a -n "$(/usr/bin/grep 'Hoehrmann' "$lic/nlohmann-json-LICENSE.txt")" -a -n "$(/usr/bin/grep 'Abseil' "$lic/nlohmann-json-LICENSE.txt")"
expect "... darts-clone and SQLite" test -s "$lic/darts-clone-LICENSE.txt" -a -s "$lic/sqlite-PUBLIC-DOMAIN.txt"
# lic_refused FILE-IN-THE-APP SCRIPT: make_pkg.sh on a copy of app2 without it (or changed); sets
# lic_status and lic_out.
lic_try() { # script, how (rm | change), file
    /bin/rm -rf "$scratch/licapp" "$scratch/licout"
    /usr/bin/ditto "$scratch/app2" "$scratch/licapp"
    if [ "$2" = rm ]; then /bin/rm -f "$scratch/licapp/$name.app/Contents/Resources/licenses/$3"
    else printf 'x\n' >>"$scratch/licapp/$name.app/Contents/Resources/licenses/$3"; fi
    seal "$scratch/licapp/$name.app"
    "$pkg/$1" --app "$scratch/licapp/$name.app" --out-dir "$scratch/licout" >"$scratch/lic.txt" 2>&1
    lic_status=$?
}
for f in LICENSE NOTICE THIRD_PARTY_NOTICES.txt nlohmann-json-LICENSE.txt darts-clone-LICENSE.txt sqlite-PUBLIC-DOMAIN.txt rime-ice-GPL-3.0.txt; do
    lic_try make_pkg.sh rm "$f"
    expect "make_pkg.sh refuses an app without licenses/$f, no package" test "$lic_status" -ne 0 -a -n "$(/usr/bin/grep -F "licenses/$f is missing" "$scratch/lic.txt")" -a ! -e "$scratch/licout/$name-v0.2.0.pkg"
done
lic_try make_pkg.sh change NOTICE
expect "make_pkg.sh refuses an app whose NOTICE is not the repository's" test "$lic_status" -ne 0 -a -n "$(/usr/bin/grep -F "licenses/NOTICE is missing or is not" "$scratch/lic.txt")"
make_mutant make_pkg.sh make_pkg.nolic.sh -e 's#^said=\$(zy_check_licenses "\$REPO_ROOT" "\$licenses") || die .*$#:#'
lic_try make_pkg.nolic.sh rm NOTICE
expect "mutant (the licences of the app not checked): a package is built without NOTICE, so the refusals above can fail" test "$lic_status" -eq 0 -a -f "$scratch/licout/$name-v0.2.0.pkg"
# A source that is missing or wrong: each in a copy of the repository files.
src_case() { # description, expected message, command run in the copy
    /bin/rm -rf "$scratch/srccopy"; /bin/mkdir -p "$scratch/srccopy"
    for f in LICENSE NOTICE THIRD_PARTY_NOTICES.txt data third_party cmake; do /usr/bin/ditto "$scratch/$f" "$scratch/srccopy/$f"; done
    (cd "$scratch/srccopy" && eval "$3")
    local said status
    said=$(lic_fn zy_check_license_sources "$scratch/srccopy" 2>&1)
    status=$?
    if [ "$status" -ne 0 ] && printf '%s' "$said" | /usr/bin/grep -q -F -- "$2"; then ok "$1"; else bad "$1 (status $status: $said)"; fi
}
src_case "a missing NOTICE is found" "no licence file NOTICE" '/bin/rm NOTICE'
src_case "an empty THIRD_PARTY_NOTICES.txt is found" "no licence file THIRD_PARTY_NOTICES.txt" ': >THIRD_PARTY_NOTICES.txt'
src_case "json.hpp without copyright lines is found" "has no copyright lines" '/usr/bin/sed -i "" "/SPDX-FileCopyrightText/d" third_party/nlohmann/json.hpp'
src_case "a miniz licence that is not third_party/miniz's is found" "miniz-MIT.txt is not third_party/miniz/LICENSE" 'echo x >>third_party/miniz/LICENSE'
src_case "another folder of third_party compiled in is found" "the licences cover:" 'echo "add_subdirectory(third_party/newlib)" >>cmake/ZhiyiMacos.cmake'
src_case "a licence the notices name and data/licenses lacks is found" "the notices name licenses/Apache-2.0.txt" '/bin/rm data/licenses/Apache-2.0.txt'
# The full build stops before CMake when a source is missing (the copy has no CMake sources, so a
# build that goes on says "(CMake)" and fails there).
lfull() { # script: sets lf_status; output in lfull.txt
    /bin/rm -rf "$scratch/lfull" "$scratch/lfull-stage"
    ZHIYI_BUILD_DIR="$scratch/lfull/build" "$pkg/$1" "$scratch/build-mac/lfull" >"$scratch/lfull.txt" 2>&1
    lf_status=$?
}
/bin/mv "$scratch/NOTICE" "$scratch/NOTICE.away"
lfull build_app.sh
expect "full build without NOTICE: refused before CMake" test "$lf_status" -ne 0 -a -n "$(/usr/bin/grep -F 'licences: no licence file NOTICE' "$scratch/lfull.txt")" -a -z "$(/usr/bin/grep -F '(CMake)' "$scratch/lfull.txt")"
make_mutant build_app.sh build_app.nosrclic.sh -e '/^said=\$(zy_check_license_sources "\$root") || die /d'
lfull build_app.nosrclic.sh
expect "mutant (the sources not checked first): the build goes on to CMake, so the refusal above can fail" test -n "$(/usr/bin/grep -F '(CMake)' "$scratch/lfull.txt")"
/bin/mv "$scratch/NOTICE.away" "$scratch/NOTICE"
/bin/rm -f "$pkg/build_app.nosrclic.sh" "$pkg/make_pkg.nolic.sh"

# The installer's pages (the package of app2 built above).
res="$scratch/expanded/Resources"
expect "the installer has a licence page: LICENSE.txt, the repository's LICENSE" test -n "$(/usr/bin/grep -F '<license file="LICENSE.txt"' "$scratch/expanded/Distribution")" -a "$(/usr/bin/cmp -s "$src_root/LICENSE" "$res/LICENSE.txt" && echo same)" = same
for lang in zh-Hans zh-Hant en; do
    page="$res/$lang.lproj/conclusion.html"
    expect "$lang conclusion page without SOURCE_URL: no sentence about the source, no marker" test -z "$(/usr/bin/grep -E 'GPL 第|GNU GPL version|<a href|@[A-Z][A-Z0-9_]*@' "$page" | /usr/bin/grep -v 'Copyright')"
done
expect "the conclusion pages mention the setup guide and logging out (zh)" test -n "$(/usr/bin/grep -F '启用指南' "$res/zh-Hans.lproj/conclusion.html")" -a -n "$(/usr/bin/grep -F '注销再登录' "$res/zh-Hans.lproj/conclusion.html")"
expect "the conclusion pages mention the setup guide and logging out (en)" test -n "$(/usr/bin/grep -F 'setup guide' "$res/en.lproj/conclusion.html")" -a -n "$(/usr/bin/grep -F 'log out and log in' "$res/en.lproj/conclusion.html")"
expect "the conclusion pages mention the setup guide and logging out (zh-Hant)" test -n "$(/usr/bin/grep -F '啟用指南' "$res/zh-Hant.lproj/conclusion.html")" -a -n "$(/usr/bin/grep -F '登出再登入' "$res/zh-Hant.lproj/conclusion.html")"
# Zhiyi is added under Simplified Chinese only (Info.plist has the one mode .Hans): every page says so,
# says Traditional is typed in it (ticked, then Shift), and none names a Traditional input source.
expect "the conclusion pages say Traditional is typed in the one input source (zh-Hans)" /usr/bin/grep -q -F "繁体中文也在 “$(get DISPLAY_NAME_ZH)” 里打" "$res/zh-Hans.lproj/conclusion.html"
expect "the conclusion pages say Traditional is typed in the one input source (en)" /usr/bin/grep -q -F "Traditional Chinese is typed in \"$(get DISPLAY_NAME_EN)\" too" "$res/en.lproj/conclusion.html"
hant_display=$(get DISPLAY_NAME_ZH | /usr/bin/sed 's/开发/開發/')
expect "the conclusion pages say Traditional is typed in the one input source (zh-Hant, the name in Traditional characters: $hant_display)" /usr/bin/grep -q -F "繁體中文也在「${hant_display}」裡打" "$res/zh-Hant.lproj/conclusion.html"
expect "... and that it is added under Simplified Chinese (zh-Hant)" /usr/bin/grep -q -F "左側選「簡體中文」，找到「${hant_display}」並加入" "$res/zh-Hant.lproj/conclusion.html"
expect "no page names a Traditional input source" test -z "$(/usr/bin/grep -F -e '（繁体）' -e '（繁體）' -e '(Traditional)' "$res/zh-Hans.lproj/conclusion.html" "$res/zh-Hant.lproj/conclusion.html" "$res/en.lproj/conclusion.html")"
expect "the zh-Hant pages have no Simplified-only form of the name" test -z "$(/usr/bin/grep -F '开发' "$res/zh-Hant.lproj/conclusion.html" "$res/zh-Hant.lproj/readme.html")"
expect "the conclusion pages say where a second copy of the user's own goes" /usr/bin/grep -q -F "Application Support/$support/replaced-copies" "$res/en.lproj/conclusion.html"
# The page before the licence: the privacy notes and the model plugins, as the Windows installer says them.
expect "the installer shows a page about privacy and model plugins" /usr/bin/grep -q -F '<readme file="readme.html"' "$scratch/expanded/Distribution"
for lang in zh-Hans zh-Hant en; do
    expect "$lang: the page is in the package, with no marker left" test -f "$res/$lang.lproj/readme.html" -a -z "$(/usr/bin/grep -E '@[A-Z][A-Z0-9_]*@' "$res/$lang.lproj/readme.html")"
done
# $1 = language, $2.. = what its page must say.
readme_says() {
    local page="$res/$1.lproj/readme.html" said
    shift
    for said; do /usr/bin/grep -q -F -- "$said" "$page" || return 1; done
}
expect "the page says what plugins get and where they get nothing, and links the notes (zh)" readme_says zh-Hans '默认关闭' '不在沙盒里' '光标前的文字' '收到的是录音' '光标后的文字、要改错的文字和你的记忆' '“不允许”' '密码框' '终端类程序' '浏览器的隐私（无痕）窗口' 'https://github.com/dd1000001000/zhiyi_ime_mac/blob/main/docs/privacy.md"'
expect "the page says what plugins get and where they get nothing, and links the notes (zh-Hant)" readme_says zh-Hant '預設關閉' '不在沙盒裡' '游標前的文字' '收到的是錄音' '游標後的文字、要改錯的文字和你的記憶' '「不允許」' '密碼框' '終端機類程式' '瀏覽器的隱私（無痕）視窗' 'https://github.com/dd1000001000/zhiyi_ime_mac/blob/main/docs/privacy.md"'
# The Profile statistics, on by default (engine ProfileConfig): what they are and where they are turned off (Windows L_176/L_177).
expect "the page says what the Profile statistics count and where they are turned off (zh)" readme_says zh-Hans '用于设置里的“个人主页”。只有数字，不含输入内容' '关闭“记录个人主页统计”'
expect "the page says what the Profile statistics count and where they are turned off (zh-Hant)" readme_says zh-Hant '用於設定裡的「個人主頁」。只有數字，不含輸入內容' '關閉「記錄個人主頁統計」'
expect "the page says what the Profile statistics count and where they are turned off (en)" readme_says en 'for the Profile page in Settings. Numbers only, nothing you type' 'turn off "Keep Profile statistics"'
expect "the page says what plugins get and where they get nothing, and links the notes (en)" readme_says en 'off by default' 'not sandboxed' 'text before the caret' 'gets the recording' 'the text after the caret, the text to correct and your memory notes' '"Don'"'"'t Allow"' 'password fields' 'terminal programs' "browser's private window" 'https://github.com/dd1000001000/zhiyi_ime_mac/blob/main/docs/privacy.en.md"'
expect "the notes the page links are in the repository" test -f "$src_root/docs/privacy.md" -a -f "$src_root/docs/privacy.en.md"
/bin/cp "$pkg/product.env" "$pkg/product.env.orig"
src_url=https://example.invalid/zhiyi/source/
with_key() { /bin/cp "$pkg/product.env.orig" "$pkg/product.env"; printf '%s\n' "$@" >>"$pkg/product.env"; }
with_key "COMMON.SOURCE_URL=$src_url"
"$pkg/make_pkg.sh" --app "$scratch/app2/$name.app" --out-dir "$scratch/outsrc" >"$scratch/psrc.txt" 2>&1
expect "SOURCE_URL set: the package is made" test $? -eq 0
/usr/sbin/pkgutil --expand "$scratch/outsrc/$name-v0.2.0.pkg" "$scratch/expsrc" >/dev/null 2>&1
for lang in zh-Hans zh-Hant en; do
    expect "... and the $lang conclusion page links it" /usr/bin/grep -q -F "<a href=\"$src_url\">$src_url</a>" "$scratch/expsrc/Resources/$lang.lproj/conclusion.html"
done
for bad_url in 'http://example.invalid/' 'https://example.invalid/a b' 'https://example.invalid/"x' 'https://example.invalid/<x>' 'https://u@example.invalid/'; do
    with_key "COMMON.SOURCE_URL=$bad_url"
    "$pkg/make_pkg.sh" --app "$scratch/app2/$name.app" --out-dir "$scratch/outbad" >"$scratch/pbad.txt" 2>&1
    expect "SOURCE_URL '$bad_url' is refused" test $? -ne 0 -a -n "$(/usr/bin/grep -F 'SOURCE_URL in product.env is not a plain https:// address' "$scratch/pbad.txt")"
done
/bin/cp "$pkg/product.env.orig" "$pkg/product.env"
# What product.env says is published: the release identity, its source and the folder of its
# releases; a developer build has neither address, and the file's own channel stays dev.
release_value() { ZHIYI_CHANNEL=release "$pkg/product_env.sh" get "$1"; }
expect "product.env: the file's channel is dev" /usr/bin/grep -q -x 'CHANNEL=dev' "$pkg/product.env"
expect "product.env: the release is 知意, ZhiyiIME, io.github.dd1000001000.inputmethod.zhiyi" test \
    "$(release_value DISPLAY_NAME_ZH) $(release_value PRODUCT_NAME) $(release_value BUNDLE_ID)" = "知意 ZhiyiIME io.github.dd1000001000.inputmethod.zhiyi"
expect "product.env: the release's source is the public repository" test "$(release_value SOURCE_URL)" = https://github.com/dd1000001000/zhiyi_ime_mac
expect "product.env: its updates come from that repository's releases" test "$(release_value UPDATE_BASE_URL)" = "$(release_value SOURCE_URL)/releases/download/"
expect_fail "product.env: a developer build has no source address" "$pkg/product_env.sh" get SOURCE_URL
expect_fail "product.env: ... and no update address" "$pkg/product_env.sh" get UPDATE_BASE_URL
# The release channel: no package without SOURCE_URL (taken out of the copy for this), nor without
# debug symbols.
/usr/bin/sed -i '' '/^release\.SOURCE_URL=/d' "$pkg/product.env"
expect_fail "control: the copy of product.env has no release SOURCE_URL for the next checks" env ZHIYI_CHANNEL=release "$pkg/product_env.sh" get SOURCE_URL
rel_name=$(ZHIYI_CHANNEL=release "$pkg/product_env.sh" get PRODUCT_NAME)
make_app "$scratch/relapp" "$(ZHIYI_CHANNEL=release "$pkg/product_env.sh" get BUNDLE_ID)" "$rel_name" 1.0.0
# Every file of the Traditional data, as stand-ins (make_pkg.sh looks only at their presence), then sealed.
rel_data="$scratch/relapp/$rel_name.app/Contents/Resources/$(get DATA_SUBDIR)"
for hn in $(bash -c '. "$1"; zy_app_hant_missing /usr/bin/python3 "$2" "$3"' _ "$pkg/data_checks.sh" "$scratch" "$rel_data"); do
    /bin/mkdir -p "$(/usr/bin/dirname "$rel_data/$hn")"
    echo stand-in >"$rel_data/$hn"
done
seal "$scratch/relapp/$rel_name.app" "$(ZHIYI_CHANNEL=release "$pkg/product_env.sh" get BUNDLE_ID)"
expect "control: the release stand-in app has all of the Traditional data" test -n "$rel_data" -a -f "$rel_data/opencc/STPhrases.txt" -a -z "$(bash -c '. "$1"; zy_app_hant_missing /usr/bin/python3 "$2" "$3"' _ "$pkg/data_checks.sh" "$scratch" "$rel_data")"
rel_pkg() { # script, more environment...
    local script=$1
    shift
    /bin/rm -rf "$scratch/outrel"
    env ZHIYI_CHANNEL=release "$@" "$pkg/$script" --app "$scratch/relapp/$rel_name.app" --out-dir "$scratch/outrel" >"$scratch/prel.txt" 2>&1
    rel_status=$?
}
rel_pkg make_pkg.sh
expect "release channel without SOURCE_URL: no package" test "$rel_status" -ne 0 -a -n "$(/usr/bin/grep -F 'the release channel needs SOURCE_URL' "$scratch/prel.txt")" -a ! -e "$scratch/outrel/$rel_name-v1.0.0.pkg"
make_mutant make_pkg.sh make_pkg.nosource.sh -e '/^\[ "\$CHANNEL" != release \] || \[ -n "\$SOURCE_URL" \] ||$/,+1d'
/bin/mkdir -p "$scratch/relapp/dSYMs"
rel_pkg make_pkg.nosource.sh
expect "mutant (the release channel not asking for SOURCE_URL): a package is made, so the refusal above can fail" test "$rel_status" -eq 0 -a -f "$scratch/outrel/$rel_name-v1.0.0.pkg"
/bin/rm -rf "$scratch/relapp/dSYMs"
with_key "release.SOURCE_URL=$src_url"
rel_pkg make_pkg.sh
expect "release channel with SOURCE_URL but without debug symbols next to the app: no package" test "$rel_status" -ne 0 -a -n "$(/usr/bin/grep -F 'no debug symbols next to the app' "$scratch/prel.txt")"
/bin/mkdir -p "$scratch/relapp/dSYMs"
rel_pkg make_pkg.sh
expect "release channel with SOURCE_URL and the debug symbols' folder: a package (this stand-in app has no native binary)" test "$rel_status" -eq 0 -a -f "$scratch/outrel/$rel_name-v1.0.0.pkg"
expect "... and it says that the Traditional data is all there" /usr/bin/grep -q -F 'Traditional Chinese data: all there' "$scratch/prel.txt"
# The release channel and the Traditional data: every release package carries all of it.
/bin/mv "$rel_data/tables/cangjie5.dict.bin" "$scratch/cangjie5.away"
seal "$scratch/relapp/$rel_name.app" "$(ZHIYI_CHANNEL=release "$pkg/product_env.sh" get BUNDLE_ID)"
rel_pkg make_pkg.sh
expect "release channel, an app without a file of the Traditional data: no package, the file named" test "$rel_status" -ne 0 -a -n "$(/usr/bin/grep -F 'the app lacks the Traditional Chinese data, which every release package carries' "$scratch/prel.txt")" -a -n "$(/usr/bin/grep -F 'tables/cangjie5.dict.bin' "$scratch/prel.txt")" -a ! -e "$scratch/outrel/$rel_name-v1.0.0.pkg"
make_mutant make_pkg.sh make_pkg.nohant.sh -e 's#^    \[ "\$CHANNEL" != release \] ||$#    true ||#'
rel_pkg make_pkg.nohant.sh
expect "mutant (the release channel not asking for the Traditional data): a package is made, so the refusal above can fail" test "$rel_status" -eq 0 -a -f "$scratch/outrel/$rel_name-v1.0.0.pkg"
/bin/mv "$scratch/cangjie5.away" "$rel_data/tables/cangjie5.dict.bin"
seal "$scratch/relapp/$rel_name.app" "$(ZHIYI_CHANNEL=release "$pkg/product_env.sh" get BUNDLE_ID)"
/bin/rm -f "$pkg/make_pkg.nohant.sh"
# With the recommendation model: the n-grams of Traditional Chinese and Cantonese must be with it.
rel_id=$(ZHIYI_CHANNEL=release "$pkg/product_env.sh" get BUNDLE_ID)
rel_res="$scratch/relapp/$rel_name.app/Contents/Resources"
/bin/mkdir -p "$rel_res/laya" "$rel_res/ngram"
echo stand-in >"$rel_res/laya/laya.feather.onnx"
echo stand-in >"$rel_res/ngram/zh.ngram"
echo stand-in >"$rel_res/ngram/zh-Hant.ngram"
echo stand-in >"$rel_res/ngram/zh-yue.ngram"
/bin/cp "$pkg/ngram/ngram-hant-NOTICE.txt" "$rel_res/licenses/ngram-hant-NOTICE.txt"
seal "$scratch/relapp/$rel_name.app" "$rel_id"
rel_pkg make_pkg.sh
expect "release channel, an app with the model and both n-grams: a package, which says so" test "$rel_status" -eq 0 -a -f "$scratch/outrel/$rel_name-v1.0.0.pkg" -a -n "$(/usr/bin/grep -F 'Traditional and Cantonese n-grams: there' "$scratch/prel.txt")"
make_mutant make_pkg.sh make_pkg.noyue.sh -e 's#^        \[ "\$CHANNEL" != release \] ||$#        true ||#'
for ng in zh-yue.ngram zh-Hant.ngram; do
    /bin/mv "$rel_res/ngram/$ng" "$scratch/$ng.away"
    seal "$scratch/relapp/$rel_name.app" "$rel_id"
    rel_pkg make_pkg.sh
    expect "release channel, an app with the model but without $ng: no package, the file named" test "$rel_status" -ne 0 -a -n "$(/usr/bin/grep -F "lacks in Contents/Resources/ngram: $ng: no package is made" "$scratch/prel.txt")" -a ! -e "$scratch/outrel/$rel_name-v1.0.0.pkg"
    rel_pkg make_pkg.noyue.sh
    expect "mutant (the release channel not asking for $ng): a package is made, so the refusal above can fail" test "$rel_status" -eq 0 -a -f "$scratch/outrel/$rel_name-v1.0.0.pkg" -a -n "$(/usr/bin/grep -F "this developer package lacks word n-grams in Contents/Resources/ngram: $ng" "$scratch/prel.txt")"
    /bin/mv "$scratch/$ng.away" "$rel_res/ngram/$ng"
done
: >"$rel_res/ngram/zh-yue.ngram"
seal "$scratch/relapp/$rel_name.app" "$rel_id"
rel_pkg make_pkg.sh
expect "... an empty zh-yue.ngram counts as missing" test "$rel_status" -ne 0 -a -n "$(/usr/bin/grep -F 'lacks in Contents/Resources/ngram: zh-yue.ngram' "$scratch/prel.txt")"
/bin/rm -rf "$rel_res/laya" "$rel_res/ngram" "$rel_res/licenses/ngram-hant-NOTICE.txt"
seal "$scratch/relapp/$rel_name.app" "$rel_id"
/bin/rm -f "$pkg/make_pkg.noyue.sh"
/bin/cp "$pkg/product.env.orig" "$pkg/product.env"
/bin/rm -f "$pkg/make_pkg.nosource.sh"

echo "== the dictionaries' stamp follows every input (dictionary_inputs.sh)"
# build_app.sh keeps the prepared dictionaries while zy_dictionary_stamp is the same. A tree in the
# scratch folder holds a small file for each input the repository has (the same paths, other bytes:
# only names, sizes and times count), and the three inputs 1.8.2-1.8.3 added to the preparation:
# the letter words, the Top-N script and the Shoudao shuangpin pack, and those of the Traditional data
# (1.9.0): its data files, the OpenCC tables and the shape tables' sources (a folder of their own).
# A change of any of them must give another stamp; nothing changed gives the same one.
dict_root="$scratch/dictroot"
bash -c '. "$1"; zy_dictionary_inputs "$2"' _ "$pkg/dictionary_inputs.sh" "$src_root" >"$scratch/dict-inputs.txt"
expect "the repository's inputs are listed (more than the scripts: the dictionaries and data/tools)" test "$(/usr/bin/wc -l <"$scratch/dict-inputs.txt")" -gt 20
while IFS= read -r file; do
    rel=${file#"$src_root"/}
    /bin/mkdir -p "$dict_root/$(/usr/bin/dirname "$rel")"
    printf '%s\n' "$rel" >"$dict_root/$rel"
done <"$scratch/dict-inputs.txt"
dict_watched=(data/pinyin_letter_words.tsv scripts/build_pinyin_topn.py data/schemes/shuangpin/shoudao_shuangpin/scheme.json
    data/pinyin-hant.regions.tsv data/jyutping.schema.json data/yue_colloquial.txt data/zhuyin-tones.bin
    data/pinyin-hant.dict.db.zip data/jyutping.dict.db.zip data/opencc/STPhrases.txt data/opencc/HKVariants.txt)
for rel in "${dict_watched[@]}"; do
    expect "$rel is one of the repository's inputs" /usr/bin/grep -q -x -F -- "$src_root/$rel" "$scratch/dict-inputs.txt"
done
# The shape tables' sources, as fetch_inputs.sh --only hant leaves them (with its marker).
dict_sources="$scratch/dictsrc"
/bin/mkdir -p "$dict_sources/rime-array" "$dict_sources/ibus-table-chinese"
printf 'array\n' >"$dict_sources/rime-array/array30_main.dict.yaml"
printf 'quick\n' >"$dict_sources/ibus-table-chinese/quick3.txt"
: >"$dict_sources/.zhiyi-fetch-inputs"; : >"$dict_sources/rime-array/.zhiyi-fetch-inputs"
dict_programs=("$scratch/dictprog/topn_builder" "$scratch/dictprog/zhiyi-scheme")
/bin/mkdir -p "$scratch/dictprog"
printf 'topn\n' >"${dict_programs[0]}"
printf 'scheme\n' >"${dict_programs[1]}"
# dict_stamp SCRIPT [SOURCES]: the stamp of the tree, with the shape tables' sources of SOURCES
# (default: the folder above; "" for a bundle without the Traditional data).
dict_stamp() { bash -c '. "$1"; shift; zy_dictionary_stamp "$@"' _ "$pkg/$1" "$dict_root" "${2-$dict_sources}" "${dict_programs[@]}"; }
# dict_stamp_follows SCRIPT REL: yes when a byte added to REL changes the stamp SCRIPT computes. REL
# is under the tree, or under the sources when it starts with "sources/".
dict_stamp_follows() {
    local before after file
    case $2 in sources/*) file="$dict_sources/${2#sources/}" ;; *) file="$dict_root/$2" ;; esac
    before=$(dict_stamp "$1")
    printf 'changed by check_scripts.sh\n' >>"$file"
    after=$(dict_stamp "$1")
    [ -n "$before" ] && [ "$before" != "$after" ] && echo yes
}
s1=$(dict_stamp dictionary_inputs.sh)
s2=$(dict_stamp dictionary_inputs.sh)
expect "unchanged inputs: the same stamp" test -n "$s1" -a "$s1" = "$s2"
for rel in "${dict_watched[@]}" data/pinyin_additions.tsv data/tools/dict_builder/runtime_dictionary.py \
    sources/rime-array/array30_main.dict.yaml sources/ibus-table-chinese/quick3.txt; do
    expect "a change of $rel gives another stamp" test "$(dict_stamp_follows dictionary_inputs.sh "$rel")" = yes
done
s3=$(dict_stamp dictionary_inputs.sh)
printf 'touched\n' >"$dict_sources/rime-array/.zhiyi-fetch-inputs"
expect "a change of the marker of fetch_inputs.sh keeps the stamp" test "$(dict_stamp dictionary_inputs.sh)" = "$s3"
expect "without the Traditional data (no sources folder): another stamp" test "$(dict_stamp dictionary_inputs.sh "")" != "$s3"
/bin/mkdir -p "$scratch/dictsrc-empty"
expect "... also against an empty sources folder" test "$(dict_stamp dictionary_inputs.sh "")" != "$(dict_stamp dictionary_inputs.sh "$scratch/dictsrc-empty")"
printf 'bigger\n' >>"${dict_programs[1]}"
expect "another zhiyi-scheme gives another stamp" test "$(dict_stamp dictionary_inputs.sh)" != "$s1"
expect "build_app.sh stamps its prepared dictionaries with zy_dictionary_stamp, with the sources of the Traditional data" \
    /usr/bin/grep -q -x -F 'stamp=$(zy_dictionary_stamp "$root" "$hant_sources" "$topn_builder" "$scheme_tool")' "$pkg/build_app.sh"
expect "... which are the folder it prepares them from, and only when it does" \
    /usr/bin/grep -q -x -F '    hant_args=(--with-hant --table-sources "$table_sources")' "$pkg/build_app.sh"
make_mutant dictionary_inputs.sh dictionary_inputs.noletters.sh -e 's# "\$root/data/pinyin_letter_words.tsv"##'
expect "mutant (the letter words not an input): their change keeps the stamp, so the check above can fail" \
    test "$(dict_stamp_follows dictionary_inputs.noletters.sh data/pinyin_letter_words.tsv)" != yes
make_mutant dictionary_inputs.sh dictionary_inputs.notopn.sh -e 's# "\$root/scripts/build_pinyin_topn.py"##'
expect "mutant (build_pinyin_topn.py not an input): its change keeps the stamp, so the check above can fail" \
    test "$(dict_stamp_follows dictionary_inputs.notopn.sh scripts/build_pinyin_topn.py)" != yes
make_mutant dictionary_inputs.sh dictionary_inputs.noregions.sh -e 's# "\$root/data/pinyin-hant.regions.tsv"##'
expect "mutant (the Taiwan / Hong Kong weights not an input): their change keeps the stamp, so the check above can fail" \
    test "$(dict_stamp_follows dictionary_inputs.noregions.sh data/pinyin-hant.regions.tsv)" != yes
make_mutant dictionary_inputs.sh dictionary_inputs.noopencc.sh -e 's# "\$root/data/opencc"##'
expect "mutant (the OpenCC tables not an input): their change keeps the stamp, so the check above can fail" \
    test "$(dict_stamp_follows dictionary_inputs.noopencc.sh data/opencc/TWVariants.txt)" != yes
make_mutant dictionary_inputs.sh dictionary_inputs.nosources.sh -e 's#/usr/bin/find "\$sources" -type f#/usr/bin/true "$sources"#'
expect "mutant (the sources folder not read): a changed table source keeps the stamp, so the check above can fail" \
    test "$(dict_stamp_follows dictionary_inputs.nosources.sh sources/ibus-table-chinese/quick3.txt)" != yes
/bin/rm -rf "$dict_root" "$dict_sources" "$scratch/dictsrc-empty" "$scratch/dictprog" "$pkg"/dictionary_inputs.*.sh

echo "== the checks of the data folder (data_checks.sh)"
dc="$scratch/datachecks"
/bin/mkdir -p "$dc"
data_check() { bash -c '. "$1"; shift; "$@"' _ "$pkg/${dc_script:-data_checks.sh}" "$@"; }
# default.json: the real one, with the macOS overlay as build_app.sh merges it, may ship.
/usr/bin/python3 -I - "$src_root/data/default.json" "$pkg/default.mac.json" "$dc/default.json" <<'PY'
import json, sys
base, overlay = (json.load(open(path, encoding="utf-8")) for path in sys.argv[1:3])
def merge(a, b):
    if not isinstance(b, dict):
        return b
    out = dict(a) if isinstance(a, dict) else {}
    for k, v in b.items():
        out[k] = merge(out.get(k), v)
    return out
json.dump(merge(base, overlay), open(sys.argv[3], "w", encoding="utf-8"), ensure_ascii=False)
PY
expect "the bundled default.json (data/default.json with default.mac.json) may ship" data_check zy_check_default_config /usr/bin/python3 "$dc/default.json"
for key in languages methods shape_tables; do
    /usr/bin/python3 -I -c 'import json,sys; c=json.load(open(sys.argv[1])); c[sys.argv[3]]={}; json.dump(c, open(sys.argv[2], "w"))' "$dc/default.json" "$dc/with-$key.json" "$key"
    said=$(data_check zy_check_default_config /usr/bin/python3 "$dc/with-$key.json" 2>&1)
    expect "a default.json with \"$key\" is refused, naming it" test $? -ne 0 -a -n "$(printf '%s' "$said" | /usr/bin/grep -F "has $key")"
done
expect_fail "a default.json that does not parse is refused" data_check zy_check_default_config /usr/bin/python3 "$pkg/check_scripts.sh"
make_mutant data_checks.sh data_checks.nokeys.sh -e 's#for key in ("languages", "methods", "shape_tables") if key in config#for key in () if key in config#'
dc_script=data_checks.nokeys.sh expect "mutant (no keys looked for): one with \"methods\" passes, so the check above can fail" \
    data_check zy_check_default_config /usr/bin/python3 "$dc/with-methods.json"
# The ODbL place-name files of rime-cantonese: a tree like an app's, then one thing at a time.
odbl_tree() { # folder: a clean tree, with a big file that names the maps but is not scanned
    /bin/rm -rf "$1"
    /bin/mkdir -p "$1/Contents/Resources/data/tables" "$1/Contents/Resources/licenses"
    printf 'jyut6ping3.chars.dict.yaml and the phrases are used\n' >"$1/Contents/Resources/licenses/THIRD_PARTY_NOTICES.txt"
    printf '{"id": "cangjie5"}\n' >"$1/Contents/Resources/data/tables/cangjie5.json"
    printf 'roadmaps.txt is a word, maps a word\n' >"$1/Contents/Resources/data/yue_colloquial.txt"
    printf 'jyut6ping3.maps' >"$1/Contents/Resources/data/jyutping.dict.bin"
}
odbl_tree "$dc/clean"
expect "a tree without the maps passes (a binary file is not read)" data_check zy_find_odbl_maps /usr/bin/python3 "$dc/clean"
odbl_found() { # description, what to add (a path under the tree), its text
    odbl_tree "$dc/odbl"
    /bin/mkdir -p "$(/usr/bin/dirname "$dc/odbl/$2")"
    printf '%s\n' "$3" >"$dc/odbl/$2"
    said=$(data_check zy_find_odbl_maps /usr/bin/python3 "$dc/odbl")
    if [ $? -ne 0 ] && printf '%s' "$said" | /usr/bin/grep -q -F -- "$2"; then ok "$1"; else bad "$1 ($said)"; fi
}
odbl_found "a jyut6ping3.maps.dict.yaml is found" Contents/Resources/data/jyut6ping3.maps.dict.yaml "x"
odbl_found "a file named maps is found" Contents/Resources/data/maps "x"
odbl_found "the ODbL text is found" Contents/Resources/licenses/ODbL-1.0.txt "x"
odbl_found "a json file naming jyut6ping3.maps is found" Contents/Resources/data/jyutping.schema.json '{"import_tables": ["jyut6ping3.maps"]}'
odbl_found "a yaml file naming it is found" Contents/Helpers/x.app/Contents/Resources/a.yaml "import_tables: [jyut6ping3.maps]"
make_mutant data_checks.sh data_checks.nomaps.sh -e 's#if b"jyut6ping3.maps" in f.read():#if False:#'
odbl_tree "$dc/odbl"
printf 'jyut6ping3.maps\n' >"$dc/odbl/Contents/Resources/data/x.tsv"
dc_script=data_checks.nomaps.sh expect "mutant (the texts not read): a tsv naming the maps passes, so the check above can fail" \
    data_check zy_find_odbl_maps /usr/bin/python3 "$dc/odbl"
expect "build_app.sh looks for the maps in the whole app" /usr/bin/grep -q -F 'said=$(zy_find_odbl_maps "$python" "$app") ||' "$pkg/build_app.sh"
expect "build_app.sh checks the bundled default.json" /usr/bin/grep -q -F 'said=$(zy_check_default_config "$python" "$data_out/default.json" 2>&1) ||' "$pkg/build_app.sh"
expect "build_app.sh verifies the Traditional data with --require-hant when it built it" \
    /usr/bin/grep -q -x -F 'if [ "$with_hant" = 1 ]; then verify_args=(--require-hant); fi' "$pkg/build_app.sh"
expect "build_app.sh copies the OpenCC tables, the Zhuyin layouts and the word lists of mixed typing" bash -c '
    /usr/bin/grep -q -F "for name in \$ZY_OPENCC_TABLES; do cp \"\$root/data/opencc/\$name\" \"\$data_out/opencc/\$name\"; done" "$1" &&
        /usr/bin/grep -q -F "for name in punctuation.json english.words.tsv uv_chars.tsv themes.json zhuyin_layouts.json \$ZY_WORD_COUNTS; do" "$1"' _ "$pkg/build_app.sh"
opencc_listed() { [ "$(bash -c '. "$1"; echo $ZY_OPENCC_TABLES' _ "$pkg/data_checks.sh" | /usr/bin/tr ' ' '\n' | LC_ALL=C /usr/bin/sort | /usr/bin/tr '\n' ' ')" = "$(LC_ALL=C /bin/ls "$src_root/data/opencc" | /usr/bin/tr '\n' ' ')" ]; }
expect "ZY_OPENCC_TABLES lists every file of data/opencc" opencc_listed
# The word lists of mixed typing: the real ones, then small ones with one thing wrong at a time.
expect "build_app.sh checks the word lists of the data folder" \
    /usr/bin/grep -q -F 'said=$(zy_word_counts_wrong "$python" "$root" "$data_out") || die ' "$pkg/build_app.sh"
word_lists=$(bash -c '. "$1"; echo $ZY_WORD_COUNTS' _ "$pkg/data_checks.sh")
expect "every word list the engine opens is in ZY_WORD_COUNTS" test "$(/usr/bin/grep -h -o -E '"(mixed_english|words\.[A-Za-z-]+)\.tsv"' \
    "$src_root/engine/src/mixed_keys.cc" "$src_root/engine/src/word_counts.cc" | /usr/bin/tr -d '"' | LC_ALL=C /usr/bin/sort -u | /usr/bin/tr '\n' ' ')" = \
    "$(printf '%s\n' $word_lists | LC_ALL=C /usr/bin/sort | /usr/bin/tr '\n' ' ')"
/bin/mkdir -p "$dc/real" "$dc/lists/data" "$dc/built"
for word_list in $word_lists; do /bin/cp "$src_root/data/$word_list" "$dc/real/"; done
expect "the word lists of data/ pass" data_check zy_word_counts_wrong /usr/bin/python3 "$src_root" "$dc/real"
word_list_files() { # good lists, in the sources and in the built data folder
    printf 'app\t30\nppt\t4\n' >"$dc/lists/data/mixed_english.tsv"
    printf '# a comment\n#total\t60\n我\t50\n我们\t10\n' >"$dc/lists/data/words.zh-Hans.tsv"
    printf '#total\t60\n我\t50\n我們\t10\n' >"$dc/lists/data/words.zh-Hant.tsv"
    /bin/cp "$dc"/lists/data/*.tsv "$dc/built/"
}
word_list_files
expect "control: the small lists pass" data_check zy_word_counts_wrong /usr/bin/python3 "$dc/lists" "$dc/built"
for word_list in $word_lists; do
    word_list_files
    /bin/rm -f "$dc/built/$word_list"
    said=$(data_check zy_word_counts_wrong /usr/bin/python3 "$dc/lists" "$dc/built")
    expect "a data folder without $word_list is refused, naming it" test $? -ne 0 -a "$said" = "$word_list is missing"
done
word_list_files
printf 'x\t1\n' >>"$dc/built/mixed_english.tsv"
said=$(data_check zy_word_counts_wrong /usr/bin/python3 "$dc/lists" "$dc/built")
expect "another mixed_english.tsv than the sources' is refused" test $? -ne 0 -a "$said" = "mixed_english.tsv is not the one of the sources"
word_list_refused() { # description, file, its text (printf), message
    word_list_files
    printf "$3" >"$dc/lists/data/$2"
    /bin/cp "$dc/lists/data/$2" "$dc/built/$2"
    said=$(data_check zy_word_counts_wrong /usr/bin/python3 "$dc/lists" "$dc/built")
    expect "$1" test $? -ne 0 -a "$said" = "$2 $4"
}
word_list_refused "words out of order are refused" words.zh-Hans.tsv '#total\t60\n我们\t10\n我\t50\n' "line 3 is out of order"
word_list_refused "a word twice is refused" words.zh-Hant.tsv '#total\t60\n我\t50\n我\t50\n' "line 3 is out of order"
word_list_refused "a list without its total is refused" words.zh-Hant.tsv '我\t50\n' "has no #total"
word_list_refused "a line without a count is refused" mixed_english.tsv 'app\t30\nppt\n' "line 2 is not a word and a count"
word_list_refused "a list with no words is refused" mixed_english.tsv '# nothing\n' "has no words"
make_mutant data_checks.sh data_checks.nolists.sh -e 's#^ZY_WORD_COUNTS="mixed_english.tsv #ZY_WORD_COUNTS="#'
word_list_files
/bin/rm -f "$dc/built/mixed_english.tsv"
dc_script=data_checks.nolists.sh expect "mutant (mixed_english.tsv not in the list): a folder without it passes, so the checks above can fail" \
    data_check zy_word_counts_wrong /usr/bin/python3 "$dc/lists" "$dc/built"
# correction_chars.inc is what its tool makes of the Unicode data here.
/bin/mkdir -p "$dc/chars/data/tools" "$dc/chars/data/unicode/17.0" "$dc/chars/engine/src"
/bin/cp "$src_root/data/tools/generate_correction_chars.py" "$dc/chars/data/tools/"
/bin/cp "$src_root/data/unicode/17.0/UnicodeData.txt" "$dc/chars/data/unicode/17.0/"
expect "generate_correction_chars.py writes engine/src/correction_chars.inc as it is" bash -c '
    /usr/bin/python3 -I "$1/data/tools/generate_correction_chars.py" && /usr/bin/cmp -s "$1/engine/src/correction_chars.inc" "$2/engine/src/correction_chars.inc"' _ "$dc/chars" "$src_root"
# What the Traditional data needs: all there gives nothing, a missing source is named.
hant_tree() { # root, sources
    local name
    /bin/rm -rf "$1" "$2"
    /bin/mkdir -p "$1/data" "$2/rime-cangjie" "$2/ibus-table-chinese" "$2/rime-array"
    /usr/bin/ditto "$src_root/scripts" "$1/scripts"
    /usr/bin/ditto "$src_root/data/tools" "$1/data/tools"
    for name in pinyin-hant.dict.db.zip pinyin-hant.regions.tsv jyutping.dict.db.zip yue_colloquial.txt zhuyin-tones.bin; do
        printf 'stand-in\n' >"$1/data/$name"
    done
    for name in cangjie5.dict.yaml cangjie5.base.dict.yaml cangjie5.stem.dict.yaml cangjie5.extended.dict.yaml; do
        printf 'stand-in\n' >"$2/rime-cangjie/$name"
    done
    printf 'stand-in\n' >"$2/ibus-table-chinese/cangjie3.txt"
    printf 'stand-in\n' >"$2/ibus-table-chinese/quick3.txt"
    printf 'stand-in\n' >"$2/rime-array/array30_main.dict.yaml"
    printf 'stand-in\n' >"$2/rime-array/array30_phrases.dict.yaml"
}
hant_tree "$dc/root" "$dc/sources"
said=$(data_check zy_hant_missing /usr/bin/python3 "$dc/root" "$dc/sources")
expect "with every source there, nothing is missing ($said)" test $? -eq 0 -a -z "$said"
/bin/rm -f "$dc/sources/rime-array/array30_phrases.dict.yaml" "$dc/root/data/zhuyin-tones.bin"
said=$(data_check zy_hant_missing /usr/bin/python3 "$dc/root" "$dc/sources")
expect "a missing table source and a missing data file are named" test $? -eq 0 -a "$(printf '%s\n' "$said" | /usr/bin/sed "s#^$dc/##" | LC_ALL=C /usr/bin/sort | /usr/bin/tr '\n' ' ')" = "root/data/zhuyin-tones.bin sources/rime-array/array30_phrases.dict.yaml "
/bin/rm -rf "$dc" "$pkg"/data_checks.*.sh

echo "== the input modes of Info.plist.template"
# One mode, .Hans, on when the input method is added: Zhiyi has no input source under Traditional
# Chinese (Mac 1.9.2; Traditional is a language inside it, chosen with Shift or the menu).
/usr/bin/sed -e 's/@@BUNDLE_ID@@/x.inputmethod.y/g' -e 's/@@[A-Z_]*@@/z/g' "$pkg/Info.plist.template" >"$scratch/modes.plist"
mode_value() { /usr/bin/plutil -extract "ComponentInputModeDict.tsInputModeListKey.x\.inputmethod\.y\.$1.$2" raw -o - "$scratch/modes.plist" 2>/dev/null; }
expect "the filled template is a property list" /usr/bin/plutil -lint "$scratch/modes.plist"
expect "the visible modes are .Hans alone" test "$(/usr/bin/plutil -extract ComponentInputModeDict.tsVisibleInputModeOrderedArrayKey json -o - "$scratch/modes.plist")" = '["x.inputmethod.y.Hans"]'
expect "the mode list has .Hans alone" test "$(/usr/bin/plutil -extract ComponentInputModeDict.tsInputModeListKey json -o - "$scratch/modes.plist" | /usr/bin/python3 -I -c 'import json, sys; print(" ".join(sorted(json.load(sys.stdin))))')" = "x.inputmethod.y.Hans"
expect ".Hans: zh-Hans, smSimpChinese, on by default, the menu icon" test "$(mode_value Hans TISIntendedLanguage) $(mode_value Hans tsInputModeScriptKey) $(mode_value Hans tsInputModeDefaultStateKey) $(mode_value Hans tsInputModeMenuIconFileKey)" = "zh-Hans smSimpChinese true menu.tiff"
expect "no .Hant mode, nothing in smTradChinese, no 繁 icon" bash -c '! /usr/bin/grep -q -e "\.Hant" -e smTradChinese -e menu-hant "$1"' _ "$pkg/Info.plist.template"
expect "the input method's repertoire is Hans (TISIntendedLanguage zh-Hans)" test "$(/usr/bin/plutil -extract tsInputMethodCharacterRepertoireKey json -o - "$scratch/modes.plist") $(/usr/bin/plutil -extract TISIntendedLanguage raw -o - "$scratch/modes.plist")" = '["Hans"] zh-Hans'
# (1.9.0: the zh-Hant strings name the developer build "知意(開發)", in Traditional characters, as decided.)
expect "build_app.sh names the one mode in en, zh-Hans and zh-Hant, and checks there is no other" bash -c '
    grep -q -x -F "write_strings en \"\$DISPLAY_NAME_EN\"" "$1" &&
        grep -q -x -F "write_strings zh-Hant \"\$DISPLAY_NAME_ZH_HANT\"" "$1" &&
        grep -q -x -F "DISPLAY_NAME_ZH_HANT=\${DISPLAY_NAME_ZH//开发/開發}" "$1" &&
        grep -q -F "die \"the input method'"'"'s Info.plist lists input modes other than" "$1" &&
        ! grep -q -e "menu-hant" -e "(Traditional)" -e "（繁體）" -e "（繁体）" "$1"' _ "$pkg/build_app.sh"
expect "make_icon.swift draws no 繁 icon" bash -c '! /usr/bin/grep -q -e hant -e 繁 "$1"' _ "$pkg/make_icon.swift"
expect "the input method does not act on the system's input mode (as 1.8: IMK handles setValue:forTag:)" bash -c '
    ! /usr/bin/grep -r -q -e kTextServiceInputModePropertyTag -e InputModeSwitch -e inputModeSelected "$1/mac/ime/App" "$1/mac/ime/Adapter"' _ "$src_root"
# zhiyi-table (tools/zhiyi_table), the settings program's helper for the shape-code tables: built,
# put in Contents/Helpers (mode 755), required, signed as <bundle id>.table-tool by build_app.sh, and
# in make_pkg.sh's list of named code (signed again with --resign, its identifier and mode checked).
expect "zhiyi-table is built, shipped in Contents/Helpers and signed by build_app.sh and make_pkg.sh" bash -c '
    grep -q -x -F "add_subdirectory(tools/zhiyi_table)" "$3" &&
    grep -q -F " zhiyi-skin zhiyi-table)" "$1" &&
    grep -q -x -F "TABLE_REL=Contents/Helpers/zhiyi-table" "$1" && grep -q -x -F "TABLE_ID=\"\$BUNDLE_ID.table-tool\"" "$1" &&
    grep -q -x -F "chmod 755 \"\$app/\$TABLE_REL\"" "$1" &&
    grep -q -x -F "        zy_sign \"\$identity\" \"\$TABLE_ID\" \"\$app/\$TABLE_REL\"" "$1" &&
    grep -q -x -F "[ -f \"\$app/\$TABLE_REL\" ] || die \"the app has no \$TABLE_REL\"" "$1" &&
    [ "$(grep -c -x -F "    verify_table_tool" "$1")" = 3 ] &&
    grep -q -x -F "    \"Contents/Helpers/zhiyi-table:\$BUNDLE_ID.table-tool:755\"" "$2"' _ "$pkg/build_app.sh" "$pkg/make_pkg.sh" "$scratch/cmake/ZhiyiMacos.cmake"
# zhiyi-mcp (tools/zhiyi_mcp), which AI apps start: the same.
expect "zhiyi-mcp is built, shipped in Contents/Helpers and signed by build_app.sh and make_pkg.sh" bash -c '
    grep -q -x -F "include(cmake/ZhiyiMcp.cmake)" "$3" &&
    grep -q -F "cmake_targets=(" "$1" && grep -F "cmake_targets=(" "$1" | grep -q -F " zhiyi-mcp " &&
    grep -q -x -F "MCP_REL=Contents/Helpers/zhiyi-mcp" "$1" && grep -q -x -F "MCP_ID=\"\$BUNDLE_ID.mcp\"" "$1" &&
    grep -q -x -F "chmod 755 \"\$app/\$MCP_REL\"" "$1" &&
    grep -q -x -F "        zy_sign \"\$identity\" \"\$MCP_ID\" \"\$app/\$MCP_REL\"" "$1" &&
    grep -q -x -F "[ -f \"\$app/\$MCP_REL\" ] || die \"the app has no \$MCP_REL\"" "$1" &&
    [ "$(grep -c -x -F "    verify_mcp_program" "$1")" = 3 ] && [ "$(grep -c -x -F "verify_mcp_program" "$1")" = 1 ] &&
    grep -q -x -F "    \"Contents/Helpers/zhiyi-mcp:\$BUNDLE_ID.mcp:755\"" "$2"' _ "$pkg/build_app.sh" "$pkg/make_pkg.sh" "$scratch/cmake/ZhiyiMacos.cmake"
expect "no script of the package names the tests' zhiyi-mcp-for-tests as something to build or copy" bash -c '
    ! grep -v "^ *#" "$1/build_app.sh" "$1/make_pkg.sh" "$1/dev_install.sh" | grep -q -F for-tests' _ "$pkg"
expect "build_app.sh copies what McpService reads, and checks it and the programs of the app" bash -c '
    grep -q -x -F "cp \"\$root/data/settings_catalog.json\" \"\$data_out/settings_catalog.json\"" "$1" &&
    grep -q -x -F "for file in \"\$root\"/data/ui.*.json \"\$root\"/mac/settings/Resources/ui.mac.*.json; do cp \"\$file\" \"\$data_out/\"; done" "$1" &&
    grep -q -F "said=\$(zy_mcp_data_wrong \"\$root\" \"\$data_out\") || die " "$1" &&
    grep -q -F "said=\$(zy_find_test_programs \"\$app\") || die " "$1"' _ "$pkg/build_app.sh"
never_enabled() {
    local f
    for f in "$pkg"/*.sh "$pkg"/*.c "$pkg/pkg/preinstall" "$pkg/pkg/postinstall"; do
        [ "$(/usr/bin/basename "$f")" = check_scripts.sh ] && continue
        ! /usr/bin/grep -q -E 'TISEnable''InputSource|TISSelect''InputSource' "$f" || return 1
    done
}
expect "the package scripts never enable or select an input source" never_enabled
/bin/rm -f "$scratch/modes.plist"

echo "== build_app.sh checks the data folder it made (verify_dictionary_bundle.py, the shuangpin packs)"
# A cached or freshly made data folder goes through scripts/verify_dictionary_bundle.py (formats,
# the manifest, the reverse indexes, the shuangpin and aux-code packs), and the 'data folder
# complete' list names the spelling table and the pack of every built-in shuangpin scheme, from
# the one list in scripts/dictionary_bundle_layout.py. Both are lines of build_app.sh: each check
# has a mutant without the line, which it must catch.
verify_line='(cd "$root" && PYTHONDONTWRITEBYTECODE=1 "$python" scripts/verify_dictionary_bundle.py --data-dir "$data_out" \'
runs_verifier() { # build_app.sh copy: the verifier runs, and its failure stops the build
    /usr/bin/grep -q -x -F -- "$verify_line" "$1" &&
        /usr/bin/grep -A 2 -x -F -- "$verify_line" "$1" | /usr/bin/grep -q -F 'die "the data folder fails its checks'
}
lists_shuangpin_packs() { # build_app.sh copy: every scheme's two files are in the complete list
    /usr/bin/grep -q -x -F 'for name in $shuangpin_names; do' "$1" &&
        /usr/bin/grep -q -F 'shuangpin_files="$shuangpin_files pinyin.$name-shuangpin.spellings.bin schemes/shuangpin/${name}_shuangpin/scheme.json"' "$1" &&
        /usr/bin/grep -q -x -F '    uv_chars.tsv ui.zh-CN.json $shuangpin_files \' "$1"
}
expect "build_app.sh runs verify_dictionary_bundle.py on the data folder and stops when it fails" runs_verifier "$pkg/build_app.sh"
expect "build_app.sh lists every shuangpin scheme's spelling table and pack as required" lists_shuangpin_packs "$pkg/build_app.sh"
make_mutant build_app.sh build_app.noverify.sh -e '/scripts\/verify_dictionary_bundle.py --data-dir/d'
expect_fail "mutant (no verify_dictionary_bundle.py step): the check above fails" runs_verifier "$pkg/build_app.noverify.sh"
make_mutant build_app.sh build_app.noshuangpin.sh -e 's# \$shuangpin_files \\$# \\#'
expect_fail "mutant (the shuangpin packs not in the list): the check above fails" lists_shuangpin_packs "$pkg/build_app.noshuangpin.sh"
/bin/rm -f "$pkg"/build_app.noverify.sh "$pkg"/build_app.noshuangpin.sh
# The verifier and the build read the same schemes, and the verifier's own modules are tracked (a
# fresh checkout imports them: .gitignore keeps the Windows-only package checks out).
same_shuangpin_schemes() {
    (cd "$src_root/scripts" && /usr/bin/python3 -I -c '
import sys
sys.path.insert(0, ".")
from dictionary_bundle_layout import SHUANGPIN_SCHEME_NAMES
import verify_dictionary_bundle as v
sys.exit(0 if tuple(n + "_shuangpin" for n in SHUANGPIN_SCHEME_NAMES) == tuple(v.SHUANGPIN_SCHEME_IDS) else 1)')
}
expect "verify_dictionary_bundle.py checks the shuangpin schemes of dictionary_bundle_layout.py" same_shuangpin_schemes
if /usr/bin/git -C "$src_root" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    for rel in scripts/package_checks/__init__.py scripts/package_checks/reverse_index.py; do
        expect "$rel is tracked (the verifier imports it)" test -n "$(/usr/bin/git -C "$src_root" ls-files -- "$rel")"
    done
fi

echo "== a mapped dictionary survives an upgrade (the SIGBUS case)"
# mapped_probe plays the running input method: it maps data/dict.bin (64 KB, MAP_SHARED, read
# only, like platform/macos/file.cc), waits, reads it again. The upgrade brings a SHORTER dict.bin
# (4 KB). A file that is rewritten IN PLACE gives SIGBUS; a new file renamed into place does not.
# The probe catches the SIGBUS and exits 43 (tests/mapped_probe.c): no crash report.
#
# Every scenario below has a mutant: a copy of the script under test with its defense taken out,
# which must make the scenario fail (the reader gets SIGBUS). A check that passes with the
# defense removed would prove nothing.
probe="$scratch/mapped_probe"
if /usr/bin/cc -Wall -Wextra -Werror -o "$probe" "$here/tests/mapped_probe.c" 2>"$scratch/probe-cc.txt"; then
    ok "the probe compiles"
else
    bad "the probe compiles ($(/usr/bin/head -3 "$scratch/probe-cc.txt"))"
fi
make_app "$scratch/big" "$bundle" "$name" 1.0.0 65536
make_app "$scratch/small" "$bundle" "$name" 2.0.0 4096
wait_for() { local i; for i in $(/usr/bin/seq 1 100); do [ -e "$1" ] && return 0; /bin/sleep 0.1; done; return 1; }
# start_probe FILE [PROGRAM_PATH [TERM_DELAY_MS]]: maps FILE; sets probe_pid. The probe runs as the
# program at PROGRAM_PATH when one is given (the package scripts end the programs of an app). With a
# delay it needs that long to flush after SIGTERM, and reads its mapping once more before it exits.
start_probe() {
    local exe=$probe
    /bin/rm -f "$scratch/ready" "$scratch/go"
    # A fresh file each time: a copy over a signed binary that ran before is killed by the kernel.
    if [ -n "${2:-}" ]; then exe=$2; /bin/mkdir -p "$(/usr/bin/dirname "$exe")"; /bin/rm -f "$exe"; /bin/cp "$probe" "$exe"; fi
    "$exe" "$1" "$scratch/ready" "$scratch/go" ${3:+"$3"} >/dev/null 2>&1 &
    probe_pid=$!
    wait_for "$scratch/ready"
}
# finish_probe: lets the probe read again and sets probe_status (0 same bytes, 42 ended by SIGTERM,
# 43 got SIGBUS; above 128 it was killed by a signal, which no scenario wants).
finish_probe() { : >"$scratch/go"; { wait "$probe_pid"; probe_status=$?; } 2>/dev/null; return 0; }
dict_in() { printf '%s' "$1$install_dir/$name.app/Contents/Resources/data/dict.bin"; }

# 1. dev_install.sh: dev_scenario SCRIPT. The probe maps the old dictionary, the script upgrades.
dev_scenario() { # script name in $pkg
    /bin/rm -rf "$scratch/m1"; /bin/mkdir -p "$scratch/m1"
    DESTDIR="$scratch/m1" dev_install --app "$scratch/big/$name.app" >/dev/null 2>&1
    start_probe "$(dict_in "$scratch/m1")"
    DESTDIR="$scratch/m1" "$pkg/$1" --app "$scratch/small/$name.app" >"$scratch/m1.txt" 2>&1
    install_status=$?
    finish_probe
}
dev_scenario dev_install.sh
expect "dev_install.sh: the upgrade with a shorter dictionary succeeds" test "$install_status" -eq 0
expect "dev_install.sh: it is the new, shorter file" test "$(/usr/bin/stat -f %z "$(dict_in "$scratch/m1")")" = 4096
expect "dev_install.sh: the process that mapped the old dictionary reads it unchanged (no SIGBUS)" test "$probe_status" -eq 0
# The mutant swaps the app IN PLACE (cp -R over the installed files instead of the two renames).
make_mutant dev_install.sh dev_install.inplace.sh \
    -e 's#^    run /bin/mv "\$INSTALLED_APP" "\$STAGE/old/\$APP_NAME"$#    :#' \
    -e 's#if ! run /bin/mv "\$STAGE/new/\$APP_NAME" "\$INSTALLED_APP"; then#if ! run /bin/cp -R "$STAGE/new/$APP_NAME/." "$INSTALLED_APP/"; then#'
dev_scenario dev_install.inplace.sh
expect "mutant: the in-place copy shortened the file the probe has mapped" test "$(/usr/bin/stat -f %z "$(dict_in "$scratch/m1")")" = 4096
expect "mutant: ... and the reader got SIGBUS, so the scenario above can fail (status $probe_status)" test "$probe_status" -eq 43

# 2. the negative control by hand: a copy over the mapped file IS the failure being guarded against.
/bin/rm -rf "$scratch/m2"; /bin/mkdir -p "$scratch/m2$install_dir"
/usr/bin/ditto "$scratch/big/$name.app" "$scratch/m2$install_dir/$name.app"
start_probe "$(dict_in "$scratch/m2")"
/bin/cp "$scratch/small/$name.app/Contents/Resources/data/dict.bin" "$(dict_in "$scratch/m2")"
finish_probe
expect "control: cp over a mapped file gives the reader SIGBUS, which it catches and reports (status $probe_status)" test "$probe_status" -eq 43

# 3. the package scripts. The scenarios down to "3b" are those of a preinstall that CANNOT set the
# old files aside (the folder above the install folder is made read-only): it then ends the processes
# before the installer writes. The scripts are rendered from the templates with a product name of their own and
# an install folder inside the scratch folder; a probe running as the program of that app is the
# "running input method", which the preinstall ends with its real kill (the fence lets exactly that
# pid through while it runs). The installer is simulated as unkindly as it can be: it copies the new
# files over the old ones IN PLACE (cp opens the existing file with O_TRUNC).
pk_name=$probe_name
render_script() { # template, output, install dir, [app_processes file in $pkg]
    bash -c '. "$1"; set -- "$2" "$3" "PRODUCT_NAME=$4" "INSTALL_DIR=$5" "APP_PROCESSES=$(/bin/cat "$6")" "BUNDLE_ID=$7" "APP_SUPPORT_DIR=$8"; render_template "$@"' _ \
        "$pkg/package_common.sh" "$pkg/pkg/$1" "$2" "$pk_name" "$3" "$pkg/${4:-app_processes.sh}" "$bundle" "$support"
    /bin/chmod 755 "$2"
}
# The mutants of the code that ends the processes (used by the package scripts below and section 9).
kill_line='^            \/bin\/kill -TERM \$pids 2>\/dev\/null || true$'
make_mutant app_processes.sh app_processes.nokill.sh -e "s/$kill_line/            :/"
make_mutant app_processes.sh app_processes.nowait.sh -e "/$kill_line/a\\
            return 0
"
make_mutant app_processes.sh app_processes.short.sh -e 's/-ge 20 ]/-ge 1 ]/'
allow() { printf '%s\n' "$@" >"$fence/allowed"; }
allow_none() { : >"$fence/allowed"; }
pk="$scratch/pk"
pk_install="$pk/Library/Input Methods"
pk_app="$pk_install/$pk_name.app"
pk_exe="$pk_app/Contents/MacOS/$pk_name"
pk_dict="$pk_app/Contents/Resources/data/dict.bin"
render_script preinstall "$scratch/pre.sh" "$pk_install"
render_script postinstall "$scratch/post.sh" "$pk_install"
expect "the rendered scripts have no marker left and are valid bash" bash -c '! grep -E "@[A-Z][A-Z0-9_]*@" "$1" "$2" && bash -n "$1" && bash -n "$2"' _ "$scratch/pre.sh" "$scratch/post.sh"
# Same bytes as the scripts of the package that make_pkg.sh built (after the "2. make_pkg" section).
pkg_scenario() { # preinstall script, [flush time of the probe in ms]
    /bin/rm -rf "$pk"; /bin/mkdir -p "$(dirname "$pk_dict")"
    /usr/bin/head -c 65536 /dev/zero | /usr/bin/tr '\0' 'x' >"$pk_dict"
    : >"$pk_app/Contents/Info.plist"
    start_probe "$pk_dict" "$pk_exe" "${2:-}"
    local t0 t1
    t0=$(/bin/date +%s)
    allow "$probe_pid"
    /bin/chmod 555 "$pk/Library" # no folder can be made beside the install folder
    "$1" / / / >"$scratch/pre.txt" 2>&1
    pre_status=$?
    /bin/chmod 755 "$pk/Library"
    allow_none
    t1=$(/bin/date +%s)
    pre_seconds=$((t1 - t0))
    # the installer starts to write: IN PLACE, over the file the old process has mapped
    /bin/cp "$scratch/small/$name.app/Contents/Resources/data/dict.bin" "$pk_dict"
    finish_probe
}
pkg_scenario "$scratch/pre.sh"
expect "preinstall exits 0" test "$pre_status" -eq 0
expect "it says that the app could not be set aside and that it ends the processes" /usr/bin/grep -q "could not be set aside; ending its processes" "$scratch/pre.txt"
expect "preinstall ended the old process before the installer wrote (it got SIGTERM, status $probe_status)" test "$probe_status" -eq 42
expect "the installer's in-place write went through (the file is 4 KB now)" test "$(/usr/bin/stat -f %z "$pk_dict")" = 4096
expect "preinstall did not move or delete the old app" test -f "$pk_app/Contents/Info.plist" -a -f "$pk_dict"
# The mutant: the same script with its body taken out. The reader keeps the mapping, the in-place
# write shortens the file, the next read is SIGBUS.
make_mutant pkg/preinstall pkg/preinstall.noop -e '2i\
exit 0
'
render_script preinstall.noop "$scratch/pre-noop.sh" "$pk_install"
pkg_scenario "$scratch/pre-noop.sh"
expect "mutant: without the preinstall the in-place installer gives the reader SIGBUS, so this scenario can fail (status $probe_status)" test "$probe_status" -eq 43
/bin/rm -f "$pkg/pkg/preinstall.noop"
# A second mutant: only the kill taken out (the wait is then 10 s of nothing; kept short here).
render_script preinstall "$scratch/pre-nokill.sh" "$pk_install" app_processes.nokill.sh
/usr/bin/sed -i "" "s/-ge 20 ]/-ge 1 ]/" "$scratch/pre-nokill.sh"
pkg_scenario "$scratch/pre-nokill.sh"
expect "mutant: without the kill line the reader gets SIGBUS as well (status $probe_status)" test "$probe_status" -eq 43

# The wait loop. The probe needs 2 s to flush after SIGTERM (it ignores the end for that long, then
# reads its dictionary once more and exits). A preinstall that returns at once lets the installer
# shorten the file under it: SIGBUS in that last read. One that waits returns after the process
# is gone, and the installer's write hurts nobody.
pkg_scenario "$scratch/pre.sh" 2000
expect "slow flush: the preinstall waited for the process (it took $pre_seconds s, at least the 2 s of the flush)" test "$pre_seconds" -ge 2
expect "slow flush: the process finished its flush and ended normally before the installer wrote (status $probe_status)" test "$probe_status" -eq 42
expect "slow flush: the in-place write of the installer went through (the file is 4 KB now)" test "$(/usr/bin/stat -f %z "$pk_dict")" = 4096
render_script preinstall "$scratch/pre-nowait.sh" "$pk_install" app_processes.nowait.sh
pkg_scenario "$scratch/pre-nowait.sh" 2000
expect "mutant: without the wait loop the preinstall returns at once ($pre_seconds s)" test "$pre_seconds" -lt 2
expect "mutant: ... the installer shortens the file under the flushing process, which gets SIGBUS, so the slow-flush check can fail (status $probe_status)" test "$probe_status" -eq 43
# A process that does not end: the real script waits 10 s for it; a copy that waits 0.5 s (the
# limit is the only change) shows what the script does then, and that its warning is true.
render_script preinstall "$scratch/pre-short.sh" "$pk_install" app_processes.short.sh
pkg_scenario "$scratch/pre-short.sh" 3000
expect "stuck process: the preinstall gives up, exits 0" test "$pre_status" -eq 0
expect "stuck process: it says the process is still running" /usr/bin/grep -q "is still running after" "$scratch/pre.txt"
expect "stuck process: it names the pid that is left" /usr/bin/grep -q "still running after 10 s: pid $probe_pid\$" "$scratch/pre.txt"
expect "stuck process: it says that the process dies with SIGBUS and what to do (end it, or log out and in)" test -n "$(/usr/bin/grep SIGBUS "$scratch/pre.txt")" -a -n "$(/usr/bin/grep 'log out and in' "$scratch/pre.txt")"
expect "stuck process: it does not claim that the process keeps the files" test -z "$(/usr/bin/grep 'keeps the files' "$scratch/pre.txt")"
expect "stuck process: and the warning is true: the installer's write gives the straggler SIGBUS (status $probe_status)" test "$probe_status" -eq 43

# 4. a preinstall on a machine where the product is not running, and on another target volume
/bin/rm -rf "$pk"; /bin/mkdir -p "$pk_install"
"$scratch/pre.sh" / / / >"$scratch/pre2.txt" 2>&1
expect "preinstall with no installed app exits 0 and says that this is a first installation" /usr/bin/grep -q "$pk_app is not there: a first installation" "$scratch/pre2.txt"
start_probe "$(dict_in "$scratch/m2")" "$pk_exe"
allow "$probe_pid"
"$scratch/pre.sh" / / /Volumes/Other >"$scratch/pre3.txt" 2>&1
allow_none
expect "preinstall for another target volume does nothing (the process is still there)" /bin/kill -0 "$probe_pid"
finish_probe
expect "... and it ends normally (status $probe_status)" test "$probe_status" -eq 0

# 5. the postinstall with its test hook. The hook is honoured only with a marker file of the current
# user under the test root, an install folder inside it and a plain absolute path. With the hook the
# script runs the root registration (the stub app of the check, inside the test root) and the REAL
# stop of the processes of that app, and stops before anything is registered for a user. The stub records a
# call; a second call (which could only be the registration for a user) ends its parent, so that a
# hook that stops working can never get as far as a registration.
hk="$scratch/hk"
hk_install="$hk/Library/Input Methods"
make_stub() { # install dir
    /bin/mkdir -p "$1/$pk_name.app/Contents/MacOS"
    printf '#!/bin/sh\nif [ -e "%s/stub.log" ]; then echo again >>"%s/stub.log"; kill -9 $PPID; fi\necho called >>"%s/stub.log"\n' "$hk" "$hk" "$hk" >"$1/$pk_name.app/Contents/MacOS/$pk_name"
    /bin/chmod +x "$1/$pk_name.app/Contents/MacOS/$pk_name"
}
run_hook() { # root value, script
    env ZHIYI_PKG_TEST_ROOT="$1" "$2" / / / 2>&1
}
# hook_scenario SCRIPT: a program of the installed app (a probe running as its voice worker) is
# running; the hook is honoured. Sets hook_out (what the script said) and probe_status (42: the
# script ended the process with SIGTERM; 0: it did not).
hook_scenario() {
    /bin/rm -rf "$hk"; /bin/mkdir -p "$hk"
    make_stub "$hk_install"
    : >"$hk/.zhiyi-pkg-test-root"
    /usr/bin/head -c 4096 /dev/zero | /usr/bin/tr '\0' 'x' >"$hk/dict.bin"
    start_probe "$hk/dict.bin" "$hk_install/$pk_name.app/Contents/Helpers/zhiyi-asr-worker"
    allow "$probe_pid"
    hook_out=$(run_hook "$hk" "$1")
    allow_none
    finish_probe
}
render_script postinstall "$scratch/post-hk.sh" "$hk_install"
hook_scenario "$scratch/post-hk.sh"
expect "hook with its marker: the postinstall stops before the registration for a user" test -n "$(printf '%s' "$hook_out" | /usr/bin/grep 'stopping before the registration for a user')"
expect "hook with its marker: only the root registration (the stub) was called, once" test "$(/bin/cat "$hk/stub.log")" = called
expect "hook with its marker: the postinstall really ended the running old process with SIGTERM (status $probe_status)" test "$probe_status" -eq 42
# The mutant: the kill line replaced by ':'. The process then survives, so the check above can fail.
render_script postinstall "$scratch/post-nokill.sh" "$hk_install" app_processes.nokill.sh
/usr/bin/sed -i "" "s/-ge 20 ]/-ge 1 ]/" "$scratch/post-nokill.sh"
hook_scenario "$scratch/post-nokill.sh"
expect "mutant: without the kill line the old process survives the postinstall (status $probe_status)" test "$probe_status" -eq 0
/bin/rm -f "$hk/.zhiyi-pkg-test-root"
# From here the stub is NOT in the install folder of the scripts under test: nothing can be
# registered whatever the hook does.
hk_other="$scratch/hk-nothing/Library/Input Methods"
/bin/mkdir -p "$hk_other"
render_script postinstall "$scratch/post-nothing.sh" "$hk_other"
hook_ignored() { # description, root value, expected reason
    local got
    got=$(run_hook "$2" "$scratch/post-nothing.sh")
    if printf '%s' "$got" | /usr/bin/grep -q "ignoring ZHIYI_PKG_TEST_ROOT ($3" && ! printf '%s' "$got" | /usr/bin/grep -q 'stopping before'; then ok "$1"; else bad "$1 ($got)"; fi
}
nothing_root="$scratch/hk-nothing"
hook_ignored "hook without a marker file is ignored" "$nothing_root" "no marker"
: >"$nothing_root/.zhiyi-pkg-test-root"
hook_ignored "hook with a relative root is ignored" "hk-nothing" "not a plain absolute path"
hook_ignored "hook with .. in the root is ignored" "$nothing_root/../hk-nothing" "not a plain absolute path"
other_root="$scratch/hk-other-root"
/bin/mkdir -p "$other_root"; : >"$other_root/.zhiyi-pkg-test-root"
hook_ignored "hook whose root does not hold the install folder is ignored (the real /Library/Input Methods is not reachable)" "$other_root" "the install folder is not inside it"
/bin/rm -f "$nothing_root/.zhiyi-pkg-test-root"
/bin/ln -s "$other_root/.zhiyi-pkg-test-root" "$nothing_root/.zhiyi-pkg-test-root"
hook_ignored "hook whose marker is a symbolic link is ignored" "$nothing_root" "no marker"
/bin/rm -f "$nothing_root/.zhiyi-pkg-test-root"
got=$("$scratch/post-nothing.sh" / / / 2>&1)
expect "without the variable the postinstall does not mention the hook, and goes on to the app check" test -z "$(printf '%s' "$got" | /usr/bin/grep -i 'ZHIYI_PKG_TEST_ROOT')" -a -n "$(printf '%s' "$got" | /usr/bin/grep 'is missing; not registering')"
# The mutant: the marker check taken out of the postinstall. The check above then fails.
make_mutant pkg/postinstall pkg/postinstall.nomarker -e 's#^        elif \[ ! -f "\$marker" \].*$#        elif false; then :#'
render_script postinstall.nomarker "$scratch/post-nomarker.sh" "$hk_other"
got=$(run_hook "$nothing_root" "$scratch/post-nomarker.sh")
expect "mutant: without the marker check the hook is no longer ignored, so the check above can fail" test -z "$(printf '%s' "$got" | /usr/bin/grep 'ignoring ZHIYI_PKG_TEST_ROOT (no marker')"
/bin/rm -f "$pkg/pkg/postinstall.nomarker"
expect "the preinstall has no test hook at all" test -z "$(/usr/bin/grep -i 'TEST_ROOT\|ZHIYI_' "$pkg/pkg/preinstall" "$pkg/app_processes.sh")"
for script in preinstall postinstall; do
    expect "the scripts of the package are the templates, rendered with the code of app_processes.sh ($script)" \
        bash -c '. "$1"; render_template "$2" "$5" "PRODUCT_NAME=$3" "INSTALL_DIR=$4" "APP_PROCESSES=$(/bin/cat "$7")" "BUNDLE_ID=$8" "APP_SUPPORT_DIR=$9"; cmp -s "$5" "$6"' _ \
        "$pkg/package_common.sh" "$pkg/pkg/$script" "$name" "$install_dir" "$scratch/$script-want.sh" "$scratch/expanded/component.pkg/Scripts/$script" "$pkg/app_processes.sh" "$bundle" "$support"
    expect "the packaged $script holds the function that ends the processes of the app" \
        /usr/bin/grep -q '^zy_stop_app() { # app, prefix of the messages$' "$scratch/expanded/component.pkg/Scripts/$script"
done

# 5b. the normal upgrade. The preinstall sets the old app's files aside and signals nothing, the
# installer writes (IN PLACE, the worst it can do) while the old process runs on with its mapping,
# and the postinstall ends it once the new files are there. The process is a probe running as the
# app's voice worker; the program of the app is a stub that stands for --register.
up="$scratch/up"
up_install="$up/Library/Input Methods"
up_app="$up_install/$pk_name.app"
render_script preinstall "$scratch/pre-up.sh" "$up_install"
render_script postinstall "$scratch/post-up.sh" "$up_install"
make_up_app() {
    /bin/mkdir -p "$up_app/Contents/MacOS" "$up_app/Contents/Resources/data" "$up_app/Contents/Helpers"
    printf '#!/bin/sh\nexit 0\n' >"$up_app/Contents/MacOS/$pk_name"
    /bin/chmod +x "$up_app/Contents/MacOS/$pk_name"
    /usr/bin/head -c 65536 /dev/zero | /usr/bin/tr '\0' 'x' >"$up_app/Contents/Resources/data/dict.bin"
}
up_leftovers() { /usr/bin/find "$up/Library" -maxdepth 1 -name ".zhiyi-$pk_name.old.*"; }
# upgrade_scenario PREINSTALL POSTINSTALL [link]: with "link" the probe is started through a
# symbolic link to the install folder. Sets pre_status, alive_after_pre, new_there, probe_status.
upgrade_scenario() {
    /bin/rm -rf "$up"; make_up_app
    : >"$up/.zhiyi-pkg-test-root"
    local program="$up_app/Contents/Helpers/zhiyi-asr-worker"
    if [ "${3:-}" = link ]; then
        /bin/ln -s "$up_install" "$up/link"
        program="$up/link/$pk_name.app/Contents/Helpers/zhiyi-asr-worker"
    fi
    # (500 ms to "flush": it reads its mapping once more after SIGTERM, and then exits 42)
    start_probe "$up_app/Contents/Resources/data/dict.bin" "$program" 500
    allow_none
    "$1" / / / >"$scratch/pre-up.txt" 2>&1
    pre_status=$?
    alive_after_pre=no; /bin/kill -0 "$probe_pid" 2>/dev/null && alive_after_pre=yes
    /bin/cp "$scratch/small/$name.app/Contents/Resources/data/dict.bin" "$up_app/Contents/Resources/data/dict.bin"
    new_there=no; [ "$(/usr/bin/stat -f %z "$up_app/Contents/Resources/data/dict.bin")" = 4096 ] && new_there=yes
    allow "$probe_pid"
    env ZHIYI_PKG_TEST_ROOT="$up" "$2" / / / >"$scratch/post-up.txt" 2>&1
    post_status=$?
    allow_none
    finish_probe
}
upgrade_scenario "$scratch/pre-up.sh" "$scratch/post-up.sh"
expect "upgrade: the preinstall exits 0 and says the files are set aside" test "$pre_status" -eq 0 -a -n "$(/usr/bin/grep 'are set aside in' "$scratch/pre-up.txt")"
expect "upgrade: the old process still runs when the preinstall is done (nothing ended before the new copy)" test "$alive_after_pre" = yes
expect "upgrade: the new file was written in place at the app's path" test "$new_there" = yes
expect "upgrade: the postinstall ended the old process, whose mapping had not changed (no SIGBUS, status $probe_status)" test "$probe_status" -eq 42 -a "$post_status" -eq 0
expect "upgrade: nothing set aside is left, and the app is at its place" test -z "$(up_leftovers)" -a -x "$up_app/Contents/MacOS/$pk_name"
upgrade_scenario "$scratch/pre-up.sh" "$scratch/post-up.sh" link
expect "upgrade: a process started through another name of the folder is ended too (its program is among the files set aside; status $probe_status)" test "$probe_status" -eq 42
make_mutant pkg/postinstall pkg/postinstall.nosweep -e '/^        zy_stop_app "\$(cd "\$old" \&\& pwd -P)\/previous.app" /,+1s/.*/        :/'
render_script postinstall.nosweep "$scratch/post-nosweep.sh" "$up_install"
upgrade_scenario "$scratch/pre-up.sh" "$scratch/post-nosweep.sh" link
expect "mutant (the files set aside not looked at): that process survives, so the check above can fail (status $probe_status)" test "$probe_status" -eq 0
make_mutant pkg/preinstall pkg/preinstall.notaside -e 's/^if set_aside; then$/if true; then/'
render_script preinstall.notaside "$scratch/pre-notaside.sh" "$up_install"
upgrade_scenario "$scratch/pre-notaside.sh" "$scratch/post-up.sh"
expect "mutant (nothing set aside, nothing ended): the installer's write gives the old process SIGBUS, so the upgrade check can fail (status $probe_status)" test "$probe_status" -eq 43
# An installation that stops after the preinstall: the app is there with its old files, and the next
# one removes what was set aside.
/bin/rm -rf "$up"; make_up_app
"$scratch/pre-up.sh" / / / >"$scratch/pre-up.txt" 2>&1
first_left=$(up_leftovers)
expect "an installation that stops after the preinstall leaves the app with all its files" test -x "$up_app/Contents/MacOS/$pk_name" -a "$(/usr/bin/stat -f %z "$up_app/Contents/Resources/data/dict.bin")" = 65536
"$scratch/pre-up.sh" / / / >"$scratch/pre-up.txt" 2>&1
expect "... and the next preinstall removes what the first one set aside (one folder again, another one)" test -n "$first_left" -a "$(up_leftovers | /usr/bin/grep -c .)" = 1 -a "$(up_leftovers)" != "$first_left"
/bin/rm -f "$pkg/pkg/postinstall.nosweep" "$pkg/pkg/preinstall.notaside"
# An installation that stops between the two renames: the only copy of the app is in the folder it
# was set aside in. The state is made by a preinstall that stops there; the next preinstall moves it
# back before anything is removed.
make_mutant pkg/preinstall pkg/preinstall.stops -e '/^    if ! \/bin\/mv "\$work\/copy" "\$APP"; then$/i\
    exit 0
'
render_script preinstall.stops "$scratch/pre-stops.sh" "$up_install"
stopped_between() { # leaves no app, one folder with previous.app (marked) and the copy
    /bin/rm -rf "$up"; make_up_app; echo old >"$up_app/Contents/Resources/mark"
    "$scratch/pre-stops.sh" / / / >"$scratch/pre-up.txt" 2>&1
}
the_app_back() { [ "$(/bin/cat "$up_app/Contents/Resources/mark" 2>/dev/null)" = old ] && [ -x "$up_app/Contents/MacOS/$pk_name" ]; }
copies_kept() { /usr/bin/find "$up" -name mark | /usr/bin/grep -c .; }
stopped_between
expect "control: an installation stopped between the renames leaves no app, and the old one set aside" \
    test ! -e "$up_app" -a -n "$(/usr/bin/find "$up/Library" -path '*.old.*/previous.app/Contents/Resources/mark')"
/bin/mkdir -p "$up/itmp"
env INSTALLER_TEMP="$up/itmp" "$scratch/pre-up.sh" / / / >"$scratch/pre-up.txt" 2>&1
expect "... the next preinstall moves it back and keeps it" the_app_back
expect "... says so, and notes an earlier installation, not a first one" \
    test -n "$(/usr/bin/grep -F 'the app it had set aside is back at' "$scratch/pre-up.txt")" -a "$(/bin/cat "$up/itmp/zhiyi-$pk_name.before")" = earlier
expect "... and then sets it aside as on any upgrade (one folder)" test "$(up_leftovers | /usr/bin/grep -c .)" = 1
# When it cannot be moved back (the install folder cannot be written), it stays where it is.
stopped_between
/bin/chmod 555 "$up_install"
"$scratch/pre-up.sh" / / / >"$scratch/pre-up.txt" 2>&1
pre_status=$?
/bin/chmod 755 "$up_install"
expect "an app that cannot be moved back is not removed with its folder (exit 0, a warning)" \
    test "$pre_status" -eq 0 -a -n "$(/usr/bin/find "$up/Library" -path '*.old.*/previous.app/Contents/Resources/mark')" -a -n "$(/usr/bin/grep -F 'could not move' "$scratch/pre-up.txt")"
# Of several, the newest comes back; what is not this product's own folder is not touched.
/bin/rm -rf "$up"
aside() { # folder name, mark
    /bin/mkdir -p "$up/Library/$1/previous.app/Contents/MacOS" "$up/Library/$1/previous.app/Contents/Resources"
    : >"$up/Library/$1/previous.app/Contents/MacOS/$pk_name"; /bin/chmod +x "$up/Library/$1/previous.app/Contents/MacOS/$pk_name"
    echo "$2" >"$up/Library/$1/previous.app/Contents/Resources/mark"
}
/bin/mkdir -p "$up_install" "$up/elsewhere/previous.app/Contents"
aside ".zhiyi-$pk_name.old.OLDEST" older; /usr/bin/touch -t 202001010000 "$up/Library/.zhiyi-$pk_name.old.OLDEST"
aside ".zhiyi-$pk_name.old.NEWEST" old
aside ".zhiyi-other.old.AAAAAA" other
/bin/ln -s "$up/elsewhere" "$up/Library/.zhiyi-$pk_name.old.LINKED"
"$scratch/pre-up.sh" / / / >"$scratch/pre-up.txt" 2>&1
expect "of two folders set aside, the newer app comes back" the_app_back
expect "... another product's folder, a link of that name and what it points to are left" \
    test -f "$up/Library/.zhiyi-other.old.AAAAAA/previous.app/Contents/Resources/mark" -a -L "$up/Library/.zhiyi-$pk_name.old.LINKED" -a -d "$up/elsewhere/previous.app/Contents"
make_mutant pkg/preinstall pkg/preinstall.norestore -e '/^if \[ ! -e "\$APP" \] && \[ ! -L "\$APP" \]; then$/,/^fi$/d' \
    -e '/^        if \[ ! -e "\$APP" \] && \[ ! -L "\$APP" \] && \[ -e "\$dir\/previous.app" \]; then$/,/^        fi$/d'
render_script preinstall.norestore "$scratch/pre-norestore.sh" "$up_install"
stopped_between
"$scratch/pre-norestore.sh" / / / >"$scratch/pre-up.txt" 2>&1
expect "mutant (nothing moved back, every folder removed): the app is lost, so the checks above can fail" test ! -e "$up_app" -a "$(copies_kept)" = 0
/bin/rm -f "$pkg/pkg/preinstall.stops" "$pkg/pkg/preinstall.norestore"
/bin/rm -rf "$up"

# 5c. what the postinstall does for the logged-in user: the setup guide after a first installation,
# and a second copy in the user's own folder. A stand-in "as-user" in the test root takes every
# command that would run as the console user: it records it, runs only the file commands (inside the
# test root) and never opens or registers anything.
gd="$scratch/gd"
gd_install="$gd/Library/Input Methods"
gd_app="$gd_install/$pk_name.app"
gd_own="$gd/home/Library/Input Methods"
gd_kept="$gd/home/Library/Application Support/$support/replaced-copies"
render_script preinstall "$scratch/pre-gd.sh" "$gd_install"
render_script postinstall "$scratch/post-gd.sh" "$gd_install"
gd_new_app() { # what the installer puts in place
    /bin/mkdir -p "$gd_app/Contents/MacOS" "$gd_app/Contents/Helpers/ZhiyiSettings.app/Contents"
    printf '#!/bin/sh\nexit 0\n' >"$gd_app/Contents/MacOS/$pk_name"
    /bin/chmod +x "$gd_app/Contents/MacOS/$pk_name"
}
gd_setup() {
    /bin/chmod -R u+w "$gd" 2>/dev/null
    /bin/rm -rf "$gd"; /bin/mkdir -p "$gd/home" "$gd/itmp" "$gd_install"
    : >"$gd/.zhiyi-pkg-test-root"
    printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s/as.log"\ncase $1 in\n    /usr/bin/find | /usr/bin/plutil | /bin/mkdir | /bin/mv) exec "$@" ;;\n    /usr/bin/open) [ ! -e "%s/open-fails" ] ;;\nesac\n' "$gd" "$gd" >"$gd/as-user"
    /bin/chmod 755 "$gd/as-user"
    : >"$gd/as.log"
}
# gd_run PREINSTALL POSTINSTALL ("-" : the preinstall is not run)
gd_run() {
    [ "$1" = - ] || env INSTALLER_TEMP="$gd/itmp" "$1" / / / >"$scratch/pre-gd.txt" 2>&1
    gd_new_app
    env INSTALLER_TEMP="$gd/itmp" ZHIYI_PKG_TEST_ROOT="$gd" "$2" / / / >"$scratch/post-gd.txt" 2>&1
    post_status=$?
}
opens() { /usr/bin/grep -c '^/usr/bin/open ' "$gd/as.log"; }
open_line="/usr/bin/open $gd_app/Contents/Helpers/ZhiyiSettings.app --args --guide"
gd_setup; gd_run "$scratch/pre-gd.sh" "$scratch/post-gd.sh"
expect "first installation: exits 0 and opens the settings program with --guide, once, as the user" test "$post_status" -eq 0 -a "$(opens)" = 1 -a -n "$(/usr/bin/grep -x -F "$open_line" "$gd/as.log")"
expect "first installation: the user's registration comes before the guide, also as the user" test "$(/usr/bin/grep -n -e "^$gd_app/Contents/MacOS/$pk_name --register\$" "$gd/as.log" | /usr/bin/cut -d: -f1)" -lt "$(/usr/bin/grep -n '^/usr/bin/open ' "$gd/as.log" | /usr/bin/cut -d: -f1)"
gd_setup; gd_new_app; gd_run "$scratch/pre-gd.sh" "$scratch/post-gd.sh"
expect "upgrade (the app was there): no guide" test "$post_status" -eq 0 -a "$(opens)" = 0 -a -n "$(/usr/bin/grep -- '--register' "$gd/as.log")"
gd_setup; gd_run - "$scratch/post-gd.sh"
expect "nothing noted by a preinstall: no guide" test "$post_status" -eq 0 -a "$(opens)" = 0
gd_setup; : >"$gd/open-fails"; gd_run "$scratch/pre-gd.sh" "$scratch/post-gd.sh"
expect "the guide cannot be opened: the postinstall still exits 0 and says the installation is complete" test "$post_status" -eq 0 -a "$(opens)" = 1 -a -n "$(/usr/bin/grep 'could not be opened; the installation is complete' "$scratch/post-gd.txt")"
make_mutant pkg/postinstall pkg/postinstall.always -e 's/^if \[ "\$before" = first \] \&\& /if /'
render_script postinstall.always "$scratch/post-always.sh" "$gd_install"
gd_setup; gd_new_app; gd_run "$scratch/pre-gd.sh" "$scratch/post-always.sh"
expect "mutant (the preinstall's note ignored): an upgrade opens the guide, so the check above can fail" test "$(opens)" = 1
# A second copy of the user's own.
own_app() { # folder name, bundle id
    /bin/mkdir -p "$gd_own/$1/Contents/MacOS"
    printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>%s</string></dict></plist>\n' "$2" >"$gd_own/$1/Contents/Info.plist"
}
gd_setup; own_app "$pk_name.app" "$bundle"; own_app "Renamed copy.app" "$bundle"; own_app "Other.app" "$bundle.other"
/usr/bin/head -c 4096 /dev/zero | /usr/bin/tr '\0' 'x' >"$gd/dict.bin"
start_probe "$gd/dict.bin" "$gd_own/$pk_name.app/Contents/MacOS/$pk_name"
allow "$probe_pid"
gd_run "$scratch/pre-gd.sh" "$scratch/post-gd.sh"
allow_none
finish_probe
expect "own copies: exits 0; both copies of this identifier are gone from ~/Library/Input Methods, the other app stays" \
    test "$post_status" -eq 0 -a ! -e "$gd_own/$pk_name.app" -a ! -e "$gd_own/Renamed copy.app" -a -f "$gd_own/Other.app/Contents/Info.plist"
expect "own copies: moved, not deleted, to Application Support/$support/replaced-copies under names no application has" \
    test "$(/usr/bin/find "$gd_kept" -mindepth 1 -maxdepth 1 -name '*.app.*.disabled' | /usr/bin/grep -c .)" = 2 -a "$(/usr/bin/find "$gd_kept" -name Info.plist | /usr/bin/grep -c .)" = 2
expect "own copies: moved as the user" test "$(/usr/bin/grep -c '^/bin/mv -n ' "$gd/as.log")" = 2
expect "own copies: the process of the copy was ended (status $probe_status)" test "$probe_status" -eq 42
expect "own copies: no guide, the input method was installed before" test "$(opens)" = 0
gd_setup; /bin/mkdir -p "$gd/dev" "$gd_own"; own_app "$pk_name.app" "$bundle"; /bin/mv "$gd_own/$pk_name.app" "$gd/dev/$pk_name.app"; /bin/ln -s "$gd/dev/$pk_name.app" "$gd_own/$pk_name.app"
gd_run "$scratch/pre-gd.sh" "$scratch/post-gd.sh"
expect "own copy that is a link: not touched, named" test "$post_status" -eq 0 -a -L "$gd_own/$pk_name.app" -a -f "$gd/dev/$pk_name.app/Contents/Info.plist" -a -n "$(/usr/bin/grep 'is a link to another copy' "$scratch/post-gd.txt")"
gd_setup; own_app "$pk_name.app" "$bundle"; /bin/mkdir -p "$gd/home/Library/Application Support"; /bin/chmod 555 "$gd/home/Library/Application Support"
gd_run "$scratch/pre-gd.sh" "$scratch/post-gd.sh"
/bin/chmod 755 "$gd/home/Library/Application Support"
expect "own copy that cannot be moved: it stays, a warning, exit 0" test "$post_status" -eq 0 -a -f "$gd_own/$pk_name.app/Contents/Info.plist" -a -n "$(/usr/bin/grep 'could not be moved; delete it yourself' "$scratch/post-gd.txt")"
make_mutant pkg/postinstall pkg/postinstall.anyid -e '/^            \[ "\$id" = "\$BUNDLE_ID" \] || continue$/d'
render_script postinstall.anyid "$scratch/post-anyid.sh" "$gd_install"
gd_setup; own_app "Other.app" "$bundle.other"; gd_run "$scratch/pre-gd.sh" "$scratch/post-anyid.sh"
expect "mutant (the identifier not compared): another input method is moved away, so the check above can fail" test ! -e "$gd_own/Other.app"
# ~/Library/Input Methods itself a symbolic link: the copy in it is found, moved, and its process,
# started by the path the folder really has, is ended.
linked_scenario() { # postinstall
    gd_setup; /bin/mkdir -p "$gd/home/Library" "$gd/home/real inputs"; /bin/ln -s "$gd/home/real inputs" "$gd_own"
    own_app "$pk_name.app" "$bundle"; own_app "Other.app" "$bundle.other"
    /usr/bin/head -c 4096 /dev/zero | /usr/bin/tr '\0' 'x' >"$gd/dict.bin"
    start_probe "$gd/dict.bin" "$(cd "$gd/home/real inputs" && pwd -P)/$pk_name.app/Contents/MacOS/$pk_name"
    allow "$probe_pid"
    gd_run "$scratch/pre-gd.sh" "$1"
    allow_none
    finish_probe
}
linked_scenario "$scratch/post-gd.sh"
expect "linked ~/Library/Input Methods: the copy in it is moved away, the other app and the link stay" \
    test "$post_status" -eq 0 -a ! -e "$gd/home/real inputs/$pk_name.app" -a -f "$gd/home/real inputs/Other.app/Contents/Info.plist" -a -L "$gd_own" -a "$(/usr/bin/find "$gd_kept" -mindepth 1 -maxdepth 1 -name "$pk_name.app.*.disabled" | /usr/bin/grep -c .)" = 1
expect "linked ~/Library/Input Methods: the process started by the real path of the copy is ended (status $probe_status)" test "$probe_status" -eq 42
make_mutant pkg/postinstall pkg/postinstall.nofollow -e 's/find -H "\$own" /find "$own" /'
render_script postinstall.nofollow "$scratch/post-nofollow.sh" "$gd_install"
linked_scenario "$scratch/post-nofollow.sh"
expect "mutant (the link not followed): the copy stays, so the check above can fail" test -f "$gd/home/real inputs/$pk_name.app/Contents/Info.plist"
make_mutant pkg/postinstall pkg/postinstall.noreal -e '/^                    zy_stop_app "\$real" /,+1s/.*/                    :/'
render_script postinstall.noreal "$scratch/post-noreal.sh" "$gd_install"
linked_scenario "$scratch/post-noreal.sh"
expect "mutant (only the path through the link looked at): the process survives, so the check above can fail (status $probe_status)" test "$probe_status" -eq 0
# The link leads to the install folder: what is there is the installed app, not a second copy.
to_install_scenario() { # postinstall
    gd_setup; gd_new_app
    printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>%s</string></dict></plist>\n' "$bundle" >"$gd_app/Contents/Info.plist"
    /bin/mkdir -p "$gd/home/Library"; /bin/ln -s "$gd_install" "$gd_own"
    gd_run "$scratch/pre-gd.sh" "$1"
}
to_install_scenario "$scratch/post-gd.sh"
expect "~/Library/Input Methods a link to the install folder: the installed app stays where it is" \
    test "$post_status" -eq 0 -a -f "$gd_app/Contents/Info.plist" -a ! -e "$gd_kept"
make_mutant pkg/postinstall pkg/postinstall.noguard -e '/^        if \[ "\$own" -ef "\$INSTALL_DIR" \]; then$/,/^        fi$/d'
render_script postinstall.noguard "$scratch/post-noguard.sh" "$gd_install"
to_install_scenario "$scratch/post-noguard.sh"
expect "mutant (the install folder not told apart): the installed app is moved away, so the check above can fail" test ! -e "$gd_app/Contents/Info.plist"
/bin/rm -f "$pkg/pkg/postinstall.nofollow" "$pkg/pkg/postinstall.noreal" "$pkg/pkg/postinstall.noguard"
expect "without the stand-in the postinstall never reaches launchctl or sudo: with it, they are not called either" test -z "$(/usr/bin/grep -E 'launchctl|sudo' "$gd/as.log" "$scratch/post-gd.txt")"
expect "outside the test hook, what touches the user runs as the console user through launchctl and sudo" \
    /usr/bin/grep -q -F 'as_user() { /bin/launchctl asuser "$uid" /usr/bin/sudo -u "$user" -H "$@" </dev/null; }' "$scratch/post-gd.sh"
/bin/rm -f "$pkg/pkg/postinstall.always" "$pkg/pkg/postinstall.anyid"
/bin/rm -rf "$gd"

# 6. dev_install.sh refuses to swap across two volumes: the "rename" would be a copy over files
# that the running input method has mapped. Checked without a second volume (nothing is mounted):
#  * the guard is two small functions of package_common.sh, volume_id (stat -f %d) and
#    same_volume_id; they are tried on device numbers, and on real paths of two volumes that exist
#    on every Mac: the folder of this check, and /dev (devfs, a volume of its own);
#  * dev_install.sh is run for real on a DESTDIR whose install folder is a symbolic link to /dev
#    (stat -L follows it) and whose scratch folder is a normal one: it must refuse, with status 2,
#    before it writes anything outside the scratch folder.
echo "== dev_install.sh: install folder and scratch folder on two volumes"
vol_fn() { bash -c '. "$1"; shift; "$@"' _ "$1" "${@:2}"; }
expect "same_volume_id: equal numbers are one volume" vol_fn "$pkg/package_common.sh" same_volume_id 16777230 16777230
expect_fail "same_volume_id: different numbers are two volumes" vol_fn "$pkg/package_common.sh" same_volume_id 16777230 2936966665
expect_fail "same_volume_id: an empty number is not a volume" vol_fn "$pkg/package_common.sh" same_volume_id "" ""
expect_fail "same_volume_id: a non-number is not a volume" vol_fn "$pkg/package_common.sh" same_volume_id abc abc
here_id=$(vol_fn "$pkg/package_common.sh" volume_id "$scratch")
dev_id=$(vol_fn "$pkg/package_common.sh" volume_id /dev)
expect "volume_id: reads the device number of a folder ($here_id) and of /dev ($dev_id)" test -n "$here_id" -a -n "$dev_id"
expect "setup: /dev is another volume than the scratch folder" test "$here_id" != "$dev_id"
expect "volume_id of a subfolder of the scratch folder is the same" test "$(vol_fn "$pkg/package_common.sh" volume_id "$HOME")" = "$here_id"
expect_fail "volume_id: a path that does not exist is an error" vol_fn "$pkg/package_common.sh" volume_id "$scratch/nothing-here"
# The mutant of the unit: same_volume_id that always says yes. The checks above must fail with it.
/usr/bin/sed 's#^same_volume_id() {.*$#same_volume_id() { return 0; }\n_unused() {#' "$pkg/package_common.sh" >"$scratch/common-yes.sh"
expect "mutant: same_volume_id that always says yes is not a no for two volumes, so the checks above can fail" vol_fn "$scratch/common-yes.sh" same_volume_id 16777230 2936966665
vroot="$scratch/vroot"
/bin/rm -rf "$vroot"; /bin/mkdir -p "$vroot/Library" "$vroot/private/var/tmp"
/bin/ln -s /dev "$vroot$install_dir"
DESTDIR="$vroot" dev_install --app "$scratch/app1/$name.app" >"$scratch/v1.txt" 2>&1
status=$?
expect "install folder and scratch folder on two volumes: refused with status 2" test "$status" -eq 2
expect "... and the reason is the volumes" /usr/bin/grep -q "are not on one volume" "$scratch/v1.txt"
expect "... nothing was installed (the install folder is /dev: nothing in it but devices)" test ! -e "/dev/$name.app"
expect "... and the scratch folder is clean" test -z "$(/bin/ls -A "$vroot/private/var/tmp")"
# The mutant of the script: the guard lines taken out. The install then goes on to the rename into
# the install folder, which for /dev fails for want of a way to make files there (not a refusal
# for the volumes).
make_mutant dev_install.sh dev_install.novolume.sh -e '/^    same_volume_id "\$root_dev" "\$stage_dev" ||$/,/not on one volume/d'
DESTDIR="$vroot" "$pkg/dev_install.novolume.sh" --app "$scratch/app1/$name.app" >"$scratch/v2.txt" 2>&1
expect "mutant: without the guard dev_install.sh does not refuse for the volumes, so the check above can fail" test -z "$(/usr/bin/grep 'are not on one volume' "$scratch/v2.txt")"
expect "... and it never created anything in /dev" test ! -e "/dev/$name.app"
/bin/rm -rf "$vroot"

# 7. build_app.sh --nest-settings: the settings program inside the input method. It runs on a fake
# app of the channel (the make_app above: it has the input method keys and an ad-hoc signature) in a
# copy of the sources it needs (mac/settings, data/ui.*.json, data/punctuation.json, VERSION,
# Menu.swift), so the root of
# the script is the scratch folder. The settings program is compiled once (the build directory of
# these runs is shared; the mutants change no compiler flag, so they reuse it).
echo "== build_app.sh --nest-settings: the settings program inside the app"
/bin/mkdir -p "$scratch/mac/settings" "$scratch/mac/ime/App" "$scratch/data"
/usr/bin/ditto "$src_root/mac/settings/Sources" "$scratch/mac/settings/Sources"
/usr/bin/ditto "$src_root/mac/settings/Resources" "$scratch/mac/settings/Resources"
/bin/cp "$src_root/mac/settings/Info.plist.template" "$scratch/mac/settings/"
/bin/cp "$src_root/mac/settings/build_settings.sh" "$scratch/mac/settings/"
/bin/cp "$src_root"/data/ui.*.json "$src_root/data/punctuation.json" "$scratch/data/"
/bin/cp "$src_root/VERSION" "$scratch/VERSION"
/bin/cp "$src_root/mac/ime/App/Menu.swift" "$scratch/mac/ime/App/Menu.swift"
nest_build="$scratch/nb/build"
# The stage folders are under build-mac/ of the copy: build_app.sh refuses a stage folder inside
# its source tree anywhere else.
st="$scratch/build-mac"
settings_id="$bundle.settings"
settings_rel="Contents/Helpers/ZhiyiSettings.app"
# nest SCRIPT FOLDER [env...]: a fresh fake app in FOLDER, the script run on it with the build folder
# above. Sets nest_status, nest_app, nest_nested; the output is in FOLDER.txt. A marker made just
# before the run dates what it wrote.
nest() {
    local script=$1 folder=$2
    shift 2
    /bin/rm -rf "$folder" "$folder.txt"
    make_app "$folder" "${nest_bundle:-$bundle}" "$name" 0.1.0
    nest_app="$folder/$name.app"
    if [ -n "${nest_prep:-}" ]; then "$nest_prep" "$nest_app"; fi
    nest_nested="$nest_app/$settings_rel"
    : >"$scratch/nest.marker"
    /bin/sleep 1  # the times of the files written below are later than the marker's
    env ZHIYI_BUILD_DIR="$nest_build" "$@" "$pkg/$script" --nest-settings "$nest_app" >"$folder.txt" 2>&1
    nest_status=$?
}
plist_value() { /usr/bin/plutil -extract "$2" raw -o - "$1/Contents/Info.plist" 2>/dev/null; }
sig_id() { /usr/bin/codesign -dv "$1" 2>&1 | /usr/bin/sed -n 's/^Identifier=//p'; }
settings_exe_ok() { # nested app: arm64, MIN_MACOS, no absolute path of this machine
    local exe="$1/Contents/MacOS/ZhiyiSettings" needle
    [ "$(/usr/bin/lipo -archs "$exe" 2>/dev/null)" = arm64 ] || return 1
    [ "$(/usr/bin/vtool -show-build "$exe" 2>/dev/null | /usr/bin/awk '$1 == "minos" { print $2 }')" = "$(get MIN_MACOS)" ] || return 1
    for needle in "$scratch" "$src_root" /Users/ /private/tmp /var/folders; do
        ! LC_ALL=C /usr/bin/grep -a -F -q -- "$needle" "$exe" || return 1
    done
}
ime_keys() { /usr/bin/plutil -p "$1/Contents/Info.plist" | /usr/bin/grep -o -E '"(InputMethod[A-Za-z]*|tsInputMethod[A-Za-z]*|ComponentInputModeDict|TIS[A-Za-z]*|LSBackgroundOnly)"'; }
# Files written since the marker anywhere in the scratch folder except the stage folder (FOLDER) and
# the build folder (nb/): the HOME, TMPDIR and ZHIYI_HOME of this check are in the scratch folder too.
# Folders count as well, by their time: a folder where something was made and removed since the
# marker (swiftc's TemporaryDirectory.* in TMPDIR) is reported, empty or not. Not counted: the
# folders that get the stage's log (FOLDER.txt) and the marker, and nb itself.
stray_writes() { # stage folder
    /usr/bin/find "$scratch" -newer "$scratch/nest.marker" \( -type f -o -type l -o -type d \) \
        ! -path "$1" ! -path "$1/*" ! -path "$1.txt" ! -path "$(/usr/bin/dirname "$1")" \
        ! -path "$scratch" ! -path "$scratch/nb" ! -path "$scratch/nb/*" ! -path "$scratch/nest.marker" -print
}

nest build_app.sh "$st/ns"
expect "--nest-settings exits 0 ($(/usr/bin/tail -n 1 "$st/ns.txt"))" test "$nest_status" -eq 0
expect "the settings program is at $settings_rel" test -x "$nest_nested/Contents/MacOS/ZhiyiSettings"
expect "it is an application bundle (APPL)" test "$(plist_value "$nest_nested" CFBundlePackageType)" = APPL
expect "its bundle identifier is the input method's plus .settings ($settings_id)" test "$(plist_value "$nest_nested" CFBundleIdentifier)" = "$settings_id"
expect "its Info.plist names the control channel of product.env (ZhiyiControlChannel = dev)" test "$(plist_value "$nest_nested" ZhiyiControlChannel)" = dev
expect "its minimum system version is MIN_MACOS" test "$(plist_value "$nest_nested" LSMinimumSystemVersion)" = "$(get MIN_MACOS)"
expect "its executable is arm64, for MIN_MACOS, and holds no absolute path of this machine" settings_exe_ok "$nest_nested"
localized_name() { /usr/bin/plutil -extract "$3" raw -o - "$1/Contents/Resources/$2.lproj/InfoPlist.strings" 2>/dev/null; }
for key in CFBundleName CFBundleDisplayName; do # the menu bar reads the first, the Dock the second
    expect "its $key is localized: $(get DISPLAY_NAME_ZH)设置" test "$(localized_name "$nest_nested" zh-Hans $key)" = "$(get DISPLAY_NAME_ZH)设置"
    expect "its $key is localized: $(get DISPLAY_NAME_EN) Settings" test "$(localized_name "$nest_nested" en $key)" = "$(get DISPLAY_NAME_EN) Settings"
    expect "its $key is localized: $(get DISPLAY_NAME_ZH | /usr/bin/sed 's/开发/開發/')設定 (zh-Hant)" test "$(localized_name "$nest_nested" zh-Hant $key)" = "$(get DISPLAY_NAME_ZH | /usr/bin/sed 's/开发/開發/')設定"
done
expect "its strings are inside it (Contents/Resources/ui)" test -s "$nest_nested/Contents/Resources/ui/ui.zh-CN.json" -a -s "$nest_nested/Contents/Resources/ui/ui.mac.en-US.json"
expect "... the Traditional ones too (ui.zh-TW.json, ui.mac.zh-TW.json)" test -s "$nest_nested/Contents/Resources/ui/ui.zh-TW.json" -a -s "$nest_nested/Contents/Resources/ui/ui.mac.zh-TW.json"
expect "its punctuation table is the one of data/ (Contents/Resources/ui/punctuation.json)" /usr/bin/cmp -s "$scratch/data/punctuation.json" "$nest_nested/Contents/Resources/ui/punctuation.json"
expect "the signature identifier of the settings program is $settings_id" test "$(sig_id "$nest_nested")" = "$settings_id"
expect "the signature identifier of the app is still $bundle" test "$(sig_id "$nest_app")" = "$bundle"
expect "codesign --verify --deep --strict passes on the app" /usr/bin/codesign --verify --deep --strict "$nest_app"
expect "codesign --verify --strict passes on the settings program alone" /usr/bin/codesign --verify --strict "$nest_nested"
expect "the app's seal names the settings program as nested code" /usr/bin/grep -q -a "Helpers/ZhiyiSettings.app" "$nest_app/Contents/_CodeSignature/CodeResources"
expect "control: the fake input method has input method keys (the key check sees them)" test -n "$(ime_keys "$nest_app")"
expect "the settings program has no input method key (InputMethod*, tsInputMethod*, ComponentInputModeDict, TIS*, LSBackgroundOnly)" test -f "$nest_nested/Contents/Info.plist" -a -z "$(ime_keys "$nest_nested")"
expect "the settings program's identifier is not the input method's" test -n "$(plist_value "$nest_nested" CFBundleIdentifier)" -a "$(plist_value "$nest_nested" CFBundleIdentifier)" != "$(plist_value "$nest_app" CFBundleIdentifier)"
strays=$(stray_writes "$st/ns")
expect "nothing was written outside the stage folder and the build folder${strays:+ (written: $(printf '%s' "$strays" | /usr/bin/head -n 3 | /usr/bin/tr '\n' ' '))}" test "$nest_status" -eq 0 -a -z "$strays"
expect "the Swift module cache is inside the build folder (not the per-user cache)" test -d "$scratch/nb/build.modules"
expect "the menu looks for the same path (Menu.swift SettingsAppLocation.relativePath)" /usr/bin/grep -q -F "static let relativePath = \"$settings_rel\"" "$scratch/mac/ime/App/Menu.swift"
expect "the menu expects the same identifier suffix (.settings)" /usr/bin/grep -q -F 'static let identifierSuffix = ".settings"' "$scratch/mac/ime/App/Menu.swift"
# The deep verification covers the settings program: a byte changed inside it breaks the app's.
/bin/rm -rf "$scratch/tamper"; /bin/mkdir -p "$scratch/tamper"
/usr/bin/ditto "$nest_app" "$scratch/tamper/$name.app"
printf ' ' >>"$scratch/tamper/$name.app/$settings_rel/Contents/Resources/ui/ui.en-US.json"
expect_fail "control: a changed file inside the settings program fails the app's deep strict verification" /usr/bin/codesign --verify --deep --strict "$scratch/tamper/$name.app"
# Run again on the same app: idempotent.
env ZHIYI_BUILD_DIR="$nest_build" "$pkg/build_app.sh" --nest-settings "$nest_app" >"$scratch/ns2.txt" 2>&1
expect "--nest-settings again on the same app exits 0 and the app verifies" test $? -eq 0 -a -z "$(/usr/bin/codesign --verify --deep --strict "$nest_app" 2>&1)"
up_to_date() { /usr/bin/grep -q -F "the settings program is up to date in the build directory" "$1"; }
expect "... and the settings program was not compiled again (same sources: up to date)" up_to_date "$scratch/ns2.txt"
# What an earlier settings program left in the app is gone: the nested app is made afresh.
: >"$nest_nested/Contents/Resources/stale-from-check"
/bin/rm -rf "$st/nsk"; /usr/bin/ditto "$st/ns" "$st/nsk"
env ZHIYI_BUILD_DIR="$nest_build" "$pkg/build_app.sh" --nest-settings "$nest_app" >"$scratch/ns3.txt" 2>&1
expect "a file left in the old settings program is gone after --nest-settings again, and the app verifies" test $? -eq 0 -a ! -e "$nest_nested/Contents/Resources/stale-from-check" -a -z "$(/usr/bin/codesign --verify --deep --strict "$nest_app" 2>&1)"
make_mutant build_app.sh build_app.keepold.sh -e 's#^    rm -rf "\$nested"$#    :#'
env ZHIYI_BUILD_DIR="$nest_build" "$pkg/build_app.keepold.sh" --nest-settings "$st/nsk/$name.app" >"$scratch/nsk.txt" 2>&1
expect "mutant (the old nested app not removed): it exits 0 and the stale file is still there, so the check above can fail" test $? -eq 0 -a -e "$st/nsk/$name.app/$settings_rel/Contents/Resources/stale-from-check"
/bin/rm -rf "$st/nsk"

# Extended attributes: codesign refuses a bundle with Finder information ("detritus"), which a copy
# from a Finder-touched source brings along (cp keeps it). The script clears them (xattr -cr) first.
finder_info=0000000000000000000400000000000000000000000000000000000000000000
ui_source="$scratch/data/ui.en-US.json"
add_detritus() { /usr/bin/xattr -wx com.apple.FinderInfo "$finder_info" "$1/Contents/Info.plist"; }
finder_infos() { /usr/bin/xattr -r -l "$1" 2>/dev/null | /usr/bin/grep -c 'com.apple.FinderInfo'; }
/usr/bin/xattr -wx com.apple.FinderInfo "$finder_info" "$ui_source"
expect "control: the source string file has Finder information (cp copies it into the settings program)" test -n "$(/usr/bin/xattr -px com.apple.FinderInfo "$ui_source" 2>/dev/null)"
nest_prep=add_detritus nest build_app.sh "$st/nsx"
expect "Finder information on the app and on a copied source: --nest-settings exits 0, the app verifies, no Finder information is left" test "$nest_status" -eq 0 -a -z "$(/usr/bin/codesign --verify --deep --strict "$nest_app" 2>&1)" -a "$(finder_infos "$nest_app")" = 0
make_mutant build_app.sh build_app.xattr.sh -e 's#^    xattr -cr "\$app"$#    :#'
nest_prep=add_detritus nest build_app.xattr.sh "$st/nsxm"
expect "mutant (no xattr -cr): codesign refuses the detritus and the script fails, so the check above can fail" test "$nest_status" -ne 0 -a -n "$(/usr/bin/grep -i 'detritus' "$st/nsxm.txt")"
/usr/bin/xattr -c "$ui_source"

# SIGN_IDENTITY reaches every codesign call, inside out. A stand-in codesign first in PATH records
# the identity and the path of each signing call and signs ad-hoc (no keychain is used).
fake_bin="$scratch/fakebin"
/bin/mkdir -p "$fake_bin"
cat >"$fake_bin/codesign" <<'FAKE'
#!/bin/bash
# check_scripts.sh: records "<identity> <path>" of each signing call, then signs ad-hoc.
args=() sign=
while [ $# -gt 0 ]; do
    case $1 in --sign|-s) sign=$2; args+=(--sign -); shift 2; continue ;; esac
    args+=("$1"); shift
done
[ -z "$sign" ] || printf '%s %s\n' "$sign" "${args[${#args[@]}-1]}" >>"${ZHIYI_CHECK_CODESIGN_LOG:?}"
exec /usr/bin/codesign "${args[@]}"
FAKE
/bin/chmod +x "$fake_bin/codesign"
fake_identity="zhiyi-check-identity"
signed_as() { # log: the identities and the paths (relative to the stage folder), one line each
    /usr/bin/sed "s#$2/##" "$1" 2>/dev/null
}
/bin/rm -f "$scratch/sign.log"
nest build_app.sh "$st/nsi" PATH="$fake_bin:$PATH" SIGN_IDENTITY="$fake_identity" ZHIYI_CHECK_CODESIGN_LOG="$scratch/sign.log"
expect "SIGN_IDENTITY: --nest-settings exits 0 with the stand-in codesign" test "$nest_status" -eq 0
expect "SIGN_IDENTITY: the settings program, then the app, both with SIGN_IDENTITY ($(signed_as "$scratch/sign.log" "$st/nsi" | /usr/bin/tr '\n' ';'))" test "$(signed_as "$scratch/sign.log" "$st/nsi")" = "$fake_identity $name.app/$settings_rel
$fake_identity $name.app"
expect "SIGN_IDENTITY: the name of the identity is not printed" test -z "$(/usr/bin/grep -F "$fake_identity" "$st/nsi.txt")"
make_mutant build_app.sh build_app.adhocnested.sh -e 's#^        zy_sign "\$identity" "\$SETTINGS_ID" "\$nested"$#        zy_sign - "$SETTINGS_ID" "$nested"#'
/bin/rm -f "$scratch/sign.log"
nest build_app.adhocnested.sh "$st/nsim" PATH="$fake_bin:$PATH" SIGN_IDENTITY="$fake_identity" ZHIYI_CHECK_CODESIGN_LOG="$scratch/sign.log"
expect "mutant (the settings program signed ad-hoc whatever SIGN_IDENTITY says): it exits 0 and the log shows '-', so the check above can fail" test "$nest_status" -eq 0 -a "$(signed_as "$scratch/sign.log" "$st/nsim" | /usr/bin/head -n 1)" = "- $name.app/$settings_rel"
# The release channel: identifier and channel follow product.env.
rel_bundle=$(ZHIYI_CHANNEL=release "$pkg/product_env.sh" get BUNDLE_ID)
nest_bundle=$rel_bundle nest build_app.sh "$st/nsr" ZHIYI_CHANNEL=release
expect "release channel: exits 0" test "$nest_status" -eq 0
expect "release channel: ZhiyiControlChannel = release" test "$(plist_value "$nest_nested" ZhiyiControlChannel)" = release
expect "release channel: the identifier is $rel_bundle.settings" test "$(plist_value "$nest_nested" CFBundleIdentifier)" = "$rel_bundle.settings" -a "$(sig_id "$nest_nested")" = "$rel_bundle.settings"
# Refusals.
nest_bundle=$bundle.other nest build_app.sh "$st/nso"
expect "an app of another bundle identifier is refused" test "$nest_status" -ne 0 -a ! -e "$nest_nested"
/bin/cp "$pkg/product.env" "$pkg/product.env.orig"
/usr/bin/sed -i '' 's/^CHANNEL=dev$/CHANNEL=beta/' "$pkg/product.env"
/usr/bin/sed -i '' 's/^dev\./beta./' "$pkg/product.env"
nest build_app.sh "$st/nsb"
expect "a channel other than dev or release is refused (ZhiyiControlChannel has two values)" test "$nest_status" -ne 0 -a ! -e "$nest_nested"
/bin/cp "$pkg/product.env.orig" "$pkg/product.env"
expect_fail "--nest-settings on a folder that is not an app" env ZHIYI_BUILD_DIR="$nest_build" "$pkg/build_app.sh" --nest-settings "$scratch/nothing.app"
# A placeholder of the template that the script does not fill: refused before the app is touched.
template="$scratch/mac/settings/Info.plist.template"
/bin/cp "$template" "$template.orig"
/usr/bin/sed -i '' '1,/<dict>/s#<dict>#<dict><key>ZhiyiBogus</key><string>@BOGUS@</string>#' "$template"
expect "control: the test template has the unknown placeholder @BOGUS@" /usr/bin/grep -q -F '@BOGUS@' "$template"
nest build_app.sh "$st/nsp"
expect "a template placeholder the script does not fill (@BOGUS@) is refused, and nothing is put at $settings_rel" test "$nest_status" -ne 0 -a ! -e "$nest_nested"
make_mutant build_app.sh build_app.placeholder.sh -e '/^    case \$info in \*@\[A-Z\]\*@\*) die /d'
nest build_app.placeholder.sh "$st/nm9"
expect "mutant (unknown placeholders not refused): it exits 0 with @BOGUS@ in the settings program's Info.plist, so the check above can fail" test "$nest_status" -eq 0 -a "$(plist_value "$nest_nested" ZhiyiBogus)" = @BOGUS@
/bin/mv "$template.orig" "$template"
# make_pkg.sh keeps the nested app as it is: same identifiers after --resign, nothing relocatable.
"$pkg/make_pkg.sh" --app "$st/ns/$name.app" --out-dir "$scratch/nsout" --resign --version 3.0.0 >"$scratch/nsp.txt" 2>&1
expect "make_pkg.sh --resign packages the app with the settings program" test -f "$scratch/nsout/$name-v3.0.0.pkg"
/bin/rm -rf "$scratch/nsx"
/usr/sbin/pkgutil --expand-full "$scratch/nsout/$name-v3.0.0.pkg" "$scratch/nsx" >/dev/null 2>&1
nsx_app="$scratch/nsx/component.pkg/Payload/$name.app"
expect "in the package: the settings program keeps its identifier after --resign" test "$(sig_id "$nsx_app/$settings_rel")" = "$settings_id"
expect "in the package: the app verifies deep and strict" /usr/bin/codesign --verify --deep --strict "$nsx_app"
expect "in the package: nothing is relocatable (the settings program cannot be moved to another copy)" /usr/bin/grep -q '<relocate/>' "$scratch/nsx/component.pkg/PackageInfo"

noverify=(-e 's/^\( *\)verify_settings_app$/\1:/')
# The update address: UPDATE_BASE_URL of product.env reaches the settings program's Info.plist.
url_value() { /usr/bin/plutil -extract ZhiyiUpdateBaseURL raw -o - "$1/Contents/Info.plist" 2>/dev/null; }
url_there() { /usr/bin/plutil -extract ZhiyiUpdateBaseURL raw -o - "$1/Contents/Info.plist" >/dev/null 2>&1; }
/bin/cp "$pkg/product.env" "$pkg/product.env.orig"
with_key() { /bin/cp "$pkg/product.env.orig" "$pkg/product.env"; printf '%s\n' "$@" >>"$pkg/product.env"; }
nest build_app.sh "$st/nu0"
expect "UPDATE_BASE_URL not set: ZhiyiUpdateBaseURL is there and empty" test "$nest_status" -eq 0 -a "$(url_there "$nest_nested" && echo there)" = there -a -z "$(url_value "$nest_nested")"
upd=https://example.invalid/zhiyi/releases/download/
with_key "COMMON.UPDATE_BASE_URL=$upd"
nest build_app.sh "$st/nu1"
expect "UPDATE_BASE_URL set: it is the settings program's ZhiyiUpdateBaseURL" test "$nest_status" -eq 0 -a "$(url_value "$nest_nested")" = "$upd"
make_mutant build_app.sh build_app.nourl.sh -e '/^    plutil -replace ZhiyiUpdateBaseURL /d'
nest build_app.nourl.sh "$st/nu2"
expect "mutant (the address not written): the script's own verification refuses it" test "$nest_status" -ne 0 -a -n "$(/usr/bin/grep -F "ZhiyiUpdateBaseURL is '', not UPDATE_BASE_URL" "$st/nu2.txt")"
make_mutant build_app.sh build_app.nourl-nv.sh "${noverify[@]}" -e '/^    plutil -replace ZhiyiUpdateBaseURL /d'
nest build_app.nourl-nv.sh "$st/nu3"
expect "mutant (not written, own verification off): the check above fails" test "$nest_status" -eq 0 -a -z "$(url_value "$nest_nested")"
for bad_url in 'http://example.invalid/d/' 'https://example.invalid/d' 'https:///d/' 'https://exa mple.invalid/d/' \
    'https://example.invalid/d/?x=/' 'https://example.invalid/#/' 'https://user@example.invalid/' 'https://例え.invalid/'; do
    with_key "COMMON.UPDATE_BASE_URL=$bad_url"
    nest build_app.sh "$st/nu4"
    expect "UPDATE_BASE_URL '$bad_url' is refused, nothing is put into the app" test "$nest_status" -ne 0 -a ! -e "$nest_nested" -a -n "$(/usr/bin/grep -F 'UPDATE_BASE_URL in product.env must be' "$st/nu4.txt")"
done
# The program's own reading of the address and key (Core/PackTrust.swift releases(at:publicKey:)),
# compiled here: a value it refuses silently turns updates off, so none of those may be built in.
# The key is one made for this run (openssl; nothing of it is kept).
new_public_key() { # the base64 of X || Y of a new P-256 key
    /usr/bin/openssl ecparam -name prime256v1 -genkey -noout 2>/dev/null |
        /usr/bin/openssl ec -pubout -outform DER 2>/dev/null | /usr/bin/tail -c 64 | /usr/bin/base64
}
update_key=$(new_public_key)
/bin/mkdir -p "$scratch/url-probe"
printf '%s\n' 'import Foundation' 'let key = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ""' \
    'while let line = readLine(strippingNewline: true) {' \
    '    print(PackTrust.releases(at: line, publicKey: key) == nil ? "refused" : "taken")' '}' >"$scratch/url-probe/main.swift"
/usr/bin/xcrun --sdk macosx swiftc -module-cache-path "$scratch/url-probe/modules" -o "$scratch/url_probe" \
    "$scratch/mac/settings/Sources/Core/PackTrust.swift" "$scratch/url-probe/main.swift" >"$scratch/url-probe/log" 2>&1
expect "the settings program's reading of the address compiles for this check ($(/usr/bin/head -n 1 "$scratch/url-probe/log"))" test -x "$scratch/url_probe"
app_says() { printf '%s\n' "$1" | "$scratch/url_probe" "${2-$update_key}"; }
for bad_url in 'https://example.invalid:abc/d/' 'https://[::1/d/' 'https://exa[mple.invalid/' 'https://exa\mple.invalid/' \
    'https://exa|mple.invalid/' 'https://exa<mple.invalid/' 'https://exa%mple.invalid/' 'https://%zz/d/' 'https://host]/' \
    'https://a:1:2/' 'https://xn--a/d/' 'https://a.XN--a/d/'; do
    with_key "COMMON.UPDATE_BASE_URL=$bad_url"
    nest build_app.sh "$st/nu7"
    expect "UPDATE_BASE_URL '$bad_url', which the settings program refuses, is refused by the build" \
        test "$(app_says "$bad_url")" = refused -a "$nest_status" -ne 0 -a ! -e "$nest_nested" -a -n "$(/usr/bin/grep -F 'UPDATE_BASE_URL in product.env must be' "$st/nu7.txt")"
done
for good_url in 'https://example.invalid:8443/a%20b/v1.0_x~+-/' 'https://127.0.0.1/' 'https://Sub-1.example.invalid./d//e/'; do
    with_key "COMMON.UPDATE_BASE_URL=$good_url"
    nest build_app.sh "$st/nu8"
    expect "UPDATE_BASE_URL '$good_url' is built in, and the settings program takes it" \
        test "$(app_says "$good_url")" = taken -a "$nest_status" -eq 0 -a "$(url_value "$nest_nested")" = "$good_url"
done
with_key "release.UPDATE_BASE_URL=$upd"
nest build_app.sh "$st/nu5"
expect "a release.UPDATE_BASE_URL is not the dev channel's" test "$nest_status" -eq 0 -a -z "$(url_value "$nest_nested")"
nest_bundle=$rel_bundle nest build_app.sh "$st/nu6" ZHIYI_CHANNEL=release
expect "... and is the release channel's" test "$nest_status" -eq 0 -a "$(url_value "$nest_nested")" = "$upd"
/bin/cp "$pkg/product.env.orig" "$pkg/product.env"
# mac/settings/build_settings.sh refuses what the packaging refuses, before it builds anything (a
# stand-in xcrun stops a run that gets past the rules, so nothing is compiled here).
/bin/mkdir -p "$scratch/no-xcrun"
printf '#!/bin/sh\nexit 7\n' >"$scratch/no-xcrun/xcrun"
/bin/chmod 755 "$scratch/no-xcrun/xcrun"
settings_build() { # script: sets bs_status, the output in bs.txt
    /bin/rm -rf "$scratch/bs-out"
    PATH="$scratch/no-xcrun:$PATH" /bin/sh "$scratch/mac/settings/$1" --no-selftest "$scratch/bs-out" >"$scratch/bs.txt" 2>&1
    bs_status=$?
}
settings_refuses() { # the rule's first words
    test "$bs_status" -ne 0 -a ! -e "$scratch/bs-out" -a -n "$(/usr/bin/grep -F "$1" "$scratch/bs.txt")"
}
past_rules() { test -n "$(/usr/bin/grep -F 'build directory:' "$scratch/bs.txt")"; }
for bad_url in 'http://example.invalid/d/' 'https://example.invalid/d' 'https:///d/' 'https://exa mple.invalid/d/' \
    'https://example.invalid/d/?x=/' 'https://example.invalid/#/' 'https://user@example.invalid/' 'https://例え.invalid/' \
    'https://example.invalid:abc/d/' 'https://[::1/d/' 'https://exa[mple.invalid/' 'https://exa\mple.invalid/' \
    'https://exa|mple.invalid/' 'https://exa<mple.invalid/' 'https://exa%mple.invalid/' 'https://%zz/d/' 'https://host]/' \
    'https://a:1:2/' 'https://xn--a/d/' 'https://a.XN--a/d/'; do
    with_key "COMMON.UPDATE_BASE_URL=$bad_url"
    settings_build build_settings.sh
    expect "build_settings.sh refuses UPDATE_BASE_URL '$bad_url' as the packaging does" settings_refuses 'UPDATE_BASE_URL in product.env must be'
done
for good_url in "$upd" 'https://example.invalid:8443/a%20b/v1.0_x~+-/' 'https://127.0.0.1/'; do
    with_key "COMMON.UPDATE_BASE_URL=$good_url"
    settings_build build_settings.sh
    expect "build_settings.sh takes UPDATE_BASE_URL '$good_url'" past_rules
done
/usr/bin/sed '/product_env\.sh" check UPDATE_BASE_URL /d' "$scratch/mac/settings/build_settings.sh" >"$scratch/mac/settings/build_settings.norule.sh"
with_key "COMMON.UPDATE_BASE_URL=http://example.invalid/d/"
settings_build build_settings.norule.sh
expect "mutant (build_settings.sh not asking about the address): it goes on, so the refusals above can fail" past_rules

# The public key of the updates: from product.env into the app, a usable one of its own or none.
packs_key=$(/usr/bin/sed -n 's/.*static let builtinPublicKey = "\([^"]*\)".*/\1/p' "$scratch/mac/settings/Sources/Core/PackTrust.swift")
off_curve="$(printf 'A%.0s' $(/usr/bin/jot 86))=="
key_value() { /usr/bin/plutil -extract ZhiyiUpdatePublicKey raw -o - "$1/Contents/Info.plist" 2>/dev/null; }
key_there() { /usr/bin/plutil -extract ZhiyiUpdatePublicKey raw -o - "$1/Contents/Info.plist" >/dev/null 2>&1; }
expect "control: the packs' public key is found in the program's source" test -n "$packs_key"
/bin/cp "$pkg/product.env.orig" "$pkg/product.env"
nest build_app.sh "$st/nk0"
expect "UPDATE_PUBLIC_KEY not set: ZhiyiUpdatePublicKey is there and empty" test "$nest_status" -eq 0 -a "$(key_there "$nest_nested" && echo there)" = there -a -z "$(key_value "$nest_nested")"
with_key "COMMON.UPDATE_BASE_URL=$upd" "COMMON.UPDATE_PUBLIC_KEY=$update_key"
nest build_app.sh "$st/nk1"
expect "UPDATE_PUBLIC_KEY set: it is the settings program's ZhiyiUpdatePublicKey, and the program takes it" \
    test "$nest_status" -eq 0 -a "$(key_value "$nest_nested")" = "$update_key" -a "$(app_says "$upd")" = taken
expect "... and the build says where the updates come from" /usr/bin/grep -q -F "updates $upd," "$st/nk1.txt"
make_mutant build_app.sh build_app.nokey.sh -e '/^    plutil -replace ZhiyiUpdatePublicKey /d'
nest build_app.nokey.sh "$st/nk2"
expect "mutant (the key not written): the script's own verification refuses it" test "$nest_status" -ne 0 -a -n "$(/usr/bin/grep -F "ZhiyiUpdatePublicKey is '', not UPDATE_PUBLIC_KEY" "$st/nk2.txt")"
for what in 'not a key' "$off_curve" "$packs_key" "${update_key%==}" "$update_key "; do
    with_key "COMMON.UPDATE_PUBLIC_KEY=$what"
    nest build_app.sh "$st/nk3"
    expect "UPDATE_PUBLIC_KEY '${what:0:12}...' (${#what} characters) is refused, nothing is put into the app" \
        test "$nest_status" -ne 0 -a ! -e "$nest_nested" -a -n "$(/usr/bin/grep -F 'UPDATE_PUBLIC_KEY in product.env must be' "$st/nk3.txt")"
    settings_build build_settings.sh
    expect "... and by build_settings.sh" settings_refuses 'UPDATE_PUBLIC_KEY in product.env must be'
done
for what in 'not a key' "$off_curve" "$packs_key" ""; do
    expect "the settings program itself has no updates with the key '${what:0:12}...'" test "$(app_says "$upd" "$what")" = refused
done
with_key "COMMON.UPDATE_PUBLIC_KEY=$update_key"
settings_build build_settings.sh
expect "build_settings.sh takes a key of the updates" past_rules
# make_pkg.sh: the address in the app is the one product.env has now. nu1 was built with $upd, ns
# without one.
url_pkg() { # make_pkg script, app folder: sets url_status
    /bin/rm -rf "$scratch/urlout"
    "$pkg/$1" --app "$2/$name.app" --out-dir "$scratch/urlout" --version 3.0.0 >"$scratch/urlp.txt" 2>&1
    url_status=$?
}
url_refused() { # address in the app, address in product.env
    test "$url_status" -ne 0 -a ! -e "$scratch/urlout/$name-v3.0.0.pkg" -a -n "$(/usr/bin/grep -F "ZhiyiUpdateBaseURL is '$1' but UPDATE_BASE_URL of product.env (dev channel) is '$2'" "$scratch/urlp.txt")"
}
url_pkg make_pkg.sh "$st/nu1"
expect "make_pkg.sh refuses an app with an update address that product.env does not have" url_refused "$upd" ""
with_key "COMMON.UPDATE_BASE_URL=$upd"
url_pkg make_pkg.sh "$st/ns"
expect "... and one built without the address product.env has" url_refused "" "$upd"
url_pkg make_pkg.sh "$st/nu1"
expect "... and packages the app whose address is that of product.env" test "$url_status" -eq 0 -a -f "$scratch/urlout/$name-v3.0.0.pkg"
make_mutant make_pkg.sh make_pkg.nourl.sh -e '/^    \[ "\$app_url" = "\$UPDATE_BASE_URL" \] ||$/,+1s/.*/    :/'
url_pkg make_pkg.nourl.sh "$st/ns"
expect "mutant (the address not compared): a package is made, so the refusals above can fail" test "$url_status" -eq 0
# The key as the address: nk1 was built with both.
with_key "COMMON.UPDATE_BASE_URL=$upd" "COMMON.UPDATE_PUBLIC_KEY=$update_key"
url_pkg make_pkg.sh "$st/nk1"
expect "make_pkg.sh packages an app whose address and key are those of product.env" test "$url_status" -eq 0 -a -f "$scratch/urlout/$name-v3.0.0.pkg"
with_key "COMMON.UPDATE_BASE_URL=$upd" "COMMON.UPDATE_PUBLIC_KEY=$(new_public_key)"
url_pkg make_pkg.sh "$st/nk1"
expect "... and refuses an app with another key" test "$url_status" -ne 0 -a ! -e "$scratch/urlout/$name-v3.0.0.pkg" -a -n "$(/usr/bin/grep -F "ZhiyiUpdatePublicKey is '$update_key' but UPDATE_PUBLIC_KEY" "$scratch/urlp.txt")"
make_mutant make_pkg.sh make_pkg.nokey.sh -e '/^    \[ "\$app_key" = "\$UPDATE_PUBLIC_KEY" \] ||$/,+1s/.*/    :/'
url_pkg make_pkg.nokey.sh "$st/nk1"
expect "mutant (the key not compared): a package is made, so the refusal above can fail" test "$url_status" -eq 0
/bin/cp "$pkg/product.env.orig" "$pkg/product.env"
/bin/rm -rf "$scratch/urlout" "$pkg/make_pkg.nourl.sh" "$pkg/make_pkg.nokey.sh" "$scratch/mac/settings/build_settings.norule.sh"

# Debug symbols: a dSYM next to the app, when the folder is there (the full build makes it).
uuid_of() { /usr/bin/dwarfdump --uuid "$1" 2>/dev/null | /usr/bin/awk '$1 == "UUID:" { print $2 }'; }
oso_of() { /usr/bin/nm -ap "$1" 2>/dev/null | /usr/bin/grep -c ' OSO '; }
dsym_prep() { /bin/mkdir -p "$(/usr/bin/dirname "$1")/dSYMs"; }
nest_prep=dsym_prep nest build_app.sh "$st/nd1"
nd_exe="$nest_nested/Contents/MacOS/ZhiyiSettings"
nd_dsym="$st/nd1/dSYMs/ZhiyiSettings.dSYM"
expect "dSYMs: ZhiyiSettings.dSYM is next to the app, outside it, with the UUID of the program in it" test "$nest_status" -eq 0 -a -n "$(uuid_of "$nd_exe")" -a "$(uuid_of "$nd_exe")" = "$(uuid_of "$nd_dsym")" -a -z "$(/usr/bin/find "$nest_app" -name '*.dSYM')"
expect "dSYMs: it has line information of the Swift sources" test "$(/usr/bin/dwarfdump --debug-info "$nd_dsym" 2>/dev/null | /usr/bin/grep -c -F '.swift")')" -gt 0
expect "dSYMs: the program in the app has no debug map (no OSO entries)" test "$(oso_of "$nd_exe")" = 0
expect "control: the program the compiler linked does have one" test "$(oso_of "$scratch/nb/build.settings/ZhiyiSettings")" -gt 0
expect "... nothing was written into the app's folder but the app and dSYMs" test "$(LC_ALL=C /bin/ls "$st/nd1" | /usr/bin/tr '\n' ' ')" = "$name.app dSYMs "

# No "/Users/" in the settings program, whatever it is for.
leak_file=$(/bin/ls "$scratch"/mac/settings/Sources/Core/*.swift | /usr/bin/head -n 1)
/bin/cp "$leak_file" "$leak_file.orig"
printf '\nlet zyCheckLeakedPath = "/Users/somebody/zhiyi-check/path"\n' >>"$leak_file"
nest build_app.sh "$st/nl1"
expect "a settings program that names a folder under /Users/ is refused" test "$nest_status" -ne 0 -a -n "$(/usr/bin/grep -F "ZhiyiSettings contains '/Users/'" "$st/nl1.txt")"
make_mutant build_app.sh build_app.anyusers.sh -e 's#^\(    for needle in "\$root" "\$build" "\$stage" "\$HOME"\) /Users/ #\1 #'
nest build_app.anyusers.sh "$st/nl2"
expect "mutant (/Users/ not looked for): that program passes, so the refusal above can fail" test "$nest_status" -eq 0
/bin/mv "$leak_file.orig" "$leak_file"
/bin/rm -f "$pkg"/build_app.nourl*.sh "$pkg/build_app.anyusers.sh"

# The mutants: copies of build_app.sh with a defense taken out. Each must make a check above fail.
# Those that would be stopped by the script's own verification are also tried with that step taken
# out (the second sed argument), so that the checks of this file are shown to catch them on their own.
noverify=(-e 's/^\( *\)verify_settings_app$/\1:/')
make_mutant build_app.sh build_app.outer-first.sh \
    -e 's#^        zy_sign "\$identity" "\$SETTINGS_ID" "\$nested"$#        :#' \
    -e 's#^    zy_sign "\$identity" "\$BUNDLE_ID" "\$app" "\$app" app$#    zy_sign "$identity" "$BUNDLE_ID" "$app" "$app" app; zy_sign "$identity" "$SETTINGS_ID" "$nested"#'
nest build_app.outer-first.sh "$st/nm1"
expect "mutant (outer app signed before the settings program): the script fails" test "$nest_status" -ne 0
make_mutant build_app.sh build_app.outer-first-nv.sh "${noverify[@]}" \
    -e 's#^        zy_sign "\$identity" "\$SETTINGS_ID" "\$nested"$#        :#' \
    -e 's#^    zy_sign "\$identity" "\$BUNDLE_ID" "\$app" "\$app" app$#    zy_sign "$identity" "$BUNDLE_ID" "$app" "$app" app; zy_sign "$identity" "$SETTINGS_ID" "$nested"#'
nest build_app.outer-first-nv.sh "$st/nm1v"
expect "mutant (signed outside in, own verification off): it exits 0, so only the check below can catch it" test "$nest_status" -eq 0
expect "mutant (signed outside in): the deep strict verification of the app fails, so the check above can fail" bash -c '! /usr/bin/codesign --verify --deep --strict "$1" 2>/dev/null' _ "$nest_app"
# (The template of mac/settings may carry the key itself, @CHANNEL@: the mutant empties that too.)
nochannel=(-e '/plutil -replace ZhiyiControlChannel/d' -e 's/@CHANNEL@|\$CHANNEL|/@CHANNEL@||/')
make_mutant build_app.sh build_app.nochannel.sh "${nochannel[@]}"
nest build_app.nochannel.sh "$st/nm2"
expect "mutant (no ZhiyiControlChannel): the script fails" test "$nest_status" -ne 0
make_mutant build_app.sh build_app.nochannel-nv.sh "${noverify[@]}" "${nochannel[@]}"
nest build_app.nochannel-nv.sh "$st/nm2v"
expect "mutant (no ZhiyiControlChannel, own verification off): the channel check above fails" test "$nest_status" -eq 0 -a "$(plist_value "$nest_nested" ZhiyiControlChannel)" != dev
devchannel=(-e 's/plutil -replace ZhiyiControlChannel -string "\$CHANNEL"/plutil -replace ZhiyiControlChannel -string dev/' -e 's/@CHANNEL@|\$CHANNEL|/@CHANNEL@|dev|/')
make_mutant build_app.sh build_app.devchannel-nv.sh "${noverify[@]}" "${devchannel[@]}"
nest_bundle=$rel_bundle nest build_app.devchannel-nv.sh "$st/nm2d" ZHIYI_CHANNEL=release
expect "mutant (channel written as dev whatever product.env says, own verification off): the release check above fails" test "$nest_status" -eq 0 -a "$(plist_value "$nest_nested" ZhiyiControlChannel)" = dev
make_mutant build_app.sh build_app.devchannel.sh "${devchannel[@]}"
nest_bundle=$rel_bundle nest build_app.devchannel.sh "$st/nm2e" ZHIYI_CHANNEL=release
expect "mutant (channel written as dev): the script's own verification refuses it in the release channel" test "$nest_status" -ne 0
make_mutant build_app.sh build_app.sameid-nv.sh "${noverify[@]}" -e 's#^SETTINGS_ID="\$BUNDLE_ID.settings"$#SETTINGS_ID="$BUNDLE_ID"#'
nest build_app.sameid-nv.sh "$st/nm3v"
expect "mutant (the settings program gets the input method's identifier): the identifier checks above fail" test "$nest_status" -eq 0 -a "$(plist_value "$nest_nested" CFBundleIdentifier)" = "$bundle" -a "$(sig_id "$nest_nested")" = "$bundle"
make_mutant build_app.sh build_app.sameid.sh -e 's#^SETTINGS_ID="\$BUNDLE_ID.settings"$#SETTINGS_ID="$BUNDLE_ID"#'
nest build_app.sameid.sh "$st/nm3"
expect "mutant (the input method's identifier): the script's own verification refuses it too" test "$nest_status" -ne 0
make_mutant build_app.sh build_app.imekeys-nv.sh "${noverify[@]}" \
    -e 's#^\(    plutil -replace ZhiyiControlChannel .*\)$#\1; plutil -replace InputMethodConnectionName -string x_Connection "$nested/Contents/Info.plist"#'
nest build_app.imekeys-nv.sh "$st/nm4v"
expect "mutant (an input method key in the settings program): the key check above fails" test "$nest_status" -eq 0 -a -n "$(ime_keys "$nest_nested")"
make_mutant build_app.sh build_app.imekeys.sh \
    -e 's#^\(    plutil -replace ZhiyiControlChannel .*\)$#\1; plutil -replace InputMethodConnectionName -string x_Connection "$nested/Contents/Info.plist"#'
nest build_app.imekeys.sh "$st/nm4"
expect "mutant (an input method key): the script's own verification refuses it too" test "$nest_status" -ne 0
make_mutant build_app.sh build_app.stray.sh -e 's#^\(    printf .APPL????. >"\$nested/Contents/PkgInfo"\)$#\1; : >"$HOME/stray-from-build"#'
nest build_app.stray.sh "$st/nm5"
expect "mutant (a file written into HOME): the check for writes outside the stage and build folders finds it" test -n "$(stray_writes "$st/nm5")"
/bin/rm -f "$HOME/stray-from-build"
make_mutant build_app.sh build_app.resources.sh -e 's#^SETTINGS_REL="Contents/Helpers/\$SETTINGS_NAME.app"$#SETTINGS_REL="Contents/Resources/$SETTINGS_NAME.app"#'
nest build_app.resources.sh "$st/nm6"
expect "mutant (placed in Contents/Resources): the script's agreement check with Menu.swift refuses it, and nothing is at $settings_rel" test "$nest_status" -ne 0 -a ! -e "$nest_nested"
# These two change the compiler flags (the settings program is compiled again): last.
make_mutant build_app.sh build_app.minos-nv.sh "${noverify[@]}" -e 's#--target "\$target"#--target arm64-apple-macos15.0#g'
nest build_app.minos-nv.sh "$st/nm7v"
expect "mutant (settings program built for macOS 15, own verification off): the executable check above fails" test "$nest_status" -eq 0 -a -x "$nest_nested/Contents/MacOS/ZhiyiSettings" -a "$(settings_exe_ok "$nest_nested" && echo passes)" != passes
make_mutant build_app.sh build_app.minos.sh -e 's#--target "\$target"#--target arm64-apple-macos15.0#g'
nest build_app.minos.sh "$st/nm7"
expect "mutant (built for macOS 15): the script's own verification refuses it too" test "$nest_status" -ne 0
# The program is compiled with line tables: its debug map names the object files, so it is stripped.
nostrip=(-e '/^    strip_debug_map "\$nested\/Contents\/MacOS\/\$SETTINGS_NAME"$/d')
make_mutant build_app.sh build_app.debug-nv.sh "${noverify[@]}" "${nostrip[@]}"
nest build_app.debug-nv.sh "$st/nm8v"
expect "mutant (settings program not stripped, own verification off): its executable names build paths, so the check above fails" test "$nest_status" -eq 0 -a -x "$nest_nested/Contents/MacOS/ZhiyiSettings" -a "$(settings_exe_ok "$nest_nested" && echo passes)" != passes
make_mutant build_app.sh build_app.debug.sh "${nostrip[@]}"
nest build_app.debug.sh "$st/nm8"
expect "mutant (not stripped): the script's own verification refuses it too" test "$nest_status" -ne 0 -a -n "$(/usr/bin/grep -F "ZhiyiSettings contains '" "$st/nm8.txt")"
# The cache of the settings program follows its sources: a changed file is compiled again (last:
# each of these compiles). The executable of the cache is newer than the marker of a run only if
# that run compiled it.
settings_cache_exe="$scratch/nb/build.settings/ZhiyiSettings"
compiled() { [ -n "$(/usr/bin/find "$settings_cache_exe" -newer "$scratch/nest.marker" 2>/dev/null)" ] && ! up_to_date "$1.txt"; }
nest build_app.sh "$st/nsc1"
nest build_app.sh "$st/nsc2"
nested_ok() { [ "$nest_status" -eq 0 ] && [ -x "$nest_nested/Contents/MacOS/ZhiyiSettings" ]; }
expect "cache: unchanged sources are not compiled again (up to date, the cache's executable is not new)" bash -c '[ "$1" = yes ] && /usr/bin/grep -q -F "is up to date in the build directory" "$2" && [ -z "$(/usr/bin/find "$3" -newer "$4")" ]' _ "$(nested_ok && echo yes)" "$st/nsc2.txt" "$settings_cache_exe" "$scratch/nest.marker"
core_file=$(/bin/ls "$scratch"/mac/settings/Sources/Core/*.swift | /usr/bin/head -n 1)
printf '\n// changed by check_scripts.sh (cache test)\n' >>"$core_file"
nest build_app.sh "$st/nsc3"
expect "cache: a changed settings source is compiled again (not up to date, the cache's executable is new)" bash -c '[ "$1" = yes ]' _ "$(nested_ok && compiled "$st/nsc3" && echo yes)"
make_mutant build_app.sh build_app.stamp.sh -e 's#shasum -a 256 <"\$file"; done#echo; done#'
nest build_app.stamp.sh "$st/nm10a"
printf '// changed again\n' >>"$core_file"
nest build_app.stamp.sh "$st/nm10b"
expect "mutant (the stamp ignores what the sources say): after a change it is 'up to date', so the check above can fail" bash -c '[ "$1" = yes ]' _ "$(nested_ok && up_to_date "$st/nm10b.txt" && ! compiled "$st/nm10b" && echo yes)"
# The settings program compiled with the caller's TMPDIR (swiftc makes and removes its temporary
# files there): the write check sees the folder written. A source change makes it compile.
make_mutant build_app.sh build_app.swifttmp.sh -e 's#^        TMPDIR="\$swift_tmp" "\${words\[@\]}" -gline#        "${words[@]}" -gline#'
printf '// changed for the TMPDIR mutant\n' >>"$core_file"
nest build_app.swifttmp.sh "$st/nm11"
nm11_strays=$(stray_writes "$st/nm11")
expect "mutant (the settings program compiled with the caller's TMPDIR): it compiled, and the write check finds TMPDIR written${nm11_strays:+ ($(printf '%s' "$nm11_strays" | /usr/bin/head -n 2 | /usr/bin/tr '\n' ' '))}" bash -c '[ "$1" = yes ] && [ -n "$2" ]' _ "$(nested_ok && compiled "$st/nm11" && echo yes)" "$nm11_strays"
# The stamp covers the flags (the command line build_settings.sh prints) and the SDK (its version and
# build): a change of either compiles again. ZHIYI_SWIFT_WERROR=0 drops -warnings-as-errors; a
# stand-in xcrun first in PATH reports another SDK build (everything else goes to the real one).
fake_sdk_bin="$scratch/fakesdk"
/bin/mkdir -p "$fake_sdk_bin"
cat >"$fake_sdk_bin/xcrun" <<'FAKE'
#!/bin/bash
# check_scripts.sh: another SDK build version; all else is the real xcrun.
for arg in "$@"; do [ "$arg" = --show-sdk-build-version ] && { echo 99Z999-check; exit 0; }; done
exec /usr/bin/xcrun "$@"
FAKE
/bin/chmod +x "$fake_sdk_bin/xcrun"
nest build_app.sh "$st/nsf1"
nest build_app.sh "$st/nsf2" ZHIYI_SWIFT_WERROR=0
expect "cache: other compiler flags (ZHIYI_SWIFT_WERROR=0) compile again" bash -c '[ "$1" = yes ]' _ "$(nested_ok && compiled "$st/nsf2" && echo yes)"
make_mutant build_app.sh build_app.noflags.sh -e 's#^    stamp=\$({ printf .%s.n. "\$command"$#    stamp=$({ :#'
nest build_app.noflags.sh "$st/nm12a"
nest build_app.noflags.sh "$st/nm12b" ZHIYI_SWIFT_WERROR=0
expect "mutant (the command line not in the stamp): other flags are 'up to date', so the check above can fail" bash -c '[ "$1" = yes ]' _ "$(nested_ok && up_to_date "$st/nm12b.txt" && ! compiled "$st/nm12b" && echo yes)"
nest build_app.sh "$st/nsf3"
nest build_app.sh "$st/nsf4" PATH="$fake_sdk_bin:$PATH"
expect "cache: another SDK build compiles again" bash -c '[ "$1" = yes ]' _ "$(nested_ok && compiled "$st/nsf4" && echo yes)"
make_mutant build_app.sh build_app.nosdk.sh -e '/^ *printf .sdk %s %s/d'
nest build_app.nosdk.sh "$st/nm13a"
nest build_app.nosdk.sh "$st/nm13b" PATH="$fake_sdk_bin:$PATH"
expect "mutant (the SDK not in the stamp): another SDK build is 'up to date', so the check above can fail" bash -c '[ "$1" = yes ]' _ "$(nested_ok && up_to_date "$st/nm13b.txt" && ! compiled "$st/nm13b" && echo yes)"
/bin/rm -rf "$fake_sdk_bin"
/bin/rm -f "$pkg"/build_app.*.sh

# 8. build_app.sh --embed-laya: step 3b (the Laya model) on fake apps. The executables are small C
# programs (with or without the engine's dlopen name "@rpath/libonnxruntime.dylib", the rpath, a
# link to the dylib); ONNX Runtime is a fake dylib that exports OrtGetApiBase; the model files are
# a few bytes. Nothing here loads a model: what the real model and dylib do is shown by the full
# build (README, "Laya 模型（可选）").
echo "== build_app.sh --embed-laya: the Laya model in the app (fake files)"
lf="$scratch/laya-fake"
/bin/mkdir -p "$lf"
min_macos=$(get MIN_MACOS)
data_subdir=$(get DATA_SUBDIR)
ort_rpath="@executable_path/../Frameworks"
printf 'const void *OrtGetApiBase(void) { return 0; }\n' >"$lf/ort.c"
printf 'int ort_something_else(void) { return 0; }\n' >"$lf/other.c"
printf '#include <stdio.h>\nint main(int c, char **v) { (void)v; if (c > 5) puts("@rpath/libonnxruntime.dylib"); return 0; }\n' >"$lf/laya.c"
printf 'int main(void) { return 0; }\n' >"$lf/plain.c"
printf '#include <stdio.h>\nconst void *OrtGetApiBase(void);\nint main(int c, char **v) { (void)v; if (c > 5) { puts("@rpath/libonnxruntime.dylib"); return OrtGetApiBase() != 0; } return 0; }\n' >"$lf/linked.c"
# fake_ort DIR SUBDIR CFLAGS...: a fake ONNX Runtime tree (dylib at SUBDIR, LICENSE, ThirdPartyNotices.txt).
fake_ort() {
    local dir=$1 sub=$2 source=$3
    shift 3
    /bin/mkdir -p "$dir/$sub"
    /usr/bin/cc -dynamiclib -install_name @rpath/libonnxruntime.dylib "$@" -o "$dir/$sub/libonnxruntime.dylib" "$lf/$source" 2>>"$lf/cc.txt"
    printf 'MIT License (fake, check_scripts.sh)\n' >"$dir/LICENSE"
    printf 'Third party notices (fake, check_scripts.sh)\n' >"$dir/ThirdPartyNotices.txt"
}
nuget=runtimes/osx-arm64/native
fake_ort "$lf/ort" "$nuget" ort.c -arch arm64 -mmacosx-version-min="$min_macos"
fake_ort "$lf/ort-lib" lib ort.c -arch arm64 -mmacosx-version-min="$min_macos"
fake_ort "$lf/ort-fat" "$nuget" ort.c -arch arm64 -arch x86_64 -mmacosx-version-min="$min_macos"
fake_ort "$lf/ort-x86" "$nuget" ort.c -arch x86_64 -mmacosx-version-min="$min_macos"
fake_ort "$lf/ort-nosym" "$nuget" other.c -arch arm64 -mmacosx-version-min="$min_macos"
fake_ort "$lf/ort-new" "$nuget" ort.c -arch arm64 -mmacosx-version-min=26.0
/bin/mkdir -p "$lf/ort-text/$nuget"; printf 'not a library\n' >"$lf/ort-text/$nuget/libonnxruntime.dylib"
/usr/bin/ditto "$lf/ort" "$lf/ort-nolicence"; /bin/rm -f "$lf/ort-nolicence/ThirdPartyNotices.txt"
# fake_exe NAME SOURCE LDFLAGS...: an arm64 executable for MIN_MACOS.
fake_exe() {
    local out=$1 source=$2
    shift 2
    /usr/bin/cc -arch arm64 -mmacosx-version-min="$min_macos" -o "$lf/$out" "$lf/$source" "$@" 2>>"$lf/cc.txt"
}
fake_exe exe-laya laya.c -Wl,-rpath,"$ort_rpath"
fake_exe exe-plain plain.c
fake_exe exe-norpath laya.c
fake_exe exe-extra laya.c -Wl,-rpath,"$ort_rpath" -Wl,-rpath,/opt/zhiyi-check-extra
fake_exe exe-plain-rpath plain.c -Wl,-rpath,"$ort_rpath"
fake_exe exe-linked linked.c -Wl,-rpath,"$ort_rpath" -L"$lf/ort/$nuget" -lonnxruntime
expect "the fake dylibs and executables compile$( [ -s "$lf/cc.txt" ] && printf ' (%s)' "$(/usr/bin/head -n 2 "$lf/cc.txt" | /usr/bin/tr '\n' ' ')")" \
    bash -c 'for f in "$@"; do [ -s "$f" ] || exit 1; done' _ "$lf"/exe-* "$lf"/ort*/"$nuget"/libonnxruntime.dylib "$lf/ort-lib/lib/libonnxruntime.dylib"
expect "control: the fake universal dylib has two architectures, the x86_64 one no arm64" test "$(/usr/bin/lipo -archs "$lf/ort-fat/$nuget/libonnxruntime.dylib" | /usr/bin/tr ' ' '\n' | /usr/bin/sort | /usr/bin/tr '\n' ' ')" = "arm64 x86_64 " -a "$(/usr/bin/lipo -archs "$lf/ort-x86/$nuget/libonnxruntime.dylib")" = x86_64
expect "control: the linked executable does link libonnxruntime" bash -c '/usr/bin/otool -L "$1" | /usr/bin/grep -q onnxruntime' _ "$lf/exe-linked"
# The model: four small files with different bytes, and an n-gram.
model="$lf/model"
/bin/mkdir -p "$model"
for f in laya.feather.onnx next_rows.json tokenizer.json unified_vocab.json; do printf 'fake %s %s\n' "$f" "$$" >"$model/$f"; done
printf 'fake n-gram\n' >"$lf/zh.ngram"
printf 'fake Traditional n-gram\n' >"$lf/zh-Hant.ngram"
printf 'fake Cantonese n-gram\n' >"$lf/zh-yue.ngram"
# laya_app FOLDER EXE: a fake app of the channel with that executable and a default.json; sets la_app.
laya_app() {
    /bin/rm -rf "$1" "$1.txt"
    make_app "$1" "$bundle" "$name" 0.1.0
    la_app="$1/$name.app"
    /bin/cp "$lf/$2" "$la_app/Contents/MacOS/$name"
    /bin/mkdir -p "$la_app/Contents/Resources/$data_subdir"
    printf '{\n    "laya": {"rank": false, "compose": false, "next_words": false},\n    "style": {"font_face": "PingFang SC"}\n}\n' >"$la_app/Contents/Resources/$data_subdir/default.json"
    /usr/bin/codesign --force --sign - --identifier "$bundle" "$la_app" >/dev/null 2>&1
}
# embed SCRIPT FOLDER EXE [env...]: build_app.sh --embed-laya on a fresh fake app; sets la_status.
embed() {
    local script=$1 folder=$2 exe=$3
    shift 3
    laya_app "$folder" "$exe"
    env -u LAYA_ORT_DIR -u ZHIYI_LAYA_MODEL_DIR -u ZHIYI_NGRAM_PATH -u ZHIYI_NGRAM_HANT_PATH -u ZHIYI_NGRAM_YUE_PATH "$@" "$pkg/$script" --embed-laya "$la_app" >"$folder.txt" 2>&1
    la_status=$?
}
with_model=(LAYA_ORT_DIR="$lf/ort" ZHIYI_LAYA_MODEL_DIR="$model" ZHIYI_NGRAM_PATH="$lf/zh.ngram")
laya_json() { /usr/bin/python3 -I -c 'import json,sys; l=json.load(open(sys.argv[1])).get("laya",{}); s={repr(l.get(k)) for k in ("rank","compose","next_words")}; print(s.pop() if len(s)==1 and "enable" not in l else "mixed", repr(l.get("model_dir","-")), repr(l.get("ngram","-")), json.load(open(sys.argv[1])).get("style"))' "$1/Contents/Resources/$data_subdir/default.json" 2>/dev/null; }
rpaths_of() { /usr/bin/otool -l "$1" | /usr/bin/awk '$1 == "cmd" && $2 == "LC_RPATH" { want = 1; next } want && $1 == "path" { print $2; want = 0 }'; }
same_files() { # app: every model file, the n-gram and the licences are the bytes of their sources
    local f
    for f in laya.feather.onnx next_rows.json tokenizer.json unified_vocab.json; do
        /usr/bin/cmp -s "$model/$f" "$1/Contents/Resources/laya/$f" || return 1
    done
    /usr/bin/cmp -s "$lf/zh.ngram" "$1/Contents/Resources/ngram/zh.ngram" &&
        /usr/bin/cmp -s "$lf/ort/LICENSE" "$1/Contents/Resources/licenses/onnxruntime-LICENSE.txt" &&
        /usr/bin/cmp -s "$lf/ort/ThirdPartyNotices.txt" "$1/Contents/Resources/licenses/onnxruntime-ThirdPartyNotices.txt"
}
no_laya_files() { [ ! -e "$1/Contents/Frameworks" ] && [ ! -e "$1/Contents/Resources/laya" ] && [ ! -e "$1/Contents/Resources/ngram" ] && [ -z "$(/bin/ls "$1/Contents/Resources/licenses" 2>/dev/null | /usr/bin/grep -i onnxruntime)" ]; }
font_kept="{'font_face': 'PingFang SC'}"

embed build_app.sh "$st/la1" exe-laya "${with_model[@]}"
expect "--embed-laya with the model exits 0 ($(/usr/bin/tail -n 1 "$st/la1.txt"))" test "$la_status" -eq 0
expect "Contents/Frameworks holds libonnxruntime.dylib and nothing else" test "$(/bin/ls -A "$la_app/Contents/Frameworks" 2>/dev/null)" = libonnxruntime.dylib
expect "the dylib is the one of LAYA_ORT_DIR (arm64, same bytes before signing: same OrtGetApiBase)" bash -c '[ "$(/usr/bin/lipo -archs "$1")" = arm64 ] && /usr/bin/nm -gU "$1" | /usr/bin/grep -q " _OrtGetApiBase$"' _ "$la_app/Contents/Frameworks/libonnxruntime.dylib"
expect "the dylib is signed with its own identifier ($bundle.onnxruntime)" test "$(sig_id "$la_app/Contents/Frameworks/libonnxruntime.dylib")" = "$bundle.onnxruntime"
expect "the model files, the n-gram and ONNX Runtime's licences are the bytes of their sources" same_files "$la_app"
expect "default.json: laya.rank/compose/next_words true, model_dir 'laya', ngram 'ngram/zh.ngram', the rest kept ($(laya_json "$la_app"))" test "$(laya_json "$la_app")" = "True 'laya' 'ngram/zh.ngram' $font_kept"
expect "codesign --verify --deep --strict passes on the app" /usr/bin/codesign --verify --deep --strict "$la_app"
expect "the app's seal covers the dylib" /usr/bin/grep -q -a "Frameworks/libonnxruntime.dylib" "$la_app/Contents/_CodeSignature/CodeResources"
expect "the sizes are printed" test "$(/usr/bin/grep -c '^embedded   ' "$st/la1.txt")" = 6 -a -n "$(/usr/bin/grep -F "embedded   Resources/laya/laya.feather.onnx  $(/usr/bin/stat -f %z "$model/laya.feather.onnx") bytes" "$st/la1.txt")"
expect "control: the fake executable has the rpath $ort_rpath and nothing links libonnxruntime" test "$(rpaths_of "$la_app/Contents/MacOS/$name")" = "$ort_rpath" -a -z "$(/usr/bin/otool -L "$la_app/Contents/MacOS/$name" | /usr/bin/grep onnxruntime)"
# Again on the same app: idempotent; then without the variables: everything of the model goes, off.
env -u LAYA_ORT_DIR -u ZHIYI_LAYA_MODEL_DIR -u ZHIYI_NGRAM_PATH "${with_model[@]}" "$pkg/build_app.sh" --embed-laya "$la_app" >"$scratch/la1b.txt" 2>&1
expect "--embed-laya again on the same app exits 0 and the files are the same" test $? -eq 0 -a "$(same_files "$la_app" && echo same)" = same
laya_app "$st/la2" exe-plain
/usr/bin/ditto "$st/la1/$name.app/Contents/Frameworks" "$la_app/Contents/Frameworks"
/usr/bin/ditto "$st/la1/$name.app/Contents/Resources/laya" "$la_app/Contents/Resources/laya"
/usr/bin/ditto "$st/la1/$name.app/Contents/Resources/ngram" "$la_app/Contents/Resources/ngram"
/usr/bin/ditto "$st/la1/$name.app/Contents/Resources/licenses" "$la_app/Contents/Resources/licenses"
/usr/bin/python3 -I -c 'import json,sys; p=sys.argv[1]; c=json.load(open(p)); c["laya"]={"rank": True, "compose": True, "next_words": True, "model_dir": "laya", "ngram": "ngram/zh.ngram"}; json.dump(c, open(p, "w"))' "$la_app/Contents/Resources/$data_subdir/default.json"
/usr/bin/codesign --force --sign - "$la_app/Contents/Frameworks/libonnxruntime.dylib" >/dev/null 2>&1
/usr/bin/codesign --force --sign - --identifier "$bundle" "$la_app" >/dev/null 2>&1
la2_app=$la_app
env -u LAYA_ORT_DIR -u ZHIYI_LAYA_MODEL_DIR -u ZHIYI_NGRAM_PATH "$pkg/build_app.sh" --embed-laya "$la2_app" >"$st/la2.txt" 2>&1
expect "without the variables, on an app that had a model: exits 0 ($(/usr/bin/tail -n 1 "$st/la2.txt"))" test $? -eq 0
expect "... no Frameworks, no model, no n-gram, no ONNX Runtime licence left" no_laya_files "$la2_app"
expect "... laya switches false ($(laya_json "$la2_app" | /usr/bin/cut -d' ' -f1))" test "$(laya_json "$la2_app" | /usr/bin/cut -d' ' -f1)" = False
expect "... and the app verifies" /usr/bin/codesign --verify --deep --strict "$la2_app"
# Traditional Chinese's n-gram (ZHIYI_NGRAM_HANT_PATH): next to zh.ngram, laya.ngram_hant names it.
ngram_hant_of() { /usr/bin/python3 -I -c 'import json,sys; print(repr(json.load(open(sys.argv[1])).get("laya",{}).get("ngram_hant","-")))' "$1/Contents/Resources/$data_subdir/default.json" 2>/dev/null; }
expect "without ZHIYI_NGRAM_HANT_PATH: laya.ngram_hant '' and no zh-Hant.ngram ($(ngram_hant_of "$st/la1/$name.app"))" test "$(ngram_hant_of "$st/la1/$name.app")" = "''" -a ! -e "$st/la1/$name.app/Contents/Resources/ngram/zh-Hant.ngram"
embed build_app.sh "$st/lh1" exe-laya "${with_model[@]}" ZHIYI_NGRAM_HANT_PATH="$lf/zh-Hant.ngram"
expect "with ZHIYI_NGRAM_HANT_PATH: exits 0 ($(/usr/bin/tail -n 1 "$st/lh1.txt"))" test "$la_status" -eq 0
expect "... Resources/ngram/zh-Hant.ngram is its bytes, next to zh.ngram" test "$(/usr/bin/cmp -s "$lf/zh-Hant.ngram" "$la_app/Contents/Resources/ngram/zh-Hant.ngram" && same_files "$la_app" && echo same)" = same
expect "... laya.ngram_hant 'ngram/zh-Hant.ngram', laya.ngram kept ($(ngram_hant_of "$la_app"); $(laya_json "$la_app"))" test "$(ngram_hant_of "$la_app")" = "'ngram/zh-Hant.ngram'" -a "$(laya_json "$la_app")" = "True 'laya' 'ngram/zh.ngram' $font_kept"
expect "... and its size is printed" /usr/bin/grep -q -F "embedded   Resources/ngram/zh-Hant.ngram  $(/usr/bin/stat -f %z "$lf/zh-Hant.ngram") bytes" "$st/lh1.txt"
# Its archive's NOTICE-jieba.txt (jieba's MIT licence) goes with it into the licences.
expect "... with its notice in the licences (licenses/ngram-hant-NOTICE.txt, mac/package/ngram's)" /usr/bin/cmp -s "$pkg/ngram/ngram-hant-NOTICE.txt" "$la_app/Contents/Resources/licenses/ngram-hant-NOTICE.txt"
expect "... which is jieba's MIT licence" test -n "$(/usr/bin/grep -F 'Copyright (c) 2013 Sun Junyi' "$pkg/ngram/ngram-hant-NOTICE.txt")" -a -n "$(/usr/bin/grep -F 'The above copyright notice and this permission notice shall be included' "$pkg/ngram/ngram-hant-NOTICE.txt")"
env -u LAYA_ORT_DIR -u ZHIYI_LAYA_MODEL_DIR -u ZHIYI_NGRAM_PATH -u ZHIYI_NGRAM_HANT_PATH "${with_model[@]}" "$pkg/build_app.sh" --embed-laya "$la_app" >"$scratch/lh1b.txt" 2>&1
expect "again without it: exits 0, the file goes, laya.ngram_hant ''" test $? -eq 0 -a ! -e "$la_app/Contents/Resources/ngram/zh-Hant.ngram" -a "$(ngram_hant_of "$la_app")" = "''"
expect "... and so does its notice" test ! -e "$la_app/Contents/Resources/licenses/ngram-hant-NOTICE.txt"
embed build_app.sh "$st/lh2" exe-laya LAYA_ORT_DIR="$lf/ort" ZHIYI_LAYA_MODEL_DIR="$model" ZHIYI_NGRAM_HANT_PATH="$lf/zh-Hant.ngram"
expect "the Traditional n-gram without zh.ngram: exits 0, laya.ngram '' and laya.ngram_hant set" test "$la_status" -eq 0 -a "$(laya_json "$la_app")" = "True 'laya' '' $font_kept" -a "$(ngram_hant_of "$la_app")" = "'ngram/zh-Hant.ngram'" -a ! -e "$la_app/Contents/Resources/ngram/zh.ngram"
# Cantonese's (ZHIYI_NGRAM_YUE_PATH), the same way: laya.ngram_yue names it.
ngram_yue_of() { /usr/bin/python3 -I -c 'import json,sys; print(repr(json.load(open(sys.argv[1])).get("laya",{}).get("ngram_yue","-")))' "$1/Contents/Resources/$data_subdir/default.json" 2>/dev/null; }
with_all_ngrams=("${with_model[@]}" ZHIYI_NGRAM_HANT_PATH="$lf/zh-Hant.ngram" ZHIYI_NGRAM_YUE_PATH="$lf/zh-yue.ngram")
expect "without ZHIYI_NGRAM_YUE_PATH: laya.ngram_yue '' and no zh-yue.ngram ($(ngram_yue_of "$st/lh2/$name.app"))" test "$(ngram_yue_of "$st/lh2/$name.app")" = "''" -a ! -e "$st/lh2/$name.app/Contents/Resources/ngram/zh-yue.ngram"
embed build_app.sh "$st/ly1" exe-laya "${with_all_ngrams[@]}"
expect "with ZHIYI_NGRAM_YUE_PATH: exits 0 ($(/usr/bin/tail -n 1 "$st/ly1.txt"))" test "$la_status" -eq 0
expect "... Resources/ngram/zh-yue.ngram is its bytes, next to the other two" test "$(/usr/bin/cmp -s "$lf/zh-yue.ngram" "$la_app/Contents/Resources/ngram/zh-yue.ngram" && /usr/bin/cmp -s "$lf/zh-Hant.ngram" "$la_app/Contents/Resources/ngram/zh-Hant.ngram" && same_files "$la_app" && echo same)" = same
expect "... laya.ngram_yue 'ngram/zh-yue.ngram', the other two kept ($(ngram_yue_of "$la_app"); $(ngram_hant_of "$la_app"); $(laya_json "$la_app"))" test "$(ngram_yue_of "$la_app")" = "'ngram/zh-yue.ngram'" -a "$(ngram_hant_of "$la_app")" = "'ngram/zh-Hant.ngram'" -a "$(laya_json "$la_app")" = "True 'laya' 'ngram/zh.ngram' $font_kept"
expect "... and its size is printed" /usr/bin/grep -q -F "embedded   Resources/ngram/zh-yue.ngram  $(/usr/bin/stat -f %z "$lf/zh-yue.ngram") bytes" "$st/ly1.txt"
env -u LAYA_ORT_DIR -u ZHIYI_LAYA_MODEL_DIR -u ZHIYI_NGRAM_PATH -u ZHIYI_NGRAM_HANT_PATH -u ZHIYI_NGRAM_YUE_PATH "${with_model[@]}" "$pkg/build_app.sh" --embed-laya "$la_app" >"$scratch/ly1b.txt" 2>&1
expect "again without it: exits 0, the file goes, laya.ngram_yue ''" test $? -eq 0 -a ! -e "$la_app/Contents/Resources/ngram/zh-yue.ngram" -a "$(ngram_yue_of "$la_app")" = "''"
embed build_app.sh "$st/la3" exe-laya LAYA_ORT_DIR="$lf/ort" ZHIYI_LAYA_MODEL_DIR="$model"
expect "without ZHIYI_NGRAM_PATH: exits 0, laya.ngram '' and no ngram folder ($(laya_json "$la_app"))" test "$la_status" -eq 0 -a "$(laya_json "$la_app")" = "True 'laya' '' $font_kept" -a ! -e "$la_app/Contents/Resources/ngram"
embed build_app.sh "$st/la4" exe-laya LAYA_ORT_DIR="$lf/ort-fat" ZHIYI_LAYA_MODEL_DIR="$model"
expect "a universal dylib is thinned to arm64" test "$la_status" -eq 0 -a "$(/usr/bin/lipo -archs "$la_app/Contents/Frameworks/libonnxruntime.dylib" 2>/dev/null)" = arm64
embed build_app.sh "$st/la5" exe-laya LAYA_ORT_DIR="$lf/ort-lib" ZHIYI_LAYA_MODEL_DIR="$model"
expect "the layout of a release archive (lib/libonnxruntime.dylib) is found" test "$la_status" -eq 0 -a -f "$la_app/Contents/Frameworks/libonnxruntime.dylib"
embed build_app.sh "$st/la6" exe-plain
expect "without the variables on a fresh app: exits 0, laya switches false, no model files" test "$la_status" -eq 0 -a "$(laya_json "$la_app" | /usr/bin/cut -d' ' -f1)" = False -a "$(no_laya_files "$la_app" && echo none)" = none
# Refusals: a clear message, and the app is not changed (the inputs are checked before anything).
refused() { # description, message (fixed string), script folder exe env...
    local description=$1 message=$2 before
    shift 2
    embed "$@"
    if [ "$la_status" -ne 0 ] && /usr/bin/grep -q -F -- "$message" "$2.txt"; then ok "$description"; else bad "$description (status $la_status: $(/usr/bin/tail -n 1 "$2.txt"))"; fi
}
unchanged() { [ "$(laya_json "$la_app" | /usr/bin/cut -d' ' -f1)" = False ] && no_laya_files "$la_app" && /usr/bin/codesign --verify --deep --strict "$la_app" 2>/dev/null; }
/bin/mkdir -p "$lf/model-missing" "$lf/model-empty"
/usr/bin/ditto "$model" "$lf/model-missing"; /bin/rm -f "$lf/model-missing/tokenizer.json"
/usr/bin/ditto "$model" "$lf/model-empty"; : >"$lf/model-empty/next_rows.json"
refused "a model file missing: refused, naming it" "ZHIYI_LAYA_MODEL_DIR has no tokenizer.json" build_app.sh "$st/lr1" exe-laya LAYA_ORT_DIR="$lf/ort" ZHIYI_LAYA_MODEL_DIR="$lf/model-missing"
expect "... and the app was not changed" unchanged
refused "an empty model file: refused" "next_rows.json in ZHIYI_LAYA_MODEL_DIR is empty" build_app.sh "$st/lr2" exe-laya LAYA_ORT_DIR="$lf/ort" ZHIYI_LAYA_MODEL_DIR="$lf/model-empty"
refused "a dylib without arm64: refused, naming its architecture" "is for 'x86_64', not arm64" build_app.sh "$st/lr3" exe-laya LAYA_ORT_DIR="$lf/ort-x86" ZHIYI_LAYA_MODEL_DIR="$model"
expect "... and the app was not changed" unchanged
refused "a text file as dylib: refused (not Mach-O)" "is not a Mach-O file" build_app.sh "$st/lr4" exe-laya LAYA_ORT_DIR="$lf/ort-text" ZHIYI_LAYA_MODEL_DIR="$model"
refused "a dylib without OrtGetApiBase: refused" "exports no OrtGetApiBase" build_app.sh "$st/lr5" exe-laya LAYA_ORT_DIR="$lf/ort-nosym" ZHIYI_LAYA_MODEL_DIR="$model"
refused "a dylib for a newer macOS than MIN_MACOS: refused" "newer than MIN_MACOS" build_app.sh "$st/lr6" exe-laya LAYA_ORT_DIR="$lf/ort-new" ZHIYI_LAYA_MODEL_DIR="$model"
refused "no ThirdPartyNotices.txt in LAYA_ORT_DIR: refused" "LAYA_ORT_DIR has no ThirdPartyNotices.txt" build_app.sh "$st/lr7" exe-laya LAYA_ORT_DIR="$lf/ort-nolicence" ZHIYI_LAYA_MODEL_DIR="$model"
refused "LAYA_ORT_DIR alone: refused" "LAYA_ORT_DIR is set but ZHIYI_LAYA_MODEL_DIR is not" build_app.sh "$st/lr8" exe-laya LAYA_ORT_DIR="$lf/ort"
refused "ZHIYI_LAYA_MODEL_DIR alone: refused" "ZHIYI_LAYA_MODEL_DIR is set but LAYA_ORT_DIR is not" build_app.sh "$st/lr9" exe-laya ZHIYI_LAYA_MODEL_DIR="$model"
refused "ZHIYI_NGRAM_PATH alone: refused" "ZHIYI_NGRAM_PATH is set without" build_app.sh "$st/lr10" exe-plain ZHIYI_NGRAM_PATH="$lf/zh.ngram"
refused "ZHIYI_NGRAM_HANT_PATH alone: refused" "ZHIYI_NGRAM_HANT_PATH is set without" build_app.sh "$st/lr10h" exe-plain ZHIYI_NGRAM_HANT_PATH="$lf/zh-Hant.ngram"
expect "... and the app was not changed" unchanged
: >"$lf/empty.ngram"
refused "an empty Traditional n-gram: refused" "ZHIYI_NGRAM_HANT_PATH is an empty file" build_app.sh "$st/lr10e" exe-laya "${with_model[@]}" ZHIYI_NGRAM_HANT_PATH="$lf/empty.ngram"
refused "a relative Traditional n-gram: refused" "ZHIYI_NGRAM_HANT_PATH must be an absolute path" build_app.sh "$st/lr10r" exe-laya "${with_model[@]}" ZHIYI_NGRAM_HANT_PATH=zh-Hant.ngram
refused "ZHIYI_NGRAM_YUE_PATH alone: refused" "ZHIYI_NGRAM_YUE_PATH is set without" build_app.sh "$st/lr10y" exe-plain ZHIYI_NGRAM_YUE_PATH="$lf/zh-yue.ngram"
refused "an empty Cantonese n-gram: refused" "ZHIYI_NGRAM_YUE_PATH is an empty file" build_app.sh "$st/lr10ye" exe-laya "${with_model[@]}" ZHIYI_NGRAM_YUE_PATH="$lf/empty.ngram"
refused "a relative Cantonese n-gram: refused" "ZHIYI_NGRAM_YUE_PATH must be an absolute path" build_app.sh "$st/lr10yr" exe-laya "${with_model[@]}" ZHIYI_NGRAM_YUE_PATH=zh-yue.ngram
refused "a Cantonese n-gram that is not there: refused" "ZHIYI_NGRAM_YUE_PATH is not a file" build_app.sh "$st/lr10yn" exe-laya "${with_model[@]}" ZHIYI_NGRAM_YUE_PATH="$lf/none.ngram"
refused "a relative model folder: refused" "must be an absolute path" build_app.sh "$st/lr11" exe-laya LAYA_ORT_DIR="$lf/ort" ZHIYI_LAYA_MODEL_DIR=model
refused "an executable that links libonnxruntime: refused (dlopen only)" "the executable links ONNX Runtime" build_app.sh "$st/lr12" exe-linked "${with_model[@]}"
refused "an executable without the rpath $ort_rpath: refused" "has no LC_RPATH $ort_rpath" build_app.sh "$st/lr13" exe-norpath "${with_model[@]}"
refused "an executable with another rpath as well: refused" "an LC_RPATH other than" build_app.sh "$st/lr14" exe-extra "${with_model[@]}"
refused "an executable not built with ZHIYI_LAYA (no @rpath/libonnxruntime.dylib) and the model: refused" "it was not built with ZHIYI_LAYA" build_app.sh "$st/lr15" exe-plain-rpath "${with_model[@]}"
refused "no model, but an executable built with ZHIYI_LAYA: refused" "but no model was given" build_app.sh "$st/lr16" exe-laya
refused "no model, but an executable with the rpath: refused" "has the rpath $ort_rpath, but no model was given" build_app.sh "$st/lr17" exe-plain-rpath
# The full build checks the inputs before CMake runs (nothing is built for an incomplete model).
/bin/rm -rf "$scratch/lfull"
env -u LAYA_ORT_DIR -u ZHIYI_NGRAM_PATH LAYA_ORT_DIR="$lf/ort" ZHIYI_LAYA_MODEL_DIR="$lf/model-missing" ZHIYI_BUILD_DIR="$scratch/lfull/build" \
    "$pkg/build_app.sh" "$st/lfull" >"$scratch/lfull.txt" 2>&1
lfull_status=$?
expect "the full build with a model file missing stops before CMake, with the message" test "$lfull_status" -ne 0 -a -n "$(/usr/bin/grep -F 'ZHIYI_LAYA_MODEL_DIR has no tokenizer.json' "$scratch/lfull.txt")" -a -z "$(/usr/bin/grep -F '(CMake)' "$scratch/lfull.txt")" -a ! -e "$scratch/lfull/build/CMakeCache.txt"
# The Traditional data: the full build looks for its sources before CMake runs. A stand-in cmake (the
# first one build_app.sh finds) fails at once, so a build that goes on stops there, after the gate.
hb="$scratch/hantbin"
/bin/mkdir -p "$hb"
printf '#!/bin/sh\necho "stand-in cmake of check_scripts.sh" >&2\nexit 1\n' >"$hb/cmake"
/bin/chmod 755 "$hb/cmake"
hant_src="$scratch/hant-sources"
hant_full() { # folder, env...: the full build in the scratch tree, with the stand-in cmake
    local folder=$1
    shift
    /bin/rm -rf "$scratch/$folder"
    env -u LAYA_ORT_DIR -u ZHIYI_LAYA_MODEL_DIR -u ZHIYI_NGRAM_PATH -u ZHIYI_NGRAM_HANT_PATH -u ZHIYI_REQUIRE_HANT \
        -u ZHIYI_TABLE_SOURCES -u ZHIYI_CHANNEL PATH="$hb:$PATH" ZHIYI_BUILD_DIR="$scratch/$folder/build" "$@" \
        "${hant_script:-$pkg/build_app.sh}" "$st/$folder" >"$scratch/$folder.txt" 2>&1
    hant_status=$?
}
before_cmake() { ! /usr/bin/grep -q -F 'stand-in cmake of check_scripts.sh' "$1"; }
hant_full hf1 ZHIYI_TABLE_SOURCES="$hant_src"
expect "a dev build without the sources goes on without the Traditional data, and says so" test "$hant_status" -ne 0 -a -n "$(/usr/bin/grep -F 'NO Traditional Chinese data in this dev build' "$scratch/hf1.txt")" -a -n "$(/usr/bin/grep -F 'stand-in cmake of check_scripts.sh' "$scratch/hf1.txt")"
hant_full hf2 ZHIYI_TABLE_SOURCES="$hant_src" ZHIYI_CHANNEL=release ZHIYI_TEST_BUILD=1
expect "a release build without them stops before CMake, naming what is missing" test "$hant_status" -ne 0 -a -n "$(/usr/bin/grep -F 'the Traditional Chinese data cannot be built, and this build must have it (the release channel)' "$scratch/hf2.txt")" -a -n "$(/usr/bin/grep -F "$hant_src/rime-cangjie/cangjie5.base.dict.yaml" "$scratch/hf2.txt")" -a "$(before_cmake "$scratch/hf2.txt" && echo yes)" = yes
hant_full hf3 ZHIYI_TABLE_SOURCES="$hant_src" ZHIYI_REQUIRE_HANT=1
expect "so does a dev build with ZHIYI_REQUIRE_HANT=1" test "$hant_status" -ne 0 -a -n "$(/usr/bin/grep -F '(ZHIYI_REQUIRE_HANT=1)' "$scratch/hf3.txt")" -a "$(before_cmake "$scratch/hf3.txt" && echo yes)" = yes
hant_full hf4 ZHIYI_TABLE_SOURCES="$hant_src" ZHIYI_REQUIRE_HANT=yes
expect "ZHIYI_REQUIRE_HANT other than 0 or 1: refused" test "$hant_status" -ne 0 -a -n "$(/usr/bin/grep -F "ZHIYI_REQUIRE_HANT is 0 or 1, not 'yes'" "$scratch/hf4.txt")"
# With every source (stand-ins: only their presence is looked at here) the data is built.
hant_tree "$scratch/hant-root" "$hant_src"
# (hn, not name: name is the app's name in this script.)
for hn in pinyin-hant.dict.db.zip pinyin-hant.regions.tsv jyutping.dict.db.zip yue_colloquial.txt zhuyin-tones.bin; do
    /bin/cp "$scratch/hant-root/data/$hn" "$scratch/data/$hn"
done
hant_full hf5 ZHIYI_TABLE_SOURCES="$hant_src" ZHIYI_CHANNEL=release ZHIYI_TEST_BUILD=1
expect "with every source, a release build goes on with the Traditional data" test -n "$(/usr/bin/grep -F 'the Traditional Chinese data is built' "$scratch/hf5.txt")" -a -n "$(/usr/bin/grep -F 'stand-in cmake of check_scripts.sh' "$scratch/hf5.txt")"
hant_full hf6
# The script writes the repository's path as cd and pwd give it (TMPDIR may end in '/').
expect "the default sources folder is build-mac/release/cache/tables of the repository" test -n "$(/usr/bin/grep -F "$(cd "$scratch" && pwd)/build-mac/release/cache/tables/rime-cangjie" "$scratch/hf6.txt")"
make_mutant build_app.sh build_app.nohantgate.sh -e 's#^if \[ "\$CHANNEL" = release \] || \[ "\${ZHIYI_REQUIRE_HANT:-0}" = 1 \]; then hant_required=1; fi$#:#'
/bin/rm -f "$scratch/data/zhuyin-tones.bin"
hant_script="$pkg/build_app.nohantgate.sh" hant_full hf7 ZHIYI_TABLE_SOURCES="$hant_src" ZHIYI_CHANNEL=release ZHIYI_TEST_BUILD=1
expect "mutant (nothing required): a release build without a source goes on, so the check above can fail" test -n "$(/usr/bin/grep -F 'stand-in cmake of check_scripts.sh' "$scratch/hf7.txt")"
for hn in pinyin-hant.dict.db.zip pinyin-hant.regions.tsv jyutping.dict.db.zip yue_colloquial.txt; do /bin/rm -f "$scratch/data/$hn"; done
/bin/rm -rf "$hb" "$hant_src" "$scratch/hant-root" "$scratch"/hf? "$pkg/build_app.nohantgate.sh"
# SIGN_IDENTITY reaches the dylib's codesign call too, which comes first.
/bin/rm -f "$scratch/sign.log"
embed build_app.sh "$st/lai" exe-laya "${with_model[@]}" PATH="$fake_bin:$PATH" SIGN_IDENTITY="$fake_identity" ZHIYI_CHECK_CODESIGN_LOG="$scratch/sign.log"
expect "SIGN_IDENTITY: the dylib, then the app, both with SIGN_IDENTITY ($(signed_as "$scratch/sign.log" "$st/lai" | /usr/bin/tr '\n' ';'))" test "$la_status" -eq 0 -a "$(signed_as "$scratch/sign.log" "$st/lai")" = "$fake_identity $name.app/Contents/Frameworks/libonnxruntime.dylib
$fake_identity $name.app"

# The mutants of step 3b. Those that the script's own verification stops are tried with it taken out
# as well (-nv: verify_laya, and for the signing order the deep verification of --embed-laya), so
# that the checks above are shown to catch them on their own.
nolaya=(-e 's/^\( *\)verify_laya$/\1:/')
nodeep=(-e 's#^    codesign --verify --deep --strict "\$app" || die "the app.s signature does not verify (deep, strict)"$#    :#')
# laya_mutant NAME SED...: a mutant and its -nv twin.
laya_mutant() { local m=$1; shift; make_mutant build_app.sh "build_app.$m.sh" "$@"; make_mutant build_app.sh "build_app.$m-nv.sh" "${nolaya[@]}" "$@"; }
laya_mutant ortname -e 's#^            cp "\$ort_dylib" "\$contents/Frameworks/\$ORT_NAME"$#            cp "$ort_dylib" "$contents/Frameworks/libonnxruntime.1.24.4.dylib"#'
embed build_app.ortname.sh "$st/lm1" exe-laya "${with_model[@]}"
expect "mutant (the dylib under its versioned name): the script fails" test "$la_status" -ne 0
embed build_app.ortname-nv.sh "$st/lm1v" exe-laya "${with_model[@]}"
expect "mutant (the versioned name, own verification off): there is no Frameworks/libonnxruntime.dylib (exit $la_status), so the Frameworks check above fails" test ! -e "$la_app/Contents/Frameworks/libonnxruntime.dylib"
laya_mutant enableoff -e 's#^switch = embed$#switch = False#'
embed build_app.enableoff.sh "$st/lm2" exe-laya "${with_model[@]}"
expect "mutant (the laya switches always false): the script's own verification refuses it" test "$la_status" -ne 0
embed build_app.enableoff-nv.sh "$st/lm2v" exe-laya "${with_model[@]}"
expect "mutant (the laya switches always false, own verification off): the default.json check above fails" test "$la_status" -eq 0 -a "$(laya_json "$la_app" | /usr/bin/cut -d' ' -f1)" = False
laya_mutant enableon -e 's#^switch = embed$#switch = True#'
embed build_app.enableon.sh "$st/lm3" exe-plain
expect "mutant (the laya switches always true): without a model the script's own verification refuses it" test "$la_status" -ne 0
embed build_app.enableon-nv.sh "$st/lm3v" exe-plain
expect "mutant (the laya switches always true, own verification off): the no-model check above fails" test "$la_status" -eq 0 -a "$(laya_json "$la_app" | /usr/bin/cut -d' ' -f1)" = True
ortlast=(-e 's#^        zy_sign "\$identity" "\$ORT_ID" "\$contents/Frameworks/\$ORT_NAME"$#        :#'
         -e 's#^    zy_sign "\$identity" "\$BUNDLE_ID" "\$app" "\$app" app$#    zy_sign "$identity" "$BUNDLE_ID" "$app" "$app" app; [ ! -e "$contents/Frameworks/$ORT_NAME" ] || zy_sign "$identity" "$ORT_ID" "$contents/Frameworks/$ORT_NAME"#')
make_mutant build_app.sh build_app.ortlast.sh "${ortlast[@]}"
embed build_app.ortlast.sh "$st/lm4" exe-laya "${with_model[@]}"
expect "mutant (the dylib signed after the app): the script fails (its deep verification)" test "$la_status" -ne 0
make_mutant build_app.sh build_app.ortlast-nv.sh "${nolaya[@]}" "${nodeep[@]}" "${ortlast[@]}"
embed build_app.ortlast-nv.sh "$st/lm4v" exe-laya "${with_model[@]}"
expect "mutant (dylib signed after the app, own verifications off): it exits 0 and the app's deep strict verification fails, so the check above can fail" test "$la_status" -eq 0 -a -n "$(/usr/bin/codesign --verify --deep --strict "$la_app" 2>&1)"
laya_mutant ortid -e 's#zy_sign "\$identity" "\$ORT_ID" #zy_sign "$identity" "" #'
embed build_app.ortid.sh "$st/lm5" exe-laya "${with_model[@]}"
expect "mutant (the dylib signed without its identifier): the script's own verification refuses it" test "$la_status" -ne 0
embed build_app.ortid-nv.sh "$st/lm5v" exe-laya "${with_model[@]}"
expect "mutant (no dylib identifier, own verification off): the identifier check above fails ($(sig_id "$la_app/Contents/Frameworks/libonnxruntime.dylib"))" test "$la_status" -eq 0 -a "$(sig_id "$la_app/Contents/Frameworks/libonnxruntime.dylib")" != "$bundle.onnxruntime"
make_mutant build_app.sh build_app.norpathcheck.sh -e '/^        printf .%s.n. "\$rpaths" | grep -x -F -- "\$ORT_RPATH" >\/dev\/null ||$/{N;d;}'
embed build_app.norpathcheck.sh "$st/lm6" exe-norpath "${with_model[@]}"
expect "mutant (the rpath of the executable not checked): an executable without it passes, so the refusal above can fail" test "$la_status" -eq 0
make_mutant build_app.sh build_app.nolinkcheck.sh -e '/^    if otool -L "\$exe" | tail -n +2 | grep -i onnxruntime >\/dev\/null; then$/,/^    fi$/d'
embed build_app.nolinkcheck.sh "$st/lm7" exe-linked "${with_model[@]}"
expect "mutant (links to libonnxruntime not checked): the linked executable passes, so the refusal above can fail" test "$la_status" -eq 0
laya_mutant cutcopy -e 's#^            cp "\$laya_model_dir/\$name" "\$contents/Resources/\$LAYA_DIR_REL/\$name"$#            head -c 6 "$laya_model_dir/$name" >"$contents/Resources/$LAYA_DIR_REL/$name"#'
embed build_app.cutcopy.sh "$st/lm8" exe-laya "${with_model[@]}"
expect "mutant (the model files cut short): the script's own verification refuses it" test "$la_status" -ne 0 -a -n "$(/usr/bin/grep -F 'missing, cut or changed' "$st/lm8.txt")"
embed build_app.cutcopy-nv.sh "$st/lm8v" exe-laya "${with_model[@]}"
expect "mutant (cut short, own verification off): it exits 0 and the same-bytes check above fails" test "$la_status" -eq 0 -a "$(same_files "$la_app" && echo same)" != same
make_mutant build_app.sh build_app.nofilecheck.sh -e '/^        \[ -f "\$laya_model_dir\/\$name" \] ||$/{N;d;}'
embed build_app.nofilecheck.sh "$st/lm9" exe-laya LAYA_ORT_DIR="$lf/ort" ZHIYI_LAYA_MODEL_DIR="$lf/model-missing"
expect "mutant (missing model files not checked): it fails without the message that names the file, so the refusal above can fail" test -z "$(/usr/bin/grep -F 'ZHIYI_LAYA_MODEL_DIR has no tokenizer.json' "$st/lm9.txt")"
make_mutant build_app.sh build_app.noarchcheck.sh -e '/^        \*) die "\$ORT_NAME of LAYA_ORT_DIR is for/d'
embed build_app.noarchcheck.sh "$st/lm10" exe-laya LAYA_ORT_DIR="$lf/ort-x86" ZHIYI_LAYA_MODEL_DIR="$model"
expect "mutant (the architecture not checked): the x86_64 dylib is not refused with the message naming its architecture, so the refusal above can fail" test -z "$(/usr/bin/grep -F "is for 'x86_64', not arm64" "$st/lm10.txt")"
laya_mutant nocleanup -e 's#^    rm -rf "\$contents/Resources/\$LAYA_DIR_REL" "\$contents/Resources/\$NGRAM_REL" "\$contents/Resources/\$NGRAM_HANT_REL" \\$#    : \\#'
nocleanup_run() { # script: the la2 scenario (an app with an old model, no variables)
    /bin/rm -rf "$st/lm11"; /usr/bin/ditto "$st/la2" "$st/lm11"
    /usr/bin/ditto "$st/la1/$name.app/Contents/Frameworks" "$st/lm11/$name.app/Contents/Frameworks"
    /usr/bin/ditto "$st/la1/$name.app/Contents/Resources/laya" "$st/lm11/$name.app/Contents/Resources/laya"
    env -u LAYA_ORT_DIR -u ZHIYI_LAYA_MODEL_DIR -u ZHIYI_NGRAM_PATH "$pkg/$1" --embed-laya "$st/lm11/$name.app" >"$st/lm11.txt" 2>&1
    la_status=$?
    la_app="$st/lm11/$name.app"
}
nocleanup_run build_app.nocleanup.sh
expect "mutant (an old model not removed): the script's own verification refuses it" test "$la_status" -ne 0
nocleanup_run build_app.nocleanup-nv.sh
expect "mutant (an old model not removed, own verification off): it exits 0 with the old model there, so the no-files check above can fail" test "$la_status" -eq 0 -a -e "$la_app/Contents/Resources/laya/laya.feather.onnx"
laya_mutant nongram -e 's#^            cp "\$laya_ngram" "\$contents/Resources/\$NGRAM_REL"$#            :#'
embed build_app.nongram.sh "$st/lm12" exe-laya "${with_model[@]}"
expect "mutant (the n-gram not copied): the script's own verification refuses it" test "$la_status" -ne 0
embed build_app.nongram-nv.sh "$st/lm12v" exe-laya "${with_model[@]}"
expect "mutant (the n-gram not copied, own verification off): the same-bytes check above fails" test "$la_status" -eq 0 -a ! -e "$la_app/Contents/Resources/ngram/zh.ngram"
laya_mutant nohant -e 's#^            cp "\$laya_ngram_hant" "\$contents/Resources/\$NGRAM_HANT_REL"$#            :#'
embed build_app.nohant.sh "$st/lm12h" exe-laya "${with_model[@]}" ZHIYI_NGRAM_HANT_PATH="$lf/zh-Hant.ngram"
expect "mutant (the Traditional n-gram not copied): the script's own verification refuses it" test "$la_status" -ne 0
embed build_app.nohant-nv.sh "$st/lm12hv" exe-laya "${with_model[@]}" ZHIYI_NGRAM_HANT_PATH="$lf/zh-Hant.ngram"
expect "mutant (the Traditional n-gram not copied, own verification off): the same-bytes check above fails" test "$la_status" -eq 0 -a ! -e "$la_app/Contents/Resources/ngram/zh-Hant.ngram"
laya_mutant nohantnotice -e 's#^            cp "\$here/ngram/\$NGRAM_HANT_NOTICE" "\$contents/Resources/licenses/\$NGRAM_HANT_NOTICE"$#            :#'
embed build_app.nohantnotice.sh "$st/lm12n" exe-laya "${with_model[@]}" ZHIYI_NGRAM_HANT_PATH="$lf/zh-Hant.ngram"
expect "mutant (the notice of the Traditional n-gram not copied): the script's own verification refuses it" test "$la_status" -ne 0 -a -n "$(/usr/bin/grep -F 'the licences lack the notice of the Traditional n-gram' "$st/lm12n.txt")"
embed build_app.nohantnotice-nv.sh "$st/lm12nv" exe-laya "${with_model[@]}" ZHIYI_NGRAM_HANT_PATH="$lf/zh-Hant.ngram"
expect "mutant (the notice not copied, own verification off): the notice check above fails" test "$la_status" -eq 0 -a ! -e "$la_app/Contents/Resources/licenses/ngram-hant-NOTICE.txt"
laya_mutant nohantkey -e 's#^    laya\["ngram_hant"\] = ngram_hant$#    pass#'
embed build_app.nohantkey.sh "$st/lm12k" exe-laya "${with_model[@]}" ZHIYI_NGRAM_HANT_PATH="$lf/zh-Hant.ngram"
expect "mutant (laya.ngram_hant not written): the script's own verification refuses it" test "$la_status" -ne 0
embed build_app.nohantkey-nv.sh "$st/lm12kv" exe-laya "${with_model[@]}" ZHIYI_NGRAM_HANT_PATH="$lf/zh-Hant.ngram"
expect "mutant (laya.ngram_hant not written, own verification off): the laya.ngram_hant check above fails ($(ngram_hant_of "$la_app"))" test "$la_status" -eq 0 -a "$(ngram_hant_of "$la_app")" != "'ngram/zh-Hant.ngram'"
laya_mutant noyue -e 's#^            cp "\$laya_ngram_yue" "\$contents/Resources/\$NGRAM_YUE_REL"$#            :#'
embed build_app.noyue.sh "$st/lm12y" exe-laya "${with_all_ngrams[@]}"
expect "mutant (the Cantonese n-gram not copied): the script's own verification refuses it" test "$la_status" -ne 0
embed build_app.noyue-nv.sh "$st/lm12yv" exe-laya "${with_all_ngrams[@]}"
expect "mutant (the Cantonese n-gram not copied, own verification off): the same-bytes check above fails" test "$la_status" -eq 0 -a ! -e "$la_app/Contents/Resources/ngram/zh-yue.ngram"
laya_mutant noyuekey -e 's#^    laya\["ngram_yue"\] = ngram_yue$#    pass#'
embed build_app.noyuekey.sh "$st/lm12yk" exe-laya "${with_all_ngrams[@]}"
expect "mutant (laya.ngram_yue not written): the script's own verification refuses it" test "$la_status" -ne 0
embed build_app.noyuekey-nv.sh "$st/lm12ykv" exe-laya "${with_all_ngrams[@]}"
expect "mutant (laya.ngram_yue not written, own verification off): the laya.ngram_yue check above fails ($(ngram_yue_of "$la_app"))" test "$la_status" -eq 0 -a "$(ngram_yue_of "$la_app")" != "'ngram/zh-yue.ngram'"
laya_mutant nolicence -e 's#^            cp "\$laya_ort_dir/\${pair%%:\*}" "\$contents/Resources/licenses/\${pair\#\*:}"$#            :#'
embed build_app.nolicence.sh "$st/lm13" exe-laya "${with_model[@]}"
expect "mutant (ONNX Runtime's licences not copied): the script's own verification refuses it" test "$la_status" -ne 0
embed build_app.nolicence-nv.sh "$st/lm13v" exe-laya "${with_model[@]}"
expect "mutant (licences not copied, own verification off): the same-bytes check above fails" test "$la_status" -eq 0 -a ! -e "$la_app/Contents/Resources/licenses/onnxruntime-LICENSE.txt"
make_mutant build_app.sh build_app.adhocort.sh -e 's#^        zy_sign "\$identity" "\$ORT_ID" "\$contents/Frameworks/\$ORT_NAME"$#        zy_sign - "$ORT_ID" "$contents/Frameworks/$ORT_NAME"#'
/bin/rm -f "$scratch/sign.log"
embed build_app.adhocort.sh "$st/lm14" exe-laya "${with_model[@]}" PATH="$fake_bin:$PATH" SIGN_IDENTITY="$fake_identity" ZHIYI_CHECK_CODESIGN_LOG="$scratch/sign.log"
expect "mutant (the dylib signed ad-hoc whatever SIGN_IDENTITY says): the log shows '-', so the SIGN_IDENTITY check above can fail" test "$la_status" -eq 0 -a "$(signed_as "$scratch/sign.log" "$st/lm14" | /usr/bin/head -n 1)" = "- $name.app/Contents/Frameworks/libonnxruntime.dylib"
/bin/rm -f "$pkg"/build_app.*.sh

# 8b. build_app.sh --embed-translation: offline translation (step 3c) on fake apps. llama-server is a
# small C program with or without the strings the patch adds, llama.cpp a folder with stand-in texts
# where the licences are taken from, the language packs are made from the test sources of
# mac/ime/Tests/headless/fixtures with a manifest written here. Nothing here translates: what the real
# server, packs and model do is shown by the full build and by
# mac/ime/Tests/headless/translator_check.py (README). Every case works in a folder of its own, so
# nothing has to be removed between them.
echo "== build_app.sh --embed-translation: offline translation in the app (fake files)"
tf="$scratch/tr-fake"
/bin/mkdir -p "$tf" "$scratch/engine/src"
# What verify_translation compares the paths with (PackStore.swift came with mac/settings above).
/bin/cp "$src_root/engine/src/machine_translation.cc" "$scratch/engine/src/"
server_rel=Contents/Helpers/llama-server
server_id="$bundle.llama-server"
gloss_rel="Contents/Resources/$data_subdir/glossary"

# The fake servers. "marks" are the three strings the patch of scripts/llama_server_pos adds.
server_source() { # source file, strings it holds...
    local out=$1 text
    shift
    {
        printf '#include <stdio.h>\nint main(int c, char **v) { (void)v; if (c > 5) {\n'
        for text in "$@"; do printf '    puts("%s");\n' "$text"; done
        printf '} return 0; }\n'
    } >"$tf/$out"
}
marks=(ZHIYI_PARENT_PID zhiyi.pos_head.layers shared_prefix zhiyi.shared_token_count)
server_source server.c "${marks[@]}"
server_source other.c "${marks[@]}" "another build of it"
server_source stock.c "stock"
server_source noparent.c zhiyi.pos_head.layers shared_prefix zhiyi.shared_token_count
server_source noprefix.c ZHIYI_PARENT_PID zhiyi.pos_head.layers zhiyi.shared_token_count
server_source noscore.c ZHIYI_PARENT_PID zhiyi.pos_head.layers shared_prefix
server_source builtpath.c "${marks[@]}" /private/tmp/zhiyi-check-build/llama.cpp/src/llama.cpp
printf 'int zy_fake_extra(void) { return 0; }\n' >"$tf/extra.c"
printf '#include <stdio.h>\nint zy_fake_extra(void);\nint main(int c, char **v) { (void)v; if (c > 5) { puts("ZHIYI_PARENT_PID"); puts("zhiyi.pos_head.layers"); puts("shared_prefix"); puts("zhiyi.shared_token_count"); return zy_fake_extra(); } return 0; }\n' >"$tf/linked.c"
tcc() { /usr/bin/cc "$@" 2>>"$tf/cc.txt"; }
arm=(-arch arm64 -mmacosx-version-min="$min_macos")
for f in server:server server.other:other stock:stock noparent:noparent noprefix:noprefix noscore:noscore builtpath:builtpath; do
    tcc "${arm[@]}" -o "$tf/${f%%:*}" "$tf/${f#*:}.c"
done
tcc -arch x86_64 -mmacosx-version-min="$min_macos" -o "$tf/x86" "$tf/server.c"
# Signed as a built server is (the linker signs arm64 only): without it, the mutant that lets this one
# in would be stopped by the same-program comparison, not shown to pass.
/usr/bin/codesign --force --sign - "$tf/x86" >/dev/null 2>&1
tcc -arch arm64 -arch x86_64 -mmacosx-version-min="$min_macos" -o "$tf/fat" "$tf/server.c"
tcc -arch arm64 -mmacosx-version-min=26.0 -o "$tf/newer" "$tf/server.c"
tcc "${arm[@]}" -Wl,-rpath,@executable_path/../Frameworks -o "$tf/rpath" "$tf/server.c"
tcc "${arm[@]}" -dynamiclib -o "$tf/dylib" "$tf/server.c"
tcc "${arm[@]}" -dynamiclib -install_name /opt/zhiyi-check/libfake.dylib -o "$tf/libfake.dylib" "$tf/extra.c"
tcc "${arm[@]}" -o "$tf/linked" "$tf/linked.c" "$tf/libfake.dylib"
printf 'not a program\n' >"$tf/text"; /bin/chmod 755 "$tf/text"
# The fake input methods: every engine has the path of the server (the advanced model runs it), only one
# built with ZHIYI_TRANSLATION the translator's marker.
tr_marker=zhiyi-feature:offline-translation
server_source exe-tr.c "/$server_rel" "$tr_marker"
server_source exe-notr.c "/$server_rel"
server_source exe-nopath.c "$tr_marker"
for f in exe-tr exe-notr exe-nopath; do tcc "${arm[@]}" -o "$tf/$f" "$tf/$f.c"; done
expect "the translator's marker is in the source only a build with ZHIYI_TRANSLATION compiles" test "$(cd "$src_root" && /usr/bin/grep -r -l -F -- "\"$tr_marker\"" engine server/src mac/bridge mac/ime/App mac/ime/Adapter mac/candidate/Sources)" = server/src/machine_translator.cc
expect "the fake servers and executables compile$([ -s "$tf/cc.txt" ] && printf ' (%s)' "$(/usr/bin/head -n 2 "$tf/cc.txt" | /usr/bin/tr '\n' ' ')")" \
    bash -c 'for f in "$@"; do [ -s "$f" ] || exit 1; done' _ "$tf/server" "$tf/server.other" "$tf/stock" "$tf/noparent" "$tf/noprefix" "$tf/builtpath" "$tf/x86" "$tf/fat" "$tf/newer" "$tf/rpath" "$tf/dylib" "$tf/linked" "$tf/exe-tr" "$tf/exe-notr" "$tf/exe-nopath"

# The fake llama.cpp: a LICENSE, and a text with the expected words where each licence is read.
fake_llama() { # folder
    local d=$1
    /bin/mkdir -p "$d/vendor/cpp-httplib" "$d/vendor/nlohmann" "$d/vendor/miniaudio" "$d/vendor/stb" "$d/vendor/sheredom" \
        "$d/vendor/hash/xxhash" "$d/vendor/hash/sha1" "$d/vendor/hash/sha256" "$d/vendor/hash/rotate-bits" "$d/licenses" "$d/common" \
        "$d/ggml/src/ggml-cpu/llamafile" "$d/src" "$d/tools/ui/vendors"
    printf 'MIT License (llama.cpp, fake, check_scripts.sh)\n' >"$d/LICENSE"
    : >"$d/vendor/CMakeLists.txt"
    printf 'Copyright (fake cpp-httplib)\n' >"$d/vendor/cpp-httplib/LICENSE"
    printf 'Niels Lohmann (fake)\n' >"$d/licenses/LICENSE-jsonhpp"
    printf '/*\nThis software is available as a choice of the following licenses (fake)\n*/\n' >"$d/vendor/miniaudio/miniaudio.h"
    printf '/* This software is available under 2 licenses (fake) */\n' >"$d/vendor/stb/stb_image.h"
    printf '/* This is free and unencumbered software (fake) */\n' >"$d/vendor/sheredom/subprocess.h"
    printf '/* BSD 2-Clause License (fake) */\n' >"$d/vendor/hash/xxhash/xxhash.h"
    printf '/* 100%% Public Domain (fake) */\n' >"$d/vendor/hash/sha1/sha1.c"
    printf '/* Public domain (fake) */\n' >"$d/vendor/hash/sha256/sha256.c"
    printf 'MIT License\n\nCopyright (c) William Casarin (fake)\n' >"$d/vendor/hash/rotate-bits/LICENSE.md"
    printf '// SPDX-FileCopyrightText: Bjoern Hoehrmann (fake)\n// SPDX-FileCopyrightText: Florian Loitsch (fake)\n// SPDX-License-Identifier: MIT\n' >"$d/vendor/nlohmann/json.hpp"
    # Licence files that are accepted: their terms are quoted from the code, or the web UI (not built).
    printf 'fake\n' >"$d/vendor/hash/sha256/LICENSE"
    printf 'fake\n' >"$d/vendor/hash/xxhash/LICENSE"
    printf 'fake\n' >"$d/tools/ui/vendors/LICENSE"
    printf '/* released into the public domain (fake) */\n' >"$d/common/base64.hpp"
    printf '// Copyright Mozilla Foundation (fake)\n\nint x;\n' >"$d/ggml/src/ggml-cpu/llamafile/sgemm.cpp"
    printf '// MIT licensed. Copyright (fake)\n' >"$d/ggml/src/ggml-cpu/ops.cpp"
    printf '// [MIT License] (fake)\n' >"$d/src/llama-vocab.cpp"
}
fake_llama "$tf/llama"
# The language packs and the release's manifest.
fixtures="$src_root/mac/ime/Tests/headless/fixtures"
/bin/mkdir -p "$tf/packs"
for id in zh-en en-zh; do
    /usr/bin/python3 -I "$fixtures/make_gloss.py" "$fixtures/m6_$id.gloss.tsv" "$tf/packs/glossary-$id.v1.gloss"
done
/bin/cat >"$tf/manifest.py" <<'EOF_MANIFEST'
# check_scripts.sh: manifest.py FOLDER OUT, the glossary.json of the packs in FOLDER.
import hashlib, json, struct, sys
folder, out = sys.argv[1:3]
packs = []
for source, target in (("zh", "en"), ("en", "zh")):
    name = "glossary-%s-%s.v1.gloss" % (source, target)
    data = open(folder + "/" + name, "rb").read()
    packs.append({"id": source + "-" + target, "source": source, "target": target, "file": name,
                  "size": len(data), "sha256": hashlib.sha256(data).hexdigest(),
                  "version": struct.unpack_from("<I", data, 12)[0], "format": 1,
                  "entries": struct.unpack_from("<I", data, 32)[0]})
json.dump({"packs": packs}, open(out, "w"))
EOF_MANIFEST
/usr/bin/python3 -I "$tf/manifest.py" "$tf/packs" "$tf/glossary.json"
expect "the fake packs and their manifest are made" test -s "$tf/packs/glossary-zh-en.v1.gloss" -a -s "$tf/packs/glossary-en-zh.v1.gloss" -a -s "$tf/glossary.json"

# tr_app FOLDER EXE: a fake app of the channel with that executable and a data folder (make_app gives
# it the licences, the two the translation notices name among them); sets tr_the_app.
tr_app() {
    make_app "$1" "$bundle" "$name" 0.1.0
    tr_the_app="$1/$name.app"
    /bin/cp "$tf/$2" "$tr_the_app/Contents/MacOS/$name"
    /bin/mkdir -p "$tr_the_app/Contents/Resources/$data_subdir" "$tr_the_app/Contents/Resources/licenses"
    printf '{}\n' >"$tr_the_app/Contents/Resources/$data_subdir/default.json"
    if [ -n "${tr_prep:-}" ]; then "$tr_prep" "$tr_the_app"; fi
    /usr/bin/codesign --force --sign - --identifier "$bundle" "$tr_the_app" >/dev/null 2>&1
}
no_tr_env=(-u ZHIYI_LLAMA_SERVER -u ZHIYI_LLAMA_DIR -u ZHIYI_GLOSSARY_DIR -u ZHIYI_GLOSSARY_MANIFEST)
# translate SCRIPT FOLDER EXE [env...]: build_app.sh --embed-translation on a fresh fake app; sets
# tr_status. SCRIPT is a path.
translate() {
    local script=$1 folder=$2 exe=$3
    shift 3
    tr_app "$folder" "$exe"
    env "${no_tr_env[@]}" "$@" "$script" --embed-translation "$tr_the_app" >"$folder.txt" 2>&1
    tr_status=$?
}
build_sh="$pkg/build_app.sh"
tr_vars() { # server [llama folder] [packs folder] [manifest]: sets with_tr, the four variables
    with_tr=(ZHIYI_LLAMA_SERVER="$1" ZHIYI_LLAMA_DIR="${2:-$tf/llama}" ZHIYI_GLOSSARY_DIR="${3:-$tf/packs}" ZHIYI_GLOSSARY_MANIFEST="${4:-$tf/glossary.json}")
}
tr_vars "$tf/server"
good_tr=("${with_tr[@]}")

# The same program: equal bytes once both signatures are taken off.
same_program() { # file, file
    /bin/cp "$1" "$tf/a.bin" && /bin/cp "$2" "$tf/b.bin" || return 1
    /usr/bin/codesign --remove-signature "$tf/a.bin" 2>/dev/null
    /usr/bin/codesign --remove-signature "$tf/b.bin" 2>/dev/null
    /usr/bin/cmp -s "$tf/a.bin" "$tf/b.bin"
}
same_packs() { # app
    local id
    [ "$(LC_ALL=C /bin/ls -A "$1/$gloss_rel" 2>/dev/null | /usr/bin/tr '\n' ' ')" = "en-zh.gloss zh-en.gloss " ] || return 1
    for id in zh-en en-zh; do
        /usr/bin/cmp -s "$tf/packs/glossary-$id.v1.gloss" "$1/$gloss_rel/$id.gloss" || return 1
        [ "$(/usr/bin/stat -f %Lp "$1/$gloss_rel/$id.gloss")" = 644 ] || return 1
    done
}
tr_licences() { # app
    local licenses="$1/Contents/Resources/licenses" title
    /usr/bin/cmp -s "$tf/llama/LICENSE" "$licenses/llama.cpp-LICENSE.txt" &&
        /usr/bin/cmp -s "$pkg/translation/zhiyi-mt-NOTICE.txt" "$licenses/zhiyi-mt-NOTICE.txt" &&
        /usr/bin/cmp -s "$pkg/translation/glossary-NOTICE.txt" "$licenses/glossary-NOTICE.txt" || return 1
    for title in cpp-httplib nlohmann miniaudio stb_image subprocess.h xxHash SHA-1 SHA-256 base64 'llamafile sgemm' YaRN ggllm.cpp \
        rotate-bits 'William Casarin (fake)' 'Bjoern Hoehrmann (fake)' 'Florian Loitsch (fake)'; do
        /usr/bin/grep -q -F -- "$title" "$licenses/llama-server-ThirdPartyNotices.txt" || return 1
    done
}
no_tr_files() { # app
    local f
    [ ! -e "$1/$server_rel" ] && [ ! -e "$1/$gloss_rel" ] || return 1
    for f in llama.cpp-LICENSE.txt llama-server-ThirdPartyNotices.txt zhiyi-mt-NOTICE.txt glossary-NOTICE.txt; do
        [ ! -e "$1/Contents/Resources/licenses/$f" ] || return 1
    done
}

translate "$build_sh" "$st/tr1" exe-tr "${good_tr[@]}"
tr1_app=$tr_the_app
expect "--embed-translation exits 0 ($(/usr/bin/tail -n 1 "$st/tr1.txt"))" test "$tr_status" -eq 0
expect "$server_rel is a plain executable file of mode 755" test -f "$tr1_app/$server_rel" -a ! -L "$tr1_app/$server_rel" -a "$(/usr/bin/stat -f %Lp "$tr1_app/$server_rel")" = 755
expect "Contents/Helpers holds llama-server and nothing else (no settings program in this fake app)" test "$(/bin/ls -A "$tr1_app/Contents/Helpers")" = llama-server
expect "it is the program of ZHIYI_LLAMA_SERVER (the same bytes without the signatures)" same_program "$tf/server" "$tr1_app/$server_rel"
expect_fail "control: another build is not the same program" same_program "$tf/server.other" "$tr1_app/$server_rel"
expect "it is signed with its own identifier ($server_id)" test "$(sig_id "$tr1_app/$server_rel")" = "$server_id"
expect "its signature verifies" /usr/bin/codesign --verify --strict "$tr1_app/$server_rel"
expect "codesign --verify --deep --strict passes on the app" /usr/bin/codesign --verify --deep --strict "$tr1_app"
expect "the app's seal covers llama-server" /usr/bin/grep -q -a "Helpers/llama-server" "$tr1_app/Contents/_CodeSignature/CodeResources"
expect "the packs are at $gloss_rel/<id>.gloss, the bytes of the released files, mode 644" same_packs "$tr1_app"
expect "llama.cpp's licence, those of what it vendors, and the model's and the packs' notices are there" tr_licences "$tr1_app"
expect "no translation model is in the app" test -z "$(/usr/bin/find "$tr1_app" -iname '*.gguf')"
expect "the sizes are printed" test "$(/usr/bin/grep -c '^embedded   ' "$st/tr1.txt")" = 3
env "${no_tr_env[@]}" "${good_tr[@]}" "$build_sh" --embed-translation "$tr1_app" >"$scratch/tr1b.txt" 2>&1
expect "--embed-translation again on the same app exits 0, the same files, verifies" test $? -eq 0 -a "$(same_packs "$tr1_app" && same_program "$tf/server" "$tr1_app/$server_rel" && echo same)" = same -a -z "$(/usr/bin/codesign --verify --deep --strict "$tr1_app" 2>&1)"
# Without the variables, on an app that had a translator (and whose engine was built without it).
had_translation() { # new folder: a copy of tr1 with the executable built without translation
    /usr/bin/ditto "$st/tr1" "$1"
    tr_the_app="$1/$name.app"
    /bin/cp "$tf/exe-notr" "$tr_the_app/Contents/MacOS/$name"
}
had_translation "$st/tr2"
env "${no_tr_env[@]}" "$build_sh" --embed-translation "$tr_the_app" >"$st/tr2.txt" 2>&1
expect "without the variables on an app that had a translator: exits 0 ($(/usr/bin/tail -n 1 "$st/tr2.txt"))" test $? -eq 0
expect "... no server, no packs, no translation licence left, no empty Helpers folder" test "$(no_tr_files "$tr_the_app" && echo none)" = none -a ! -e "$tr_the_app/Contents/Helpers"
expect "... the other licences stay and the app verifies" test -f "$tr_the_app/Contents/Resources/licenses/Apache-2.0.txt" -a -z "$(/usr/bin/codesign --verify --deep --strict "$tr_the_app" 2>&1)"
translate "$build_sh" "$st/tr3" exe-notr
expect "without the variables on a fresh app: exits 0 and none of it" test "$tr_status" -eq 0 -a "$(no_tr_files "$tr_the_app" && echo none)" = none -a -n "$(/usr/bin/grep -F 'translation: none' "$st/tr3.txt")"

# An app without llama-server (the advanced model runs it too) is a test build and says so.
test_mark() { plist_value "$1" ZhiyiTestBuild; }
expect "an app without llama-server is marked as a test build, in Info.plist and in what is said" test "$(test_mark "$tr_the_app")" = true -a -n "$(/usr/bin/grep -F 'TEST BUILD' "$st/tr3.txt")"
expect "an app with llama-server is not" test -z "$(test_mark "$tr1_app")" -a -z "$(/usr/bin/grep -F 'TEST BUILD' "$st/tr1.txt")"
/usr/bin/ditto "$st/tr3" "$st/tr4"
/bin/cp "$tf/exe-tr" "$st/tr4/$name.app/Contents/MacOS/$name"
env "${no_tr_env[@]}" "${good_tr[@]}" "$build_sh" --embed-translation "$st/tr4/$name.app" >"$st/tr4.txt" 2>&1
expect "a test build that gets llama-server is no longer marked" test $? -eq 0 -a -z "$(test_mark "$st/tr4/$name.app")"
make_mutant build_app.sh build_app.nomark.sh -e 's/^        plutil -insert "\$TEST_BUILD_KEY" .*$/        :/'
translate "$pkg/build_app.nomark.sh" "$st/trnm" exe-notr
expect "mutant (a test build not marked): the script's own verification refuses it" test "$tr_status" -ne 0 -a -n "$(/usr/bin/grep -F 'does not say ZhiyiTestBuild' "$st/trnm.txt")"
make_mutant build_app.sh build_app.keepmark.sh -e 's/^    plutil -remove "\$TEST_BUILD_KEY" .*$/    :/'
add_test_mark() { /usr/bin/plutil -insert ZhiyiTestBuild -bool true "$1/Contents/Info.plist"; }
tr_prep=add_test_mark
translate "$pkg/build_app.keepmark.sh" "$st/trkm" exe-tr "${good_tr[@]}"
expect "mutant (the mark kept on an app with llama-server): the script's own verification refuses it" test "$tr_status" -ne 0 -a -n "$(/usr/bin/grep -F 'but the app has llama-server' "$st/trkm.txt")"
tr_prep=
# The release channel: refused without llama-server, unless a test build is asked for.
rel_translate() { # script, folder, exe, env...: --embed-translation on a fake release app; sets tr_status, tr_the_app
    local script=$1 folder=$2 exe=$3 rel_id
    shift 3
    rel_id=$(ZHIYI_CHANNEL=release "$pkg/product_env.sh" get BUNDLE_ID)
    make_app "$folder" "$rel_id" "$rel_name" 0.1.0
    tr_the_app="$folder/$rel_name.app"
    /bin/cp "$tf/$exe" "$tr_the_app/Contents/MacOS/$rel_name"
    /bin/mkdir -p "$tr_the_app/Contents/Resources/$data_subdir"
    printf '{}\n' >"$tr_the_app/Contents/Resources/$data_subdir/default.json"
    seal "$tr_the_app" "$rel_id"
    env "${no_tr_env[@]}" ZHIYI_CHANNEL=release "$@" "$script" --embed-translation "$tr_the_app" >"$folder.txt" 2>&1
    tr_status=$?
}
rel_translate "$build_sh" "$st/trr1" exe-notr
expect "release channel without llama-server: refused, and the app was not changed" test "$tr_status" -ne 0 -a -n "$(/usr/bin/grep -F 'a release app needs llama-server' "$st/trr1.txt")" -a -z "$(test_mark "$tr_the_app")" -a -z "$(/usr/bin/codesign --verify --deep --strict "$tr_the_app" 2>&1)"
rel_translate "$build_sh" "$st/trr2" exe-notr ZHIYI_TEST_BUILD=1
expect "release channel with ZHIYI_TEST_BUILD=1: a build marked as a test build" test "$tr_status" -eq 0 -a "$(test_mark "$tr_the_app")" = true
rel_translate "$build_sh" "$st/trr3" exe-tr "${good_tr[@]}"
expect "release channel with llama-server: exits 0, no mark" test "$tr_status" -eq 0 -a -z "$(test_mark "$tr_the_app")"
make_mutant build_app.sh build_app.norelgate.sh -e 's/^        die "a release app needs llama-server .*$/        :/'
rel_translate "$pkg/build_app.norelgate.sh" "$st/trr4" exe-notr
expect "mutant (the release channel not asking for llama-server): it exits 0, so the refusal above can fail" test "$tr_status" -eq 0
env "${no_tr_env[@]}" ZHIYI_CHANNEL=release ZHIYI_BUILD_DIR="$scratch/trfull/build" "$build_sh" "$st/trfull" >"$scratch/trfull.txt" 2>&1
trfull_status=$?
expect "the full release build without llama-server stops before CMake, with the message" test "$trfull_status" -ne 0 -a -n "$(/usr/bin/grep -F 'a release app needs llama-server' "$scratch/trfull.txt")" -a -z "$(/usr/bin/grep -F '(CMake)' "$scratch/trfull.txt")" -a ! -e "$scratch/trfull/build/CMakeCache.txt"

# Refusals: a clear message, and the app is not changed (the inputs are checked before anything).
tr_refused() { # description, message (fixed string), script folder exe env...
    local description=$1 message=$2
    shift 2
    translate "$@"
    if [ "$tr_status" -ne 0 ] && /usr/bin/grep -q -F -- "$message" "$2.txt"; then ok "$description"; else bad "$description (status $tr_status: $(/usr/bin/tail -n 1 "$2.txt"))"; fi
}
tr_unchanged() { no_tr_files "$tr_the_app" && /usr/bin/codesign --verify --deep --strict "$tr_the_app" 2>/dev/null; }
n=0
refuse_server() { # description, message, server
    n=$((n + 1))
    tr_vars "$3"
    tr_refused "$1: refused" "$2" "$build_sh" "$st/trs$n" exe-tr "${with_tr[@]}"
    expect "... and the app was not changed" tr_unchanged
}
refuse_server "a server that is not there" "is not a file" "$tf/nothing"
refuse_server "a text file as server" "is not a Mach-O file" "$tf/text"
refuse_server "an x86_64 server" "is for 'x86_64', not arm64 only" "$tf/x86"
refuse_server "a universal server" "not arm64 only" "$tf/fat"
refuse_server "a library instead of a program" "is not an executable program" "$tf/dylib"
refuse_server "a server for a newer macOS than MIN_MACOS" "newer than MIN_MACOS" "$tf/newer"
refuse_server "a server that links a library outside the system" "links something outside the system" "$tf/linked"
refuse_server "a server with an rpath" "has an rpath" "$tf/rpath"
refuse_server "a server with a path of a build folder in it" "contains the path '/private/tmp'" "$tf/builtpath"
refuse_server "llama-server without the patch" "lacks 'ZHIYI_PARENT_PID'" "$tf/stock"
refuse_server "a server without the watch of its parent" "lacks 'ZHIYI_PARENT_PID'" "$tf/noparent"
refuse_server "a server without the shared prefix" "lacks 'shared_prefix'" "$tf/noprefix"
refuse_server "a server of 1.9.2, without the scores" "lacks 'zhiyi.shared_token_count'" "$tf/noscore"
tr_refused "ZHIYI_LLAMA_SERVER alone: refused" "ZHIYI_LLAMA_SERVER is set but ZHIYI_LLAMA_DIR is not" "$build_sh" "$st/tra1" exe-tr ZHIYI_LLAMA_SERVER="$tf/server"
tr_refused "no ZHIYI_GLOSSARY_DIR: refused" "ZHIYI_GLOSSARY_DIR is not" "$build_sh" "$st/tra2" exe-tr ZHIYI_LLAMA_SERVER="$tf/server" ZHIYI_LLAMA_DIR="$tf/llama" ZHIYI_GLOSSARY_MANIFEST="$tf/glossary.json"
tr_refused "no ZHIYI_GLOSSARY_MANIFEST: refused" "ZHIYI_GLOSSARY_MANIFEST is not" "$build_sh" "$st/tra3" exe-tr ZHIYI_LLAMA_SERVER="$tf/server" ZHIYI_LLAMA_DIR="$tf/llama" ZHIYI_GLOSSARY_DIR="$tf/packs"
tr_refused "the packs without the server: refused" "is set without ZHIYI_LLAMA_SERVER" "$build_sh" "$st/tra4" exe-notr ZHIYI_GLOSSARY_DIR="$tf/packs"
tr_vars server
tr_refused "a relative server path: refused" "must be an absolute path" "$build_sh" "$st/tra5" exe-tr "${with_tr[@]}"
# llama.cpp's licences.
llama_case() { # new folder name: a fake llama.cpp to damage; sets with_tr
    fake_llama "$tf/$1"
    tr_vars "$tf/server" "$tf/$1"
}
llama_case llama-nolicence; /bin/rm -f "${tf:?}/llama-nolicence/LICENSE"
tr_refused "llama.cpp without LICENSE: refused" "ZHIYI_LLAMA_DIR has no LICENSE" "$build_sh" "$st/trl1" exe-tr "${with_tr[@]}"
llama_case llama-newvendor; /bin/mkdir "$tf/llama-newvendor/vendor/zy-new-library"
tr_refused "llama.cpp vendors something unknown: refused, naming it" "has no licence for: zy-new-library" "$build_sh" "$st/trl2" exe-tr "${with_tr[@]}"
expect "... and the app was not changed" tr_unchanged
llama_case llama-newlicence; printf 'x\n' >"$tf/llama-newlicence/licenses/LICENSE-zy-new"
tr_refused "llama.cpp has a licence file the list does not know: refused" "has no licence for: LICENSE-zy-new" "$build_sh" "$st/trl3" exe-tr "${with_tr[@]}"
# At any depth: code or a licence file added inside a folder that is known.
llama_case llama-newhash; /bin/mkdir "$tf/llama-newhash/vendor/hash/zy-new-lib"; printf 'x\n' >"$tf/llama-newhash/vendor/hash/zy-new-lib/LICENSE"
tr_refused "a new library under vendor/hash: refused, naming it" "has no licence for: vendor/hash/zy-new-lib" "$build_sh" "$st/trl6" exe-tr "${with_tr[@]}"
expect "... and the app was not changed" tr_unchanged
llama_case llama-deeplicence; printf 'x\n' >"$tf/llama-deeplicence/vendor/hash/sha1/LICENSE.md"
deep_licence=("${with_tr[@]}")
tr_refused "a licence file inside a known library: refused, naming it" "not quoted: vendor/hash/sha1/LICENSE.md" "$build_sh" "$st/trl7" exe-tr "${deep_licence[@]}"
expect "... and the app was not changed" tr_unchanged
llama_case llama-deepcopying; /bin/mkdir -p "$tf/llama-deepcopying/ggml/src/zy-lib"; printf 'x\n' >"$tf/llama-deepcopying/ggml/src/zy-lib/COPYING"
tr_refused "a COPYING file deep in ggml: refused, naming it" "not quoted: ggml/src/zy-lib/COPYING" "$build_sh" "$st/trl8" exe-tr "${with_tr[@]}"
llama_case llama-norotate; /bin/rm -f "${tf:?}/llama-norotate/vendor/hash/rotate-bits/LICENSE.md"
tr_refused "the licence of rotate-bits is gone: refused, naming it" "ZHIYI_LLAMA_DIR has no vendor/hash/rotate-bits/LICENSE.md" "$build_sh" "$st/trl9" exe-tr "${with_tr[@]}"
llama_case llama-otherspdx; printf '// SPDX-License-Identifier: Apache-2.0\n' >>"$tf/llama-otherspdx/vendor/nlohmann/json.hpp"
tr_refused "json.hpp names a licence other than MIT: refused" "vendor/nlohmann/json.hpp of ZHIYI_LLAMA_DIR has no licence text" "$build_sh" "$st/trl10" exe-tr "${with_tr[@]}"
llama_case llama-nostb; /bin/rm -f "${tf:?}/llama-nostb/vendor/stb/stb_image.h"
tr_refused "a source with a licence is gone: refused, naming it" "ZHIYI_LLAMA_DIR has no vendor/stb/stb_image.h" "$build_sh" "$st/trl4" exe-tr "${with_tr[@]}"
llama_case llama-notext; printf '/* nothing */\n' >"$tf/llama-notext/vendor/miniaudio/miniaudio.h"
tr_refused "a source without its licence text: refused" "has no licence text saying" "$build_sh" "$st/trl5" exe-tr "${with_tr[@]}"
# The language packs.
pack_case() { # new folder name: a copy of the packs and the manifest to damage; sets with_tr
    /usr/bin/ditto "$tf/packs" "$tf/$1"; /bin/cp "$tf/glossary.json" "$tf/$1.json"
    tr_vars "$tf/server" "$tf/llama" "$tf/$1" "$tf/$1.json"
}
edit_manifest() { # manifest, python statement on the pack p of en-zh (d is the whole document)
    /usr/bin/python3 -I -c 'import json,sys; f=sys.argv[1]; d=json.load(open(f)); p=[e for e in d["packs"] if e["id"]=="en-zh"][0]; exec(sys.argv[2]); json.dump(d, open(f,"w"))' "$1" "$2"
}
change_last_byte() { /usr/bin/python3 -I -c 'import sys; p=sys.argv[1]; d=bytearray(open(p,"rb").read()); d[-1]^=1; open(p,"wb").write(d)' "$1"; }
pack_case p-missing; /bin/rm -f "${tf:?}/p-missing/glossary-en-zh.v1.gloss"
tr_refused "a pack is missing: refused, naming it" "the language pack en-zh is missing" "$build_sh" "$st/trp1" exe-tr "${with_tr[@]}"
expect "... and the app was not changed" tr_unchanged
pack_case p-longer; printf 'x' >>"$tf/p-longer/glossary-en-zh.v1.gloss"
tr_refused "a pack of another size: refused" "bytes, the manifest says" "$build_sh" "$st/trp2" exe-tr "${with_tr[@]}"
pack_case p-changed; change_last_byte "$tf/p-changed/glossary-en-zh.v1.gloss"
changed_pack=("${with_tr[@]}")
tr_refused "a pack with a changed byte: refused (SHA-256)" "is not the manifest's" "$build_sh" "$st/trp3" exe-tr "${changed_pack[@]}"
pack_case p-version; edit_manifest "$tf/p-version.json" 'p["version"]=2'
tr_refused "a pack whose header is not what the manifest says: refused" "the header of glossary-en-zh.v1.gloss is not" "$build_sh" "$st/trp4" exe-tr "${with_tr[@]}"
pack_case p-unlisted; edit_manifest "$tf/p-unlisted.json" 'd["packs"].remove(p)'
tr_refused "a pack the manifest does not list: refused" "the manifest lists en-zh 0 times" "$build_sh" "$st/trp5" exe-tr "${with_tr[@]}"
pack_case p-notjson; printf 'not json\n' >"$tf/p-notjson.json"
tr_refused "a manifest that is not one: refused" "is not a glossary.json" "$build_sh" "$st/trp6" exe-tr "${with_tr[@]}"
# The app itself.
tr_refused "an engine built without translation: refused" "it was not built with ZHIYI_TRANSLATION" "$build_sh" "$st/trx1" exe-notr "${good_tr[@]}"
tr_refused "an engine that does not look for the server: refused" "it does not look for the server there" "$build_sh" "$st/trx6" exe-nopath "${good_tr[@]}"
tr_refused "no translator given, but an engine built with translation: refused" "but no translator was given" "$build_sh" "$st/trx2" exe-tr
# ... and on an app that has its translator, before anything of it is touched.
had_all() { # new folder: a copy of tr1, and the same again to compare with
    /bin/rm -rf "$1" "$1.before"
    /usr/bin/ditto "$st/tr1" "$1"
    /usr/bin/ditto "$st/tr1" "$1.before"
    tr_the_app="$1/$name.app"
}
had_all "$st/trx3"
env "${no_tr_env[@]}" "$build_sh" --embed-translation "$tr_the_app" >"$st/trx3.txt" 2>&1
expect "--embed-translation without variables on an app with a translator: refused, saying nothing was changed" test $? -ne 0 -a -n "$(/usr/bin/grep -F '(nothing was changed)' "$st/trx3.txt")"
expect "... and the app is as it was: server, packs, licences, signature" /usr/bin/diff -r "$st/trx3.before" "$st/trx3"
make_mutant build_app.sh build_app.lategate.sh -e '/^    die "the executable has \$TRANSLATION_MARKER (built with ZHIYI_TRANSLATION), but no translator was given: set /s/die .*$/true/'
had_all "$st/trx4"
env "${no_tr_env[@]}" "$pkg/build_app.lategate.sh" --embed-translation "$tr_the_app" >"$st/trx4.txt" 2>&1
expect "mutant (not refused first): the translator is removed before the failure, so the check above can fail" test $? -ne 0 -a ! -e "$tr_the_app/$server_rel"
/bin/rm -rf "$st/trx3.before" "$st/trx4.before"
no_data() { /bin/rm -f "${1:?}/Contents/Resources/${data_subdir:?}/default.json"; /bin/rmdir "$1/Contents/Resources/$data_subdir"; }
tr_prep=no_data
tr_refused "an app without the data folder: refused" "no data folder in the app" "$build_sh" "$st/trx3" exe-tr "${good_tr[@]}"
add_model() { printf 'fake model\n' >"$1/Contents/Resources/zhiyi-mt-fake.gguf"; }
tr_prep=add_model
tr_refused "a translation model inside the app: refused" "the app holds a translation model" "$build_sh" "$st/trx4" exe-tr "${good_tr[@]}"
no_apache() { /bin/rm -f "${1:?}/Contents/Resources/licenses/Apache-2.0.txt"; }
tr_prep=no_apache
tr_refused "the licence text a notice names is not in the app: refused" "the licences lack licenses/Apache-2.0.txt" "$build_sh" "$st/trx5" exe-tr "${good_tr[@]}"
tr_prep=
# The full build checks the inputs before CMake runs.
tr_vars "$tf/stock"
env "${no_tr_env[@]}" "${with_tr[@]}" ZHIYI_BUILD_DIR="$scratch/tfull/build" "$build_sh" "$st/tfull" >"$scratch/tfull.txt" 2>&1
tfull_status=$?
expect "the full build with a server without the patch stops before CMake, with the message" test "$tfull_status" -ne 0 -a -n "$(/usr/bin/grep -F "lacks 'ZHIYI_PARENT_PID'" "$scratch/tfull.txt")" -a -z "$(/usr/bin/grep -F '(CMake)' "$scratch/tfull.txt")" -a ! -e "$scratch/tfull/build/CMakeCache.txt"
# SIGN_IDENTITY reaches llama-server's codesign call, which comes before the app's.
/bin/rm -f "${scratch:?}/sign.log"
translate "$build_sh" "$st/tri" exe-tr "${good_tr[@]}" PATH="$fake_bin:$PATH" SIGN_IDENTITY="$fake_identity" ZHIYI_CHECK_CODESIGN_LOG="$scratch/sign.log"
expect "SIGN_IDENTITY: llama-server, then the app, both with SIGN_IDENTITY ($(signed_as "$scratch/sign.log" "$st/tri" | /usr/bin/tr '\n' ';'))" test "$tr_status" -eq 0 -a "$(signed_as "$scratch/sign.log" "$st/tri")" = "$fake_identity $name.app/$server_rel
$fake_identity $name.app"

# The other modes that sign: llama-server is signed again, inside out, and checked.
# add_server_from APP FILE: that program as the app's llama-server, signed under another identifier.
add_server_from() {
    /bin/mkdir -p "$1/Contents/Helpers"
    /bin/cp "$2" "$1/$server_rel"; /bin/chmod 755 "$1/$server_rel"
    sign_as zy.check.other "$1/$server_rel"
    seal "$1"
}
add_good_server() { add_server_from "$1" "$tf/server"; }
add_stock_server() { add_server_from "$1" "$tf/stock"; }
add_closed_server() { add_server_from "$1" "$tf/server"; /bin/chmod 700 "$1/$server_rel"; }
/bin/rm -f "${scratch:?}/sign.log"
nest_prep=add_good_server
nest build_app.sh "$st/trn1" PATH="$fake_bin:$PATH" SIGN_IDENTITY="$fake_identity" ZHIYI_CHECK_CODESIGN_LOG="$scratch/sign.log"
expect "--nest-settings on an app with llama-server: exits 0 ($(/usr/bin/tail -n 1 "$st/trn1.txt"))" test "$nest_status" -eq 0
expect "... llama-server has its identifier again, the app verifies deep and strict" test "$(sig_id "$nest_app/$server_rel")" = "$server_id" -a -z "$(/usr/bin/codesign --verify --deep --strict "$nest_app" 2>&1)"
expect "... signed in this order with SIGN_IDENTITY: llama-server, the settings program, the app" test "$(signed_as "$scratch/sign.log" "$st/trn1")" = "$fake_identity $name.app/$server_rel
$fake_identity $name.app/$settings_rel
$fake_identity $name.app"
expect "... and it was checked" /usr/bin/grep -q -F "llama-server: $server_rel, $server_id, signed" "$st/trn1.txt"
nest_prep=add_stock_server
nest build_app.sh "$st/trn2"
expect "--nest-settings on an app with a llama-server without the patch: refused" test "$nest_status" -ne 0 -a -n "$(/usr/bin/grep -F "lacks 'ZHIYI_PARENT_PID'" "$st/trn2.txt")"
nest_prep=add_closed_server
nest build_app.sh "$st/trn3"
expect "--nest-settings on an app whose llama-server has mode 700: refused" test "$nest_status" -ne 0 -a -n "$(/usr/bin/grep -F 'has mode 700, not 755' "$st/trn3.txt")"
nest_prep=
laya_on() { # script, new folder, server file: --embed-laya (no model) on an app with that server
    tr_app "$2" exe-notr
    add_server_from "$tr_the_app" "$3"
    env -u LAYA_ORT_DIR -u ZHIYI_LAYA_MODEL_DIR -u ZHIYI_NGRAM_PATH "${no_tr_env[@]}" "$pkg/$1" --embed-laya "$tr_the_app" >"$2.txt" 2>&1
    tr_status=$?
}
laya_on build_app.sh "$st/try1" "$tf/server"
expect "--embed-laya on an app with llama-server: exits 0, its identifier again, the app verifies" test "$tr_status" -eq 0 -a "$(sig_id "$tr_the_app/$server_rel")" = "$server_id" -a -z "$(/usr/bin/codesign --verify --deep --strict "$tr_the_app" 2>&1)" -a -n "$(/usr/bin/grep -F "llama-server: $server_rel, $server_id, signed" "$st/try1.txt")"
laya_on build_app.sh "$st/try2" "$tf/stock"
expect "--embed-laya on an app with a llama-server without the patch: refused" test "$tr_status" -ne 0 -a -n "$(/usr/bin/grep -F "lacks 'ZHIYI_PARENT_PID'" "$st/try2.txt")"

# make_pkg.sh: --resign signs llama-server again; without it the identifier and the mode must be right.
tr_pkg() { # script, app folder, new out folder, more arguments...: sets pkg_status, pkgd_app
    local script=$1 folder=$2 out=$3
    shift 3
    "$pkg/$script" --app "$folder/$name.app" --out-dir "$out" --version 3.0.0 "$@" >"$out.txt" 2>&1
    pkg_status=$?
    [ ! -f "$out/$name-v3.0.0.pkg" ] || /usr/sbin/pkgutil --expand-full "$out/$name-v3.0.0.pkg" "$out.x" >/dev/null 2>&1
    pkgd_app="$out.x/component.pkg/Payload/$name.app"
}
pkgd_ok() { # the app in the package: server mode 755, its identifier, signatures, packs
    [ "$(/usr/bin/stat -f %Lp "$pkgd_app/$server_rel")" = 755 ] && [ "$(sig_id "$pkgd_app/$server_rel")" = "$server_id" ] &&
        /usr/bin/codesign --verify --strict "$pkgd_app/$server_rel" && /usr/bin/codesign --verify --deep --strict "$pkgd_app" && same_packs "$pkgd_app"
}
# trk: tr1 with its server signed under another identifier, the app sealed again.
/usr/bin/ditto "$st/tr1" "$st/trk"
sign_as zy.check.other "$st/trk/$name.app/$server_rel"
seal "$st/trk/$name.app"
expect "control: that server has another identifier and the app verifies" test "$(sig_id "$st/trk/$name.app/$server_rel")" = zy.check.other -a -z "$(/usr/bin/codesign --verify --deep --strict "$st/trk/$name.app" 2>&1)"
tr_pkg make_pkg.sh "$st/tr1" "$scratch/trpk1"
expect "make_pkg.sh packages the app with the translator: server 755 and $server_id, packs, signatures" test "$pkg_status" -eq 0 -a "$(pkgd_ok >/dev/null 2>&1 && echo ok)" = ok
# An app without llama-server: packaged only when it is marked as a test build.
tr_pkg make_pkg.sh "$st/tr3" "$scratch/trpk8"
expect "make_pkg.sh packages a developer test build and says so" test "$pkg_status" -eq 0 -a -n "$(/usr/bin/grep -F 'TEST BUILD' "$scratch/trpk8.txt")"
/usr/bin/ditto "$st/tr3" "$st/trunm"
/usr/bin/plutil -remove ZhiyiTestBuild "$st/trunm/$name.app/Contents/Info.plist"
seal "$st/trunm/$name.app"
tr_pkg make_pkg.sh "$st/trunm" "$scratch/trpk9"
expect "make_pkg.sh refuses an app without llama-server that is not marked, no package" test "$pkg_status" -ne 0 -a -n "$(/usr/bin/grep -F 'the advanced model could not run' "$scratch/trpk9.txt")" -a ! -e "$scratch/trpk9/$name-v3.0.0.pkg"
make_mutant make_pkg.sh make_pkg.noserverrule.sh -e 's#^    die "the app has no Contents/Helpers/llama-server: .*$#    :#'
tr_pkg make_pkg.noserverrule.sh "$st/trunm" "$scratch/trpk10"
expect "mutant (llama-server not asked for): a package is made, so the refusal above can fail" test "$pkg_status" -eq 0
/usr/bin/ditto "$st/tr1" "$st/trmk"
add_test_mark "$st/trmk/$name.app"
seal "$st/trmk/$name.app"
tr_pkg make_pkg.sh "$st/trmk" "$scratch/trpk11"
expect "make_pkg.sh refuses an app with llama-server that is marked as a test build" test "$pkg_status" -ne 0 -a -n "$(/usr/bin/grep -F 'is marked as a test build' "$scratch/trpk11.txt")"
# In the release channel the package of a test build has another name.
rel_test="$st/trr2/$rel_name.app"
for hn in $(bash -c '. "$1"; zy_app_hant_missing /usr/bin/python3 "$2" "$3"' _ "$pkg/data_checks.sh" "$scratch" "$rel_test/Contents/Resources/$data_subdir"); do
    /bin/mkdir -p "$(/usr/bin/dirname "$rel_test/Contents/Resources/$data_subdir/$hn")"
    echo stand-in >"$rel_test/Contents/Resources/$data_subdir/$hn"
done
seal "$rel_test" "$(ZHIYI_CHANNEL=release "$pkg/product_env.sh" get BUNDLE_ID)"
/bin/mkdir -p "$st/trr2/dSYMs"
/usr/bin/xcrun dsymutil "$rel_test/Contents/MacOS/$rel_name" -o "$st/trr2/dSYMs/$rel_name.dSYM" >/dev/null 2>&1
env ZHIYI_CHANNEL=release "$pkg/make_pkg.sh" --app "$rel_test" --out-dir "$scratch/trpk12" --version 3.0.0 >"$scratch/trpk12.txt" 2>&1
expect "the package of a release test build is named -test and has no release name ($(/usr/bin/tail -n 1 "$scratch/trpk12.txt"))" test $? -eq 0 -a -f "$scratch/trpk12/$rel_name-v3.0.0-test.pkg" -a ! -e "$scratch/trpk12/$rel_name-v3.0.0.pkg"
tr_pkg make_pkg.sh "$st/trk" "$scratch/trpk2" --resign
expect "make_pkg.sh --resign signs llama-server as $server_id, whatever it was before" test "$pkg_status" -eq 0 -a "$(pkgd_ok >/dev/null 2>&1 && echo ok)" = ok
tr_pkg make_pkg.sh "$st/trk" "$scratch/trpk3"
expect "make_pkg.sh without --resign refuses a llama-server under another identifier, no package" test "$pkg_status" -ne 0 -a -n "$(/usr/bin/grep -F 'llama-server is not signed with the identifier' "$scratch/trpk3.txt")" -a ! -e "$scratch/trpk3/$name-v3.0.0.pkg"
/usr/bin/ditto "$st/tr1" "$st/trm"; /bin/chmod 700 "$st/trm/$name.app/$server_rel"
tr_pkg make_pkg.sh "$st/trm" "$scratch/trpk4"
expect "make_pkg.sh refuses a llama-server that is not mode 755" test "$pkg_status" -ne 0 -a -n "$(/usr/bin/grep -F 'not a plain file of mode 755' "$scratch/trpk4.txt")" -a ! -e "$scratch/trpk4/$name-v3.0.0.pkg"
make_mutant make_pkg.sh make_pkg.noserversign.sh -e 's#^        if \[ -e "\$APP_COPY/\${entry%%:\*}" \]; then$#        if [ -e "$APP_COPY/${entry%%:*}" ] \&\& [ "${entry%%:*}" != Contents/Helpers/llama-server ]; then#'
tr_pkg make_pkg.noserversign.sh "$st/trk" "$scratch/trpk5" --resign
expect "mutant (--resign leaves llama-server as it was): its own check refuses it" test "$pkg_status" -ne 0
make_mutant make_pkg.sh make_pkg.noservercheck.sh -e 's#^            die "\${rel\#\#\*/} is not signed with the identifier.*$#            true#'
tr_pkg make_pkg.noservercheck.sh "$st/trk" "$scratch/trpk6"
expect "mutant (the identifier not checked): a package with the other identifier is built, so the checks above can fail" test "$pkg_status" -eq 0 -a "$(sig_id "$pkgd_app/$server_rel")" = zy.check.other
make_mutant make_pkg.sh make_pkg.nomodecheck.sh -e 's#^            die "\$rel of the app is not a plain file of mode .*$#            true#'
tr_pkg make_pkg.nomodecheck.sh "$st/trm" "$scratch/trpk7"
expect "mutant (the mode not checked): a package is built, so the refusal above can fail" test "$pkg_status" -eq 0

# make_pkg.sh: what the licences of an embedded part say is compared with where they came from.
spoiled() { # app folder, new folder, licence file: a line added to it, the app sealed again
    /bin/rm -rf "$2"; /usr/bin/ditto "$1" "$2"
    printf 'changed\n' >>"$2/$name.app/Contents/Resources/licenses/$3"
    seal "$2/$name.app"
}
lic_pkg() { # script, app folder, [VAR=value...]: sets pkg_status; the output is in $scratch/licp.txt
    local script=$1 folder=$2
    shift 2
    /bin/rm -rf "$scratch/licp"
    env "$@" "$pkg/$script" --app "$folder/$name.app" --out-dir "$scratch/licp" --version 3.0.0 >"$scratch/licp.txt" 2>&1
    pkg_status=$?
}
lic_refused() { # licence file
    test "$pkg_status" -ne 0 -a ! -e "$scratch/licp/$name-v3.0.0.pkg" -a -n "$(/usr/bin/grep -F "licenses/$1 of the app is not" "$scratch/licp.txt")"
}
lic_pkg make_pkg.sh "$st/tr1" ZHIYI_LLAMA_DIR="$tf/llama"
expect "make_pkg.sh with ZHIYI_LLAMA_DIR: the translator's licences are those of their sources, a package" test "$pkg_status" -eq 0 -a -z "$(/usr/bin/grep -F 'not compared' "$scratch/licp.txt")"
for file in zhiyi-mt-NOTICE.txt glossary-NOTICE.txt; do
    spoiled "$st/tr1" "$st/trl" "$file"
    lic_pkg make_pkg.sh "$st/trl"
    expect "make_pkg.sh refuses an app whose $file is not the repository's" lic_refused "$file"
done
for file in llama.cpp-LICENSE.txt llama-server-ThirdPartyNotices.txt; do
    spoiled "$st/tr1" "$st/trl" "$file"
    lic_pkg make_pkg.sh "$st/trl" ZHIYI_LLAMA_DIR="$tf/llama"
    expect "make_pkg.sh with ZHIYI_LLAMA_DIR refuses an app whose $file is not what it gives" lic_refused "$file"
done
lic_pkg make_pkg.sh "$st/trl"
expect "... without ZHIYI_LLAMA_DIR there is nothing to compare it with: a package, and it says so" test "$pkg_status" -eq 0 -a -n "$(/usr/bin/grep -F 'licences of llama.cpp: not compared' "$scratch/licp.txt")"
make_mutant make_pkg.sh make_pkg.nocompare.sh -e 's#^    /usr/bin/cmp -s "\$2" "\$licenses/\$1" || die .*$#    :#' \
    -e '/^        \/usr\/bin\/cmp -s "\$WORK\/llama-notices.txt" /,+1s/.*/        :/'
for file in glossary-NOTICE.txt llama-server-ThirdPartyNotices.txt; do
    spoiled "$st/tr1" "$st/trl" "$file"
    lic_pkg make_pkg.nocompare.sh "$st/trl" ZHIYI_LLAMA_DIR="$tf/llama"
    expect "mutant (nothing compared): a package with a changed $file, so the refusals above can fail" test "$pkg_status" -eq 0
done
/bin/rm -rf "$st/trl" "$scratch/licp"

# The mutants of step 3c. Those that the script's own verification stops are tried with it taken out
# as well (-nv), so that the checks above are shown to catch them on their own.
notrv=(-e 's/^\( *\)verify_translation$/\1:/')
tr_mutant() { local m=$1; shift; make_mutant build_app.sh "build_app.$m.sh" "$@"; make_mutant build_app.sh "build_app.$m-nv.sh" "${notrv[@]}" "$@"; }
tr_mutant srvid -e 's#zy_sign "\$identity" "\$SERVER_ID" #zy_sign "$identity" "" #'
translate "$pkg/build_app.srvid.sh" "$st/tm1" exe-tr "${good_tr[@]}"
expect "mutant (llama-server signed without its identifier): the script's own verification refuses it" test "$tr_status" -ne 0
translate "$pkg/build_app.srvid-nv.sh" "$st/tm1v" exe-tr "${good_tr[@]}"
expect "mutant (no server identifier, own verification off): the identifier check above fails ($(sig_id "$tr_the_app/$server_rel"))" test "$tr_status" -eq 0 -a "$(sig_id "$tr_the_app/$server_rel")" != "$server_id"
srvlast=(-e 's#^        zy_sign "\$identity" "\$SERVER_ID" "\$app/\$SERVER_REL"$#        :#'
         -e 's#^    zy_sign "\$identity" "\$BUNDLE_ID" "\$app" "\$app" app$#    zy_sign "$identity" "$BUNDLE_ID" "$app" "$app" app; [ ! -e "$app/$SERVER_REL" ] || zy_sign "$identity" "$SERVER_ID" "$app/$SERVER_REL"#')
make_mutant build_app.sh build_app.srvlast.sh "${srvlast[@]}"
translate "$pkg/build_app.srvlast.sh" "$st/tm2" exe-tr "${good_tr[@]}"
expect "mutant (llama-server signed after the app): the script fails (its deep verification)" test "$tr_status" -ne 0
make_mutant build_app.sh build_app.srvlast-nv.sh "${notrv[@]}" "${nodeep[@]}" "${srvlast[@]}"
translate "$pkg/build_app.srvlast-nv.sh" "$st/tm2v" exe-tr "${good_tr[@]}"
expect "mutant (signed after the app, own verifications off): it exits 0 and the app's deep strict verification fails, so the check above can fail" test "$tr_status" -eq 0 -a -n "$(/usr/bin/codesign --verify --deep --strict "$tr_the_app" 2>&1)"
/bin/cp "$tf/server" "$tf/server.closed"; /bin/chmod 700 "$tf/server.closed"
tr_vars "$tf/server.closed"; closed_tr=("${with_tr[@]}")
translate "$build_sh" "$st/tm3c" exe-tr "${closed_tr[@]}"
expect "a server given with mode 700 is 755 in the app" test "$tr_status" -eq 0 -a "$(/usr/bin/stat -f %Lp "$tr_the_app/$server_rel")" = 755
tr_mutant nochmod -e 's#^    chmod 755 "\$app/\$SERVER_REL"$#    :#'
translate "$pkg/build_app.nochmod.sh" "$st/tm3" exe-tr "${closed_tr[@]}"
expect "mutant (no chmod 755): the script's own verification refuses it" test "$tr_status" -ne 0
translate "$pkg/build_app.nochmod-nv.sh" "$st/tm3v" exe-tr "${closed_tr[@]}"
expect "mutant (no chmod 755, own verification off): the mode check above fails" test "$tr_status" -eq 0 -a "$(/usr/bin/stat -f %Lp "$tr_the_app/$server_rel")" != 755
tr_mutant cutpack -e 's#^        cp "\$gloss_dir/\$file" "\$contents/\$GLOSS_REL/\$id.gloss"$#        head -c 120 "$gloss_dir/$file" >"$contents/$GLOSS_REL/$id.gloss"#'
translate "$pkg/build_app.cutpack.sh" "$st/tm4" exe-tr "${good_tr[@]}"
expect "mutant (the packs cut short): the script's own verification refuses it" test "$tr_status" -ne 0 -a -n "$(/usr/bin/grep -F 'cut or changed' "$st/tm4.txt")"
translate "$pkg/build_app.cutpack-nv.sh" "$st/tm4v" exe-tr "${good_tr[@]}"
expect "mutant (cut short, own verification off): the same-packs check above fails" test "$tr_status" -eq 0 -a "$(same_packs "$tr_the_app" && echo same)" != same
tr_mutant otherserver -e 's#^    cp "\$llama_server" "\$app/\$SERVER_REL"$#    cp "$llama_server.other" "$app/$SERVER_REL"#'
translate "$pkg/build_app.otherserver.sh" "$st/tm5" exe-tr "${good_tr[@]}"
expect "mutant (another program embedded): the script's own verification refuses it" test "$tr_status" -ne 0 -a -n "$(/usr/bin/grep -F 'is not the llama-server of ZHIYI_LLAMA_SERVER' "$st/tm5.txt")"
translate "$pkg/build_app.otherserver-nv.sh" "$st/tm5v" exe-tr "${good_tr[@]}"
expect "mutant (another program, own verification off): the same-program check above fails" test "$tr_status" -eq 0 -a "$(same_program "$tf/server" "$tr_the_app/$server_rel" && echo same)" != same
# A certificate's signature is pages larger than an ad-hoc one. A stand-in codesign makes every
# signature asked for with an identity that large (ad-hoc, with room reserved for it:
# --signature-size; no keychain is used): the comparison with ZHIYI_LLAMA_SERVER must still know the
# program, and still tell another.
big_bin="$scratch/fakebin-big"
/bin/mkdir -p "$big_bin"
cat >"$big_bin/codesign" <<'FAKE'
#!/bin/bash
# check_scripts.sh: a signing call with an identity signs ad-hoc, with a very large signature.
args=() pad=
while [ $# -gt 0 ]; do
    case $1 in --sign|-s) [ "$2" = - ] || pad=1; args+=(--sign -); shift 2; continue ;; esac
    args+=("$1"); shift
done
[ -z "$pad" ] || exec /usr/bin/codesign --signature-size 40000 "${args[@]}"
exec /usr/bin/codesign "${args[@]}"
FAKE
/bin/chmod +x "$big_bin/codesign"
large=(PATH="$big_bin:$PATH" SIGN_IDENTITY="$fake_identity")
signature_size() { /usr/bin/otool -l "$1" | /usr/bin/awk '$2 == "LC_CODE_SIGNATURE" { found = 1 } found && $1 == "datasize" { print $2; exit }'; }
translate "$build_sh" "$st/trbig1" exe-tr "${good_tr[@]}" "${large[@]}"
expect "llama-server signed with a signature as large as a certificate's: --embed-translation exits 0 ($(/usr/bin/tail -n 1 "$st/trbig1.txt"))" test "$tr_status" -eq 0
expect "... its signature is more than 18000 bytes larger than the given server's" test "$(($(signature_size "$tr_the_app/$server_rel") - $(signature_size "$tf/server")))" -gt 18000
expect_fail "control: only taking the two signatures off leaves the two files different" same_program "$tf/server" "$tr_the_app/$server_rel"
make_mutant build_app.sh build_app.striponly.sh -e 's#^    translation_files unreserve "\$1"$#    :#'
translate "$pkg/build_app.striponly.sh" "$st/trbig2" exe-tr "${good_tr[@]}" "${large[@]}"
expect "mutant (__LINKEDIT's size left as the signature made it): the large signature is taken for another program, so the check above can fail" test "$tr_status" -ne 0 -a -n "$(/usr/bin/grep -F 'is not the llama-server of ZHIYI_LLAMA_SERVER' "$st/trbig2.txt")"
translate "$pkg/build_app.otherserver.sh" "$st/trbig3" exe-tr "${good_tr[@]}" "${large[@]}"
expect "another program with such a signature is still refused" test "$tr_status" -ne 0 -a -n "$(/usr/bin/grep -F 'is not the llama-server of ZHIYI_LLAMA_SERVER' "$st/trbig3.txt")"
tr_mutant nonotice -e 's#^    for name in \$TRANSLATION_NOTICES; do cp "\$here/translation/\$name" "\$licenses/\$name"; done$#    :#'
translate "$pkg/build_app.nonotice.sh" "$st/tm6" exe-tr "${good_tr[@]}"
expect "mutant (the notices not copied): the script's own verification refuses it" test "$tr_status" -ne 0
translate "$pkg/build_app.nonotice-nv.sh" "$st/tm6v" exe-tr "${good_tr[@]}"
expect "mutant (notices not copied, own verification off): the licence check above fails" test "$tr_status" -eq 0 -a "$(tr_licences "$tr_the_app" && echo there)" != there
tr_mutant keepold -e 's#^    rm -f "\${app:?}/\${SERVER_REL:?}"$#    :#' -e 's#^    rm -rf "\${contents:?}/\${GLOSS_REL:?}"$#    :#'
had_translation "$st/tm7"
env "${no_tr_env[@]}" "$pkg/build_app.keepold.sh" --embed-translation "$tr_the_app" >"$st/tm7.txt" 2>&1
expect "mutant (an old translator not removed): the script's own verification refuses it" test $? -ne 0
had_translation "$st/tm7v"
env "${no_tr_env[@]}" "$pkg/build_app.keepold-nv.sh" --embed-translation "$tr_the_app" >"$st/tm7v.txt" 2>&1
expect "mutant (old files kept, own verification off): it exits 0 with the server and packs there, so the no-files check above can fail" test $? -eq 0 -a -e "$tr_the_app/$server_rel" -a -e "$tr_the_app/$gloss_rel/zh-en.gloss"
make_mutant build_app.sh build_app.adhocsrv.sh -e 's#^        zy_sign "\$identity" "\$SERVER_ID" "\$app/\$SERVER_REL"$#        zy_sign - "$SERVER_ID" "$app/$SERVER_REL"#'
/bin/rm -f "${scratch:?}/sign.log"
translate "$pkg/build_app.adhocsrv.sh" "$st/tm8" exe-tr "${good_tr[@]}" PATH="$fake_bin:$PATH" SIGN_IDENTITY="$fake_identity" ZHIYI_CHECK_CODESIGN_LOG="$scratch/sign.log"
expect "mutant (llama-server signed ad-hoc whatever SIGN_IDENTITY says): the log shows '-', so the SIGN_IDENTITY check above can fail" test "$tr_status" -eq 0 -a "$(signed_as "$scratch/sign.log" "$st/tm8" | /usr/bin/head -n 1)" = "- $name.app/$server_rel"
# The checks of the server binary: each taken out, the program it stops gets through.
make_mutant build_app.sh build_app.noarch.sh -e '/^    \[ "\$archs" = arm64 \] || die "\$what is for/d'
tr_vars "$tf/x86"
translate "$pkg/build_app.noarch.sh" "$st/tm9" exe-tr "${with_tr[@]}"
expect "mutant (the architecture not checked): the x86_64 server gets in, so the refusal above can fail" test "$tr_status" -eq 0
make_mutant build_app.sh build_app.nomarkers.sh -e 's#^SERVER_MARKERS=.*$#SERVER_MARKERS=#'
tr_vars "$tf/stock"
translate "$pkg/build_app.nomarkers.sh" "$st/tm10" exe-tr "${with_tr[@]}"
expect "mutant (the patch not looked for): a stock server gets in, so the refusal above can fail" test "$tr_status" -eq 0
make_mutant build_app.sh build_app.nolibs.sh -e '/^    \[ -z "\$libs" \] || die "\$what links something outside/d'
tr_vars "$tf/linked"
translate "$pkg/build_app.nolibs.sh" "$st/tm11" exe-tr "${with_tr[@]}"
expect "mutant (the libraries not checked): the server linking outside the system gets in" test "$tr_status" -eq 0
make_mutant build_app.sh build_app.nopaths.sh -e '/die "\$what contains the path/s/.*/        true/'
tr_vars "$tf/builtpath"
translate "$pkg/build_app.nopaths.sh" "$st/tm12" exe-tr "${with_tr[@]}"
expect "mutant (build paths not looked for): the server with one gets in" test "$tr_status" -eq 0
make_mutant build_app.sh build_app.nominos.sh -e '/^    \[ "\$(version_number "\$minos")" -le "\$(version_number "\$MIN_MACOS")" \] ||$/{N;d;}'
tr_vars "$tf/newer"
translate "$pkg/build_app.nominos.sh" "$st/tm13" exe-tr "${with_tr[@]}"
expect "mutant (the minimum macOS not checked): the newer server gets in" test "$tr_status" -eq 0
make_mutant build_app.sh build_app.noengine.sh -e '/^        \[ "\$has_marker" = 1 \] ||$/{N;d;}'
translate "$pkg/build_app.noengine.sh" "$st/tm14" exe-notr "${good_tr[@]}"
expect "mutant (the engine not asked whether it has translation): an app without it gets the translator" test "$tr_status" -eq 0
make_mutant build_app.sh build_app.nomodel.sh -e '/^    \[ -z "\$models" \] || die "the app holds a translation model/d'
tr_prep=add_model
translate "$pkg/build_app.nomodel.sh" "$st/tm15" exe-tr "${good_tr[@]}"
tr_prep=
expect "mutant (models not looked for): the app with a model passes, so the refusal above can fail" test "$tr_status" -eq 0
make_mutant build_app.sh build_app.nosrvverify.sh -e 's/^    verify_llama_server$/    :/'
nest_prep=add_stock_server
nest build_app.nosrvverify.sh "$st/tm16"
nest_prep=
expect "mutant (--nest-settings does not check llama-server): the stock server passes, so the refusal above can fail" test "$nest_status" -eq 0
laya_on build_app.nosrvverify.sh "$st/tm17" "$tf/stock"
expect "mutant (--embed-laya does not check llama-server): the stock server passes" test "$tr_status" -eq 0
# translation_files.py, in a copy of this folder (build_app.sh runs the one beside it).
py_mutant() { # new folder name, sed arguments...
    local dir="$scratch/mac/$1"
    shift
    /usr/bin/ditto "$pkg" "$dir"
    /usr/bin/sed "$@" "$pkg/translation_files.py" >"$dir/translation_files.py"
    expect_fail "the mutant of translation_files.py differs from it" /usr/bin/cmp -s "$pkg/translation_files.py" "$dir/translation_files.py"
}
py_mutant pym-sha -e 's/^    if hashlib.sha256(data).hexdigest() != digest:$/    if False:/'
translate "$scratch/mac/pym-sha/build_app.sh" "$st/tm18" exe-tr "${changed_pack[@]}"
expect "mutant (the packs' SHA-256 not checked): the changed pack gets in, so the refusal above can fail" test "$tr_status" -eq 0
py_mutant pym-vendor -e 's/^    if unknown:$/    if False:/'
llama_case llama-newvendor2; /bin/mkdir "$tf/llama-newvendor2/vendor/zy-new-library"
translate "$scratch/mac/pym-vendor/build_app.sh" "$st/tm19" exe-tr "${with_tr[@]}"
expect "mutant (unknown vendored code not refused): it passes, so the refusal above can fail" test "$tr_status" -eq 0
llama_case llama-newhash2; /bin/mkdir "$tf/llama-newhash2/vendor/hash/zy-new-lib"
translate "$scratch/mac/pym-vendor/build_app.sh" "$st/tm20" exe-tr "${with_tr[@]}"
expect "mutant (unknown vendored code not refused): a new folder under vendor/hash passes too" test "$tr_status" -eq 0
py_mutant pym-deep -e 's/^    if unquoted:$/    if False:/'
translate "$scratch/mac/pym-deep/build_app.sh" "$st/tm21" exe-tr "${deep_licence[@]}"
expect "mutant (nested licence files not refused): it passes, so the refusals above can fail" test "$tr_status" -eq 0
# A component taken out of the list: rotate-bits (its licence file then stops the build), json.hpp's holders.
no_rotate=(-e '/^    ("rotate-bits (in the SHA-256 code)"/d')
py_mutant pym-rotate "${no_rotate[@]}"
translate "$scratch/mac/pym-rotate/build_app.sh" "$st/tm22" exe-tr "${good_tr[@]}"
expect "mutant (rotate-bits not quoted): its licence file stops the build" test "$tr_status" -ne 0 -a -n "$(/usr/bin/grep -F 'not quoted: vendor/hash/rotate-bits/LICENSE.md' "$st/tm22.txt")"
py_mutant pym-rotate-nv "${no_rotate[@]}" -e 's/^    if unquoted:$/    if False:/'
translate "$scratch/mac/pym-rotate-nv/build_app.sh" "$st/tm23" exe-tr "${good_tr[@]}"
expect "mutant (rotate-bits not quoted, licence files not compared): the licence check above fails" test "$tr_status" -eq 0 -a "$(tr_licences "$tr_the_app" && echo there)" != there
py_mutant pym-holders -e '/^    ("Code inside JSON for Modern C++"/d'
translate "$scratch/mac/pym-holders/build_app.sh" "$st/tm24" exe-tr "${good_tr[@]}"
expect "mutant (the holders inside json.hpp not quoted): the licence check above fails" test "$tr_status" -eq 0 -a "$(tr_licences "$tr_the_app" && echo there)" != there
/bin/rm -f "${pkg:?}"/build_app.*.sh "${pkg:?}"/make_pkg.*.sh

# 8c. Voice input (step 3d), on fake apps: an executable that opens ONNX Runtime by name and links
# AVFAudio, a small program as zhiyi-asr-worker (it answers --selftest), the fake runtime of section
# 8, the microphone texts and the notice of the models, put in as the full build puts them. The
# signing modes and make_pkg.sh run on them for real. What the full build does itself (CMake with
# ZHIYI_VOICE, the voice bar's Swift files) needs a real build (README, "语音输入（可选）"); only its
# refusals are checked here. Nothing here opens a microphone or runs the input method.
echo "== voice input in the app (fake files): --embed-laya, make_pkg.sh"
vf="$scratch/voice-fake"
/bin/mkdir -p "$vf"
worker_rel=Contents/Helpers/zhiyi-asr-worker
worker_id="$bundle.asr-worker"
ort_in_app=Contents/Frameworks/libonnxruntime.dylib
display_en=$(get DISPLAY_NAME_EN)
display_zh=$(get DISPLAY_NAME_ZH)
mic_en="$display_en uses the microphone for voice input. Speech is recognized on this Mac; recordings are not saved or uploaded."
mic_zh="${display_zh}在语音输入时使用麦克风。语音在本机识别，录音不保存、不上传。"
# (1.9.0: the zh-Hant text names the developer build in Traditional characters, 知意(開發), as decided.)
display_zh_hant=${display_zh//开发/開發}
mic_zh_hant="${display_zh_hant}在語音輸入時使用麥克風。語音在本機識別，錄音不保存、不上傳。"
printf '#include <stdio.h>\n#include <string.h>\nint main(int c, char **v) { if (c == 2 && strcmp(v[1], "--selftest") == 0) { puts("zhiyi-asr-worker: ONNX Runtime opened"); return 0; } return 3; }\n' >"$vf/worker.c"
printf 'int main(void) { return 4; }\n' >"$vf/broken.c"
cc_voice() { # output, source, flags...
    local out=$1 source=$2
    shift 2
    /usr/bin/cc -arch arm64 -mmacosx-version-min="$min_macos" -o "$out" "$source" "$@" 2>>"$vf/cc.txt"
}
cc_voice "$vf/exe-voice" "$lf/laya.c" -Wl,-rpath,"$ort_rpath" -framework AVFAudio
cc_voice "$vf/exe-voice-noaudio" "$lf/laya.c" -Wl,-rpath,"$ort_rpath"
cc_voice "$vf/exe-audio" "$lf/plain.c" -framework AVFAudio
cc_voice "$vf/worker" "$vf/worker.c" -Wl,-rpath,"$ort_rpath"
cc_voice "$vf/worker-norpath" "$vf/worker.c"
cc_voice "$vf/worker-broken" "$vf/broken.c" -Wl,-rpath,"$ort_rpath"
printf 'int zy_voice_probe(void) { return 0; }\n' >"$vf/voicecode.c"
cc_voice "$vf/exe-voicecode" "$lf/plain.c" "$vf/voicecode.c"
expect "the fake voice programs compile$([ -s "$vf/cc.txt" ] && printf ' (%s)' "$(/usr/bin/head -n 2 "$vf/cc.txt" | /usr/bin/tr '\n' ' ')")" \
    test -x "$vf/exe-voice" -a -x "$vf/exe-voice-noaudio" -a -x "$vf/exe-audio" -a -x "$vf/worker" -a -x "$vf/worker-norpath" -a -x "$vf/worker-broken"
expect "control: the fake voice executable links AVFAudio, the other one does not" \
    test -n "$(/usr/bin/otool -L "$vf/exe-voice" | /usr/bin/grep /AVFAudio.framework/)" -a -z "$(/usr/bin/otool -L "$vf/exe-voice-noaudio" | /usr/bin/grep /AVFAudio.framework/)"

# voice_app FOLDER: a fake app as the full build leaves a voice app (without the Laya model), signed
# inside out; sets va_app. va_exe and va_worker name other programs.
voice_app() {
    /bin/rm -rf "$1" "$1.txt"
    make_app "$1" "$bundle" "$name" 0.1.0
    va_app="$1/$name.app"
    local res="$va_app/Contents/Resources"
    /bin/cp "${va_exe:-$vf/exe-voice}" "$va_app/Contents/MacOS/$name"
    /bin/mkdir -p "$res/$data_subdir" "$res/licenses" "$res/en.lproj" "$res/zh-Hans.lproj" "$res/zh-Hant.lproj" "$va_app/Contents/Helpers" "$va_app/Contents/Frameworks"
    printf '{\n    "laya": {"rank": false, "compose": false, "next_words": false},\n    "style": {"font_face": "PingFang SC"}\n}\n' >"$res/$data_subdir/default.json"
    printf 'CFBundleName = "x";\nNSMicrophoneUsageDescription = "%s";\n' "$mic_en" >"$res/en.lproj/InfoPlist.strings"
    printf 'CFBundleName = "x";\nNSMicrophoneUsageDescription = "%s";\n' "$mic_zh" >"$res/zh-Hans.lproj/InfoPlist.strings"
    printf 'CFBundleName = "x";\nNSMicrophoneUsageDescription = "%s";\n' "$mic_zh_hant" >"$res/zh-Hant.lproj/InfoPlist.strings"
    /usr/bin/plutil -replace NSMicrophoneUsageDescription -string "$mic_en" "$va_app/Contents/Info.plist"
    /bin/cp "${va_worker:-$vf/worker}" "$va_app/$worker_rel"
    /bin/chmod 755 "$va_app/$worker_rel"
    /bin/cp "$lf/ort/$nuget/libonnxruntime.dylib" "$va_app/$ort_in_app"
    /bin/chmod 644 "$va_app/$ort_in_app" # as build_app.sh leaves it
    /bin/cp "$lf/ort/LICENSE" "$res/licenses/onnxruntime-LICENSE.txt"
    /bin/cp "$lf/ort/ThirdPartyNotices.txt" "$res/licenses/onnxruntime-ThirdPartyNotices.txt"
    /bin/cp "$pkg/voice/voice-models-NOTICE.txt" "$res/licenses/"
    if [ -n "${va_spoil:-}" ]; then $va_spoil "$va_app"; fi
    sign_as "$bundle.onnxruntime" "$va_app/$ort_in_app"
    [ ! -f "$va_app/$worker_rel" ] || sign_as "$worker_id" "$va_app/$worker_rel" "$va_app" worker
    seal "$va_app"
}
no_laya_env=(env -u LAYA_ORT_DIR -u ZHIYI_LAYA_MODEL_DIR -u ZHIYI_NGRAM_PATH -u ZHIYI_VOICE)
# vembed SCRIPT FOLDER [env...]: build_app.sh --embed-laya on a fresh fake voice app; sets va_status.
vembed() {
    local script=$1 folder=$2
    shift 2
    voice_app "$folder"
    "${no_laya_env[@]}" "$@" "$pkg/$script" --embed-laya "$va_app" >"$folder.txt" 2>&1
    va_status=$?
}
runtime_there() { [ -f "$1/$ort_in_app" ] && [ -s "$1/Contents/Resources/licenses/onnxruntime-LICENSE.txt" ] && [ -s "$1/Contents/Resources/licenses/onnxruntime-ThirdPartyNotices.txt" ] && [ "$(sig_id "$1/$ort_in_app")" = "$bundle.onnxruntime" ]; }
voice_ok() { # the signed voice app: worker, runtime, texts, notice, signatures
    [ "$(sig_id "$1/$worker_rel")" = "$worker_id" ] && /usr/bin/codesign --verify --strict "$1/$worker_rel" &&
        /usr/bin/codesign --verify --deep --strict "$1" && runtime_there "$1" &&
        [ "$(plist_value "$1" NSMicrophoneUsageDescription)" = "$mic_en" ] &&
        /usr/bin/cmp -s "$pkg/voice/voice-models-NOTICE.txt" "$1/Contents/Resources/licenses/voice-models-NOTICE.txt"
}

vembed build_app.sh "$st/v1"
expect "--embed-laya on a voice app without any variable: exits 0 ($(/usr/bin/tail -n 1 "$st/v1.txt"))" test "$va_status" -eq 0
expect "... ONNX Runtime and its licences are kept, no model, laya switches false" test "$(runtime_there "$va_app" && echo yes)" = yes -a ! -e "$va_app/Contents/Resources/laya" -a "$(laya_json "$va_app" | /usr/bin/cut -d' ' -f1)" = False
expect "... the worker is signed as $worker_id, the app verifies, the microphone text and the notice are there" voice_ok "$va_app"
expect "... the worker's --selftest was run and verify_voice reports it" test -n "$(/usr/bin/grep -x 'zhiyi-asr-worker: ONNX Runtime opened' "$st/v1.txt")" -a -n "$(/usr/bin/grep "^voice: zhiyi-asr-worker signed as $worker_id" "$st/v1.txt")"
va_v1=$va_app
"${no_laya_env[@]}" "${with_model[@]}" "$pkg/build_app.sh" --embed-laya "$va_v1" >"$st/v1m.txt" 2>&1
expect "--embed-laya with the model on a voice app: exits 0, the model and its licences are there" test $? -eq 0 -a "$(same_files "$va_v1" && echo same)" = same -a "$(voice_ok "$va_v1" >/dev/null 2>&1 && echo ok)" = ok
"${no_laya_env[@]}" "$pkg/build_app.sh" --embed-laya "$va_v1" >"$st/v1n.txt" 2>&1
expect "... and without the variables again: the model goes, the runtime of the voice app stays" test $? -eq 0 -a ! -e "$va_v1/Contents/Resources/laya" -a ! -e "$va_v1/Contents/Resources/ngram" -a "$(voice_ok "$va_v1" >/dev/null 2>&1 && echo ok)" = ok
vembed build_app.sh "$st/v2" LAYA_ORT_DIR="$lf/ort-lib"
expect "--embed-laya on a voice app with LAYA_ORT_DIR alone: exits 0, the runtime is replaced, no model" test "$va_status" -eq 0 -a "$(voice_ok "$va_app" >/dev/null 2>&1 && echo ok)" = ok -a ! -e "$va_app/Contents/Resources/laya"

# What verify_voice refuses.
vrefused() { # description, message (fixed string), folder
    voice_app "$3"
    "${no_laya_env[@]}" "$pkg/build_app.sh" --embed-laya "$va_app" >"$3.txt" 2>&1
    local status=$?
    if [ "$status" -ne 0 ] && /usr/bin/grep -q -F -- "$2" "$3.txt"; then ok "$1"; else bad "$1 (status $status: $(/usr/bin/tail -n 1 "$3.txt"))"; fi
}
spoil_zh() { printf 'CFBundleName = "x";\n' >"$1/Contents/Resources/zh-Hans.lproj/InfoPlist.strings"; }
spoil_zh_hant() { printf 'CFBundleName = "x";\n' >"$1/Contents/Resources/zh-Hant.lproj/InfoPlist.strings"; }
spoil_plist() { /usr/bin/plutil -remove NSMicrophoneUsageDescription "$1/Contents/Info.plist"; }
spoil_noworker() { /bin/rm -f "$1/$worker_rel"; }
spoil_noruntime() { /bin/rm -f "$1/$ort_in_app"; }
spoil_nolicence() { /bin/rm -f "$1/Contents/Resources/licenses/onnxruntime-LICENSE.txt"; }
spoil_nonotice() { /bin/rm -f "$1/Contents/Resources/licenses/voice-models-NOTICE.txt"; }
va_spoil=spoil_zh vrefused "a voice app without the Chinese microphone text: refused" "zh-Hans.lproj/InfoPlist.strings has no NSMicrophoneUsageDescription" "$st/vr1"
va_spoil=spoil_zh_hant vrefused "a voice app without the Traditional Chinese microphone text: refused" "zh-Hant.lproj/InfoPlist.strings has no NSMicrophoneUsageDescription" "$st/vr1h"
va_spoil=spoil_plist vrefused "a worker but no microphone text in Info.plist: refused" "Info.plist has no NSMicrophoneUsageDescription" "$st/vr2"
va_spoil=spoil_noworker vrefused "the microphone text but no worker: refused" "no $worker_rel" "$st/vr3"
va_spoil=spoil_noruntime vrefused "a voice app without ONNX Runtime (and no LAYA_ORT_DIR): refused" "Contents/Frameworks must hold libonnxruntime.dylib" "$st/vr4"
va_spoil=spoil_nolicence vrefused "a kept runtime without its licence: refused" "give LAYA_ORT_DIR" "$st/vr5"
va_spoil=spoil_nonotice vrefused "a voice app without the notice of the models: refused" "the licences lack voice-models-NOTICE.txt" "$st/vr6"
va_worker="$vf/worker-broken" vrefused "a worker whose --selftest fails: refused" "zhiyi-asr-worker --selftest failed" "$st/vr7"
va_worker="$vf/worker-norpath" vrefused "a worker without the rpath of the application: refused" "the one LC_RPATH of $worker_rel must be" "$st/vr8"
va_exe="$vf/exe-voice-noaudio" vrefused "an executable that does not link AVFAudio: refused" "it was not built with voice input" "$st/vr9"
# The other way: an app without voice input.
laya_app "$st/vn1" exe-plain
/usr/bin/plutil -replace NSMicrophoneUsageDescription -string "$mic_en" "$la_app/Contents/Info.plist"
/usr/bin/codesign --force --sign - --identifier "$bundle" "$la_app" >/dev/null 2>&1
"${no_laya_env[@]}" "$pkg/build_app.sh" --embed-translation "$la_app" >"$st/vn1.txt" 2>&1
expect "--embed-translation on an app that only asks for the microphone: refused (no worker)" test $? -ne 0 -a -n "$(/usr/bin/grep -F 'InfoPlist.strings has no NSMicrophoneUsageDescription' "$st/vn1.txt")"
laya_app "$st/vn2" exe-plain
"${no_laya_env[@]}" ZHIYI_VOICE=1 "$pkg/build_app.sh" --embed-laya "$la_app" >"$st/vn2.txt" 2>&1
expect "an app without voice input stays one, whatever ZHIYI_VOICE says: no microphone text, no worker" test $? -eq 0 -a -n "$(/usr/bin/grep -x 'voice: none of it in the app' "$st/vn2.txt")" -a -z "$(plist_value "$la_app" NSMicrophoneUsageDescription)" -a ! -e "$la_app/$worker_rel"
plain_refused() { # description, message, folder, executable, command that changes the app
    laya_app "$3" exe-plain
    /bin/cp "$4" "$la_app/Contents/MacOS/$name"
    $5 "$la_app"
    /usr/bin/codesign --force --sign - --identifier "$bundle" "$la_app" >/dev/null 2>&1
    "${no_laya_env[@]}" "$pkg/build_app.sh" --embed-laya "$la_app" >"$3.txt" 2>&1
    local status=$?
    if [ "$status" -ne 0 ] && /usr/bin/grep -q -F -- "$2" "$3.txt"; then ok "$1"; else bad "$1 (status $status: $(/usr/bin/tail -n 1 "$3.txt"))"; fi
}
add_zh_text() { /bin/mkdir -p "$1/Contents/Resources/zh-Hans.lproj"; printf 'NSMicrophoneUsageDescription = "x";\n' >"$1/Contents/Resources/zh-Hans.lproj/InfoPlist.strings"; }
add_notice() { /bin/mkdir -p "$1/Contents/Resources/licenses"; /bin/cp "$pkg/voice/voice-models-NOTICE.txt" "$1/Contents/Resources/licenses/"; }
nothing() { :; }
plain_refused "no voice input, but a microphone text in a strings file: refused" "zh-Hans.lproj/InfoPlist.strings asks for the microphone" "$st/vn3" "$lf/exe-plain" add_zh_text
plain_refused "no voice input, but an executable that links an audio framework: refused" "the executable links an audio framework" "$st/vn4" "$vf/exe-audio" nothing
plain_refused "no voice input, but the notice of the voice models: refused" "the notice of the voice models" "$st/vn5" "$lf/exe-plain" add_notice
expect "control: the fake executable with voice code names it and links no audio framework" \
    test -n "$(/usr/bin/nm "$vf/exe-voicecode" | /usr/bin/grep zy_voice_probe)" -a -z "$(/usr/bin/otool -L "$vf/exe-voicecode" | /usr/bin/grep -E '/(AVFAudio|AVFoundation).framework/')"
plain_refused "no voice input, but voice input code in the executable: refused" "the executable has voice input code" "$st/vn6" "$vf/exe-voicecode" nothing

# The full build: what it refuses before CMake runs.
vfull() { # description, message, env...
    local description=$1 message=$2
    shift 2
    /bin/rm -rf "$scratch/vfull"
    "${no_laya_env[@]}" "$@" ZHIYI_BUILD_DIR="$scratch/vfull/build" "$pkg/build_app.sh" "$st/vfull" >"$scratch/vfull.txt" 2>&1
    local status=$?
    if [ "$status" -ne 0 ] && /usr/bin/grep -q -F -- "$message" "$scratch/vfull.txt" && ! /usr/bin/grep -q -F '(CMake)' "$scratch/vfull.txt"; then
        ok "$description"
    else
        bad "$description (status $status: $(/usr/bin/tail -n 1 "$scratch/vfull.txt"))"
    fi
}
vfull "ZHIYI_VOICE=1 without LAYA_ORT_DIR: refused before CMake" "ZHIYI_VOICE=1 needs LAYA_ORT_DIR" ZHIYI_VOICE=1
vfull "ZHIYI_VOICE=1 with a model folder but no runtime: refused" "ZHIYI_VOICE=1 needs LAYA_ORT_DIR" ZHIYI_VOICE=1 ZHIYI_LAYA_MODEL_DIR="$model"
vfull "ZHIYI_VOICE=yes: refused" "ZHIYI_VOICE is 0 or 1" ZHIYI_VOICE=yes
vfull "ZHIYI_VOICE=1 with an n-gram but no model: refused" "ZHIYI_NGRAM_PATH is set without" ZHIYI_VOICE=1 LAYA_ORT_DIR="$lf/ort" ZHIYI_NGRAM_PATH="$lf/zh.ngram"
vfull "ZHIYI_VOICE=1 with a runtime without its licence: refused" "LAYA_ORT_DIR has no ThirdPartyNotices.txt" ZHIYI_VOICE=1 LAYA_ORT_DIR="$lf/ort-nolicence"
vfull "without ZHIYI_VOICE the runtime alone is still refused" "LAYA_ORT_DIR is set but ZHIYI_LAYA_MODEL_DIR is not" LAYA_ORT_DIR="$lf/ort"

# SIGN_IDENTITY and the order: the runtime, the worker, then the app.
/bin/rm -f "$scratch/sign.log"
vembed build_app.sh "$st/vi" PATH="$fake_bin:$PATH" SIGN_IDENTITY="$fake_identity" ZHIYI_CHECK_CODESIGN_LOG="$scratch/sign.log"
expect "SIGN_IDENTITY: the runtime, the worker, then the app ($(signed_as "$scratch/sign.log" "$st/vi" | /usr/bin/tr '\n' ';'))" test "$va_status" -eq 0 -a "$(signed_as "$scratch/sign.log" "$st/vi")" = "$fake_identity $name.app/$ort_in_app
$fake_identity $name.app/$worker_rel
$fake_identity $name.app"

# --nest-settings signs and checks the worker too.
va_nest_prep() { voice_app "$scratch/va-nest"; /usr/bin/ditto "$va_app" "$1"; }
nest_prep=va_nest_prep nest build_app.sh "$st/vns"
expect "--nest-settings on a voice app: exits 0, the worker's identifier, the app verifies, verify_voice ran" \
    test "$nest_status" -eq 0 -a "$(sig_id "$nest_app/$worker_rel")" = "$worker_id" -a -n "$(/usr/bin/grep "^voice: zhiyi-asr-worker signed as" "$st/vns.txt")" -a -z "$(/usr/bin/codesign --verify --deep --strict "$nest_app" 2>&1)"

# make_pkg.sh.
vpk() { # script, app folder, new out folder, more arguments...: sets pkg_status, pkgd_app
    local script=$1 folder=$2 out=$3
    shift 3
    "$pkg/$script" --app "$folder/$name.app" --out-dir "$out" --version 3.0.0 "$@" >"$out.txt" 2>&1
    pkg_status=$?
    [ ! -f "$out/$name-v3.0.0.pkg" ] || /usr/sbin/pkgutil --expand-full "$out/$name-v3.0.0.pkg" "$out.x" >/dev/null 2>&1
    pkgd_app="$out.x/component.pkg/Payload/$name.app"
}
pkgd_voice() { [ "$(/usr/bin/stat -f %Lp "$pkgd_app/$worker_rel")" = 755 ] && voice_ok "$pkgd_app"; }
voice_app "$st/vp1"
vpk make_pkg.sh "$st/vp1" "$scratch/vpk1"
expect "make_pkg.sh packages a voice app: the worker (755, $worker_id), the runtime, the texts, signatures" test "$pkg_status" -eq 0 -a "$(pkgd_voice >/dev/null 2>&1 && echo ok)" = ok
# vpk-other: the worker and the runtime signed under other identifiers, the app sealed again.
voice_app "$st/vpo"
sign_as zy.check.other "$va_app/$ort_in_app"
sign_as zy.check.other "$va_app/$worker_rel" "$va_app" worker
seal "$va_app"
expect "control: that app verifies with both under another identifier" test "$(sig_id "$va_app/$worker_rel")" = zy.check.other -a "$(sig_id "$va_app/$ort_in_app")" = zy.check.other -a -z "$(/usr/bin/codesign --verify --deep --strict "$va_app" 2>&1)"
vpk make_pkg.sh "$st/vpo" "$scratch/vpk2" --resign
expect "make_pkg.sh --resign signs the worker as $worker_id and the runtime as $bundle.onnxruntime" test "$pkg_status" -eq 0 -a "$(pkgd_voice >/dev/null 2>&1 && echo ok)" = ok
voice_app "$st/vp3"
vpk make_pkg.sh "$st/vp3" "$scratch/vpk3" --resign
expect "make_pkg.sh --resign: the app in the package verifies deep and strict" /usr/bin/codesign --verify --deep --strict "$pkgd_app"
vpk make_pkg.sh "$st/vpo" "$scratch/vpk4"
expect "make_pkg.sh without --resign refuses other identifiers, no package" test "$pkg_status" -ne 0 -a -n "$(/usr/bin/grep -F 'is not signed with the identifier' "$scratch/vpk4.txt")" -a ! -e "$scratch/vpk4/$name-v3.0.0.pkg"
voice_app "$st/vpm"; /bin/chmod 700 "$va_app/$worker_rel"
vpk make_pkg.sh "$st/vpm" "$scratch/vpk5"
expect "make_pkg.sh refuses a worker that is not mode 755" test "$pkg_status" -ne 0 -a -n "$(/usr/bin/grep -F "$worker_rel of the app is not a plain file of mode 755" "$scratch/vpk5.txt")"
voice_app "$st/vpd"; /bin/chmod 600 "$va_app/$ort_in_app"
vpk make_pkg.sh "$st/vpd" "$scratch/vpk9"
expect "make_pkg.sh refuses a runtime that is not mode 644" test "$pkg_status" -ne 0 -a -n "$(/usr/bin/grep -F "$ort_in_app of the app is not a plain file of mode 644" "$scratch/vpk9.txt")"
va_spoil=spoil_noworker voice_app "$st/vpn"
vpk make_pkg.sh "$st/vpn" "$scratch/vpk6" --resign
expect "make_pkg.sh refuses an app that asks for the microphone and has no worker" test "$pkg_status" -ne 0 -a -n "$(/usr/bin/grep -F 'no Contents/Helpers/zhiyi-asr-worker' "$scratch/vpk6.txt")"
make_mutant make_pkg.sh make_pkg.noworker.sh -e '/^    "Contents\/Helpers\/zhiyi-asr-worker:\$BUNDLE_ID.asr-worker:755")$/s/.*/    )/'
vpk make_pkg.noworker.sh "$st/vpo" "$scratch/vpk7" --resign
expect "mutant (make_pkg.sh does not know the worker): --resign leaves its other identifier ($(sig_id "$pkgd_app/$worker_rel")), so the check above can fail" test "$(sig_id "$pkgd_app/$worker_rel")" = zy.check.other
make_mutant make_pkg.sh make_pkg.noort.sh -e 's#^named_code=("Contents/Frameworks/libonnxruntime.dylib:\$BUNDLE_ID.onnxruntime:644"$#named_code=(#' \
    -e '/# signed above$/d'
vpk make_pkg.noort.sh "$st/vpo" "$scratch/vpk8" --resign
expect "mutant (--resign signs the runtime as any dylib): it loses its identifier ($(sig_id "$pkgd_app/$ort_in_app")), so the check above can fail" test "$pkg_status" -eq 0 -a "$(sig_id "$pkgd_app/$ort_in_app")" != "$bundle.onnxruntime"

# make_pkg.sh: the parts a voice app needs, with and without --resign, and the other way round.
spoil_en() { printf 'CFBundleName = "x";\n' >"$1/Contents/Resources/en.lproj/InfoPlist.strings"; }
spoil_emptymic() { /usr/bin/plutil -replace NSMicrophoneUsageDescription -string "" "$1/Contents/Info.plist"; }
vp_refused() { # description, message, spoil function, [make_pkg script]
    va_spoil=$3 voice_app "$st/vq"
    /bin/rm -rf "$scratch/vq"
    vpk "${4:-make_pkg.sh}" "$st/vq" "$scratch/vq" --resign
    if [ "$pkg_status" -ne 0 ] && /usr/bin/grep -q -F -- "$2" "$scratch/vq.txt" && [ ! -e "$scratch/vq/$name-v3.0.0.pkg" ]; then
        ok "$1"
    else
        bad "$1 (status $pkg_status: $(/usr/bin/tail -n 1 "$scratch/vq.txt"))"
    fi
    /bin/rm -f "$scratch/vq.txt"
}
vp_refused "make_pkg.sh --resign refuses a voice app without ONNX Runtime" "a voice app without Contents/Frameworks/libonnxruntime.dylib" spoil_noruntime
vp_refused "make_pkg.sh --resign refuses a voice app without the Chinese microphone text" "without the microphone text in zh-Hans.lproj" spoil_zh
vp_refused "make_pkg.sh --resign refuses a voice app without the English microphone text" "without the microphone text in en.lproj" spoil_en
vp_refused "make_pkg.sh --resign refuses a voice app without the Traditional Chinese microphone text" "without the microphone text in zh-Hant.lproj" spoil_zh_hant
vp_refused "make_pkg.sh --resign refuses a voice app with an empty microphone text in Info.plist" "the microphone text of Info.plist is empty" spoil_emptymic
vp_refused "make_pkg.sh refuses a voice app without the notice of the voice models" "but not licenses/voice-models-NOTICE.txt" spoil_nonotice
vp_refused "make_pkg.sh refuses an app with ONNX Runtime and without its licence" "but not licenses/onnxruntime-LICENSE.txt" spoil_nolicence
voice_app "$st/vl"
lic_pkg make_pkg.sh "$st/vl" LAYA_ORT_DIR="$lf/ort"
expect "make_pkg.sh with LAYA_ORT_DIR: ONNX Runtime's licences are those of its folder, a package" test "$pkg_status" -eq 0 -a -z "$(/usr/bin/grep -F 'not compared' "$scratch/licp.txt")"
spoiled "$st/vl" "$st/vl2" voice-models-NOTICE.txt
lic_pkg make_pkg.sh "$st/vl2"
expect "make_pkg.sh refuses an app whose voice-models-NOTICE.txt is not the repository's" lic_refused voice-models-NOTICE.txt
make_mutant make_pkg.sh make_pkg.nocompare.sh -e 's#^    /usr/bin/cmp -s "\$2" "\$licenses/\$1" || die .*$#    :#'
for file in onnxruntime-LICENSE.txt onnxruntime-ThirdPartyNotices.txt; do
    spoiled "$st/vl" "$st/vl2" "$file"
    lic_pkg make_pkg.sh "$st/vl2" LAYA_ORT_DIR="$lf/ort"
    expect "make_pkg.sh with LAYA_ORT_DIR refuses an app whose $file is not the runtime's" lic_refused "$file"
    lic_pkg make_pkg.nocompare.sh "$st/vl2" LAYA_ORT_DIR="$lf/ort"
    expect "mutant (nothing compared): a package with that $file, so the refusal above can fail" test "$pkg_status" -eq 0
done
lic_pkg make_pkg.sh "$st/vl2"
expect "... without LAYA_ORT_DIR: a package, and it says that they were not compared" test "$pkg_status" -eq 0 -a -n "$(/usr/bin/grep -F 'licences of ONNX Runtime: not compared' "$scratch/licp.txt")"
/bin/rm -rf "$st/vl" "$st/vl2" "$scratch/licp"
make_mutant make_pkg.sh make_pkg.noruntime.sh -e '/^        die "a voice app without Contents\/Frameworks\/libonnxruntime.dylib/s/die .*$/true/'
va_spoil=spoil_noruntime voice_app "$st/vq2"
vpk make_pkg.noruntime.sh "$st/vq2" "$scratch/vq2" --resign
expect "mutant (the runtime not asked for): such an app is packaged, so the refusal above can fail" test "$pkg_status" -eq 0
make_mutant make_pkg.sh make_pkg.nolang.sh -e 's/^    for lang in en zh-Hans zh-Hant; do$/    for lang in en; do/'
va_spoil=spoil_zh voice_app "$st/vq3"
vpk make_pkg.nolang.sh "$st/vq3" "$scratch/vq3" --resign
expect "mutant (only the English text asked for): the app without the Chinese one is packaged, so the refusal above can fail" test "$pkg_status" -eq 0
audio_app() { # new folder: an app whose executable links an audio framework and has no voice parts
    /bin/rm -rf "$1"; make_app "$1" "$bundle" "$name" 0.1.0
    /bin/cp "$vf/exe-audio" "$1/$name.app/Contents/MacOS/$name"
    seal "$1/$name.app"
}
audio_app "$st/va1"
vpk make_pkg.sh "$st/va1" "$scratch/va1" --resign
expect "make_pkg.sh --resign refuses an executable that links an audio framework without the voice parts" test "$pkg_status" -ne 0 -a -n "$(/usr/bin/grep -F 'links an audio framework, but the app has no voice input' "$scratch/va1.txt")" -a ! -e "$scratch/va1/$name-v3.0.0.pkg"
make_mutant make_pkg.sh make_pkg.noaudio.sh -e '/^        die "the executable links an audio framework/s/die .*$/true/'
vpk make_pkg.noaudio.sh "$st/va1" "$scratch/va2" --resign
expect "mutant (the linked frameworks not looked at): it is packaged, so the refusal above can fail" test "$pkg_status" -eq 0
# make_pkg.sh and the debug symbols: those of exactly the binaries it packages, copied next to the
# package. The dSYMs here are made by dsymutil from the stand-in programs.
dsyms_for() { # folder of the app
    local binary
    /bin/rm -rf "$1/dSYMs"; /bin/mkdir -p "$1/dSYMs"
    bash -c '. "$1"; zy_native_binaries "$2"' _ "$pkg/dsyms.sh" "$1/$name.app" | while IFS= read -r binary; do
        /usr/bin/xcrun dsymutil "$binary" -o "$1/dSYMs/${binary##*/}.dSYM" >/dev/null 2>&1
    done
}
voice_app "$st/vd"; dsyms_for "$st/vd"
vpk make_pkg.sh "$st/vd" "$scratch/vd1" --resign
vd_out="$scratch/vd1/$name-v3.0.0.dSYMs"
expect "make_pkg.sh keeps a dSYM next to the package for every native binary of the app (program, worker, runtime)" \
    test "$pkg_status" -eq 0 -a "$(LC_ALL=C /bin/ls "$vd_out" | /usr/bin/tr '\n' ' ')" = "$name.dSYM libonnxruntime.dylib.dSYM zhiyi-asr-worker.dSYM "
expect "... with the UUIDs of the binaries in the package (after --resign)" \
    test -n "$(uuid_of "$pkgd_app/$worker_rel")" -a "$(uuid_of "$pkgd_app/$worker_rel")" = "$(uuid_of "$vd_out/zhiyi-asr-worker.dSYM")" -a "$(uuid_of "$pkgd_app/Contents/MacOS/$name")" = "$(uuid_of "$vd_out/$name.dSYM")" -a "$(uuid_of "$pkgd_app/$ort_in_app")" = "$(uuid_of "$vd_out/libonnxruntime.dylib.dSYM")"
expect "... and none in the package itself" test -z "$(/usr/bin/find "$pkgd_app" -name '*.dSYM')"
/bin/rm -rf "$st/vd/dSYMs/zhiyi-asr-worker.dSYM"
vpk make_pkg.sh "$st/vd" "$scratch/vd2"
expect "a binary without its dSYM: no package" test "$pkg_status" -ne 0 -a -n "$(/usr/bin/grep -F 'no zhiyi-asr-worker.dSYM' "$scratch/vd2.txt")" -a ! -e "$scratch/vd2/$name-v3.0.0.pkg"
/usr/bin/ditto "$st/vd/dSYMs/$name.dSYM" "$st/vd/dSYMs/zhiyi-asr-worker.dSYM"
vpk make_pkg.sh "$st/vd" "$scratch/vd3"
expect "a dSYM of another binary (another UUID): no package" test "$pkg_status" -ne 0 -a -n "$(/usr/bin/grep -F 'zhiyi-asr-worker.dSYM has another UUID' "$scratch/vd3.txt")"
make_mutant make_pkg.sh make_pkg.nodsyms.sh -e 's#^    said=\$(zy_check_dsyms "\$APP_COPY" "\$DSYMS") || die .*$#    :#' -e 's#^    said=\$(zy_check_dsyms "\$APP_COPY" "\$dsym_out") || die .*$#    :#'
vpk make_pkg.nodsyms.sh "$st/vd" "$scratch/vd4"
expect "mutant (the UUIDs not compared): a package is built with the wrong symbols, so the refusal above can fail" test "$pkg_status" -eq 0
voice_app "$st/vd5"
vpk make_pkg.sh "$st/vd5" "$scratch/vd5"
expect "dev channel without a dSYMs folder: packaged, with a warning, and no symbols claimed" test "$pkg_status" -eq 0 -a -n "$(/usr/bin/grep -F 'warning: no debug symbols next to the app' "$scratch/vd5.txt")" -a ! -e "$scratch/vd5/$name-v3.0.0.dSYMs"

# The mutants of step 3d in build_app.sh.
vmutant() { make_mutant build_app.sh "build_app.$1.sh" "${@:2}"; }
vmutant nokeep -e 's#^    if \[ "\$voice" = 1 \] \&\& \[ "\$ort_embed" = 0 \]; then keep_ort=1; fi$#    :#'
vembed build_app.nokeep.sh "$st/vm1"
expect "mutant (--embed-laya does not keep the runtime of a voice app): it is gone and the script fails, so the check above can fail" test "$va_status" -ne 0 -a ! -e "$va_app/$ort_in_app"
vmutant workerid -e 's#zy_sign "\$identity" "\$WORKER_ID" #zy_sign "$identity" "" #'
vembed build_app.workerid.sh "$st/vm2"
expect "mutant (the worker signed without its identifier): the script's own verification refuses it" test "$va_status" -ne 0 -a -n "$(/usr/bin/grep -F 'is not signed with the identifier' "$st/vm2.txt")"
vmutant workerid-nv -e 's#zy_sign "\$identity" "\$WORKER_ID" #zy_sign "$identity" "" #' -e 's/^\( *\)verify_voice$/\1:/'
vembed build_app.workerid-nv.sh "$st/vm2v"
expect "mutant (no worker identifier, verify_voice off): the identifier check above fails ($(sig_id "$va_app/$worker_rel"))" test "$va_status" -eq 0 -a "$(sig_id "$va_app/$worker_rel")" != "$worker_id"
vmutant workerlast -e 's#^        zy_sign "\$identity" "\$WORKER_ID" "\$app/\$WORKER_REL" "\$app" worker$#        :#' \
    -e 's#^    zy_sign "\$identity" "\$BUNDLE_ID" "\$app" "\$app" app$#    zy_sign "$identity" "$BUNDLE_ID" "$app" "$app" app; [ ! -e "$app/$WORKER_REL" ] || zy_sign "$identity" "$WORKER_ID" "$app/$WORKER_REL" "$app" worker#'
/bin/rm -f "$scratch/sign.log"
vembed build_app.workerlast.sh "$st/vm3" PATH="$fake_bin:$PATH" SIGN_IDENTITY="$fake_identity" ZHIYI_CHECK_CODESIGN_LOG="$scratch/sign.log"
expect "mutant (the worker signed after the app): the log shows that order, so the order check above can fail" test "$(signed_as "$scratch/sign.log" "$st/vm3" | /usr/bin/tail -n 1)" = "$fake_identity $name.app/$worker_rel"
vmutant noselftest -e 's#"\$worker" --selftest </dev/null 2>\&1); then$#/usr/bin/true </dev/null 2>\&1); then#'
va_worker="$vf/worker-broken" vembed build_app.noselftest.sh "$st/vm4"
expect "mutant (the worker's --selftest not run): a broken worker passes, so the refusal above can fail" test "$va_status" -eq 0
vmutant nozhcheck -e 's#for lang in en:"\$MIC_EN" zh-Hans:"\$MIC_ZH" zh-Hant:"\$MIC_ZH_HANT"; do$#for lang in en:"$MIC_EN"; do#'
va_spoil=spoil_zh vembed build_app.nozhcheck.sh "$st/vm5"
expect "mutant (the Chinese microphone text not checked): the app passes without it, so the refusal above can fail" test "$va_status" -eq 0
vmutant novoicecode -e '/^        ! nm "\$exe" 2>\/dev\/null | grep -E /,+1d'
laya_app "$st/vm7" exe-plain
/bin/cp "$vf/exe-voicecode" "$la_app/Contents/MacOS/$name"
/usr/bin/codesign --force --sign - --identifier "$bundle" "$la_app" >/dev/null 2>&1
"${no_laya_env[@]}" "$pkg/build_app.novoicecode.sh" --embed-laya "$la_app" >"$st/vm7.txt" 2>&1
expect "mutant (voice code not looked for): such an app passes, so the refusal above can fail" test $? -eq 0
vmutant nodetect -e 's#^        voice=1$#        voice=0#'
vembed build_app.nodetect.sh "$st/vm6"
expect "mutant (voice input not read off the app): --embed-laya fails on a voice app, so the first check above can fail" test "$va_status" -ne 0
/bin/rm -f "${pkg:?}"/build_app.*.sh "${pkg:?}"/make_pkg.*.sh

# ---------------------------------------------------------------------------------------------
# 8d. The hardened runtime, the entitlements (signing.sh) and the guard of the model plugins, on
# fake apps: stand-in programs, one of which names the guard as an executable with the plugin host
# does.
# ---------------------------------------------------------------------------------------------
echo "== the hardened runtime and the plugin guard"
pg="$scratch/pg"
/bin/mkdir -p "$pg"
guard_rel=Contents/Helpers/zhiyi-plugin-guard
guard_id="$bundle.plugin-guard"
printf '#include <stdio.h>\nint main(int c, char **v) { (void)v; if (c > 5) puts("../Helpers/zhiyi-plugin-guard"); return 0; }\n' >"$pg/host.c"
printf 'int main(void) { return 0; }\n' >"$pg/guard.c"
for program in host guard; do
    /usr/bin/cc -arch arm64 -mmacosx-version-min="$(get MIN_MACOS)" "$pg/$program.c" -o "$pg/$program" 2>>"$pg/cc.txt"
done
expect "control: the stand-ins are built" test -x "$pg/host" -a -x "$pg/guard"
hardened() { bash -c '. "$1"; zy_is_hardened "$2"' _ "$pkg/signing.sh" "$1"; }
entitled() { bash -c '. "$1"; zy_entitlements_of "$2"' _ "$pkg/signing.sh" "$1" | /usr/bin/tr '\n' ' '; }
mic_ent=com.apple.security.device.audio-input
lib_ent=com.apple.security.cs.disable-library-validation
host_only() { /bin/cp "$pg/host" "$1/Contents/MacOS/$name"; seal "$1"; }
host_and_guard() {
    /bin/mkdir -p "$1/Contents/Helpers"
    /bin/cp "$pg/guard" "$1/$guard_rel"; /bin/chmod 755 "$1/$guard_rel"
    host_only "$1"
}
nest_prep=host_only nest build_app.sh "$st/pg1"
expect "an app whose executable runs plugins, without the guard: refused" test "$nest_status" -ne 0 -a -n "$(/usr/bin/grep -F "the app has no $guard_rel" "$st/pg1.txt")"
nest_prep=host_and_guard nest build_app.sh "$st/pg2"
expect "with the guard: exits 0, the guard has its identifier ($guard_id)" test "$nest_status" -eq 0 -a "$(sig_id "$nest_app/$guard_rel")" = "$guard_id"
for part in "$nest_app" "$nest_app/Contents/MacOS/$name" "$nest_app/$guard_rel" "$nest_nested"; do
    expect "... hardened runtime, no entitlements: ${part#"$st/pg2/"}" test "$(hardened "$part" && echo yes)" = yes -a -z "$(entitled "$part")"
done
make_mutant build_app.sh build_app.noguardsign.sh -e 's#^        zy_sign "\$identity" "\$GUARD_ID" "\$app/\$GUARD_REL"$#        :#'
nest_prep=host_and_guard nest build_app.noguardsign.sh "$st/pg3"
expect "mutant (the guard not signed): refused" test "$nest_status" -ne 0
make_mutant build_app.sh build_app.softsettings.sh -e 's#^        zy_sign "\$identity" "\$SETTINGS_ID" "\$nested"$#        codesign --force --sign "$identity" --identifier "$SETTINGS_ID" "$nested"#'
nest_prep=host_and_guard nest build_app.softsettings.sh "$st/pg4"
expect "mutant (the settings program signed without the hardened runtime): the build fails" test "$nest_status" -ne 0 -a -n "$(/usr/bin/grep -F 'no hardened runtime: Contents/Helpers/ZhiyiSettings.app' "$st/pg4.txt")"
nest_prep=
tr_pkg make_pkg.sh "$st/pg2" "$scratch/pgpk1"
expect "make_pkg.sh packages it: the guard in the package is $guard_id, mode 755, hardened" test "$pkg_status" -eq 0 -a "$(sig_id "$pkgd_app/$guard_rel")" = "$guard_id" -a "$(/usr/bin/stat -f %Lp "$pkgd_app/$guard_rel")" = 755 -a "$(hardened "$pkgd_app/$guard_rel" && echo yes)" = yes
# soft: pg2 with everything signed without the hardened runtime.
/usr/bin/ditto "$st/pg2" "$st/pgsoft"
soft_app="$st/pgsoft/$name.app"
/usr/bin/codesign --force --sign - --identifier "$guard_id" "$soft_app/$guard_rel" >/dev/null 2>&1
/usr/bin/codesign --force --sign - "$soft_app/$settings_rel" >/dev/null 2>&1
/usr/bin/codesign --force --sign - --identifier "$bundle" "$soft_app" >/dev/null 2>&1
expect "control: that app verifies and has no hardened runtime" test -z "$(/usr/bin/codesign --verify --deep --strict "$soft_app" 2>&1)" -a "$(hardened "$soft_app" || echo no)" = no
tr_pkg make_pkg.sh "$st/pgsoft" "$scratch/pgpk2"
expect "make_pkg.sh without --resign refuses code without the hardened runtime, no package" test "$pkg_status" -ne 0 -a -n "$(/usr/bin/grep -F 'no hardened runtime' "$scratch/pgpk2.txt")" -a ! -e "$scratch/pgpk2/$name-v3.0.0.pkg"
tr_pkg make_pkg.sh "$st/pgsoft" "$scratch/pgpk3" --resign
expect "make_pkg.sh --resign gives all of it the hardened runtime" test "$pkg_status" -eq 0 -a "$(hardened "$pkgd_app" && hardened "$pkgd_app/$guard_rel" && hardened "$pkgd_app/$settings_rel" && echo yes)" = yes -a "$(sig_id "$pkgd_app/$guard_rel")" = "$guard_id"
make_mutant make_pkg.sh make_pkg.nosigncheck.sh -e 's#^said=\$(zy_check_signing "\$APP_COPY") || die .*$#:#'
tr_pkg make_pkg.nosigncheck.sh "$st/pgsoft" "$scratch/pgpk4"
expect "mutant (the signatures not checked): such an app is packaged, so the refusal above can fail" test "$pkg_status" -eq 0
/usr/bin/ditto "$st/pg2" "$st/pgno"
/bin/rm -f "$st/pgno/$name.app/$guard_rel"
seal "$st/pgno/$name.app"
tr_pkg make_pkg.sh "$st/pgno" "$scratch/pgpk5"
expect "make_pkg.sh refuses an app that runs plugins and lacks the guard, no package" test "$pkg_status" -ne 0 -a -n "$(/usr/bin/grep -F "the app has no $guard_rel" "$scratch/pgpk5.txt")" -a ! -e "$scratch/pgpk5/$name-v3.0.0.pkg"
make_mutant make_pkg.sh make_pkg.noguard.sh -e 's#^        die "the app has no Contents/Helpers/zhiyi-plugin-guard.*$#        true#'
tr_pkg make_pkg.noguard.sh "$st/pgno" "$scratch/pgpk6"
expect "mutant (the guard not asked for): it is packaged, so the refusal above can fail" test "$pkg_status" -eq 0

# zhiyi-mcp and what the input method answers it from (mcp_checks.sh). First the two checks alone, on
# the files of the repository, then in apps.
echo "== settings by AI apps: zhiyi-mcp and its data"
mcp_rel=Contents/Helpers/zhiyi-mcp
mcp_id="$bundle.mcp"
mc="$scratch/mcpdata"
mcp_check() { bash -c '. "$1"; shift; "$@"' _ "$pkg/${mc_script:-mcp_checks.sh}" "$@"; }
mcp_data() { # data folder: the files, as build_app.sh copies them (default.json: any)
    /bin/mkdir -p "$1"
    /bin/cp "$src_root/data/settings_catalog.json" "$src_root/data/themes.json" "$src_root/data/punctuation.json" \
        "$src_root/data/default.json" "$src_root/data/mixed_english.tsv" "$src_root"/data/words.zh-Han?.tsv "$src_root"/data/ui.*.json "$src_root"/mac/settings/Resources/ui.mac.*.json "$1/"
}
mcp_data "$mc/data"
expect "the files McpService reads: a data folder with all of them passes" mcp_check zy_mcp_data_wrong "$src_root" "$mc/data"
for f in settings_catalog.json default.json themes.json punctuation.json ui.zh-CN.json ui.zh-TW.json ui.en-US.json \
    ui.mac.zh-CN.json ui.mac.zh-TW.json ui.mac.en-US.json; do
    /bin/mv "$mc/data/$f" "$mc/away"
    said=$(mcp_check zy_mcp_data_wrong "$src_root" "$mc/data")
    expect "... without $f: refused, naming it" test $? -ne 0 -a "$said" = "$f is missing"
    /bin/mv "$mc/away" "$mc/data/$f"
done
printf ' ' >>"$mc/data/settings_catalog.json"
said=$(mcp_check zy_mcp_data_wrong "$src_root" "$mc/data")
expect "... with another settings_catalog.json than the sources': refused" test $? -ne 0 -a "$said" = "settings_catalog.json is not the one of the sources"
mcp_data "$mc/data"
printf '{}\n' >"$mc/data/ui.fr-FR.json"
said=$(mcp_check zy_mcp_data_wrong "$src_root" "$mc/data")
expect "... with the texts of a language the sources do not have: refused" test $? -ne 0 -a "$said" = "ui.fr-FR.json is not a text file of the sources"
/bin/rm -f "$mc/data/ui.fr-FR.json"
make_mutant mcp_checks.sh mcp_checks.nodata.sh -e 's#^ZY_MCP_DATA="settings_catalog.json #ZY_MCP_DATA="#'
/bin/mv "$mc/data/settings_catalog.json" "$mc/away"
mc_script=mcp_checks.nodata.sh expect "mutant (the catalog not in the list): a folder without it passes, so the checks above can fail" mcp_check zy_mcp_data_wrong "$src_root" "$mc/data"
/bin/mv "$mc/away" "$mc/data/settings_catalog.json"
# Stand-ins: the program, and the program of the tests, which knows --socket.
printf '#include <string.h>\nint main(int c, char **v) { return c > 2 && strcmp(v[1], "--socket") == 0 ? 3 : 0; }\n' >"$pg/mcptest.c"
/usr/bin/cc -O0 -fno-builtin -arch arm64 -mmacosx-version-min="$(get MIN_MACOS)" "$pg/mcptest.c" -o "$pg/mcptest" 2>>"$pg/cc.txt"
expect "control: the stand-in for the tests' program is built" test -x "$pg/mcptest"
mcp_with() { # app, program: put in and the data with it, sealed by the caller
    host_and_guard "$1"
    /bin/cp "$2" "$1/$mcp_rel"; /bin/chmod 755 "$1/$mcp_rel"
    mcp_data "$1/Contents/Resources/$data_subdir"
    seal "$1"
}
mcp_app() { mcp_with "$1" "$pg/guard"; }
mcp_test_option() { mcp_with "$1" "$pg/mcptest"; }
mcp_test_name() { mcp_with "$1" "$pg/guard"; /bin/cp "$pg/guard" "$1/$mcp_rel-for-tests"; seal "$1"; }
nest_prep=mcp_app nest build_app.sh "$st/mc1"
expect "an app with zhiyi-mcp: signed as $mcp_id, hardened, no entitlements" test "$nest_status" -eq 0 -a "$(sig_id "$nest_app/$mcp_rel")" = "$mcp_id" -a "$(hardened "$nest_app/$mcp_rel" && echo yes)" = yes -a -z "$(entitled "$nest_app/$mcp_rel")"
make_mutant build_app.sh build_app.nomcpsign.sh -e 's#^        zy_sign "\$identity" "\$MCP_ID" "\$app/\$MCP_REL"$#        :#'
nest_prep=mcp_app nest build_app.nomcpsign.sh "$st/mc2"
expect "mutant (zhiyi-mcp not signed): refused" test "$nest_status" -ne 0
nest_prep=mcp_test_option nest build_app.sh "$st/mc3"
expect "a zhiyi-mcp with the tests' option --socket: build_app.sh refuses the app" test "$nest_status" -ne 0 -a -n "$(/usr/bin/grep -F "$mcp_rel (has the tests' option --socket)" "$st/mc3.txt")"
nest_prep=mcp_test_name nest build_app.sh "$st/mc4"
expect "an app with zhiyi-mcp-for-tests: build_app.sh refuses it" test "$nest_status" -ne 0 -a -n "$(/usr/bin/grep -F "$mcp_rel-for-tests (made for the tests)" "$st/mc4.txt")"
make_mutant build_app.sh build_app.testprograms.sh -e 's#^    said=\$(zy_find_test_programs "\$app") || die .*$#    :#'
nest_prep=mcp_test_option nest build_app.testprograms.sh "$st/mc5"
expect "mutant (the tests' programs not looked for): it passes, so the refusals above can fail" test "$nest_status" -eq 0
nest_prep=
# make_pkg.sh takes the scratch folder for the repository: it needs the sources of those files.
/bin/cp "$src_root/data/settings_catalog.json" "$src_root/data/themes.json" "$src_root/data/mixed_english.tsv" \
    "$src_root"/data/words.zh-Han?.tsv "$scratch/data/"
tr_pkg make_pkg.sh "$st/mc1" "$scratch/mcpk1"
expect "make_pkg.sh packages it: zhiyi-mcp in the package is $mcp_id, mode 755" test "$pkg_status" -eq 0 -a "$(sig_id "$pkgd_app/$mcp_rel")" = "$mcp_id" -a "$(/usr/bin/stat -f %Lp "$pkgd_app/$mcp_rel")" = 755
mcp_variant() { # folder, command on the app...: a copy of mc1, changed and sealed again
    local folder=$1
    shift
    /usr/bin/ditto "$st/mc1" "$folder"
    "$@" "$folder/$name.app"
    seal "$folder/$name.app"
}
no_catalog() { /bin/rm -f "$1/Contents/Resources/$data_subdir/settings_catalog.json"; }
no_words() { /bin/rm -f "$1/Contents/Resources/$data_subdir/words.zh-Hans.tsv"; }
no_mac_texts() { /bin/rm -f "$1/Contents/Resources/$data_subdir/ui.mac.zh-TW.json"; }
other_id() { sign_as zy.check.other "$1/$mcp_rel"; }
for_tests() { /bin/cp "$1/$mcp_rel" "$1/$mcp_rel-for-tests"; }
refused_pkg() { # app folder, out folder, message
    tr_pkg make_pkg.sh "$1" "$2"
    [ "$pkg_status" -ne 0 ] && /usr/bin/grep -q -F -- "$3" "$2.txt" && [ ! -e "$2/$name-v3.0.0.pkg" ]
}
mcp_variant "$st/mcnc" no_catalog
expect "make_pkg.sh refuses it without settings_catalog.json, no package" refused_pkg "$st/mcnc" "$scratch/mcpk2" "settings_catalog.json is missing"
mcp_variant "$st/mcnt" no_mac_texts
expect "... without ui.mac.zh-TW.json" refused_pkg "$st/mcnt" "$scratch/mcpk3" "ui.mac.zh-TW.json is missing"
mcp_variant "$st/mcnw" no_words
expect "... without words.zh-Hans.tsv" refused_pkg "$st/mcnw" "$scratch/mcpk8" "words.zh-Hans.tsv is missing"
mcp_variant "$st/mcid" other_id
expect "... with zhiyi-mcp under another identifier" refused_pkg "$st/mcid" "$scratch/mcpk4" "zhiyi-mcp is not signed with the identifier $mcp_id"
mcp_variant "$st/mcft" for_tests
expect "... with zhiyi-mcp-for-tests in it" refused_pkg "$st/mcft" "$scratch/mcpk5" "$mcp_rel-for-tests (made for the tests)"
tr_pkg make_pkg.sh "$st/mcid" "$scratch/mcpk6" --resign
expect "make_pkg.sh --resign signs zhiyi-mcp as $mcp_id, whatever it was before" test "$pkg_status" -eq 0 -a "$(sig_id "$pkgd_app/$mcp_rel")" = "$mcp_id"
make_mutant make_pkg.sh make_pkg.nomcpdata.sh -e 's#^if \[ -e "\$APP_COPY/Contents/Helpers/zhiyi-mcp" \]; then$#if false; then#'
tr_pkg make_pkg.nomcpdata.sh "$st/mcnc" "$scratch/mcpk7"
expect "mutant (the data not looked at): it is packaged, so the refusals above can fail" test "$pkg_status" -eq 0
/bin/rm -rf "$mc" "$pkg"/mcp_checks.*.sh
# The entitlements of a voice app: the microphone and ONNX Runtime for the input method, ONNX
# Runtime for the worker, none for the rest.
vembed build_app.sh "$st/pgv"
expect "a voice app signed ad-hoc: the input method has audio-input and library validation off" test "$va_status" -eq 0 -a "$(entitled "$va_app")" = "$lib_ent $mic_ent "
expect "... the worker has library validation off and not the microphone" test "$(entitled "$va_app/$worker_rel")" = "$lib_ent "
expect "... the runtime has no entitlements" test -z "$(entitled "$va_app/$ort_in_app")"
voice_app "$st/pgm"
/usr/bin/codesign --force --sign - --options runtime --identifier "$bundle" "$va_app" >/dev/null 2>&1
tr_pkg make_pkg.sh "$st/pgm" "$scratch/pgpk7"
expect "make_pkg.sh refuses a voice app whose input method lacks its entitlements" test "$pkg_status" -ne 0 -a -n "$(/usr/bin/grep -F 'entitlements of ' "$scratch/pgpk7.txt")" -a ! -e "$scratch/pgpk7/$name-v3.0.0.pkg"
/bin/rm -f "${pkg:?}"/build_app.*.sh "${pkg:?}"/make_pkg.*.sh

# 9. Every process of the installed app is ended before or after that app is replaced or removed
# (app_processes.sh): by the path of the app, never by name. Stand-ins (small programs of this
# check) run as the input method, the settings program, llama-server and the voice worker of an app
# in the scratch folder; programs of the same names run from other folders, a reader has one of the
# files open and a mapper has it mapped: those must survive.
#
# 9a checks the lookup alone, with no signal sent, and its mutants. 9b runs the real stops, each
# behind a GUARD: a "logger copy" of the very code that is about to run, whose kill writes the pids
# to a log instead; when it names anything but the stand-ins to be ended, or the copy still has a
# kill ("UNSAFE") or does not run, the real run is refused (and counted as a failure). Under the
# guard is the fence (top of this file). 9c shows that the guard refuses widened lookups and changed
# kill lines, 9d runs the package's preinstall and postinstall.
echo "== the processes of an app are ended by its path, never by name"
# The filter of what a process was started as, on made-up "pid command" lines. Nothing is run.
awk_lines='  100 /A/B C.app/Contents/MacOS/x
  101 /A/B C.app/Contents/MacOS/../Helpers/zhiyi-asr-worker
  102 /A/B C.app/Contents/../../x
  103 /A/B C.app.old/Contents/MacOS/x
  104 /A/B C.appContents/MacOS/x
  105 /Z/A/B C.app/Contents/MacOS/x
    1 /A/B C.app/Contents/MacOS/x
  106 x /A/B C.app/Contents/MacOS/x
  107 /A/B C.app/Contents/Helpers/llama-server
  108 /A/B C.app/Contents/Helpers/../../../x'
filtered() { printf '%s\n' "$awk_lines" | bash -c '. "$1"; zy_started_under "/A/B C.app"' _ "$pkg/app_processes.sh" | /usr/bin/tr '\n' ' '; }
expect "what a process was started as: inside the app's Contents only (a space in the path, MacOS/.. of the voice worker; not a look-alike folder, not a way out by .., not pid 1)" \
    test "$(filtered)" = "100 101 107 "
expect "a path that is not an absolute .app path names no process" test -z "$(bash -c '. "$1"; for p in x.app /a/../b.app /a/b / ""; do zy_app_pids "$p"; done' _ "$pkg/app_processes.sh")"
# The loop of zy_stop_app with made-up pids and a stub instead of kill (nothing is signalled): a
# process that appears while it waits gets SIGTERM as well, and none gets it twice.
loop_out=$(bash -c '. "$1"; counter=$2; echo 0 >"$counter"
    zy_app_pids() { local n; n=$(/bin/cat "$counter"); echo $((n + 1)) >"$counter"; case $n in 0) echo 99991 ;; 1) echo 99991; echo 99992 ;; esac; }
    function /bin/kill { echo "stub $*"; }
    function /bin/ps { :; }
    function /bin/sleep { :; }
    zy_stop_app /x/y.app ""; echo "status $?"' _ "$pkg/app_processes.sh" "$scratch/loop-count" | /usr/bin/grep '^stub\|^status' | /usr/bin/tr '\n' ';')
expect "the stop: a process that appears while waiting is ended too, none is signalled twice ($loop_out)" test "$loop_out" = "stub -TERM 99991;stub -TERM 99992;status 0;"

printf '#include <unistd.h>\nint main(void) { for (;;) pause(); }\n' >"$scratch/sleeper.c"
# The slow one needs 2 s after SIGTERM before it exits (its flush), like the probe of section 3.
/bin/cat >"$scratch/slow.c" <<'EOF_SLOW'
#include <signal.h>
#include <time.h>
static volatile sig_atomic_t term;
static void on_term(int s) { (void)s; term = 1; }
int main(void) {
    sigset_t block, old;
    sigemptyset(&block);
    sigaddset(&block, SIGTERM);
    sigprocmask(SIG_BLOCK, &block, &old);
    signal(SIGTERM, on_term);
    while (!term) sigsuspend(&old);
    struct timespec t = {2, 0};
    while (nanosleep(&t, &t) != 0) {}
    return 0;
}
EOF_SLOW
# The mapper maps a file (which lsof lists like a program's own) without running it.
printf '#include <fcntl.h>\n#include <sys/mman.h>\n#include <unistd.h>\nint main(int n, char **v) { int fd = n > 1 ? open(v[1], O_RDONLY) : -1; if (fd < 0 || mmap(0, 1, PROT_READ, MAP_SHARED, fd, 0) == MAP_FAILED) return 1; close(fd); for (;;) pause(); }\n' >"$scratch/mapper.c"
if /usr/bin/cc -Wall -Werror -o "$scratch/sleeper" "$scratch/sleeper.c" 2>"$scratch/sleeper-cc.txt" &&
    /usr/bin/cc -Wall -Werror -o "$scratch/slow" "$scratch/slow.c" 2>>"$scratch/sleeper-cc.txt" &&
    /usr/bin/cc -Wall -Werror -o "$scratch/mapper" "$scratch/mapper.c" 2>>"$scratch/sleeper-cc.txt"; then
    ok "the stand-ins compile"
else
    bad "the stand-ins compile ($(/usr/bin/head -n 2 "$scratch/sleeper-cc.txt"))"
fi

settings_rel="Contents/Helpers/ZhiyiSettings.app/Contents/MacOS/ZhiyiSettings"
# put PATH [BINARY]: a fresh copy of the sleeper (or BINARY) at PATH.
put() {
    /bin/mkdir -p "$(/usr/bin/dirname "$1")"
    /bin/rm -f "$1"; /bin/cp "${2:-$scratch/sleeper}" "$1"
}
# start_as PATH [ARGUMENT]: starts the program by exactly this path; prints its pid once it runs.
start_as() {
    local pid i
    "$@" </dev/null >/dev/null 2>&1 &
    pid=$!
    for i in $(/usr/bin/seq 1 100); do
        [ "$(/bin/ps -ww -o comm= -p "$pid" 2>/dev/null)" = "$1" ] && break
        /bin/sleep 0.05
    done
    echo "$pid"
}
# hold_open PATH: a process that has PATH open for reading (fd 3) and does not run it; prints its pid.
hold_open() {
    /bin/bash -c 'exec 3<"$1"; exec /bin/sleep 600' _ "$1" </dev/null >/dev/null 2>&1 &
    echo $!
}
opened() { # pid file: does the process have the file open or mapped yet?
    local i
    for i in $(/usr/bin/seq 1 50); do
        /usr/sbin/lsof -a -p "$1" -t -- "$2" >/dev/null 2>&1 && return 0
        /bin/sleep 0.1
    done
    return 1
}
alive() { /bin/kill -0 "$1" 2>/dev/null; }
# gone_now PID: the process has exited (no such process, or a zombie not collected yet).
gone_now() {
    local st
    st=$(/bin/ps -o stat= -p "$1" 2>/dev/null)
    case $st in '' | Z*) return 0 ;; *) return 1 ;; esac
}
gone_within() { # pid, tenths of a second
    local i
    for i in $(/usr/bin/seq 1 "$2"); do gone_now "$1" && return 0; /bin/sleep 0.1; done
    gone_now "$1"
}
# named_in FILE: the distinct pids FILE holds (one per line or several to a line, as kill gets them).
named_in() { /usr/bin/tr -s ' \t' '\n\n' <"$1" | /usr/bin/grep -v '^$' | /usr/bin/sort -u; }
sorted() { printf '%s\n' "$@" | /usr/bin/sort -u; }

# The processes around the app at APP (whose input method executable is Contents/MacOS/IME):
#   its own   t_ime, t_set (settings), t_srv (llama-server), t_wrk (the voice worker, started the way
#             the input method starts it: Contents/MacOS/../Helpers/...), t_lnk (the input method's
#             program started through a symbolic link to the app), t_mcp (zhiyi-mcp, as an AI app
#             starts it)
#   others    d_ime d_set d_srv d_wrk d_mcp (the same names in another folder), d_old (in "APP.old"),
#             r_pid (has a program of APP open), m_pid (has it mapped)
own_roles="t_ime t_set t_srv t_wrk t_mcp t_lnk"
other_roles="d_ime d_set d_srv d_wrk d_mcp d_old r_pid m_pid"
slow_ime=0
start_around() { # app, ime name
    local app=$1 ime=$2 decoy="$scratch/decoy/${1##*/}" link="$scratch/linked-${1##*/}"
    if [ "$slow_ime" = 1 ]; then put "$app/Contents/MacOS/$ime" "$scratch/slow"; else put "$app/Contents/MacOS/$ime"; fi
    put "$app/$settings_rel"; put "$app/Contents/Helpers/llama-server"; put "$app/Contents/Helpers/zhiyi-asr-worker"
    put "$app/Contents/Helpers/zhiyi-mcp"; put "$decoy/Contents/Helpers/zhiyi-mcp"
    put "$decoy/Contents/MacOS/$ime"; put "$decoy/$settings_rel"; put "$decoy/Contents/Helpers/llama-server"
    put "$decoy/Contents/Helpers/zhiyi-asr-worker"; put "$app.old/Contents/MacOS/$ime"
    /bin/rm -f "$link"; /bin/ln -s "$app" "$link"
    t_ime=$(start_as "$app/Contents/MacOS/$ime")
    t_set=$(start_as "$app/$settings_rel")
    t_srv=$(start_as "$app/Contents/Helpers/llama-server")
    t_wrk=$(start_as "$app/Contents/MacOS/../Helpers/zhiyi-asr-worker")
    t_mcp=$(start_as "$app/Contents/Helpers/zhiyi-mcp")
    t_lnk=$(start_as "$link/Contents/MacOS/$ime")
    d_ime=$(start_as "$decoy/Contents/MacOS/$ime")
    d_set=$(start_as "$decoy/$settings_rel")
    d_srv=$(start_as "$decoy/Contents/Helpers/llama-server")
    d_wrk=$(start_as "$decoy/Contents/Helpers/zhiyi-asr-worker")
    d_mcp=$(start_as "$decoy/Contents/Helpers/zhiyi-mcp")
    d_old=$(start_as "$app.old/Contents/MacOS/$ime")
    r_pid=$(hold_open "$app/Contents/MacOS/$ime"); opened "$r_pid" "$app/Contents/MacOS/$ime"
    m_pid=$(start_as "$scratch/mapper" "$app/Contents/MacOS/$ime"); opened "$m_pid" "$app/Contents/MacOS/$ime"
}
pids_of() { local role; for role in "$@"; do printf '%s\n' "${!role}"; done; }
# replace_app APP IME: what an upgrade does: the old tree is renamed away and deleted, new files
# are at the old paths.
replace_app() {
    /bin/mv "$1" "$1.gone"; /bin/rm -rf "$1.gone"
    put "$1/Contents/MacOS/$2"; put "$1/$settings_rel"; put "$1/Contents/Helpers/llama-server"; put "$1/Contents/Helpers/zhiyi-asr-worker"
    put "$1/Contents/Helpers/zhiyi-mcp"
}
# End what is left of them, each by its pid.
end_around() {
    local role pid
    for role in $own_roles $other_roles; do
        pid=${!role}
        gone_now "$pid" || /bin/kill -TERM "$pid" 2>/dev/null
    done
    for role in $own_roles $other_roles; do gone_within "${!role}" 60 || /bin/kill -KILL "${!role}" 2>/dev/null; done
}
sapp="$scratch/procs/$name.app"

# 9a. The lookup alone; no signal is sent. lookup_case FILE APP [replaced | deleted]: sets l_named
# (what the code of FILE names for APP) after, if asked, replacing or deleting the app under the
# running processes.
lookup_of() { bash -c '. "$1"; zy_app_pids "$2"' _ "$1" "$2"; }
lookup_case() { # app_processes file, app, [replaced|deleted]
    start_around "$sapp" "$name"
    case ${3:-} in
        replaced) replace_app "$sapp" "$name" ;;
        deleted) /bin/rm -rf "$sapp" ;;
    esac
    lookup_of "$pkg/$1" "$2" >"$scratch/named.txt" 2>/dev/null
    l_named=$(named_in "$scratch/named.txt")
    l_own=$(sorted $(pids_of $own_roles))
    l_started=$(sorted $(pids_of t_ime t_set t_srv t_wrk t_mcp)) # those started by a path inside the app
    l_set=$t_set l_lnk=$t_lnk l_wrk=$t_wrk l_map=$m_pid l_old=$d_old l_reader=$r_pid
    end_around
}
has() { printf '%s\n' "$l_named" | /usr/bin/grep -q -x "$1"; }
lookup_case app_processes.sh "$sapp"
expect "the lookup names exactly the six processes of the app: not the same names elsewhere, not 'APP.old', not the reader, not the mapper" test "$l_named" = "$l_own"
lookup_case app_processes.sh "$sapp/Contents/Helpers/ZhiyiSettings.app"
expect "the lookup of the nested settings program names it alone" test "$l_named" = "$l_set"
lookup_case app_processes.sh "$sapp" replaced
expect "after the app was replaced the five started by a path inside it are still named, and nothing else" test "$l_named" = "$l_started"
lookup_case app_processes.sh "$sapp" deleted
expect "after the app was deleted they are named as well" test "$l_named" = "$l_started"
make_mutant app_processes.sh app_processes.noconfirm.sh -e 's#^                    "\$physical/Contents/"\*) echo "\$pid" ;;$#                    *) echo "$pid" ;;#'
lookup_case app_processes.noconfirm.sh "$sapp"
expect "mutant (a pid lsof lists is not confirmed): the mapper is named, so the check above can fail" has "$l_map"
make_mutant app_processes.sh app_processes.wideprefix.sh -e 's#^    ZY_PREFIX="\$1/Contents/" #    ZY_PREFIX="$1" #'
lookup_case app_processes.wideprefix.sh "$sapp"
expect "mutant (the path without /Contents/ as the prefix): the look-alike 'APP.old' is named, so the check above can fail" has "$l_old"
make_mutant app_processes.sh app_processes.nolsof.sh -e '/^zy_running_from() { # app$/a\
    return 0
'
lookup_case app_processes.nolsof.sh "$sapp"
expect "mutant (only what a process was started as): the one started through a link is missed, so the check above can fail" test "$l_named" = "$l_started"
make_mutant app_processes.sh app_processes.nops.sh -e 's#| zy_started_under "\$1" || true$#| /usr/bin/true || true#'
lookup_case app_processes.nops.sh "$sapp" replaced
expect "mutant (only the files that are there now): after a replacement nothing is found, so the check above can fail" test -z "$l_named"
make_mutant app_processes.sh app_processes.nocollapse.sh -e '/^            while (sub(/d'
lookup_case app_processes.nocollapse.sh "$sapp" replaced
expect "mutant (MacOS/.. not understood): the voice worker of a replaced app is missed, so the check above can fail" test -n "$l_named" -a "$l_named" != "$l_started"

# The real stops. logger_copy SCRIPT COPY: COPY is SCRIPT (app_processes.sh or a rendered pkg
# script) with its kill replaced by writing the pids to $ZY_SIGNAL_LOG, and the wait after the kill
# cut to one look. It must have changed, and no line of it but a comment or a message may say kill
# (mentions_kill), or it is not run.
logger_copy() {
    /usr/bin/sed -e 's|/bin/kill -TERM |/bin/echo >>"${ZY_SIGNAL_LOG:-/dev/null}" |' -e 's|-ge [0-9][0-9]* ]|-ge 0 ]|' "$1" >"$2"
    /bin/chmod 755 "$2"
    ! /usr/bin/cmp -s "$1" "$2" && [ -z "$(mentions_kill "$2")" ]
}
# variant FILE: a package_common.sh that uses the app_processes.sh of FILE (a name in $pkg); prints it.
variant() {
    local d="$scratch/variant/$1"
    /bin/mkdir -p "$d"
    /bin/cp "$pkg/package_common.sh" "$d/package_common.sh"
    /bin/cp "$pkg/$1" "$d/app_processes.sh"
    echo "$d/package_common.sh"
}
# stop_fn FILE APP: stop_app_processes, as dev_install.sh and uninstall.sh call it.
stop_fn() { bash -c '. "$1"; DRY_RUN=0; DESTDIR=; stop_app_processes "$2"' _ "$(variant "$1")" "$2"; }
# (the folder above the install folder read-only: the preinstall's way when it cannot set the app aside)
pre_run() {
    local status
    /bin/chmod 555 "$pk/Library"
    "$1" / / /
    status=$?
    /bin/chmod 755 "$pk/Library"
    return "$status"
}
pre_aside() { "$1" / / /; }
pre_other() { "$1" / / /Volumes/Other; }
post_run() { /bin/rm -f "$hk/stub.log"; : >"$hk/.zhiyi-pkg-test-root"; env ZHIYI_PKG_TEST_ROOT="$hk" "$1" / / /; }
# What the logger copies would signal; "UNSAFE" when a copy may not be run or does not run.
logged_stop() { # app_processes file, app
    local log="$scratch/signal-log.txt"
    : >"$log"
    logger_copy "$pkg/$1" "$pkg/$1.logger" || { echo "UNSAFE"; return 1; }
    ZY_SIGNAL_LOG="$log" stop_fn "$1.logger" "$2" >"$scratch/logger.txt" 2>&1 || { echo "UNSAFE"; return 1; }
    /bin/cat "$log"
}
logged_script() { # runner, rendered pkg script
    local log="$scratch/signal-log.txt"
    : >"$log"
    logger_copy "$2" "$2.logger" || { echo "UNSAFE"; return 1; }
    ZY_SIGNAL_LOG="$log" "$1" "$2.logger" >"$scratch/logger.txt" 2>&1 || { echo "UNSAFE"; return 1; }
    /bin/cat "$log"
}

# around_case APP IME WANTED GUARD COMMAND...: the processes around APP run; WANTED names the roles
# that must end. GUARD prints the pids the logger copy of the code COMMAND runs would signal;
# COMMAND runs only when every one of them is wanted, and the fence lets only the wanted pids
# through. Sets refused, ended (yes: every wanted one exited), ended_now (yes: they had exited when
# COMMAND returned), spared (yes: every other one lives) and untouched (yes: every wanted one lives).
around_before= # a command run once the processes are up (to replace the app under them)
around_case() {
    local app=$1 ime=$2 wanted=$3 guard=$4 named want role pid
    shift 4
    start_around "$app" "$ime"
    [ -z "$around_before" ] || $around_before "$app" "$ime"
    want=$(sorted $(pids_of $wanted))
    refused=no
    $guard >"$scratch/guard.txt" 2>/dev/null
    named=$(named_in "$scratch/guard.txt")
    if [ -n "$named" ] && [ -n "$(printf '%s\n' "$named" | /usr/bin/grep -v -x -F "$want")" ]; then
        refused=yes
        : >"$scratch/stop.txt"
        [ "${quiet_refusal:-0}" = 1 ] || bad "GUARD: the lookup in the ${app##*/} case names pids that are not stand-ins to be ended: its real stop is NOT run"
    else
        allow $want
        "$@" >"$scratch/stop.txt" 2>&1
        allow_none
    fi
    ended_now=yes; ended=yes; spared=yes; untouched=yes
    for role in $wanted; do gone_now "${!role}" || ended_now=no; done
    for role in $wanted; do
        pid=${!role}
        if [ "$refused" = no ]; then gone_within "$pid" 50 || ended=no; else ended=no; fi
        alive "$pid" || untouched=no
    done
    for role in $own_roles $other_roles; do
        case " $wanted " in *" $role "*) ;; *) alive "${!role}" || spared=no ;; esac
    done
    end_around
}

# The guard itself: a lookup that names one more pid refuses the real run (the command would leave a
# mark); one that names only wanted stand-ins lets it run.
guard_extra() { echo "$t_ime $d_ime"; }
guard_real() { logged_stop app_processes.sh "$sapp"; }
mark_run() { : >"$scratch/guard-ran"; }
/bin/rm -f "$scratch/guard-ran"
quiet_refusal=1 around_case "$sapp" "$name" "$own_roles" guard_extra mark_run
expect "the guard: a lookup that names another process as well refuses the real run (it did not run)" test "$refused" = yes -a ! -e "$scratch/guard-ran" -a "$untouched" = yes
around_case "$sapp" "$name" "$own_roles" guard_real mark_run
expect "the guard: a lookup that names only the stand-ins to be ended lets the run go on" test "$refused" = no -a -e "$scratch/guard-ran"
/bin/rm -f "$scratch/guard-ran"

# 9b. stop_app_processes, as dev_install.sh and uninstall.sh call it.
around_case "$sapp" "$name" "$own_roles" guard_real stop_fn app_processes.sh "$sapp"
expect "stop_app_processes: the input method, the settings program, llama-server, the voice worker and zhiyi-mcp of the app end" test "$ended" = yes
expect "stop_app_processes: and had ended when it returned" test "$ended_now" = yes -a -n "$(/usr/bin/grep "every process of $sapp has ended" "$scratch/stop.txt")"
expect "stop_app_processes: the same names in other folders, the reader and the mapper still run" test "$spared" = yes
guard_set() { logged_stop app_processes.sh "$sapp/Contents/Helpers/ZhiyiSettings.app"; }
around_case "$sapp" "$name" t_set guard_set stop_fn app_processes.sh "$sapp/Contents/Helpers/ZhiyiSettings.app"
expect "stop_app_processes of the nested settings program (dev_install.sh, before the swap): it alone ends" test "$ended" = yes -a "$spared" = yes
around_before=replace_app
around_case "$sapp" "$name" "t_ime t_set t_srv t_wrk t_mcp" guard_real stop_fn app_processes.sh "$sapp"
expect "stop_app_processes after the app was replaced (dev_install.sh, after the swap): the old processes end, nothing else" test "$ended" = yes -a "$spared" = yes
around_before=
/usr/bin/sed 's/-ge 20 ]/-ge 1 ]/' "$pkg/app_processes.nokill.sh" >"$pkg/app_processes.nokillshort.sh"
guard_nokill() { logged_stop app_processes.nokillshort.sh "$sapp"; }
around_case "$sapp" "$name" "$own_roles" guard_nokill stop_fn app_processes.nokillshort.sh "$sapp"
expect "mutant (no kill): the processes survive, so the checks above can fail" test "$untouched" = yes -a "$refused" = no
expect "... and the script warns that something is still running" /usr/bin/grep -q "warning: a process of .* is still running" "$scratch/stop.txt"
slow_ime=1
around_case "$sapp" "$name" "$own_roles" guard_real stop_fn app_processes.sh "$sapp"
expect "the stop waits: the input method that needs 2 s to flush had exited when it returned" test "$ended_now" = yes
guard_nowait() { logged_stop app_processes.nowait.sh "$sapp"; }
around_case "$sapp" "$name" "$own_roles" guard_nowait stop_fn app_processes.nowait.sh "$sapp"
expect "mutant (no wait): it returns while the slow one still runs, so the check above can fail" test "$ended_now" = no -a "$ended" = yes
slow_ime=0
no_app="$scratch/no-such-app/$name.app"
guard_none() { logged_stop app_processes.sh "$no_app"; }
around_case "$sapp" "$name" "" guard_none stop_fn app_processes.sh "$no_app"
expect "an app with no process running: says so, and everything else lives" test -n "$(/usr/bin/grep "no process of $no_app is running" "$scratch/stop.txt")" -a "$spared" = yes

# 9c. Widened lookups and changed kill lines: the guard must refuse each (the command behind the
# guard is mark_run, NEVER the mutant's stop: a guard that failed here would run nothing that sends
# a signal). No signal may have gone through the fence either.
refused_case() { # description, app_processes mutant
    guard_mutant_file=$2
    guard_mutant() { logged_stop "$guard_mutant_file" "$sapp"; }
    /bin/rm -f "$scratch/guard-ran"
    /bin/cp "$fence/sent" "$scratch/sent-before"
    quiet_refusal=1 around_case "$sapp" "$name" "$own_roles" guard_mutant mark_run
    expect "$1: the guard refuses the real run (it names $(named_in "$scratch/guard.txt" | /usr/bin/grep -c .)), and no signal is sent" \
        test "$refused" = yes -a ! -e "$scratch/guard-ran" -a "$untouched" = yes -a "$spared" = yes -a "$(/bin/cat "$fence/sent")" = "$(/bin/cat "$scratch/sent-before")"
}
look_line='^        left=\$(zy_app_pids "\$1")$'
make_mutant app_processes.sh app_processes.inline-map.sh -e "s#$look_line#        left=\$(/usr/sbin/lsof -a -d txt -t -- \"\$1\"/Contents/MacOS/* 2>/dev/null || true)#"
refused_case "mutant (zy_stop_app signals whatever has a program of the app mapped)" app_processes.inline-map.sh
make_mutant app_processes.sh app_processes.inline-noa.sh -e "s#$look_line#        left=\$(/usr/sbin/lsof -d txt -t -- \"\$1\"/Contents/MacOS/* 2>/dev/null || true)#"
refused_case "mutant (lsof without -a in zy_stop_app: the selections ORed)" app_processes.inline-noa.sh
for m in builtin-kill other-signal behind-echo inside-a-message in-a-helper; do
    helper=
    case $m in
        builtin-kill) m_sed="s#$kill_line#            kill -TERM \$pids 2>/dev/null || true#" ;;
        other-signal) m_sed="s#$kill_line#            /bin/kill -INT \$pids 2>/dev/null || true#" ;;
        behind-echo) m_sed="s#$kill_line#            echo ending; /bin/kill -KILL \$pids 2>/dev/null || true#" ;;
        inside-a-message) m_sed="s#$kill_line#            echo \"\$(/bin/kill -HUP \$pids)\"#" ;;
        in-a-helper) m_sed="s#$kill_line#            end_them \$pids#"
            helper='end_them() { /bin/kill -KILL "$@"; }' ;;
    esac
    make_mutant app_processes.sh app_processes.$m.sh -e "$m_sed"
    [ -z "$helper" ] || printf '%s\n' "$helper" >>"$pkg/app_processes.$m.sh"
    expect "mutant ($m): the preflight names the line, so the check would not run at all with it" test -n "$(unfenced_kills "$pkg/app_processes.$m.sh")"
    refused_case "mutant ($m): the logger copy still has a kill (UNSAFE)" app_processes.$m.sh
    expect "mutant ($m): the guard says UNSAFE" test "$(/bin/cat "$scratch/guard.txt")" = UNSAFE
done
# A logger copy that does not run to its end tells nothing about the lookup: refused as well (an
# empty log would otherwise let the real run go on).
make_mutant app_processes.sh app_processes.fails.sh -e '/^zy_stop_app() { # app, prefix of the messages$/a\
    exit 3
'
refused_case "mutant (zy_stop_app that fails before it looks)" app_processes.fails.sh
expect "mutant (zy_stop_app that fails): the guard says UNSAFE" test "$(/bin/cat "$scratch/guard.txt")" = UNSAFE
make_mutant pkg/preinstall pkg/preinstall.fails -e '2i\
exit 3
'
render_script preinstall.fails "$scratch/pre-fails.sh" "$pk_install"
expect "mutant (a preinstall that fails): the guard of the pkg scripts says UNSAFE" test "$(logged_script pre_run "$scratch/pre-fails.sh")" = UNSAFE
/bin/rm -f "$pkg/pkg/preinstall.fails"

# 9d. The package scripts, for real (rendered as in section 3: their own product name and install
# folder), each behind the guard of its own logger copy. The input method of these apps is not
# Contents/MacOS/<product name>: in the postinstall's app that file is the registration stub.
render_script preinstall "$scratch/pre.sh" "$pk_install"
render_script postinstall "$scratch/post-hk.sh" "$hk_install"
hk_app="$hk_install/$pk_name.app"
guard_pre() { logged_script pre_run "$scratch/pre.sh"; }
around_case "$pk_app" zyime "$own_roles" guard_pre pre_run "$scratch/pre.sh"
expect "preinstall: every process of the installed app ends, and had ended when it returned" test "$ended" = yes -a "$ended_now" = yes
expect "preinstall: the same names elsewhere, the reader and the mapper still run" test "$spared" = yes
render_script preinstall "$scratch/pre-nokill.sh" "$pk_install" app_processes.nokillshort.sh
guard_pre_nokill() { logged_script pre_run "$scratch/pre-nokill.sh"; }
around_case "$pk_app" zyime "$own_roles" guard_pre_nokill pre_run "$scratch/pre-nokill.sh"
expect "mutant (preinstall without the kill): the processes survive, so the check above can fail" test "$untouched" = yes -a "$refused" = no
guard_pre_aside() { logged_script pre_aside "$scratch/pre.sh"; }
around_case "$pk_app" zyime "$own_roles" guard_pre_aside pre_aside "$scratch/pre.sh"
expect "preinstall that sets the app aside leaves every process running" test "$untouched" = yes -a "$spared" = yes -a "$refused" = no
/bin/rm -rf "$pk/Library"/.zhiyi-"$pk_name".old.*
guard_pre_other() { logged_script pre_other "$scratch/pre.sh"; }
around_case "$pk_app" zyime "$own_roles" guard_pre_other pre_other "$scratch/pre.sh"
expect "preinstall for another target volume leaves every process alone" test "$untouched" = yes -a "$spared" = yes -a "$refused" = no
guard_post() { logged_script post_run "$scratch/post-hk.sh"; }
/bin/rm -rf "$hk"; /bin/mkdir -p "$hk"; make_stub "$hk_install"
around_case "$hk_app" zyime "$own_roles" guard_post post_run "$scratch/post-hk.sh"
expect "postinstall (test hook): every process of the installed app ends, nothing else" test "$ended" = yes -a "$spared" = yes
/bin/rm -rf "$hk"; /bin/mkdir -p "$hk"; make_stub "$hk_install"
replace_hk_app() { replace_app "$@"; make_stub "$hk_install"; } # the new app has its program again
around_before=replace_hk_app
around_case "$hk_app" zyime "t_ime t_set t_srv t_wrk t_mcp" guard_post post_run "$scratch/post-hk.sh"
expect "postinstall: processes of the replaced app (their files are gone) are ended too" test "$ended" = yes -a "$spared" = yes
around_before=
/bin/rm -f "$hk/.zhiyi-pkg-test-root" "$pkg"/app_processes.*.sh "$pkg"/app_processes.*.logger "$pkg"/app_processes.sh.logger

# dev_install.sh calls it for the settings program before the app is replaced; dry run: printed.
dev_install --dry-run --app "$scratch/app1/$name.app" >"$scratch/stop-dev.txt" 2>&1
stop_line=$(/usr/bin/grep -n -x -F "    # not run (dry run or DESTDIR): end the processes of $install_dir/$name.app/Contents/Helpers/ZhiyiSettings.app" "$scratch/stop-dev.txt" | /usr/bin/head -n 1 | /usr/bin/cut -d: -f1)
replace_line=$(/usr/bin/grep -n "replace the installed app" "$scratch/stop-dev.txt" | /usr/bin/head -n 1 | /usr/bin/cut -d: -f1)
expect "dev_install.sh --dry-run: the settings program of the installed app is ended before the app is replaced (lines ${stop_line:-none} < ${replace_line:-none})" \
    test -n "$stop_line" -a -n "$replace_line" -a "${stop_line:-0}" -lt "${replace_line:-0}"

# The fence over the whole run: the real stops above went through it, and no script asked for more.
expect "the fence: the real stops of the sections above went through it" test -n "$(/usr/bin/grep '^kill -TERM ' "$fence/sent")"
expect "the fence refused nothing: no script under test asked for a signal to anything but the check's own stand-ins ($(/usr/bin/head -n 1 "$fence/refused" | /usr/bin/cut -c 1-80))" test ! -s "$fence/refused"

echo "== run_in_fresh_tmp.sh (the wrapper of the laya_model tests)"
if "$here/tests/run_in_fresh_tmp_test.sh" >"$scratch/fresh.txt" 2>&1; then
    ok "tests/run_in_fresh_tmp_test.sh: $(/usr/bin/grep -c '^ok:' "$scratch/fresh.txt") checks passed"
else
    bad "tests/run_in_fresh_tmp_test.sh"; /usr/bin/grep -v '^ok:' "$scratch/fresh.txt"
fi

echo
echo "$checks checks, $failures failed"
[ "$failures" -eq 0 ]
