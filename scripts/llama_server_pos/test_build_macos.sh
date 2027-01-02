#!/bin/bash
# Zhiyi IME: build_macos.sh must build from folders with spaces and other characters a shell treats
# specially, and must still keep those folders' names out of the binary. It runs the real script on
# a stand-in of a few lines instead of llama.cpp, so it takes seconds and needs no sources.
#
#     test_build_macos.sh [<build_macos.sh to test>]
#
# Needs what build_macos.sh needs (Xcode, CMake; environment CMAKE).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd -P)"
SCRIPT="${1:-$HERE/build_macos.sh}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/zhiyi-build-test.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
WORK="$(cd "$WORK" && pwd -P)"

# A project with what build_macos.sh needs of llama.cpp: the files that show the patch, and a
# llama-server target. Its two sources, one in the source folder (C++) and one generated into the
# build folder (C), carry their own paths (__FILE__) into the binary. The subfolder has its own
# project(), as ggml has.
make_stand_in() {
    mkdir -p "$1/tools/server" "$1/ggml" "$1/src/models"
    echo '    output_b    = create_tensor(); // Zhiyi' > "$1/src/models/qwen3.cpp"
    : > "$1/tools/server/server-pos.cpp"
    : > "$1/tools/server/server-score.cpp"
    : > "$1/tools/server/server-parent.h"
    cat > "$1/CMakeLists.txt" <<'EOF'
cmake_minimum_required(VERSION 3.16)
project(stand_in C CXX)
add_subdirectory(ggml)
file(WRITE "${CMAKE_BINARY_DIR}/generated.c" "const char * generated_file(void) { return __FILE__; }\n")
add_executable(llama-server main.cpp "${CMAKE_BINARY_DIR}/generated.c")
target_link_libraries(llama-server PRIVATE part)
set_target_properties(llama-server PROPERTIES RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/bin")
EOF
    cat > "$1/ggml/CMakeLists.txt" <<'EOF'
project(stand_in_part C CXX ASM)
add_library(part STATIC part.c)
EOF
    cat > "$1/ggml/part.c" <<'EOF'
const char * part_file(void) { return __FILE__; }
EOF
    cat > "$1/main.cpp" <<'EOF'
#include <cstdio>
extern "C" const char * generated_file(void);
extern "C" const char * part_file(void);
int main() {
    std::puts(__FILE__);
    std::puts(part_file());
    std::puts(generated_file());
}
EOF
}

FAILED=0

# check <name> <llama.cpp folder> <BUILD_DIR or empty> <output file>
check() {
    local name="$1" root="$2" build="$3" output="$4" log="$WORK/log" said expected
    make_stand_in "$root"
    if ! BUILD_DIR="$build" JOBS=2 "$SCRIPT" "$root" "$output" > "$log" 2>&1; then
        echo "FAIL $name: build_macos.sh failed"
        grep -i -E 'error|build_macos\.sh:' "$log" | head -n 5
        FAILED=1
        return
    fi
    # Both folders are named relative to where they were: both mappings reached the compiler.
    expected="$(printf 'llama.cpp/main.cpp\nllama.cpp/ggml/part.c\nbuild/generated.c')"
    said="$("$output" 2>&1)"
    if [ "$said" != "$expected" ]; then
        echo "FAIL $name: the binary names its sources as:"
        echo "$said"
        FAILED=1
        return
    fi
    echo "ok   $name"
}

# A source folder without a part of the patch (an older one, say) is refused.
make_stand_in "$WORK/old/llama.cpp"
rm "$WORK/old/llama.cpp/tools/server/server-score.cpp"
if "$SCRIPT" "$WORK/old/llama.cpp" > "$WORK/log" 2>&1 || ! grep -q 'server-score\.cpp' "$WORK/log"; then
    echo "FAIL a folder without server-score.cpp was not refused"
    FAILED=1
else
    echo "ok   a folder without server-score.cpp is refused"
fi
make_stand_in "$WORK/old194/llama.cpp"
echo '    output      = create_tensor();' > "$WORK/old194/llama.cpp/src/models/qwen3.cpp"
if "$SCRIPT" "$WORK/old194/llama.cpp" > "$WORK/log" 2>&1 || ! grep -q 'qwen3\.cpp does not read output\.bias' "$WORK/log"; then
    echo "FAIL a folder patched before 1.9.5 (qwen3.cpp unchanged) was not refused"
    FAILED=1
else
    echo "ok   a folder patched before 1.9.5 (qwen3.cpp unchanged) is refused"
fi

check "plain folders" "$WORK/plain/llama.cpp" "" "$WORK/plain/out/llama-server"
check "space in the llama.cpp folder" "$WORK/with space/llama.cpp" "" "$WORK/with space/out put/llama-server"
check "space in BUILD_DIR only" "$WORK/b/llama.cpp" "$WORK/b/build dir" "$WORK/b/llama-server"
# Not here: '"', which CMake cannot take in a path, nor an apostrophe and a '#' in one path, where
# the rules CMake writes for make fail with any project.
ODD="$WORK/it's a (test) & \$HOME"
check "apostrophe, parentheses, ampersand, dollar" "$ODD/llama.cpp" "" "$ODD/llama-server"
check "hash" "$WORK/folder #1/llama.cpp" "" "$WORK/folder #1/llama-server"

exit "$FAILED"
