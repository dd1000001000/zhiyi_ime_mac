# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# zhiyi_bridge_test: the service and sessions of ZhiyiBridge.h over the real dictionaries: start
# and its errors, typing 'nihao', candidates, a click, a commit, settings changes and their
# notification on the main queue, the menu, stop, and a start again. Needs the dictionary bundle
# of mac/core (platform/README.md, "Runtime data"): ctest makes it once (fixture mac_core_data).
# The test works in a new folder under TMPDIR, sets ZHIYI_HOME to it, and never opens the real
# user data; set TMPDIR to an empty folder when running it by hand.

set_source_files_properties(zhiyi_bridge_test.mm PROPERTIES
    LANGUAGE CXX
    COMPILE_FLAGS "-x objective-c++ -fobjc-arc")

add_executable(zhiyi_bridge_test zhiyi_bridge_test.mm)
target_link_libraries(zhiyi_bridge_test PRIVATE zhiyi-bridge "-framework Foundation"
                                                "-framework CoreFoundation")
# The private header of the bridge (ZYBInternal.h) is used for the capability and next-words checks.
target_include_directories(zhiyi_bridge_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/..)

set(ZHIYI_TEST_DATA_DIR "${CMAKE_BINARY_DIR}/mac-core-test-data")
add_test(NAME zhiyi_bridge_test COMMAND zhiyi_bridge_test)
set_tests_properties(zhiyi_bridge_test PROPERTIES
    FIXTURES_REQUIRED mac_core_data
    ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
    TIMEOUT 900
    SKIP_RETURN_CODE 77)

# zhiyi_bridge_control_test: the control server of the input method process (ZYBControl.mm) over
# the real engine and real Unix domain sockets in a folder of its own under TMPDIR (or
# /private/tmp): subscribe, patches, refused patches, lexicon / word list / backup requests, stop
# with requests in flight, a second process on the same channel (a child of the test), failures
# that must not stop typing. `--bench` measures typing latency while patches stream in.
# Threads and sockets: run it under TSan and ASan as well (scripts/mac_sanitize.sh --regex).
set_source_files_properties(zhiyi_bridge_control_test.mm PROPERTIES
    LANGUAGE CXX
    COMPILE_FLAGS "-x objective-c++ -fobjc-arc")
add_executable(zhiyi_bridge_control_test zhiyi_bridge_control_test.mm)
target_link_libraries(zhiyi_bridge_control_test PRIVATE zhiyi-bridge cxxime-control-socket
                                                        "-framework Foundation"
                                                        "-framework CoreFoundation")
target_include_directories(zhiyi_bridge_control_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/..)
# Warnings are errors; the three kinds that engine headers have are off (as mac/core's W2 tests).
target_compile_options(zhiyi_bridge_control_test PRIVATE -Wall -Wextra -Werror
                       -Wno-unused-lambda-capture -Wno-unused-parameter
                       -Wno-missing-field-initializers)
# What the bridge was built with (laya_model_built, the log when the settings need the model).
target_compile_definitions(zhiyi_bridge_control_test PRIVATE ZYB_TEST_EXPECT_LAYA=$<BOOL:${ZHIYI_LAYA}>
                           ZHIYI_SOURCE_DIR="${CMAKE_SOURCE_DIR}"
                           ZHIYI_MCP_PROGRAM="$<TARGET_FILE:zhiyi-mcp-for-tests>")
add_dependencies(zhiyi_bridge_control_test zhiyi-mcp-for-tests)
add_test(NAME zhiyi_bridge_control_test COMMAND zhiyi_bridge_control_test)
set_tests_properties(zhiyi_bridge_control_test PROPERTIES
    FIXTURES_REQUIRED mac_core_data
    ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
    TIMEOUT 900
    SKIP_RETURN_CODE 77)

# zhiyi_bridge_uni_test: 高级模型 over fakes the test answers for: 混输, the text after the caret, 改错
# with its window, 记忆, the speed test, the exit sequence and a second start.
set_source_files_properties(zhiyi_bridge_uni_test.mm PROPERTIES
    LANGUAGE CXX
    COMPILE_FLAGS "-x objective-c++ -fobjc-arc")
add_executable(zhiyi_bridge_uni_test zhiyi_bridge_uni_test.mm)
target_link_libraries(zhiyi_bridge_uni_test PRIVATE zhiyi-bridge "-framework Foundation"
                                                    "-framework CoreFoundation")
target_include_directories(zhiyi_bridge_uni_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/..)
target_compile_options(zhiyi_bridge_uni_test PRIVATE -Wall -Wextra -Werror
                       -Wno-unused-lambda-capture -Wno-unused-parameter
                       -Wno-missing-field-initializers)
add_test(NAME zhiyi_bridge_uni_test COMMAND zhiyi_bridge_uni_test)
set_tests_properties(zhiyi_bridge_uni_test PROPERTIES
    FIXTURES_REQUIRED mac_core_data
    ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
    TIMEOUT 600
    SKIP_RETURN_CODE 77)

# zhiyi_bridge_skin_test: a user skin through zhiyi-skin, the control socket, the engine's loader,
# the runtime JSON ("skin_look") and the crash guard.
set_source_files_properties(zhiyi_bridge_skin_test.mm PROPERTIES
    LANGUAGE CXX
    COMPILE_FLAGS "-x objective-c++ -fobjc-arc")
add_executable(zhiyi_bridge_skin_test zhiyi_bridge_skin_test.mm)
target_link_libraries(zhiyi_bridge_skin_test PRIVATE zhiyi-bridge cxxime-skin-tool-lib
                                                     cxxime-control-socket "-framework Foundation"
                                                     "-framework CoreFoundation")
target_include_directories(zhiyi_bridge_skin_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/..)
target_compile_definitions(zhiyi_bridge_skin_test PRIVATE ZHIYI_SOURCE_DATA="${CMAKE_SOURCE_DIR}/data")
target_compile_options(zhiyi_bridge_skin_test PRIVATE -Wall -Wextra -Werror
                       -Wno-unused-lambda-capture -Wno-unused-parameter
                       -Wno-missing-field-initializers)
add_test(NAME zhiyi_bridge_skin_test COMMAND zhiyi_bridge_skin_test)
set_tests_properties(zhiyi_bridge_skin_test PROPERTIES
    FIXTURES_REQUIRED mac_core_data
    ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
    TIMEOUT 600
    SKIP_RETURN_CODE 77)

# zhiyi_bridge_data_move_test: moving the user data folder (ZYBDataMove.mm, ZYBService.mm) over the
# real engine and the real control socket: the pointer per channel and its fallback, every refusal,
# a move in each mode, failures that must leave the old data in use, the user's own files in either
# folder, -stop during a copy. All in a
# folder of its own under TMPDIR (HOME and ZHIYI_HOME point there). Threads: run it under TSan too.
set_source_files_properties(zhiyi_bridge_data_move_test.mm PROPERTIES
    LANGUAGE CXX
    COMPILE_FLAGS "-x objective-c++ -fobjc-arc")
add_executable(zhiyi_bridge_data_move_test zhiyi_bridge_data_move_test.mm)
target_link_libraries(zhiyi_bridge_data_move_test PRIVATE zhiyi-bridge cxxime-control-socket
                                                          "-framework Foundation"
                                                          "-framework CoreFoundation")
target_include_directories(zhiyi_bridge_data_move_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/..)
target_compile_options(zhiyi_bridge_data_move_test PRIVATE -Wall -Wextra -Werror
                       -Wno-unused-lambda-capture -Wno-unused-parameter
                       -Wno-missing-field-initializers)
add_test(NAME zhiyi_bridge_data_move_test COMMAND zhiyi_bridge_data_move_test)
set_tests_properties(zhiyi_bridge_data_move_test PROPERTIES
    FIXTURES_REQUIRED mac_core_data
    ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
    TIMEOUT 900
    SKIP_RETURN_CODE 77)

# Every name the sources put in the data folder is on the list of cxxime/data_files.h: a move and
# mac/package/uninstall.sh --purge know Zhiyi's files by it. Reads the sources only.
find_program(ZHIYI_TEST_PYTHON python3)
if(ZHIYI_TEST_PYTHON)
    add_test(NAME mac_data_files_check
        COMMAND ${ZHIYI_TEST_PYTHON} -I ${CMAKE_CURRENT_SOURCE_DIR}/data_files_check.py ${CMAKE_SOURCE_DIR})
    set_tests_properties(mac_data_files_check PROPERTIES TIMEOUT 120)
endif()

# zhiyi_bridge_translation_test (ZHIYI_TRANSLATION): offline translations through the service, with
# the fake llama-server of mac/core/tests/translation as Contents/Helpers/llama-server of a made-up
# application that holds the test: a late translation fills the open page without moving it; -stop
# and a data folder move leave no model server. Writes under a new folder in /private/tmp.
if(ZHIYI_TRANSLATION AND TARGET mac_translation_fake_llama_server)
    set_source_files_properties(zhiyi_bridge_translation_test.mm PROPERTIES
        LANGUAGE CXX
        COMPILE_FLAGS "-x objective-c++ -fobjc-arc")
    add_executable(zhiyi_bridge_translation_test zhiyi_bridge_translation_test.mm)
    target_link_libraries(zhiyi_bridge_translation_test PRIVATE zhiyi-bridge cxxime-control-socket
                          nlohmann_json "-framework Foundation" "-framework CoreFoundation")
    target_include_directories(zhiyi_bridge_translation_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/..
        ${CMAKE_SOURCE_DIR}/mac/core/tests ${CMAKE_SOURCE_DIR}/mac/core/tests/translation)
    target_compile_options(zhiyi_bridge_translation_test PRIVATE -Wall -Wextra -Werror
                           -Wno-unused-lambda-capture -Wno-unused-parameter
                           -Wno-missing-field-initializers)
    add_dependencies(zhiyi_bridge_translation_test mac_translation_fake_llama_server)
    set(ZHIYI_BRIDGE_TRANSLATION_APP "${CMAKE_CURRENT_BINARY_DIR}/Bridge Translation 知意.app/Contents")
    add_custom_command(TARGET zhiyi_bridge_translation_test POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E make_directory "${ZHIYI_BRIDGE_TRANSLATION_APP}/MacOS"
                "${ZHIYI_BRIDGE_TRANSLATION_APP}/Helpers"
        COMMAND ${CMAKE_COMMAND} -E copy $<TARGET_FILE:zhiyi_bridge_translation_test>
                "${ZHIYI_BRIDGE_TRANSLATION_APP}/MacOS/zhiyi_bridge_translation_test"
        COMMAND ${CMAKE_COMMAND} -E copy $<TARGET_FILE:mac_translation_fake_llama_server>
                "${ZHIYI_BRIDGE_TRANSLATION_APP}/Helpers/llama-server"
        VERBATIM)
    add_test(NAME zhiyi_bridge_translation_test
             COMMAND "${ZHIYI_BRIDGE_TRANSLATION_APP}/MacOS/zhiyi_bridge_translation_test")
    set_tests_properties(zhiyi_bridge_translation_test PROPERTIES
        FIXTURES_REQUIRED mac_core_data
        ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
        TIMEOUT 300
        SKIP_RETURN_CODE 77)
endif()

# zhiyi_bridge_control_leaks: the tests that send patches and requests, under leaks(1): a block of
# a handler that nothing points to any more at the end is a failure. Not in sanitizer builds
# (leaks does not work with their allocators; ASan's leak check is not available on macOS).
if(NOT CMAKE_CXX_FLAGS MATCHES "-fsanitize" AND EXISTS /usr/bin/leaks)
    add_test(NAME zhiyi_bridge_control_leaks
             COMMAND /bin/sh ${CMAKE_CURRENT_SOURCE_DIR}/run_leaks.sh
                     $<TARGET_FILE:zhiyi_bridge_control_test>
                     subscribe_gets_the_initial_snapshot merge_patch_is_applied
                     bad_patch_is_refused requests stop_with_a_mutation_in_flight
                     stop_with_a_request_in_flight)
    set_tests_properties(zhiyi_bridge_control_leaks PROPERTIES
        FIXTURES_REQUIRED mac_core_data
        ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
        TIMEOUT 300
        SKIP_RETURN_CODE 77)
endif()

# zhiyi_bridge_bundle_link_check: the merged archive alone links into a program (as the Swift link
# does: the archive, -lc++, Foundation and Security, no CMake closure). A library missing from the archive
# list in ../CMakeLists.txt is a build failure here, not only at the Swift link of mac/ime.
if(ZHIYI_BRIDGE_BUNDLE)
    set_source_files_properties(bundle_link_check.m PROPERTIES
        LANGUAGE C
        COMPILE_FLAGS "-x objective-c -fobjc-arc")
    add_executable(zhiyi_bridge_bundle_link_check bundle_link_check.m)
    add_dependencies(zhiyi_bridge_bundle_link_check zhiyi-bridge-bundle)
    target_include_directories(zhiyi_bridge_bundle_link_check PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/..)
    target_compile_options(zhiyi_bridge_bundle_link_check PRIVATE -Wall -Wextra -Werror)
    target_link_libraries(zhiyi_bridge_bundle_link_check PRIVATE "${ZHIYI_BRIDGE_BUNDLE}" c++
                                                                 "-framework Foundation"
                                                                 "-framework Security")
    add_test(NAME zhiyi_bridge_bundle_link_check COMMAND zhiyi_bridge_bundle_link_check)
    set_tests_properties(zhiyi_bridge_bundle_link_check PROPERTIES TIMEOUT 60)
endif()

# zhiyi_bridge_voice_test (ZHIYI_VOICE): voice input through the bridge, with a made-up system and
# microphone and the made-up detector, recognizers and voice bar of mac/voice/tests. It links neither
# zhiyi-voice-system nor the Swift overlay; zhiyi_bridge_voice_symbols_check looks that it holds no
# microphone code.
if(ZHIYI_VOICE AND TARGET mac_voice_service_under_test)
    set_source_files_properties(zhiyi_bridge_voice_test.mm PROPERTIES
        LANGUAGE CXX
        COMPILE_FLAGS "-x objective-c++ -fobjc-arc")
    add_executable(zhiyi_bridge_voice_test zhiyi_bridge_voice_test.mm
                   ${CMAKE_SOURCE_DIR}/mac/voice/tests/fake_recognizers.cc)
    target_link_libraries(zhiyi_bridge_voice_test PRIVATE zhiyi-bridge zhiyi-bridge-voice
                          mac_voice_service_under_test "-framework Foundation"
                          "-framework CoreFoundation")
    target_include_directories(zhiyi_bridge_voice_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/..
        ${CMAKE_SOURCE_DIR}/mac/voice/tests ${CMAKE_SOURCE_DIR}/mac/core/tests)
    target_compile_options(zhiyi_bridge_voice_test PRIVATE -Wall -Wextra -Werror
                           -Wno-unused-lambda-capture -Wno-unused-parameter
                           -Wno-missing-field-initializers)
    add_test(NAME zhiyi_bridge_voice_test COMMAND zhiyi_bridge_voice_test)
    set_tests_properties(zhiyi_bridge_voice_test PROPERTIES
        FIXTURES_REQUIRED mac_core_data
        ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
        TIMEOUT 300
        SKIP_RETURN_CODE 77)
    # The library of the headless voice program (mac/ime/Tests/voice/build_and_check.sh, which
    # builds this target; not built otherwise): the made-up system, the bridge, voice input over
    # the made-up detector, recognizers and bar, and everything under them, in one archive.
    set(ZHIYI_VOICE_TYPING_DIR ${CMAKE_SOURCE_DIR}/mac/ime/Tests/voice)
    set_source_files_properties(${ZHIYI_VOICE_TYPING_DIR}/voice_world.mm PROPERTIES
        LANGUAGE CXX
        COMPILE_FLAGS "-x objective-c++ -fobjc-arc")
    add_library(zhiyi-voice-test-world STATIC EXCLUDE_FROM_ALL
        ${ZHIYI_VOICE_TYPING_DIR}/voice_world.mm
        ${CMAKE_SOURCE_DIR}/mac/voice/tests/fake_recognizers.cc)
    target_link_libraries(zhiyi-voice-test-world PUBLIC zhiyi-bridge zhiyi-bridge-voice
                          mac_voice_service_under_test)
    target_include_directories(zhiyi-voice-test-world PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/..
        ${CMAKE_SOURCE_DIR}/mac/voice/tests ${CMAKE_SOURCE_DIR}/mac/core/tests)
    target_compile_options(zhiyi-voice-test-world PRIVATE -Wall -Wextra -Werror
                           -Wno-unused-lambda-capture -Wno-unused-parameter
                           -Wno-missing-field-initializers)
    set(ZHIYI_VOICE_TEST_BUNDLE "${CMAKE_BINARY_DIR}/libzhiyi-voice-test-bundle.a")
    add_custom_command(
        OUTPUT "${ZHIYI_VOICE_TEST_BUNDLE}"
        COMMAND ${CMAKE_COMMAND} -E rm -f "${ZHIYI_VOICE_TEST_BUNDLE}"
        COMMAND xcrun --sdk macosx libtool -static -o "${ZHIYI_VOICE_TEST_BUNDLE}"
                "$<TARGET_FILE:zhiyi-voice-test-world>" "$<TARGET_FILE:zhiyi-bridge-voice>"
                "$<TARGET_FILE:cxxime-mac-voice-key>"
                "$<TARGET_FILE:mac_voice_service_under_test>" ${ZHIYI_BRIDGE_BASE_ARCHIVES}
        DEPENDS zhiyi-voice-test-world zhiyi-bridge-voice cxxime-mac-voice-key
                mac_voice_service_under_test ${ZHIYI_BRIDGE_BASE_DEPENDS}
        VERBATIM)
    add_custom_target(zhiyi-voice-test-bundle DEPENDS "${ZHIYI_VOICE_TEST_BUNDLE}")
    find_program(ZHIYI_BRIDGE_NM NAMES nm HINTS /usr/bin)
    if(ZHIYI_BRIDGE_NM)
        add_test(NAME zhiyi_bridge_voice_symbols_check
            COMMAND ${CMAKE_COMMAND} -DNM=${ZHIYI_BRIDGE_NM}
                    -DPROGRAM=$<TARGET_FILE:zhiyi_bridge_voice_test>
                    -P ${CMAKE_CURRENT_SOURCE_DIR}/no_devices_check.cmake)
        # The bundle's own users: only a caller of ZYBSystemVoiceDevices gets the devices.
        if(TARGET zhiyi_bridge_bundle_link_check)
            add_test(NAME zhiyi_bridge_voice_bundle_symbols_check
                COMMAND ${CMAKE_COMMAND} -DNM=${ZHIYI_BRIDGE_NM}
                        -DPROGRAM=$<TARGET_FILE:zhiyi_bridge_bundle_link_check>
                        -P ${CMAKE_CURRENT_SOURCE_DIR}/no_devices_check.cmake)
        endif()
    endif()
endif()

# zhiyi_bridge_plugin_test: model plugins through the whole process (import, confirmation, word
# choice, composition, translation, next words, voice, delete, stop) with the made-up plugin of
# mac/core/tests/plugins and a made-up application signed with the hardened runtime, as there.
if(TARGET mac_plugin_fake)
    set_source_files_properties(zhiyi_bridge_plugin_test.mm PROPERTIES
        LANGUAGE CXX
        COMPILE_FLAGS "-x objective-c++ -fobjc-arc")
    add_executable(zhiyi_bridge_plugin_test zhiyi_bridge_plugin_test.mm)
    target_link_libraries(zhiyi_bridge_plugin_test PRIVATE zhiyi-bridge cxxime-control-socket miniz
                          nlohmann_json "-framework Foundation" "-framework CoreFoundation")
    target_include_directories(zhiyi_bridge_plugin_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/..)
    target_compile_options(zhiyi_bridge_plugin_test PRIVATE -Wall -Wextra -Werror
                           -Wno-unused-lambda-capture -Wno-unused-parameter
                           -Wno-missing-field-initializers -Wno-unused-function)
    target_compile_definitions(zhiyi_bridge_plugin_test PRIVATE
        FAKE_PLUGIN="$<TARGET_FILE:mac_plugin_fake>"
        ZHIYI_UI_DIR="${CMAKE_SOURCE_DIR}/data"
        # Without it nothing asks for translations (machine_translator_stub.cc).
        ZYB_TEST_TRANSLATION=$<BOOL:${ZHIYI_TRANSLATION}>)
    if(ZHIYI_VOICE AND TARGET mac_voice_service_under_test)
        target_sources(zhiyi_bridge_plugin_test PRIVATE ${CMAKE_SOURCE_DIR}/mac/voice/tests/fake_recognizers.cc)
        target_link_libraries(zhiyi_bridge_plugin_test PRIVATE zhiyi-bridge-voice mac_voice_service_under_test)
        target_include_directories(zhiyi_bridge_plugin_test PRIVATE ${CMAKE_SOURCE_DIR}/mac/voice/tests
                                   ${CMAKE_SOURCE_DIR}/mac/core/tests)
        target_compile_definitions(zhiyi_bridge_plugin_test PRIVATE ZYB_TEST_VOICE=1)
    endif()
    add_dependencies(zhiyi_bridge_plugin_test mac_plugin_fake zhiyi-plugin-guard)
    set(ZHIYI_BRIDGE_PLUGIN_APP "${CMAKE_CURRENT_BINARY_DIR}/BridgePlugin.app/Contents")
    set(ZHIYI_PLUGIN_TEST_ENTITLEMENTS "${CMAKE_SOURCE_DIR}/mac/core/tests/plugins/test.entitlements")
    add_custom_command(TARGET zhiyi_bridge_plugin_test POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E make_directory "${ZHIYI_BRIDGE_PLUGIN_APP}/MacOS"
                "${ZHIYI_BRIDGE_PLUGIN_APP}/Helpers"
        COMMAND ${CMAKE_COMMAND} -E copy $<TARGET_FILE:zhiyi_bridge_plugin_test>
                "${ZHIYI_BRIDGE_PLUGIN_APP}/MacOS/zhiyi_bridge_plugin_test"
        COMMAND ${CMAKE_COMMAND} -E copy $<TARGET_FILE:zhiyi-plugin-guard>
                "${ZHIYI_BRIDGE_PLUGIN_APP}/Helpers/zhiyi-plugin-guard"
        COMMAND codesign --force -s - --options runtime "${ZHIYI_BRIDGE_PLUGIN_APP}/Helpers/zhiyi-plugin-guard"
        COMMAND codesign --force -s - --options runtime --entitlements "${ZHIYI_PLUGIN_TEST_ENTITLEMENTS}"
                "${ZHIYI_BRIDGE_PLUGIN_APP}/MacOS/zhiyi_bridge_plugin_test"
        VERBATIM)
    add_test(NAME zhiyi_bridge_plugin_test
             COMMAND "${ZHIYI_BRIDGE_PLUGIN_APP}/MacOS/zhiyi_bridge_plugin_test")
    set_tests_properties(zhiyi_bridge_plugin_test PROPERTIES
        FIXTURES_REQUIRED mac_core_data
        ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
        TIMEOUT 300
        SKIP_RETURN_CODE 77)
    if(ZHIYI_VOICE AND ZHIYI_BRIDGE_NM)
        add_test(NAME zhiyi_bridge_plugin_symbols_check
            COMMAND ${CMAKE_COMMAND} -DNM=${ZHIYI_BRIDGE_NM}
                    -DPROGRAM=$<TARGET_FILE:zhiyi_bridge_plugin_test>
                    -P ${CMAKE_CURRENT_SOURCE_DIR}/no_devices_check.cmake)
    endif()
endif()
