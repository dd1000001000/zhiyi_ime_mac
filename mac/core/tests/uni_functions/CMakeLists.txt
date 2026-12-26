# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# The functions of 高级模型 (改错, 混输, 高级选词, 高级联想, 记忆) without the model: README.md. Included by
# mac/core/CMakeLists.txt, which sets ZHIYI_TEST_DATA_DIR and ZHIYI_W2_WARNINGS.

foreach(name text_correction correction_service memory_rules memory_store uni_queue uni_scorer mixed_session)
    add_executable(mac_core_${name}_test ${name}_test.cc)
    target_link_libraries(mac_core_${name}_test PRIVATE cxxime-mac-core)
    target_include_directories(mac_core_${name}_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/..)
    target_compile_options(mac_core_${name}_test PRIVATE ${ZHIYI_W2_WARNINGS})
    add_test(NAME mac_core_${name}_test COMMAND mac_core_${name}_test)
    set_tests_properties(mac_core_${name}_test PROPERTIES TIMEOUT 300)
endforeach()

foreach(name memory_store uni_scorer mixed_session)
    set_tests_properties(mac_core_${name}_test PROPERTIES
        FIXTURES_REQUIRED mac_core_data
        ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
        SKIP_RETURN_CODE 77)
endforeach()

# The words of 改错's window, from data/ui.<language>.json.
target_compile_definitions(mac_core_correction_service_test PRIVATE ZHIYI_SOURCE_DATA="${CMAKE_SOURCE_DIR}/data")

# The queue starts the fake llama-server of tests/uni_model.
target_compile_definitions(mac_core_uni_queue_test PRIVATE
    ZHIYI_FAKE_LLAMA_SERVER="$<TARGET_FILE:mac_uni_fake_llama_server>")
add_dependencies(mac_core_uni_queue_test mac_uni_fake_llama_server)
