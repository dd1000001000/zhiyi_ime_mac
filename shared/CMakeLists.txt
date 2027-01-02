project(cxxime-shared CXX)

add_library(cxxime-shared STATIC
    src/key_event.cc
    src/keyboard_shortcut.cc
    src/key_gesture.cc
    src/data_path.cc
    src/diagnostic_log_maintenance.cc
    src/diagnostic_log_path.cc
    src/dictionary_manifest.cc
    src/dictionary_monitor.cc
    src/hant_pack.cc
    src/diagnostics_config.cc
    src/mpscq.cc
    src/ordinary_candidate.cc
    src/problem_log.cc
    src/query_trace_log.cc
    src/skin_image_check.cc
    src/skin_package.cc
    src/user_backup.cc
    src/user_dict_validation.cc
    src/utf8_path.cc
)

target_include_directories(cxxime-shared PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}/include
)
target_include_directories(cxxime-shared PRIVATE
    ${CXXIME_GENERATED_INCLUDE_DIR}
)

target_link_libraries(cxxime-shared PUBLIC zhiyi-platform)
target_link_libraries(cxxime-shared PUBLIC nlohmann_json)
target_link_libraries(cxxime-shared PRIVATE miniz)
