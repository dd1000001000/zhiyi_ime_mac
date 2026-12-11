# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# What the portable code needs from the system (include/zhiyi/). Only macOS has an implementation;
# the Windows version keeps its Win32 code.

project(zhiyi-platform CXX)

find_library(ZHIYI_COREFOUNDATION CoreFoundation REQUIRED)
find_library(ZHIYI_FOUNDATION Foundation REQUIRED)

# Objective-C++, compiled as one of the C++ sources so that it gets the same flags and compiler.
set_source_files_properties(macos/calendar.mm macos/trash.mm PROPERTIES
    LANGUAGE CXX
    COMPILE_OPTIONS "-xobjective-c++;-fobjc-arc")

add_library(zhiyi-platform STATIC
    macos/calendar.mm
    macos/file.cc
    macos/log.cc
    macos/paths.cc
    macos/plugin.cc
    macos/safe_file.cc
    macos/sha256.cc
    macos/system.cc
    macos/trash.mm
    macos/unicode.cc
)
target_include_directories(zhiyi-platform PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/include)
target_link_libraries(zhiyi-platform PUBLIC ${ZHIYI_COREFOUNDATION} ${ZHIYI_FOUNDATION})

if(CXXIME_BUILD_TESTS)
    add_executable(zhiyi_platform_test tests/platform_test.cc)
    target_link_libraries(zhiyi_platform_test PRIVATE zhiyi-platform)
    add_test(NAME zhiyi_platform_test COMMAND zhiyi_platform_test)
endif()
