#!/bin/bash
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Configures, builds and runs every ctest target of the macOS build under AddressSanitizer +
# UndefinedBehaviorSanitizer ("asan") and under ThreadSanitizer ("tsan"), in temporary folders.
#
#   scripts/mac_sanitize.sh [options] [asan] [tsan]      both when none is named
#   scripts/mac_sanitize.sh --selftest                   prove that the script itself notices things
#
# Options:
#   --work DIR        where builds, logs, HOME and TMPDIR of the tests go (default: a new folder
#                     under ${TMPDIR:-/private/tmp}; kept, its path is printed). Must not be inside
#                     the source tree: checked before anything is made (a refused DIR is not
#                     created), with symbolic links and letter case resolved; ".." in a part of DIR
#                     that does not exist yet is refused. Builds are reused when DIR is used again.
#   --source DIR      the source tree to configure (default: the repository of this script)
#   --jobs N          build jobs (default: all cores)
#   --test-jobs N     ctest -j (default 1: the tests share one dictionary bundle fixture and TSan
#                     timings are only meaningful on a quiet machine)
#   --regex RE        ctest -R RE (default: every test)
#   --allow-skipped   a test that skips itself (exit 77) is not a failure
#   -h, --help
#
# What it does for each sanitizer S, in WORK/S:
#   1. cmake -S SOURCE -B WORK/S -DCXXIME_BUILD_TESTS=ON with /usr/bin/cc, /usr/bin/c++, the macOS
#      SDK, deployment target 14.0, Debug, and the sanitizer flags on C, C++ and the linker;
#   2. cmake --build (log: WORK/S.build.log);
#   3. ctest -V under HOME=ZHIYI_HOME=WORK/home-S and TMPDIR=WORK/home-S/tmp (also for steps 1
#      and 2), with the runtime options below (log: WORK/S.ctest.log). The tests therefore do not
#      see the real user data folders; --selftest proves the three variables reach configure,
#      build and test. A test that writes to an absolute path of its own is not prevented;
#   4. reads the log: a sanitizer report counts even when the test that printed it passed
#      (UBSan reports and goes on by default; halt_on_error=1 is also set, so a report ends the
#      test, but the log is read as well, in case a test catches the exit status).
#
# Exit status (the worst of the sanitizers, in this order of severity):
#   0   everything built, every test passed, no sanitizer report, nothing skipped
#   2   configure or build failed
#   3   a sanitizer report is in the output of a test (whether or not the test failed)
#   1   a test failed with no sanitizer report
#   4   no test was found, or a test skipped itself (unless --allow-skipped)
#   64  wrong usage
#   5   --selftest: the script did not notice what it must notice
# Run time: a sanitizer build of the engine and the dictionary bundle for the tests take several
# minutes each, the bundle (made once per sanitizer by the mac_core_test_data fixture) the longest.
#
# Runtime options: ASAN_OPTIONS=detect_container_overflow=0 (the system C++ library is not built
# with the sanitizer; platform/README.md), halt_on_error=1 for UBSan with stack traces,
# TSAN_OPTIONS=halt_on_error=0 exitcode=66 (every report is collected, and the status is non-zero).
# AddressSanitizer and ThreadSanitizer cannot be in one build, hence two builds.
#
# What it does not show: the Swift code (mac/ime, mac/candidate: their own build_and_test.sh
# scripts; TSan for them is `swiftc -sanitize=thread`, not run here), and anything that needs the
# window server.

set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
source_dir=$(cd "$here/.." && pwd)
work=
jobs=$(/usr/sbin/sysctl -n hw.ncpu 2>/dev/null || echo 4)
test_jobs=1
regex=
allow_skipped=0
selftest=0
names=()

usage() { /usr/bin/awk 'NR < 4 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"; }
die_usage() { echo "mac_sanitize: $*" >&2; echo "try: $0 --help" >&2; exit 64; }

while [ $# -gt 0 ]; do
    case $1 in
        --work) [ $# -ge 2 ] || die_usage "--work needs a folder"; work=$2; shift 2 ;;
        --source) [ $# -ge 2 ] || die_usage "--source needs a folder"; source_dir=$2; shift 2 ;;
        --jobs) [ $# -ge 2 ] || die_usage "--jobs needs a number"; jobs=$2; shift 2 ;;
        --test-jobs) [ $# -ge 2 ] || die_usage "--test-jobs needs a number"; test_jobs=$2; shift 2 ;;
        --regex) [ $# -ge 2 ] || die_usage "--regex needs a pattern"; regex=$2; shift 2 ;;
        --allow-skipped) allow_skipped=1; shift ;;
        --selftest) selftest=1; shift ;;
        -h | --help) usage; exit 0 ;;
        asan | tsan) names+=("$1"); shift ;;
        *) die_usage "unknown argument: $1" ;;
    esac
done
[[ $jobs =~ ^[1-9][0-9]*$ ]] || die_usage "--jobs: not a number: $jobs"
[[ $test_jobs =~ ^[1-9][0-9]*$ ]] || die_usage "--test-jobs: not a number: $test_jobs"
[ ${#names[@]} -gt 0 ] || names=(asan tsan)
# canon DIR (an existing folder): its absolute path, symbolic links resolved and, on a file system
# that ignores case, in the letter case it really has (realpath does that; the pwd -P of bash 3.2
# does not, and /USERS/... would then not be seen as inside /Users/...).
canon() {
    if [ -x /bin/realpath ]; then /bin/realpath "$1"; else (cd "$1" && pwd -P); fi
}
if [ "$selftest" -eq 0 ]; then
    [ -f "$source_dir/CMakeLists.txt" ] || die_usage "no CMakeLists.txt in $source_dir"
    source_dir=$(canon "$source_dir") || die_usage "cannot resolve $source_dir"
fi

# resolve_new DIR: the absolute path DIR will have, symbolic links resolved, without making
# anything: the part that exists is resolved with canon, the rest is appended. ".." in the part
# that does not exist yet is refused (it could lead anywhere once made).
resolve_new() {
    local p=$1 rest= base
    case $p in /*) ;; *) p=$PWD/$p ;; esac
    while [ ! -d "$p" ]; do
        base=${p##*/}
        case $base in ..) return 1 ;; '' | .) ;; *) rest=/$base$rest ;; esac
        p=${p%/*}
        [ -n "$p" ] || p=/
    done
    p=$(canon "$p") || return 1
    [ "$p" = / ] && p=
    printf '%s\n' "$p$rest"
}
# (every folder of the source tree exists, so a path inside it always has the source folder
# among the parts that resolve_new resolves)
inside_source() { case $1/ in "$source_dir"/*) return 0 ;; esac; return 1; }

if [ -z "$work" ]; then
    work=$(/usr/bin/mktemp -d "${TMPDIR:-/private/tmp}/zhiyi-sanitize.XXXXXX") || exit 2
else
    # Checked before anything is made: a refused --work leaves nothing behind.
    resolved=$(resolve_new "$work") || die_usage "--work: '..' in a folder that does not exist yet: $work"
    if [ "$selftest" -eq 0 ] && inside_source "$resolved"; then
        die_usage "--work must not be inside the source tree ($source_dir)"
    fi
    /bin/mkdir -p "$work" || die_usage "cannot make $work"
fi
work=$(canon "$work") || exit 2

flags_for() {
    case $1 in
        asan) echo "-fsanitize=address,undefined -fno-omit-frame-pointer" ;;
        tsan) echo "-fsanitize=thread -fno-omit-frame-pointer" ;;
    esac
}

# The lines a sanitizer prints. Kept in one place: --selftest feeds planted bugs through it.
report_pattern='ERROR: AddressSanitizer|ERROR: LeakSanitizer|WARNING: ThreadSanitizer|SUMMARY: (Address|Undefined|Thread)Sanitizer|runtime error:|Sanitizer CHECK failed|ThreadSanitizer: (data race|thread leak|lock-order)'
reports_in() { /usr/bin/grep -E -c "$report_pattern" "$1" 2>/dev/null || true; }

# run_one NAME  ->  prints a status line, sets one_status to 0, 1, 2, 3 or 4.
one_status=0
run_one() {
    local name=$1 flags dir home
    flags=$(flags_for "$name")
    dir=$work/$name
    home=$work/home-$name
    one_status=0
    /bin/mkdir -p "$home/tmp" || { one_status=2; return; }
    echo "== $name: configure ($dir)"
    if ! /usr/bin/env HOME="$home" TMPDIR="$home/tmp" ZHIYI_HOME="$home" cmake -S "$source_dir" -B "$dir" \
            -DCMAKE_OSX_SYSROOT=macosx -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
            -DCMAKE_C_COMPILER=/usr/bin/cc -DCMAKE_CXX_COMPILER=/usr/bin/c++ \
            -DCMAKE_BUILD_TYPE=Debug -DCXXIME_BUILD_TESTS=ON \
            "-DCMAKE_C_FLAGS=$flags" \
            "-DCMAKE_CXX_FLAGS=$flags -DCXXIME_ENABLE_TRACE_LOG" \
            "-DCMAKE_EXE_LINKER_FLAGS=${flags%% -fno-omit*}" \
            >"$work/$name.configure.log" 2>&1; then
        echo "mac_sanitize: $name: configure failed, see $work/$name.configure.log" >&2
        /usr/bin/tail -n 15 "$work/$name.configure.log" >&2
        one_status=2; return
    fi
    echo "== $name: build (log $work/$name.build.log)"
    if ! /usr/bin/env HOME="$home" TMPDIR="$home/tmp" ZHIYI_HOME="$home" cmake --build "$dir" -j "$jobs" \
            >"$work/$name.build.log" 2>&1; then
        echo "mac_sanitize: $name: build failed, see $work/$name.build.log" >&2
        /usr/bin/grep -E "error|Error" "$work/$name.build.log" | /usr/bin/head -n 15 >&2
        one_status=2; return
    fi

    local ctest_args=(--test-dir "$dir" --timeout 1800)
    [ -z "$regex" ] || ctest_args+=(-R "$regex")
    local total
    total=$(/usr/bin/env HOME="$home" TMPDIR="$home/tmp" ZHIYI_HOME="$home" ctest "${ctest_args[@]}" -N 2>/dev/null |
            /usr/bin/sed -n 's/^Total Tests: *//p')
    if [ -z "$total" ] || [ "$total" -eq 0 ]; then
        echo "mac_sanitize: $name: no test found (regex '${regex}')" >&2
        one_status=4; return
    fi
    echo "== $name: ctest, $total tests (log $work/$name.ctest.log)"
    local ctest_rc=0
    # The one known finding of the vendored miniz (mac/core/tests/ubsan.supp, explained there).
    local ubsan_opts="print_stacktrace=1:halt_on_error=1"
    [ ! -f "$source_dir/mac/core/tests/ubsan.supp" ] ||
        ubsan_opts="$ubsan_opts:suppressions=$source_dir/mac/core/tests/ubsan.supp"
    /usr/bin/env -i PATH="$PATH" HOME="$home" TMPDIR="$home/tmp" ZHIYI_HOME="$home" \
        ASAN_OPTIONS="detect_container_overflow=0:abort_on_error=0" \
        UBSAN_OPTIONS="$ubsan_opts" \
        TSAN_OPTIONS="halt_on_error=0:exitcode=66:second_deadlock_stack=1" \
        ctest "${ctest_args[@]}" -j "$test_jobs" -V >"$work/$name.ctest.log" 2>&1 || ctest_rc=$?

    local reports skipped failed
    reports=$(reports_in "$work/$name.ctest.log")
    skipped=$(/usr/bin/grep -c -E '\*\*\*Skipped|Not Run' "$work/$name.ctest.log" || true)
    failed=$ctest_rc
    /usr/bin/grep -E "tests passed|tests failed|\*\*\*|Total Test time" "$work/$name.ctest.log" | /usr/bin/tail -n 12
    echo "== $name: ctest status $ctest_rc, sanitizer report lines $reports, skipped $skipped"
    if [ "$reports" -gt 0 ]; then
        echo "mac_sanitize: $name: the sanitizer reported something:" >&2
        /usr/bin/grep -E "$report_pattern" "$work/$name.ctest.log" | /usr/bin/head -n 10 >&2
        one_status=3; return
    fi
    if [ "$failed" -ne 0 ]; then
        echo "mac_sanitize: $name: ctest failed (status $failed), see $work/$name.ctest.log" >&2
        one_status=1; return
    fi
    if [ "$skipped" -gt 0 ] && [ "$allow_skipped" -eq 0 ]; then
        echo "mac_sanitize: $name: $skipped test(s) skipped themselves (use --allow-skipped to accept)" >&2
        one_status=4; return
    fi
    one_status=0
}

# The worst of a set of statuses, by severity 2 > 3 > 1 > 4 > 0.
worse() {
    local a=$1 b=$2 rank_a rank_b
    rank() { case $1 in 2) echo 5 ;; 3) echo 4 ;; 1) echo 3 ;; 4) echo 2 ;; *) echo 0 ;; esac; }
    rank_a=$(rank "$a"); rank_b=$(rank "$b")
    if [ "$rank_b" -gt "$rank_a" ]; then echo "$b"; else echo "$a"; fi
}

# ---------------------------------------------------------------------------------------------
# --selftest: the script is run on a tiny made-up project (one test per case) and on planted bugs,
# and what it answers is compared with what it must answer. A check that is never seen to fail
# proves nothing; each case here is a way the real run could go wrong.
selftest_case() {  # selftest_case EXPECTED_STATUS NAME  (the project is in $work/selftest/NAME)
    local expected=$1 name=$2 got
    "$0" --work "$work/selftest-work-$name" --source "$work/selftest/$name" --jobs 2 "${extra_args[@]}" >"$work/selftest-$name.out" 2>&1
    got=$?
    if [ "$got" -ne "$expected" ]; then
        echo "selftest FAIL: $name: expected exit $expected, got $got" >&2
        /usr/bin/tail -n 20 "$work/selftest-$name.out" >&2
        return 1
    fi
    echo "selftest ok:   $name -> exit $got"
}

make_mini() {  # make_mini NAME  then CMake lines on stdin for the tests
    local dir=$work/selftest/$1
    /bin/mkdir -p "$dir"
    {
        echo 'cmake_minimum_required(VERSION 3.20)'
        echo 'project(mini C CXX)'
        echo 'enable_testing()'
        /bin/cat
    } >"$dir/CMakeLists.txt"
    # the sources are written by the caller into $dir
    echo "$dir"
}

if [ "$selftest" -eq 1 ]; then
    extra_args=(--test-jobs 1)
    status=0
    check() { "$@" || status=5; }
    d=$(make_mini ok <<'EOF'
add_executable(t t.cc)
add_test(NAME t COMMAND t)
EOF
)
    echo 'int main() { return 0; }' >"$d/t.cc"

    d=$(make_mini failing <<'EOF'
add_executable(t t.cc)
add_test(NAME t COMMAND t)
EOF
)
    echo 'int main() { return 1; }' >"$d/t.cc"

    d=$(make_mini skipping <<'EOF'
add_executable(t t.cc)
add_test(NAME t COMMAND t)
set_tests_properties(t PROPERTIES SKIP_RETURN_CODE 77)
EOF
)
    echo 'int main() { return 77; }' >"$d/t.cc"

    d=$(make_mini notests <<'EOF'
add_executable(t t.cc)
EOF
)
    echo 'int main() { return 0; }' >"$d/t.cc"

    d=$(make_mini brokenbuild <<'EOF'
add_executable(t t.cc)
add_test(NAME t COMMAND t)
EOF
)
    echo 'int main() { this is not C++ }' >"$d/t.cc"

    # A heap use after free that the test itself survives: it catches nothing and exits 0 when
    # the sanitizer's own exit status is hidden by the test (the report in the log must be enough).
    d=$(make_mini uaf <<'EOF'
add_executable(t t.cc)
add_test(NAME t COMMAND sh -c "$<TARGET_FILE:t> ; exit 0")
EOF
)
    cat >"$d/t.cc" <<'EOF'
#include <cstdlib>
int main(int argc, char**) {
    volatile char* p = static_cast<char*>(std::malloc(8 + argc));
    std::free(const_cast<char*>(p));
    return p[0];
}
EOF

    # The same bug, and the test fails because of it (the usual case: the sanitizer aborts the
    # program). The report must win over "a test failed": status 3, not 1.
    d=$(make_mini uaffail <<'EOF2'
add_executable(t t.cc)
add_test(NAME t COMMAND t)
EOF2
)
    cat >"$d/t.cc" <<'EOF2'
#include <cstdlib>
int main(int argc, char**) {
    volatile char* p = static_cast<char*>(std::malloc(8 + argc));
    std::free(const_cast<char*>(p));
    return p[0];
}
EOF2

    # Signed overflow: UBSan prints "runtime error:" (the test hides the exit status).
    d=$(make_mini ub <<'EOF'
add_executable(t t.cc)
add_test(NAME t COMMAND sh -c "$<TARGET_FILE:t> ; exit 0")
EOF
)
    cat >"$d/t.cc" <<'EOF'
#include <climits>
int main(int argc, char**) {
    volatile int x = INT_MAX - 1 + argc;
    return (x + 2) == 0;
}
EOF

    # A data race: two threads write one int.
    d=$(make_mini race <<'EOF'
find_package(Threads REQUIRED)
add_executable(t t.cc)
target_link_libraries(t Threads::Threads)
add_test(NAME t COMMAND sh -c "$<TARGET_FILE:t> ; exit 0")
EOF
)
    cat >"$d/t.cc" <<'EOF'
#include <thread>
int shared_value = 0;
int main() {
    std::thread a([] { for (int i = 0; i < 1000; ++i) shared_value = shared_value + 1; });
    std::thread b([] { for (int i = 0; i < 1000; ++i) shared_value = shared_value + 1; });
    a.join();
    b.join();
    return 0;
}
EOF

    # A clean threaded program must NOT be reported (the pattern is not a catch-all).
    d=$(make_mini cleanthreads <<'EOF'
find_package(Threads REQUIRED)
add_executable(t t.cc)
target_link_libraries(t Threads::Threads)
add_test(NAME t COMMAND t)
EOF
)
    cat >"$d/t.cc" <<'EOF'
#include <atomic>
#include <thread>
std::atomic<int> shared_value{0};
int main() {
    std::thread a([] { for (int i = 0; i < 1000; ++i) shared_value++; });
    std::thread b([] { for (int i = 0; i < 1000; ++i) shared_value++; });
    a.join();
    b.join();
    return shared_value == 2000 ? 0 : 1;
}
EOF

    # Isolation and build type: the configure step, the build step and the test itself check that
    # HOME, TMPDIR and ZHIYI_HOME are the home-S folder of the work folder (S = the sanitizer of
    # the build), that the test runs with S compiled in, and that the build is Debug (asserts on,
    # no optimisation). A run with the user's HOME, /tmp as TMPDIR or a Release build fails here.
    d=$(make_mini isolated <<'EOF'
file(STRINGS "${CMAKE_CURRENT_SOURCE_DIR}/expected_work.txt" W LIMIT_COUNT 1)
set(STEP configure)
include(${CMAKE_CURRENT_SOURCE_DIR}/check_env.cmake)
add_custom_target(env_at_build ALL
    COMMAND ${CMAKE_COMMAND} -DW=${W} -DSTEP=build -P ${CMAKE_CURRENT_SOURCE_DIR}/check_env.cmake)
add_executable(t t.cc)
add_test(NAME t COMMAND t "${W}")
EOF
)
    # the work folder this case is given (selftest_case: $work/selftest-work-NAME, resolved)
    printf '%s\n' "$work/selftest-work-isolated" >"$d/expected_work.txt"
    cat >"$d/check_env.cmake" <<'EOF'
foreach(v HOME TMPDIR ZHIYI_HOME)
    if(NOT DEFINED ENV{${v}})
        message(FATAL_ERROR "${STEP}: ${v} is not set")
    endif()
endforeach()
if(NOT ("$ENV{HOME}" STREQUAL "${W}/home-asan" OR "$ENV{HOME}" STREQUAL "${W}/home-tsan"))
    message(FATAL_ERROR "${STEP}: HOME is $ENV{HOME}, not ${W}/home-asan or -tsan")
endif()
if(NOT "$ENV{TMPDIR}" STREQUAL "$ENV{HOME}/tmp")
    message(FATAL_ERROR "${STEP}: TMPDIR is $ENV{TMPDIR}, not $ENV{HOME}/tmp")
endif()
if(NOT "$ENV{ZHIYI_HOME}" STREQUAL "$ENV{HOME}")
    message(FATAL_ERROR "${STEP}: ZHIYI_HOME is $ENV{ZHIYI_HOME}, not $ENV{HOME}")
endif()
EOF
    cat >"$d/t.cc" <<'EOF'
#include <cstdio>
#include <cstdlib>
#include <string>
#if defined(__has_feature)
#if __has_feature(address_sanitizer)
#define SANITIZER "asan"
#elif __has_feature(thread_sanitizer)
#define SANITIZER "tsan"
#endif
#endif
static int same(const char* name, const std::string& want) {
    const char* got = std::getenv(name);
    if (got && want == got) return 1;
    std::printf("%s is %s, not %s\n", name, got ? got : "(not set)", want.c_str());
    return 0;
}
int main(int argc, char** argv) {
#ifndef SANITIZER
    std::puts("no sanitizer compiled in");
    return 1;
#else
#if defined(NDEBUG) || defined(__OPTIMIZE__)
    std::puts("not a Debug build (NDEBUG or optimisation)");
    return 1;
#else
    if (argc < 2) return 1;
    const std::string home = std::string(argv[1]) + "/home-" SANITIZER;
    const int ok = same("HOME", home) & same("TMPDIR", home + "/tmp") & same("ZHIYI_HOME", home);
    std::puts(ok ? "isolated" : "NOT isolated");
    return ok ? 0 : 1;
#endif
#endif
}
EOF

    # --work inside the source tree is refused (64), and nothing is made: not the folder, not a
    # parent of it. The source is a copy of "ok"; each way of naming a folder inside it is tried.
    d=$(make_mini inside <<'EOF'
add_executable(t t.cc)
add_test(NAME t COMMAND t)
EOF
)
    echo 'int main() { return 0; }' >"$d/t.cc"
    inside_src=$d

    check selftest_case 0 ok
    check selftest_case 1 failing
    check selftest_case 4 skipping
    check selftest_case 4 notests
    check selftest_case 2 brokenbuild
    check selftest_case 3 uaf
    check selftest_case 3 uaffail
    check selftest_case 3 ub
    check selftest_case 3 race
    check selftest_case 0 cleanthreads
    check selftest_case 0 isolated
    # The ok case ran ctest with the timeout of the script (-V prints what ctest computed).
    if /usr/bin/grep -q "Test timeout computed to be: 1800$" "$work/selftest-work-ok/asan.ctest.log" &&
        /usr/bin/grep -q "Test timeout computed to be: 1800$" "$work/selftest-work-ok/tsan.ctest.log"; then
        echo "selftest ok:   ctest timeout 1800"
    else
        echo "selftest FAIL: the ctest log of 'ok' does not show the timeout of 1800 s" >&2
        /usr/bin/grep "Test timeout" "$work/selftest-work-ok/asan.ctest.log" >&2
        status=5
    fi
    # refused NAME WORK MUST_NOT_EXIST: --work WORK with --source inside_src gives 64 and leaves
    # MUST_NOT_EXIST absent.
    refused() {
        local name=$1 w=$2 absent=$3 got
        "$0" --work "$w" --source "$inside_src" --jobs 2 asan >"$work/selftest-$name.out" 2>&1
        got=$?
        if [ "$got" -ne 64 ]; then
            echo "selftest FAIL: $name: expected exit 64, got $got" >&2
            /usr/bin/tail -n 20 "$work/selftest-$name.out" >&2
            return 1
        fi
        if [ -e "$absent" ] || [ -L "$absent" ]; then
            echo "selftest FAIL: $name: refused, but $absent was made" >&2
            return 1
        fi
        echo "selftest ok:   $name -> exit 64, nothing made"
    }
    check refused inside "$inside_src/build" "$inside_src/build"
    check refused inside_nested "$inside_src/a/b/c" "$inside_src/a"
    check refused inside_is_source "$inside_src" "$inside_src/asan"
    check refused inside_dot "$inside_src/./y" "$inside_src/y"
    (cd "$inside_src" && "$here/${0##*/}" --work build-relative --source . --jobs 2 asan >"$work/selftest-inside_relative.out" 2>&1)
    if [ $? -eq 64 ] && [ ! -e "$inside_src/build-relative" ]; then
        echo "selftest ok:   inside_relative -> exit 64, nothing made"
    else
        echo "selftest FAIL: inside_relative: a relative --work inside the source was not refused cleanly" >&2
        status=5
    fi
    /bin/ln -s "$inside_src" "$work/selftest/link-to-source"
    check refused inside_by_link "$work/selftest/link-to-source/build" "$inside_src/build"
    upper=$(printf '%s' "$inside_src" | /usr/bin/tr '[:lower:]' '[:upper:]')
    if [ "$upper" != "$inside_src" ] && [ -d "$upper" ]; then   # a file system that ignores case
        check refused inside_other_case "$upper/build" "$inside_src/build"
    else
        echo "selftest note: inside_other_case not run (the file system tells case apart)"
    fi
    # '..' in a part that does not exist yet is refused too, and that part is not made
    check refused dotdot "$work/selftest/not-yet/../elsewhere" "$work/selftest/not-yet"
    # skipping is fine with --allow-skipped
    extra_args=(--test-jobs 1 --allow-skipped)
    check selftest_case 0 skipping
    # the worst-of rule
    [ "$(worse 4 1)" = 1 ] && [ "$(worse 1 3)" = 3 ] && [ "$(worse 3 2)" = 2 ] && [ "$(worse 0 4)" = 4 ] &&
        echo "selftest ok:   worse() order" || { echo "selftest FAIL: worse() order" >&2; status=5; }
    if [ "$status" -eq 0 ]; then echo "mac_sanitize --selftest: all cases behaved ($work)"; fi
    exit "$status"
fi
# The selftest runs the cases above with a sanitizer name chosen by the project: asan and tsan
# both apply, and the planted bugs need the matching one. See the selftest block: each mini project
# is run for BOTH sanitizers and the worst status wins, so "uaf" is caught by asan, "race" by tsan.

final=0
for name in "${names[@]}"; do
    run_one "$name"
    echo "== $name: status $one_status"
    final=$(worse "$final" "$one_status")
done
echo "mac_sanitize: exit $final (work folder $work)"
exit "$final"
