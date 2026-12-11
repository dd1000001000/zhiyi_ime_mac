# zhiyi-scheme: the command line tool for input-scheme packs (F8, docs/schemes.md), installed next
# to zhiyi-server.exe: validate a pack, compile a shuangpin pack to the table the IME builds in
# memory (the dictionary bundle's pinyin.<x>-shuangpin.spellings.bin and the test fixtures).
project(cxxime_scheme_tool CXX)

add_executable(cxxime-scheme-tool main.cc)
if(APPLE)
    # The scheme manager's commands (manage_mac.h), a library so that they can be tested: the
    # Windows settings program's own manager and import (settings/). The application ships the tool
    # in Contents/Helpers.
    add_library(cxxime-scheme-manage STATIC
        manage_mac.cc
        ${CMAKE_SOURCE_DIR}/settings/scheme_choices.cc
        ${CMAKE_SOURCE_DIR}/settings/scheme_manager.cc
    )
    target_include_directories(cxxime-scheme-manage PUBLIC
        ${CMAKE_CURRENT_SOURCE_DIR}
        ${CMAKE_SOURCE_DIR}/settings
    )
    target_link_libraries(cxxime-scheme-manage PUBLIC
        cxxime-engine
        cxxime-shared
        zhiyi-platform
        nlohmann_json
        miniz
    )
    # mac_helper_application.h
    target_include_directories(cxxime-scheme-tool PRIVATE ${CMAKE_SOURCE_DIR}/shared/src)
    target_link_libraries(cxxime-scheme-tool PRIVATE cxxime-scheme-manage "-framework CoreFoundation")
endif()
target_link_libraries(cxxime-scheme-tool PRIVATE cxxime-engine cxxime-shared)
set_target_properties(cxxime-scheme-tool PROPERTIES OUTPUT_NAME "zhiyi-scheme")
if(WIN32)
    target_compile_options(cxxime-scheme-tool PRIVATE /utf-8)
    cxxime_add_version_resource(
        cxxime-scheme-tool
        "知意输入法 方案工具"
        "zhiyi-scheme.exe"
        VFT_APP
    )
endif()
