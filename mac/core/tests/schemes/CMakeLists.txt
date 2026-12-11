# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# The scheme manager's commands of zhiyi-scheme (tools/zhiyi_scheme/manage_mac.h, over
# settings/scheme_manager and scheme_choices): import (archives are untrusted), list, check, view,
# export, remove. Made-up packs in temporary folders; nothing is put into the Trash. Included by
# mac/core/CMakeLists.txt, after the dictionary fixture (the full pinyin syllables).

add_executable(mac_scheme_manage_test scheme_manage_test.cc)
target_link_libraries(mac_scheme_manage_test PRIVATE cxxime-scheme-manage nlohmann_json)
target_include_directories(mac_scheme_manage_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/..)
target_compile_definitions(mac_scheme_manage_test PRIVATE ZHIYI_SOURCE_DATA="${CMAKE_SOURCE_DIR}/data")
# miniz.h defines static inline stand-ins for zlib's names.
target_compile_options(mac_scheme_manage_test PRIVATE -Wall -Wextra -Werror -Wno-unused-function
                       -Wno-unused-parameter -Wno-missing-field-initializers)
add_test(NAME mac_scheme_manage_test COMMAND mac_scheme_manage_test)
set_tests_properties(mac_scheme_manage_test PROPERTIES
    FIXTURES_REQUIRED mac_core_data
    ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
    TIMEOUT 120)
