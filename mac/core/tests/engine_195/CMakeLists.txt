# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# What Windows 1.9.5 brought to the engine (engine_195_test.cc) and "only my own voice" without its model
# (own_voice_test.cc). Included by cmake/ZhiyiMacos.cmake after mac/core (the dictionary bundle) and mac/voice.
set(ZHIYI_195_WARNINGS -Wall -Wextra -Werror -Wno-unused-lambda-capture -Wno-unused-parameter
                       -Wno-missing-field-initializers)

add_executable(mac_core_engine_195_test engine_195_test.cc)
target_link_libraries(mac_core_engine_195_test PRIVATE cxxime-engine cxxime-shared zhiyi-platform)
target_include_directories(mac_core_engine_195_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/..)
target_compile_definitions(mac_core_engine_195_test PRIVATE ZHIYI_DEFAULT_JSON="${CMAKE_SOURCE_DIR}/data/default.json")
target_compile_options(mac_core_engine_195_test PRIVATE ${ZHIYI_195_WARNINGS})
add_test(NAME mac_core_engine_195_test COMMAND mac_core_engine_195_test)
set_tests_properties(mac_core_engine_195_test PROPERTIES
    FIXTURES_REQUIRED mac_core_data
    ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${CMAKE_BINARY_DIR}/mac-core-test-data"
    TIMEOUT 300)

if(ZHIYI_VOICE)
    add_executable(mac_core_own_voice_test own_voice_test.cc ${CMAKE_SOURCE_DIR}/engine/src/own_voice.cc)
    target_link_libraries(mac_core_own_voice_test PRIVATE zhiyi-voice-recognizers zhiyi-onnxruntime-headers
                                                          cxxime-engine cxxime-shared zhiyi-platform)
    target_include_directories(mac_core_own_voice_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/.. ${CMAKE_SOURCE_DIR}/engine/src)
    target_compile_options(mac_core_own_voice_test PRIVATE ${ZHIYI_195_WARNINGS})
    add_test(NAME mac_core_own_voice_test COMMAND mac_core_own_voice_test)
    set_tests_properties(mac_core_own_voice_test PROPERTIES TIMEOUT 120)
endif()
