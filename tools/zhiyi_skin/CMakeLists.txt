# zhiyi-skin: the command line tool for skin authors and the settings program (docs/skins.md). The
# commands are a library so that they can be tested. Windows draws previews (preview.cc); the
# macOS build has no preview yet and ships the tool in the application's Contents/Helpers.
project(cxxime_skin_tool CXX)

if(APPLE)
    add_library(cxxime-skin-tool-lib STATIC skin_tool.cc)
    target_include_directories(cxxime-skin-tool-lib PUBLIC
        ${CMAKE_CURRENT_SOURCE_DIR}
    )
    # skin_files_mac.h
    target_include_directories(cxxime-skin-tool-lib PRIVATE ${CMAKE_SOURCE_DIR}/shared/src)
    target_link_libraries(cxxime-skin-tool-lib PUBLIC
        cxxime-engine
        cxxime-control-socket
        cxxime-shared
        zhiyi-platform
        nlohmann_json
    )

    add_executable(zhiyi-skin main_mac.cc)
    # mac_helper_application.h
    target_include_directories(zhiyi-skin PRIVATE ${CMAKE_SOURCE_DIR}/shared/src)
    target_link_libraries(zhiyi-skin PRIVATE cxxime-skin-tool-lib "-framework CoreFoundation")
    return()
endif()

add_library(cxxime-skin-tool-lib STATIC EXCLUDE_FROM_ALL
    preview.cc
    skin_tool.cc
)
target_include_directories(cxxime-skin-tool-lib PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}
)
target_link_libraries(cxxime-skin-tool-lib PUBLIC
    cxxime-ui-skin
    cxxime-ui
    cxxime-engine
    cxxime-ipc
    cxxime-shared
    gdi32
    user32
)

add_executable(cxxime-skin-tool main.cc)
target_link_libraries(cxxime-skin-tool PRIVATE cxxime-skin-tool-lib)
set_target_properties(cxxime-skin-tool PROPERTIES OUTPUT_NAME "zhiyi-skin")
cxxime_add_version_resource(
    cxxime-skin-tool
    "知意输入法 皮肤工具"
    "zhiyi-skin.exe"
    VFT_APP
)
