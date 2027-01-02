# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# The tests of the model plugin host. Included by mac/core/CMakeLists.txt.
#
# The tests lie in a made-up application, PluginTest.app: their programs in Contents/MacOS, the
# guard in Contents/Helpers, signed ad-hoc with the hardened runtime as the input method is
# (without it the host starts no plugin, zhiyi/plugin.h). The made-up plugin lies outside of it.

set(ZHIYI_PLUGIN_SDK_DIR "" CACHE PATH
    "A checkout of the public plugin SDK: its template and example are run by mac_plugin_sdk_test")
set(ZHIYI_PLUGIN_TEST_WARNINGS -Wall -Wextra -Werror -Wno-unused-lambda-capture -Wno-unused-parameter
                               -Wno-missing-field-initializers)

# What a library of plugin_manifest and friends refuses in a package or an archive; no process.
add_executable(mac_plugin_package_test plugin_package_test.cc)
target_link_libraries(mac_plugin_package_test PRIVATE cxxime-session miniz)
# miniz.h defines static inline stand-ins for zlib's names.
target_compile_options(mac_plugin_package_test PRIVATE ${ZHIYI_PLUGIN_TEST_WARNINGS} -Wno-unused-function)
add_test(NAME mac_plugin_package_test COMMAND mac_plugin_package_test)
set_tests_properties(mac_plugin_package_test PROPERTIES TIMEOUT 120)

add_executable(mac_plugin_fake fake_plugin.cc)
target_link_libraries(mac_plugin_fake PRIVATE nlohmann_json "-framework CoreGraphics")
target_compile_options(mac_plugin_fake PRIVATE ${ZHIYI_PLUGIN_TEST_WARNINGS})
add_library(mac_plugin_inject_probe SHARED inject_probe.c)

set(ZHIYI_PLUGIN_APP "${CMAKE_CURRENT_BINARY_DIR}/PluginTest.app/Contents")

# The guard of the made-up application, put there and signed once for all the tests: a parallel
# build would otherwise have each of them writing and signing the same file at once.
set(ZHIYI_PLUGIN_TEST_GUARD "${ZHIYI_PLUGIN_APP}/Helpers/zhiyi-plugin-guard")
add_custom_command(OUTPUT "${ZHIYI_PLUGIN_TEST_GUARD}"
    COMMAND ${CMAKE_COMMAND} -E make_directory "${ZHIYI_PLUGIN_APP}/Helpers"
    COMMAND ${CMAKE_COMMAND} -E copy $<TARGET_FILE:zhiyi-plugin-guard> "${ZHIYI_PLUGIN_TEST_GUARD}"
    COMMAND codesign --force -s - --options runtime "${ZHIYI_PLUGIN_TEST_GUARD}"
    DEPENDS zhiyi-plugin-guard
    VERBATIM)
add_custom_target(mac_plugin_test_guard DEPENDS "${ZHIYI_PLUGIN_TEST_GUARD}")

# zhiyi_plugin_test(NAME SOURCE...): the executable, copied into the made-up application and signed.
function(zhiyi_plugin_test name)
    add_executable(${name} ${ARGN})
    target_link_libraries(${name} PRIVATE cxxime-session nlohmann_json "-framework ApplicationServices")
    target_compile_options(${name} PRIVATE ${ZHIYI_PLUGIN_TEST_WARNINGS})
    add_dependencies(${name} mac_plugin_test_guard)
    add_custom_command(TARGET ${name} POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E make_directory "${ZHIYI_PLUGIN_APP}/MacOS"
        COMMAND ${CMAKE_COMMAND} -E copy $<TARGET_FILE:${name}> "${ZHIYI_PLUGIN_APP}/MacOS/${name}"
        COMMAND codesign --force -s - --options runtime
                --entitlements "${CMAKE_CURRENT_SOURCE_DIR}/test.entitlements" "${ZHIYI_PLUGIN_APP}/MacOS/${name}"
        VERBATIM)
    add_test(NAME ${name} COMMAND "${ZHIYI_PLUGIN_APP}/MacOS/${name}")
endfunction()

zhiyi_plugin_test(mac_plugin_host_test plugin_host_test.cc)
add_dependencies(mac_plugin_host_test mac_plugin_fake mac_plugin_inject_probe)
target_compile_definitions(mac_plugin_host_test PRIVATE
    FAKE_PLUGIN="$<TARGET_FILE:mac_plugin_fake>"
    INJECT_LIBRARY="$<TARGET_FILE:mac_plugin_inject_probe>")
set_tests_properties(mac_plugin_host_test PROPERTIES TIMEOUT 300 SKIP_RETURN_CODE 77 RUN_SERIAL TRUE)

# What the settings program asks about plugins, and the confirmation nothing runs without.
zhiyi_plugin_test(mac_plugin_admin_test plugin_admin_test.cc)
target_link_libraries(mac_plugin_admin_test PRIVATE miniz)
# miniz.h defines static inline stand-ins for zlib's names.
target_compile_options(mac_plugin_admin_test PRIVATE -Wno-unused-function)
add_dependencies(mac_plugin_admin_test mac_plugin_fake)
target_compile_definitions(mac_plugin_admin_test PRIVATE
    FAKE_PLUGIN="$<TARGET_FILE:mac_plugin_fake>"
    ZHIYI_UI_DIR="${CMAKE_SOURCE_DIR}/data")
set_tests_properties(mac_plugin_admin_test PROPERTIES TIMEOUT 300 SKIP_RETURN_CODE 77)

# A plugin in place of the downloaded 高级模型: the host, OwnModel, 高级联想 from two sources and 自动记忆.
zhiyi_plugin_test(mac_plugin_own_model_test own_model_test.cc)
add_dependencies(mac_plugin_own_model_test mac_plugin_fake)
target_compile_definitions(mac_plugin_own_model_test PRIVATE
    FAKE_PLUGIN="$<TARGET_FILE:mac_plugin_fake>"
    ZHIYI_UI_DIR="${CMAKE_SOURCE_DIR}/data")
set_tests_properties(mac_plugin_own_model_test PROPERTIES TIMEOUT 300 SKIP_RETURN_CODE 77)

zhiyi_plugin_test(mac_plugin_sdk_test plugin_sdk_test.cc)
target_compile_definitions(mac_plugin_sdk_test PRIVATE ZHIYI_PLUGIN_SDK_DEFAULT="${ZHIYI_PLUGIN_SDK_DIR}")
set_tests_properties(mac_plugin_sdk_test PROPERTIES TIMEOUT 300 SKIP_RETURN_CODE 77)

# What a session gives a plugin, over the dictionaries of the session tests. The second with the test-only LayaRerank.
zhiyi_plugin_test(mac_plugin_session_test plugin_session_test.cc)
zhiyi_plugin_test(mac_plugin_choice_test plugin_choice_test.cc ../fake_laya_rerank.cc)
foreach(name mac_plugin_session_test mac_plugin_choice_test)
    target_link_libraries(${name} PRIVATE cxxime-mac-core)
    target_include_directories(${name} PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/..)
    add_dependencies(${name} mac_plugin_fake)
    target_compile_definitions(${name} PRIVATE FAKE_PLUGIN="$<TARGET_FILE:mac_plugin_fake>")
    set_tests_properties(${name} PROPERTIES
        FIXTURES_REQUIRED mac_core_data
        ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
        TIMEOUT 300
        SKIP_RETURN_CODE 77)
endforeach()
