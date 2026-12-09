# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# zhiyi-cli: key sequences in, candidates out (platform/README.md). The engine mode uses only the
# engine's and shared's public interfaces. The session mode (--session) goes through
# SessionManager and the dispatch code of mac/core, and is built when that library exists.

project(zhiyi-cli CXX)

add_executable(zhiyi-cli zhiyi_cli.cc)
target_link_libraries(zhiyi-cli PRIVATE cxxime-engine cxxime-shared nlohmann_json)
target_include_directories(zhiyi-cli PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})

if(TARGET cxxime-mac-core)
    target_sources(zhiyi-cli PRIVATE session_mode.cc)
    target_compile_definitions(zhiyi-cli PRIVATE ZHIYI_CLI_SESSION)
    target_link_libraries(zhiyi-cli PRIVATE cxxime-mac-core)
endif()

if(CXXIME_BUILD_TESTS)
    add_test(NAME zhiyi_cli_help COMMAND zhiyi-cli --help)
endif()
