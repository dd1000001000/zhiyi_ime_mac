# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Tests of the portable laya units (cmake/ZhiyiLayaCore.cmake, README.md here). No ONNX Runtime, no
# model, no download: every file they read is made by the test in its own temporary folder.
# Registered by mac/core/CMakeLists.txt; the library it needs is created here when nothing
# included cmake/ZhiyiLayaCore.cmake before.

include("${CMAKE_CURRENT_LIST_DIR}/../../../../cmake/ZhiyiLayaCore.cmake")

if(CXXIME_BUILD_TESTS)
    set(ZHIYI_LAYA_TEST_NAMES
        text_util
        tokenizer
        slots
        model_sentences
        ngram
        continuation_cache
        continuation_scorer
    )
    foreach(name IN LISTS ZHIYI_LAYA_TEST_NAMES)
        add_executable(laya_${name}_test "${CMAKE_CURRENT_LIST_DIR}/${name}_test.cc")
        target_link_libraries(laya_${name}_test PRIVATE zhiyi-laya-core nlohmann_json)
        target_compile_options(laya_${name}_test PRIVATE -Wall -Wextra -Werror)
        add_test(NAME laya_${name}_test COMMAND laya_${name}_test)
        set_tests_properties(laya_${name}_test PROPERTIES TIMEOUT 300)
    endforeach()

    # The headers of the engine are not clean under -Wextra (unused parameters, a missing field
    # initializer, an unused lambda capture): not this test's warnings.
    target_compile_options(laya_continuation_scorer_test PRIVATE
        -Wno-unused-parameter -Wno-missing-field-initializers -Wno-unused-lambda-capture)

    # Every object of the library linked in, so that an unresolved symbol stops the build.
    add_executable(laya_link_check "${CMAKE_CURRENT_LIST_DIR}/link_check.cc")
    target_link_libraries(laya_link_check PRIVATE zhiyi-laya-core)
    target_link_options(laya_link_check PRIVATE "LINKER:-force_load,$<TARGET_FILE:zhiyi-laya-core>")
    add_test(NAME laya_link_check COMMAND laya_link_check)
endif()
