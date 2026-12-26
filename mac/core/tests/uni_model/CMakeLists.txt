# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# The tests of 高级模型 (engine/include/cxxime/uni_model.h) and of the llama-server process it shares with the
# translator (llama_process.h). README.md. Included by mac/core/CMakeLists.txt.
#
# The real model is never in the repository: ZHIYI_UNI_MODEL_DIR (the folder with uni.json) and ZHIYI_LLAMA_SERVER
# (the patched llama-server, scripts/llama_server_pos) come from the environment of the ctest run or, when given at
# configure time, from these cache variables.

set(ZHIYI_UNI_MODEL_DIR "$ENV{ZHIYI_UNI_MODEL_DIR}" CACHE PATH
    "Folder with uni.json for mac_core_uni_real_model (empty: taken from the environment at run time)")
set(ZHIYI_LLAMA_SERVER "$ENV{ZHIYI_LLAMA_SERVER}" CACHE FILEPATH
    "The patched llama-server for mac_core_uni_real_model (empty: taken from the environment at run time)")
set(zhiyi_uni_model_env "")
foreach(name ZHIYI_UNI_MODEL_DIR ZHIYI_LLAMA_SERVER)
    if(${name})
        list(APPEND zhiyi_uni_model_env "${name}=${${name}}")
    endif()
endforeach()

set(ZHIYI_UNI_WARNINGS -Wall -Wextra -Werror -Wno-unused-lambda-capture -Wno-unused-parameter
                       -Wno-missing-field-initializers)

add_executable(mac_uni_fake_llama_server fake_llama_server.cc)
target_link_libraries(mac_uni_fake_llama_server PRIVATE nlohmann_json)
target_compile_options(mac_uni_fake_llama_server PRIVATE ${ZHIYI_UNI_WARNINGS})

foreach(name llama_process uni_model uni_real_model)
    add_executable(mac_core_${name}_test ${name}_test.cc)
    target_link_libraries(mac_core_${name}_test PRIVATE cxxime-engine cxxime-shared zhiyi-platform nlohmann_json)
    target_include_directories(mac_core_${name}_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/..)
    target_compile_options(mac_core_${name}_test PRIVATE ${ZHIYI_UNI_WARNINGS})
    # Notes in a prompt are converted with the tables of data/opencc.
    target_compile_definitions(mac_core_${name}_test PRIVATE
        ZHIYI_FAKE_LLAMA_SERVER="$<TARGET_FILE:mac_uni_fake_llama_server>"
        ZHIYI_SOURCE_DATA_DIR="${CMAKE_SOURCE_DIR}/data/")
    add_test(NAME mac_core_${name}_test COMMAND mac_core_${name}_test)
    set_tests_properties(mac_core_${name}_test PROPERTIES TIMEOUT 300)
endforeach()
add_dependencies(mac_core_llama_process_test mac_uni_fake_llama_server)
add_dependencies(mac_core_uni_model_test mac_uni_fake_llama_server)
# RUN_SERIAL: it measures times.
set_tests_properties(mac_core_uni_real_model_test PROPERTIES
    TIMEOUT 1200 RUN_SERIAL ON SKIP_RETURN_CODE 77 ENVIRONMENT "${zhiyi_uni_model_env}")
