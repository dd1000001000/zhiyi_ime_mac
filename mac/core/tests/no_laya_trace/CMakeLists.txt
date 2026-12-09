# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# mac_core_no_laya_trace: nothing the product is made of holds the LAYA_TRACE debug output, which
# prints typed text (engine/src/laya_trace.h). Registered by cmake/ZhiyiMacos.cmake, after every
# other target, with CXXIME_BUILD_TESTS and without ZHIYI_LAYA_TRACE.

# The control, so that the check can fail: the sources that have the output, compiled with it.
# Only compiled and read, never linked.
set(zhiyi_trace_sources "${CMAKE_SOURCE_DIR}/engine/src/pinyin_translator.cc")
if(ZHIYI_LAYA)
    list(APPEND zhiyi_trace_sources "${CMAKE_SOURCE_DIR}/engine/src/laya_rerank.cc")
endif()
add_library(zhiyi-laya-trace-control OBJECT ${zhiyi_trace_sources})
target_compile_definitions(zhiyi-laya-trace-control PRIVATE ZHIYI_LAYA_TRACE)
# The include folders and definitions the engine compiles these sources with.
target_include_directories(zhiyi-laya-trace-control PRIVATE
    $<TARGET_PROPERTY:cxxime-engine,INCLUDE_DIRECTORIES>)
target_link_libraries(zhiyi-laya-trace-control PRIVATE cxxime-engine)
if(ZHIYI_LAYA)
    target_link_libraries(zhiyi-laya-trace-control PRIVATE zhiyi-onnxruntime-headers)
endif()

# The libraries of the input method process and, with voice input, the recognizer process. The
# merged archive of the Swift link is read too: it is what goes into the application.
set(zhiyi_product_files)
foreach(target cxxime-engine cxxime-shared cxxime-session cxxime-ipc-protocol cxxime-mac-core
               cxxime-control-socket zhiyi-platform zhiyi-laya-core zhiyi-bridge
               zhiyi-bridge-voice zhiyi-bridge-voice-system cxxime-mac-voice-key
               zhiyi-voice-service zhiyi-voice-remote zhiyi-voice-system zhiyi-voice-recognizers
               zhiyi-asr-worker)
    if(TARGET ${target})
        list(APPEND zhiyi_product_files "$<TARGET_FILE:${target}>")
    endif()
endforeach()
if(TARGET zhiyi-bridge-bundle)
    list(APPEND zhiyi_product_files "${CMAKE_BINARY_DIR}/libzhiyi-bridge-bundle.a")
endif()
# "|" between the files: a ";" would split the argument of add_test.
list(JOIN zhiyi_product_files "|" zhiyi_product_argument)

add_test(NAME mac_core_no_laya_trace
    COMMAND ${CMAKE_COMMAND} "-DFILES=${zhiyi_product_argument}"
            "-DCONTROL=$<JOIN:$<TARGET_OBJECTS:zhiyi-laya-trace-control>,|>"
            -P "${CMAKE_CURRENT_SOURCE_DIR}/check.cmake")
set_tests_properties(mac_core_no_laya_trace PROPERTIES TIMEOUT 300)
