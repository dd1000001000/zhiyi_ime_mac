# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# The tests of the Laya model on macOS (ZHIYI_LAYA, README.md here): ONNX Runtime opened by the
# engine, the real model, LayaRerank, and the product without them. Registered by
# cmake/ZhiyiMacos.cmake only with ZHIYI_LAYA and CXXIME_BUILD_TESTS.
#
# The model is never in the repository: ZHIYI_LAYA_MODEL_DIR (the folder with laya.feather.onnx,
# tokenizer.json, unified_vocab.json, next_rows.json) and ZHIYI_NGRAM_PATH (zh.ngram) come from the
# environment of the ctest run or, when given at configure time, from these cache variables. A test
# that needs them and does not get them exits 77 (skipped) and says why.

set(ZHIYI_LAYA_MODEL_DIR "$ENV{ZHIYI_LAYA_MODEL_DIR}" CACHE PATH
    "Laya model folder for the laya_model tests (empty: taken from the environment at run time)")
set(ZHIYI_NGRAM_PATH "$ENV{ZHIYI_NGRAM_PATH}" CACHE FILEPATH
    "zh.ngram for the laya_model tests (empty: taken from the environment at run time)")
set(zhiyi_laya_model_env "")
if(ZHIYI_LAYA_MODEL_DIR)
    list(APPEND zhiyi_laya_model_env "ZHIYI_LAYA_MODEL_DIR=${ZHIYI_LAYA_MODEL_DIR}")
endif()
if(ZHIYI_NGRAM_PATH)
    list(APPEND zhiyi_laya_model_env "ZHIYI_NGRAM_PATH=${ZHIYI_NGRAM_PATH}")
endif()

# Warnings are errors in these tests. The engine headers have an unused lambda capture, unused
# parameters and missing field initializers (not ours to change here).
set(ZHIYI_LAYA_MODEL_WARNINGS -Wall -Wextra -Werror -Wno-unused-lambda-capture -Wno-unused-parameter
                              -Wno-missing-field-initializers)

# add_laya_model_test(NAME SOURCE RPATH_DIR [LIBS ...]): RPATH_DIR is the folder the executable
# finds libonnxruntime.dylib in ("" for none).
function(add_laya_model_test name source rpath_dir)
    add_executable(${name} "${CMAKE_CURRENT_LIST_DIR}/${source}")
    target_link_libraries(${name} PRIVATE cxxime-engine ${ARGN})
    target_include_directories(${name} PRIVATE "${CMAKE_CURRENT_LIST_DIR}")
    target_compile_options(${name} PRIVATE ${ZHIYI_LAYA_MODEL_WARNINGS})
    if(rpath_dir)
        set_target_properties(${name} PROPERTIES BUILD_RPATH "${rpath_dir}")
    else()
        set_target_properties(${name} PROPERTIES SKIP_BUILD_RPATH ON)
    endif()
    # Through run_in_fresh_tmp.sh: TMPDIR is a new empty folder, and a test that leaves anything in
    # it (a folder its remove_at_exit did not remove) fails.
    add_test(NAME ${name} COMMAND /bin/sh "${CMAKE_CURRENT_LIST_DIR}/run_in_fresh_tmp.sh" $<TARGET_FILE:${name}>)
    # On a timeout ctest sends SIGTERM first (CMake 3.27 or newer; its SIGKILL runs no trap), so
    # that run_in_fresh_tmp.sh ends its test and removes the folder.
    set_tests_properties(${name} PROPERTIES TIMEOUT 1800 SKIP_RETURN_CODE 77 ENVIRONMENT "${zhiyi_laya_model_env}"
        TIMEOUT_SIGNAL_NAME SIGTERM TIMEOUT_SIGNAL_GRACE_PERIOD 5)
endfunction()

# The real model through laya::Reranker and laya::NextWords: load, scores, sentences, next words,
# load and unload, two threads.
add_laya_model_test(laya_model_reranker_test reranker_test.cc "${ZHIYI_LAYA_ORT_RUNTIME_DIR}")

# LayaRerank with the shipped relative paths under the resources (ZHIYI_RESOURCE_DIR), and from
# several threads at once.
add_laya_model_test(laya_model_rerank_test rerank_test.cc "${ZHIYI_LAYA_ORT_RUNTIME_DIR}")

# The process ends while the model loads (exit_test.cc): one process per case, because the wait for
# the loader is the end of its life. A FIFO among the model files holds the load.
add_executable(laya_model_exit_test "${CMAKE_CURRENT_LIST_DIR}/exit_test.cc")
target_link_libraries(laya_model_exit_test PRIVATE cxxime-engine)
target_include_directories(laya_model_exit_test PRIVATE "${CMAKE_CURRENT_LIST_DIR}")
target_compile_options(laya_model_exit_test PRIVATE ${ZHIYI_LAYA_MODEL_WARNINGS})
set_target_properties(laya_model_exit_test PROPERTIES BUILD_RPATH "${ZHIYI_LAYA_ORT_RUNTIME_DIR}")
foreach(case_name waits hang change)
    add_test(NAME laya_model_exit_${case_name}
             COMMAND /bin/sh "${CMAKE_CURRENT_LIST_DIR}/run_in_fresh_tmp.sh" $<TARGET_FILE:laya_model_exit_test> ${case_name})
    set_tests_properties(laya_model_exit_${case_name} PROPERTIES
        TIMEOUT 900 SKIP_RETURN_CODE 77 ENVIRONMENT "${zhiyi_laya_model_env}"
        TIMEOUT_SIGNAL_NAME SIGTERM TIMEOUT_SIGNAL_GRACE_PERIOD 5)
endforeach()

# ONNX Runtime as the engine opens it (runtime_test.cc): one executable per case, each with its own
# rpath. The stand-ins for libonnxruntime.dylib are built here (fake_onnxruntime.c), each in a folder
# of its own under the name the engine opens; "garbage" is a text file under that name.
set(zhiyi_fake_ort_modes foreign=1 null_base=2 old=3 counting=4)
foreach(entry IN LISTS zhiyi_fake_ort_modes)
    string(REPLACE "=" ";" pair "${entry}")
    list(GET pair 0 case_name)
    list(GET pair 1 mode)
    add_library(laya_model_fake_ort_${case_name} SHARED "${CMAKE_CURRENT_LIST_DIR}/fake_onnxruntime.c")
    target_compile_definitions(laya_model_fake_ort_${case_name} PRIVATE FAKE_ORT_MODE=${mode})
    set_target_properties(laya_model_fake_ort_${case_name} PROPERTIES
        OUTPUT_NAME onnxruntime
        LIBRARY_OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/fake-ort-${case_name}"
        C_VISIBILITY_PRESET hidden)
endforeach()
set(zhiyi_garbage_ort_dir "${CMAKE_CURRENT_BINARY_DIR}/fake-ort-garbage")
file(WRITE "${zhiyi_garbage_ort_dir}/libonnxruntime.dylib" "this is not a library\n")

foreach(case_name none garbage foreign null_base old counting real)
    if(case_name STREQUAL "none")
        set(rpath_dir "")
    elseif(case_name STREQUAL "real")
        set(rpath_dir "${ZHIYI_LAYA_ORT_RUNTIME_DIR}")
    else()
        set(rpath_dir "${CMAKE_CURRENT_BINARY_DIR}/fake-ort-${case_name}")
    endif()
    add_laya_model_test(laya_model_runtime_${case_name} runtime_test.cc "${rpath_dir}")
    target_compile_definitions(laya_model_runtime_${case_name} PRIVATE LAYA_RUNTIME_CASE="${case_name}")
    if(TARGET laya_model_fake_ort_${case_name})
        add_dependencies(laya_model_runtime_${case_name} laya_model_fake_ort_${case_name})
    endif()
    if(case_name STREQUAL "none")
        # A stand-in in the current directory must not be opened (runtime_test.cc).
        target_compile_definitions(laya_model_runtime_none PRIVATE
            LAYA_PLANTED_DIR="${CMAKE_CURRENT_BINARY_DIR}/fake-ort-foreign")
        add_dependencies(laya_model_runtime_none laya_model_fake_ort_foreign)
    endif()
endforeach()

# SessionManager over the real dictionaries (mac/core's fixture) and the real model: typing with it,
# and without the model folder; and the same without the runtime (no rpath).
foreach(variant session session_no_runtime)
    if(variant STREQUAL "session")
        add_laya_model_test(laya_model_${variant}_test session_test.cc "${ZHIYI_LAYA_ORT_RUNTIME_DIR}" cxxime-mac-core)
        target_compile_definitions(laya_model_${variant}_test PRIVATE LAYA_SESSION_RUNTIME=1)
    else()
        add_laya_model_test(laya_model_${variant}_test session_test.cc "" cxxime-mac-core)
        target_compile_definitions(laya_model_${variant}_test PRIVATE LAYA_SESSION_RUNTIME=0)
    endif()
    target_include_directories(laya_model_${variant}_test PRIVATE "${CMAKE_SOURCE_DIR}/mac/core/tests")
    set_tests_properties(laya_model_${variant}_test PROPERTIES
        FIXTURES_REQUIRED mac_core_data
        ENVIRONMENT "${zhiyi_laya_model_env};ZHIYI_TEST_DATA_DIR=${CMAKE_BINARY_DIR}/mac-core-test-data")
endforeach()

# P50 / P95 of the model alone and of typing with it (latency_test.cc): printed, not checked.
# RUN_SERIAL: other tests running at the same time would be measured too.
add_laya_model_test(laya_model_latency_test latency_test.cc "${ZHIYI_LAYA_ORT_RUNTIME_DIR}" cxxime-mac-core)
target_include_directories(laya_model_latency_test PRIVATE "${CMAKE_SOURCE_DIR}/mac/core/tests")
set_tests_properties(laya_model_latency_test PROPERTIES
    RUN_SERIAL ON
    FIXTURES_REQUIRED mac_core_data
    ENVIRONMENT "${zhiyi_laya_model_env};ZHIYI_TEST_DATA_DIR=${CMAKE_BINARY_DIR}/mac-core-test-data")
