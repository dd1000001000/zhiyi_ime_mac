# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Settings changed by an AI app (docs/settings-mcp.md) on macOS. Included by cmake/ZhiyiMacos.cmake after
# mac/control, mac/core and (with ZHIYI_VOICE) mac/voice, before mac/bridge, which links cxxime-mcp-service.
#
#   cxxime-settings-model  the settings' rules without a window (settings/): values, checks, texts, the
#                          list of settings an AI app sees. The settings program itself is mac/settings.
#   cxxime-mcp-service     McpService (server/src/mcp_service.h), in the input method's process.
#   zhiyi-mcp              the program an AI app starts, shipped in the application's Contents/Helpers.

add_library(cxxime-settings-model STATIC
    ${CMAKE_SOURCE_DIR}/settings/basic_view_model.cc
    ${CMAKE_SOURCE_DIR}/settings/dictionary_settings.cc
    ${CMAKE_SOURCE_DIR}/settings/gpu_adapters_mac.cc
    ${CMAKE_SOURCE_DIR}/settings/i18n.cc
    ${CMAKE_SOURCE_DIR}/settings/input_view_model.cc
    ${CMAKE_SOURCE_DIR}/settings/installed_models.cc
    ${CMAKE_SOURCE_DIR}/settings/learning_settings.cc
    ${CMAKE_SOURCE_DIR}/settings/lists_view_model.cc
    ${CMAKE_SOURCE_DIR}/settings/mcp_methods.cc
    ${CMAKE_SOURCE_DIR}/settings/models_settings.cc
    ${CMAKE_SOURCE_DIR}/settings/punctuation_table.cc
    ${CMAKE_SOURCE_DIR}/settings/scheme_choices.cc
    ${CMAKE_SOURCE_DIR}/settings/scheme_manager.cc
    ${CMAKE_SOURCE_DIR}/settings/settings_catalog.cc
    ${CMAKE_SOURCE_DIR}/settings/settings_tables.cc
    ${CMAKE_SOURCE_DIR}/settings/settings_view_model.cc
    ${CMAKE_SOURCE_DIR}/settings/switch_keys.cc
)
target_include_directories(cxxime-settings-model PUBLIC ${CMAKE_SOURCE_DIR}/settings)
# cxxime-session: plugin_manifest.h (installed_models.cc).
target_link_libraries(cxxime-settings-model PUBLIC
    cxxime-session
    cxxime-engine
    cxxime-ipc-protocol
    cxxime-shared
    zhiyi-platform
    miniz
    nlohmann_json
    "-framework CoreFoundation"
)
# Which models are installed is read by the engine's files of the feature.
if(ZHIYI_TRANSLATION)
    target_compile_definitions(cxxime-settings-model PRIVATE ZHIYI_SETTINGS_TRANSLATION)
endif()
if(ZHIYI_VOICE)
    target_link_libraries(cxxime-settings-model PUBLIC zhiyi-voice-remote)
else()
    target_sources(cxxime-settings-model PRIVATE ${CMAKE_SOURCE_DIR}/engine/src/voice_files.cc)
endif()

add_library(cxxime-mcp-service STATIC ${CMAKE_SOURCE_DIR}/server/src/mcp_service.cc)
target_link_libraries(cxxime-mcp-service PUBLIC cxxime-settings-model cxxime-session)

add_library(cxxime-mcp-server STATIC ${CMAKE_SOURCE_DIR}/tools/zhiyi_mcp/mcp_server.cc)
target_include_directories(cxxime-mcp-server PUBLIC ${CMAKE_SOURCE_DIR}/tools/zhiyi_mcp)
target_include_directories(cxxime-mcp-server PRIVATE ${CXXIME_GENERATED_INCLUDE_DIR})
target_link_libraries(cxxime-mcp-server PUBLIC cxxime-control-socket nlohmann_json)
target_compile_options(cxxime-mcp-server PRIVATE -Wall -Wextra -Werror)

add_executable(zhiyi-mcp ${CMAKE_SOURCE_DIR}/tools/zhiyi_mcp/main_mac.cc)
# mac_helper_application.h
target_include_directories(zhiyi-mcp PRIVATE ${CMAKE_SOURCE_DIR}/shared/src)
target_link_libraries(zhiyi-mcp PRIVATE cxxime-mcp-server cxxime-shared zhiyi-platform "-framework CoreFoundation")
target_compile_options(zhiyi-mcp PRIVATE -Wall -Wextra -Werror)

if(CXXIME_BUILD_TESTS)
    # The same program with --socket <path>; never shipped.
    add_executable(zhiyi-mcp-for-tests ${CMAKE_SOURCE_DIR}/tools/zhiyi_mcp/main_mac.cc)
    target_compile_definitions(zhiyi-mcp-for-tests PRIVATE ZHIYI_MCP_SOCKET_OPTION)
    target_include_directories(zhiyi-mcp-for-tests PRIVATE ${CMAKE_SOURCE_DIR}/shared/src)
    target_link_libraries(zhiyi-mcp-for-tests PRIVATE cxxime-mcp-server cxxime-shared zhiyi-platform
                                                      "-framework CoreFoundation")

    set(ZHIYI_MCP_WARNINGS -Wall -Wextra -Werror -Wno-unused-lambda-capture -Wno-unused-parameter
                           -Wno-missing-field-initializers)  # as the engine headers need

    # What an AI app may see and change, with the real settings file and writer. No dictionaries.
    add_executable(mac_core_mcp_service_test ${CMAKE_SOURCE_DIR}/mac/core/tests/mcp_service_test.cc)
    target_link_libraries(mac_core_mcp_service_test PRIVATE cxxime-mcp-service)
    target_compile_definitions(mac_core_mcp_service_test PRIVATE ZHIYI_SOURCE_DIR="${CMAKE_SOURCE_DIR}")
    target_compile_options(mac_core_mcp_service_test PRIVATE ${ZHIYI_MCP_WARNINGS})
    # In the made-up application of the plugin tests (mac/core/tests/plugins), signed as the input method
    # is: elsewhere plugins count as none (zhiyi/plugin.h).
    set(ZHIYI_MCP_TEST_APP "${CMAKE_BINARY_DIR}/mac/core/tests/plugins/PluginTest.app/Contents")
    add_dependencies(mac_core_mcp_service_test mac_plugin_test_guard)
    add_custom_command(TARGET mac_core_mcp_service_test POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E make_directory "${ZHIYI_MCP_TEST_APP}/MacOS"
        COMMAND ${CMAKE_COMMAND} -E copy $<TARGET_FILE:mac_core_mcp_service_test>
                "${ZHIYI_MCP_TEST_APP}/MacOS/mac_core_mcp_service_test"
        COMMAND codesign --force -s - --options runtime
                --entitlements "${CMAKE_SOURCE_DIR}/mac/core/tests/plugins/test.entitlements"
                "${ZHIYI_MCP_TEST_APP}/MacOS/mac_core_mcp_service_test"
        VERBATIM)
    add_test(NAME mac_core_mcp_service_test COMMAND "${ZHIYI_MCP_TEST_APP}/MacOS/mac_core_mcp_service_test")
    set_tests_properties(mac_core_mcp_service_test PROPERTIES TIMEOUT 1800)

    # zhiyi-mcp itself, with a made-up input method on the control socket.
    add_executable(mac_core_mcp_program_test ${CMAKE_SOURCE_DIR}/mac/core/tests/mcp_program_test.cc)
    target_link_libraries(mac_core_mcp_program_test PRIVATE cxxime-control-socket nlohmann_json)
    target_compile_definitions(mac_core_mcp_program_test PRIVATE
        ZHIYI_MCP_PROGRAM="$<TARGET_FILE:zhiyi-mcp-for-tests>")
    target_compile_options(mac_core_mcp_program_test PRIVATE ${ZHIYI_MCP_WARNINGS})
    add_dependencies(mac_core_mcp_program_test zhiyi-mcp-for-tests)
    add_test(NAME mac_core_mcp_program_test COMMAND mac_core_mcp_program_test)
    set_tests_properties(mac_core_mcp_program_test PROPERTIES TIMEOUT 120)
endif()
