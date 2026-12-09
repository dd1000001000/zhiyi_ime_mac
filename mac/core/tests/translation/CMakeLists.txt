# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# The tests of the offline translator (ZHIYI_TRANSLATION; README.md). Included by
# mac/core/CMakeLists.txt.

set(ZHIYI_TRANSLATION_WARNINGS -Wall -Wextra -Werror -Wno-unused-lambda-capture -Wno-unused-parameter
                               -Wno-missing-field-initializers)

add_executable(mac_translation_fake_llama_server fake_llama_server.cc)
target_link_libraries(mac_translation_fake_llama_server PRIVATE nlohmann_json)
target_compile_options(mac_translation_fake_llama_server PRIVATE ${ZHIYI_TRANSLATION_WARNINGS})

add_executable(mac_core_translation_test translation_test.cc)
target_link_libraries(mac_core_translation_test PRIVATE cxxime-mac-core nlohmann_json)
target_include_directories(mac_core_translation_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/..)
target_compile_options(mac_core_translation_test PRIVATE ${ZHIYI_TRANSLATION_WARNINGS})
# The prompt fixtures are not part of the repository: --fixtures is skipped without them.
target_compile_definitions(mac_core_translation_test PRIVATE
    ZHIYI_FAKE_LLAMA_SERVER="$<TARGET_FILE:mac_translation_fake_llama_server>"
    ZHIYI_PROMPT_FIXTURES="${CMAKE_SOURCE_DIR}/test/engine/mt_student_prompts.json")
add_dependencies(mac_core_translation_test mac_translation_fake_llama_server)
add_test(NAME mac_core_translation_test COMMAND mac_core_translation_test)
set_tests_properties(mac_core_translation_test PROPERTIES TIMEOUT 300)
add_test(NAME mac_core_translation_fixtures_test COMMAND mac_core_translation_test --fixtures)
set_tests_properties(mac_core_translation_fixtures_test PROPERTIES TIMEOUT 120 SKIP_RETURN_CODE 77)

# The product's path, nothing injected: SessionManager and MachineTranslator::instance() over the
# dictionaries, in a made-up application whose Contents/Helpers/llama-server is the fake.
add_executable(mac_core_translation_session_test translation_session_test.cc)
target_link_libraries(mac_core_translation_session_test PRIVATE cxxime-mac-core nlohmann_json)
target_include_directories(mac_core_translation_session_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/..)
target_compile_options(mac_core_translation_session_test PRIVATE ${ZHIYI_TRANSLATION_WARNINGS})
add_dependencies(mac_core_translation_session_test mac_translation_fake_llama_server)
set(ZHIYI_TRANSLATION_APP "${CMAKE_CURRENT_BINARY_DIR}/Translation Test 知意.app/Contents")
add_custom_command(TARGET mac_core_translation_session_test POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E make_directory "${ZHIYI_TRANSLATION_APP}/MacOS" "${ZHIYI_TRANSLATION_APP}/Helpers"
    COMMAND ${CMAKE_COMMAND} -E copy $<TARGET_FILE:mac_core_translation_session_test>
            "${ZHIYI_TRANSLATION_APP}/MacOS/translation_session_test"
    COMMAND ${CMAKE_COMMAND} -E copy $<TARGET_FILE:mac_translation_fake_llama_server>
            "${ZHIYI_TRANSLATION_APP}/Helpers/llama-server"
    VERBATIM)
add_test(NAME mac_core_translation_session_test
    COMMAND "${ZHIYI_TRANSLATION_APP}/MacOS/translation_session_test")
set_tests_properties(mac_core_translation_session_test PROPERTIES
    FIXTURES_REQUIRED mac_core_data
    ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
    TIMEOUT 900
    SKIP_RETURN_CODE 77)
