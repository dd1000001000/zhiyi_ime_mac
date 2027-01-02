# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Voice input's recognizers on macOS (README.md). Included by cmake/ZhiyiMacos.cmake with
# ZHIYI_VOICE, which needs ZHIYI_LAYA (the ONNX Runtime headers and the engine's loader).
#
#   zhiyi-voice-remote       what the input method links: the model files' locations, the speech
#                            detector (Silero VAD) and the speaker model of "only my own voice",
#                            both in process, and the front end, and the proxy
#                            that has the interfaces of SpeechRecognizer and QwenRecognizer.
#   zhiyi-voice-service      the voice service of the input method: server/src/voice_service.cc
#                            with the macOS recorder, overlay calls and hooks (no Apple framework;
#                            the zy_voice_overlay_* functions come from mac/voice/overlay).
#   zhiyi-voice-system       the microphone (AVAudioEngine), its permission and secure input.
#   zhiyi-voice-recognizers  the real recognizers, for the worker (never with the one above).
#   zhiyi-asr-worker         the child process: <build>/voice/Helpers/zhiyi-asr-worker, with the
#                            runtime next to it in <build>/voice/Frameworks, laid out as in the
#                            application's Contents (packaging copies both from there).

set(ZHIYI_VOICE_ENGINE_SRC "${CMAKE_SOURCE_DIR}/engine/src")

add_library(zhiyi-voice-remote STATIC
    ${ZHIYI_VOICE_ENGINE_SRC}/voice_recognizer.cc
    ${ZHIYI_VOICE_ENGINE_SRC}/voice_files.cc
    ${ZHIYI_VOICE_ENGINE_SRC}/own_voice.cc
    remote_recognizer.cc
)
# The voice sample's file is in cxxime-session.
set_source_files_properties(${ZHIYI_VOICE_ENGINE_SRC}/own_voice.cc PROPERTIES
    COMPILE_DEFINITIONS ZHIYI_OWN_VOICE_MODEL)
target_compile_definitions(zhiyi-voice-remote PRIVATE ZHIYI_VOICE_REMOTE)
target_include_directories(zhiyi-voice-remote PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/include)
target_link_libraries(zhiyi-voice-remote PUBLIC cxxime-engine zhiyi-platform)
target_link_libraries(zhiyi-voice-remote PRIVATE zhiyi-onnxruntime-headers nlohmann_json)

add_library(zhiyi-voice-service STATIC
    ${CMAKE_SOURCE_DIR}/server/src/voice_service.cc
    ${CMAKE_SOURCE_DIR}/server/src/voice_plugin_backend.cc
    voice_builtin_mac.cc
    voice_recorder_mac.cc
    voice_overlay_mac.cc
    voice_hooks_mac.cc
    voice_sample_mac.cc
)
# The service knows it runs over the recognizer proxy (zy_voice_remote.h).
target_compile_definitions(zhiyi-voice-service PRIVATE ZHIYI_VOICE_REMOTE)
target_include_directories(zhiyi-voice-service PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}/include ${CMAKE_CURRENT_SOURCE_DIR}/overlay/include)
# cxxime-mac-core: VoiceHooks, SessionManager and the server's headers.
target_link_libraries(zhiyi-voice-service PUBLIC zhiyi-voice-remote cxxime-mac-core)
target_link_libraries(zhiyi-voice-service PRIVATE nlohmann_json)

set(ZHIYI_VOICE_SYSTEM_SOURCES
    system/audio_source_mac.mm system/pcm_converter.mm system/voice_environment_mac.mm)
set_source_files_properties(${ZHIYI_VOICE_SYSTEM_SOURCES} PROPERTIES
    LANGUAGE CXX
    COMPILE_FLAGS "-x objective-c++ -fobjc-arc")
add_library(zhiyi-voice-system STATIC ${ZHIYI_VOICE_SYSTEM_SOURCES})
target_include_directories(zhiyi-voice-system PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/include)
target_link_libraries(zhiyi-voice-system PUBLIC zhiyi-voice-service)
target_link_libraries(zhiyi-voice-system PUBLIC
    "-framework Foundation" "-framework AVFoundation" "-framework AVFAudio" "-framework Carbon")
target_compile_options(zhiyi-voice-system PRIVATE -Wall -Wextra -Werror -Wno-unused-parameter
    -Wno-unused-lambda-capture -Wno-missing-field-initializers)  # as the engine headers need

add_library(zhiyi-voice-recognizers STATIC
    ${ZHIYI_VOICE_ENGINE_SRC}/voice_recognizer.cc
    ${ZHIYI_VOICE_ENGINE_SRC}/qwen_asr.cc
)
target_link_libraries(zhiyi-voice-recognizers PUBLIC cxxime-engine zhiyi-platform)
target_link_libraries(zhiyi-voice-recognizers PRIVATE zhiyi-onnxruntime-headers nlohmann_json)

set(ZHIYI_VOICE_BUNDLE_DIR "${CMAKE_BINARY_DIR}/voice")
add_executable(zhiyi-asr-worker worker/worker_main.cc worker/worker_loop.cc)
target_link_libraries(zhiyi-asr-worker PRIVATE zhiyi-voice-recognizers zhiyi-onnxruntime-headers)
# Only the rpath of the application: nothing of the build directory ends up in the product.
set_target_properties(zhiyi-asr-worker PROPERTIES
    RUNTIME_OUTPUT_DIRECTORY "${ZHIYI_VOICE_BUNDLE_DIR}/Helpers"
    BUILD_RPATH "@executable_path/../Frameworks")
configure_file("${ZHIYI_LAYA_ORT_DYLIB}" "${ZHIYI_VOICE_BUNDLE_DIR}/Frameworks/libonnxruntime.dylib" COPYONLY)

if(CXXIME_BUILD_TESTS)
    add_subdirectory(tests)
endif()
