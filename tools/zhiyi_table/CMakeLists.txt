# zhiyi-table (macOS): the shape-code tables' files for the settings program (table_tool.h):
# preview, import and compile, reimport, delete, export, and a table's own words. The Windows
# settings program does this in its own process (settings/tables_service.cc). The application
# ships the tool in Contents/Helpers.
project(cxxime_table_tool CXX)

if(APPLE)
    # The commands are a library so that they can be tested.
    add_library(cxxime-table-tool-lib STATIC table_tool.cc)
    target_include_directories(cxxime-table-tool-lib PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
    target_link_libraries(cxxime-table-tool-lib PUBLIC
        cxxime-engine
        cxxime-shared
        zhiyi-platform
        nlohmann_json
    )

    add_executable(zhiyi-table main.cc)
    # mac_helper_application.h
    target_include_directories(zhiyi-table PRIVATE ${CMAKE_SOURCE_DIR}/shared/src)
    target_link_libraries(zhiyi-table PRIVATE cxxime-table-tool-lib "-framework CoreFoundation")
endif()
