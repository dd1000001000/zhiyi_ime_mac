# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# What Windows 1.9.6 brought to the engine: the parts by themselves (parts_196_test.cc) and typing (typing_196_test.cc,
# in both candidate orders). Included by cmake/ZhiyiMacos.cmake after mac/core (the dictionary bundle).
foreach(name parts_196 typing_196)
    add_executable(mac_core_${name}_test ${name}_test.cc)
    target_link_libraries(mac_core_${name}_test PRIVATE cxxime-engine cxxime-shared zhiyi-platform)
    target_include_directories(mac_core_${name}_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/..)
    target_compile_definitions(mac_core_${name}_test PRIVATE ZHIYI_DEFAULT_JSON="${CMAKE_SOURCE_DIR}/data/default.json")
    target_compile_options(mac_core_${name}_test PRIVATE -Wall -Wextra -Werror -Wno-unused-lambda-capture
                                                         -Wno-unused-parameter -Wno-missing-field-initializers)
endforeach()
add_test(NAME mac_core_parts_196_test COMMAND mac_core_parts_196_test)
set_tests_properties(mac_core_parts_196_test PROPERTIES TIMEOUT 120)
add_test(NAME mac_core_typing_196_test COMMAND mac_core_typing_196_test)
set_tests_properties(mac_core_typing_196_test PROPERTIES
    FIXTURES_REQUIRED mac_core_data
    ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${CMAKE_BINARY_DIR}/mac-core-test-data"
    TIMEOUT 300)
