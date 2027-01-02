# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# The tests of mac/voice (../README.md, "Tests"). All of them keep to folders of their own under
# TMPDIR; none opens a microphone or a window.

set(ZHIYI_VOICE_WARNINGS -Wall -Wextra -Werror -Wno-unused-lambda-capture -Wno-unused-parameter
                         -Wno-missing-field-initializers)
set(ZHIYI_VOICE_TEST_SUPPORT "${CMAKE_SOURCE_DIR}/mac/core/tests")  # test_support.h, watchdog.h

# add_voice_program(NAME SOURCE LIBS...)
function(add_voice_program name source)
    add_executable(${name} "${source}")
    target_link_libraries(${name} PRIVATE ${ARGN})
    target_include_directories(${name} PRIVATE "${ZHIYI_VOICE_TEST_SUPPORT}")
    target_compile_options(${name} PRIVATE ${ZHIYI_VOICE_WARNINGS})
endfunction()

# The worker's real loop over a made-up recognizer: no ONNX Runtime.
add_executable(mac_voice_fake_asr_worker fake_asr_worker.cc ../worker/worker_loop.cc)
target_compile_options(mac_voice_fake_asr_worker PRIVATE ${ZHIYI_VOICE_WARNINGS})

# The proxy against it.
add_voice_program(mac_voice_remote_test remote_recognizer_test.cc zhiyi-voice-remote)
target_compile_definitions(mac_voice_remote_test PRIVATE
    ZHIYI_FAKE_ASR_WORKER="$<TARGET_FILE:mac_voice_fake_asr_worker>")
add_dependencies(mac_voice_remote_test mac_voice_fake_asr_worker)
add_test(NAME mac_voice_remote_test COMMAND mac_voice_remote_test)
set_tests_properties(mac_voice_remote_test PROPERTIES TIMEOUT 200)

# Where the proxy looks for the worker, in a made-up application.
set(ZHIYI_VOICE_APP "${CMAKE_CURRENT_BINARY_DIR}/Voice Test 知意.app/Contents")
add_custom_command(TARGET mac_voice_remote_test POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E make_directory "${ZHIYI_VOICE_APP}/MacOS" "${ZHIYI_VOICE_APP}/Helpers"
    COMMAND ${CMAKE_COMMAND} -E copy $<TARGET_FILE:mac_voice_remote_test> "${ZHIYI_VOICE_APP}/MacOS/remote_test"
    COMMAND ${CMAKE_COMMAND} -E copy $<TARGET_FILE:mac_voice_fake_asr_worker>
            "${ZHIYI_VOICE_APP}/Helpers/zhiyi-asr-worker"
    VERBATIM)
add_test(NAME mac_voice_default_worker_path_test COMMAND "${ZHIYI_VOICE_APP}/MacOS/remote_test" --default-path)
set_tests_properties(mac_voice_default_worker_path_test PROPERTIES TIMEOUT 120)

add_voice_program(mac_voice_files_test voice_files_test.cc zhiyi-voice-remote)
add_test(NAME mac_voice_files_test COMMAND mac_voice_files_test)
set_tests_properties(mac_voice_files_test PROPERTIES TIMEOUT 60)

# The real worker, without models.
add_voice_program(mac_voice_worker_test worker_test.cc zhiyi-voice-remote)
target_compile_definitions(mac_voice_worker_test PRIVATE ZHIYI_ASR_WORKER="$<TARGET_FILE:zhiyi-asr-worker>")
add_dependencies(mac_voice_worker_test zhiyi-asr-worker)
add_test(NAME mac_voice_worker_test COMMAND mac_voice_worker_test)
set_tests_properties(mac_voice_worker_test PROPERTIES TIMEOUT 150)

# Every object of the input method's library links, with its public headers; and it holds none of
# the real recognition.
add_voice_program(mac_voice_link_check link_check.cc zhiyi-voice-remote)
target_include_directories(mac_voice_link_check PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/../overlay/include")
target_link_options(mac_voice_link_check PRIVATE "LINKER:-force_load,$<TARGET_FILE:zhiyi-voice-remote>")
add_test(NAME mac_voice_link_check COMMAND mac_voice_link_check)
if(CMAKE_NM)
    set(ZHIYI_VOICE_NM "${CMAKE_NM}")
else()
    find_program(ZHIYI_VOICE_NM nm)
endif()
if(ZHIYI_VOICE_NM)
    add_test(NAME mac_voice_link_contents_check
        COMMAND ${CMAKE_COMMAND} -DNM=${ZHIYI_VOICE_NM} -DREMOTE=$<TARGET_FILE:zhiyi-voice-remote>
                -DREAL=$<TARGET_FILE:zhiyi-voice-recognizers> -P ${CMAKE_CURRENT_SOURCE_DIR}/link_check.cmake)
endif()

# ---- The voice service (../README.md, "Voice service") ----

# The recorder alone, with a made-up microphone and speech detector.
add_voice_program(mac_voice_recorder_test recorder_test.cc zhiyi-platform cxxime-shared)
target_sources(mac_voice_recorder_test PRIVATE ../voice_recorder_mac.cc fake_detector.cc)
target_include_directories(mac_voice_recorder_test PRIVATE
    ../include "${CMAKE_SOURCE_DIR}/server/src" "${CMAKE_SOURCE_DIR}/engine/include")
add_test(NAME mac_voice_recorder_test COMMAND mac_voice_recorder_test)
set_tests_properties(mac_voice_recorder_test PROPERTIES TIMEOUT 90)

# The service's sources as the input method has them, but with a made-up speech detector and
# overlay: each test adds its recognizers (made-up ones, or the real proxy).
add_library(mac_voice_service_under_test STATIC
    ${CMAKE_SOURCE_DIR}/server/src/voice_service.cc
    ${CMAKE_SOURCE_DIR}/server/src/voice_plugin_backend.cc ../voice_builtin_mac.cc
    ../voice_recorder_mac.cc ../voice_overlay_mac.cc ../voice_hooks_mac.cc ../voice_sample_mac.cc
    ${CMAKE_SOURCE_DIR}/engine/src/voice_files.cc
    fake_detector.cc fake_own_voice.cc fake_overlay.cc)
target_compile_definitions(mac_voice_service_under_test PUBLIC ZHIYI_VOICE_REMOTE)
target_include_directories(mac_voice_service_under_test PUBLIC
    ../include ../overlay/include "${ZHIYI_VOICE_TEST_SUPPORT}")
target_link_libraries(mac_voice_service_under_test PUBLIC cxxime-mac-core zhiyi-platform)
target_link_libraries(mac_voice_service_under_test PRIVATE nlohmann_json)

# Every state, refusal and ending of a recording, with made-up recognizers.
add_voice_program(mac_voice_service_test service_test.cc mac_voice_service_under_test)
target_sources(mac_voice_service_test PRIVATE fake_recognizers.cc)
add_test(NAME mac_voice_service_test COMMAND mac_voice_service_test)
set_tests_properties(mac_voice_service_test PROPERTIES TIMEOUT 200)

# The voice sample of "only my own voice" as the settings program asks for it.
add_voice_program(mac_voice_sample_test voice_sample_test.cc mac_voice_service_under_test nlohmann_json)
target_sources(mac_voice_sample_test PRIVATE fake_recognizers.cc)
add_test(NAME mac_voice_sample_test COMMAND mac_voice_sample_test)
set_tests_properties(mac_voice_sample_test PROPERTIES TIMEOUT 120)

# A voice plugin that does not work, with the real plugin host: it starts plugins only for a program
# with the hardened runtime and the guard beside it (mac/core/tests/plugins), so in an application
# made up and signed here.
add_voice_program(mac_voice_service_plugin_test service_plugin_test.cc mac_voice_service_under_test nlohmann_json)
target_sources(mac_voice_service_plugin_test PRIVATE fake_recognizers.cc)
target_compile_definitions(mac_voice_service_plugin_test PRIVATE
    FAKE_PLUGIN="$<TARGET_FILE:mac_plugin_fake>"
    ZHIYI_UI_DIR="${CMAKE_SOURCE_DIR}/data")
add_dependencies(mac_voice_service_plugin_test mac_plugin_fake zhiyi-plugin-guard)
set(ZHIYI_VOICE_PLUGIN_APP "${CMAKE_CURRENT_BINARY_DIR}/VoicePluginTest.app/Contents")
add_custom_command(TARGET mac_voice_service_plugin_test POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E make_directory "${ZHIYI_VOICE_PLUGIN_APP}/MacOS" "${ZHIYI_VOICE_PLUGIN_APP}/Helpers"
    COMMAND ${CMAKE_COMMAND} -E copy $<TARGET_FILE:zhiyi-plugin-guard> "${ZHIYI_VOICE_PLUGIN_APP}/Helpers/zhiyi-plugin-guard"
    COMMAND codesign --force -s - --options runtime "${ZHIYI_VOICE_PLUGIN_APP}/Helpers/zhiyi-plugin-guard"
    COMMAND ${CMAKE_COMMAND} -E copy $<TARGET_FILE:mac_voice_service_plugin_test>
            "${ZHIYI_VOICE_PLUGIN_APP}/MacOS/service_plugin_test"
    COMMAND codesign --force -s - --options runtime "${ZHIYI_VOICE_PLUGIN_APP}/MacOS/service_plugin_test"
    VERBATIM)
add_test(NAME mac_voice_service_plugin_test COMMAND "${ZHIYI_VOICE_PLUGIN_APP}/MacOS/service_plugin_test")
set_tests_properties(mac_voice_service_plugin_test PROPERTIES TIMEOUT 200 SKIP_RETURN_CODE 77)

# The bar against the next key: class VoiceOverlay is made up by the test, so these are the sources
# of the library above without the overlay's two.
add_library(mac_voice_service_without_bar STATIC
    ${CMAKE_SOURCE_DIR}/server/src/voice_service.cc
    ${CMAKE_SOURCE_DIR}/server/src/voice_plugin_backend.cc ../voice_builtin_mac.cc
    ../voice_recorder_mac.cc ../voice_hooks_mac.cc ../voice_sample_mac.cc
    ${CMAKE_SOURCE_DIR}/engine/src/voice_files.cc
    fake_detector.cc fake_own_voice.cc fake_recognizers.cc)
target_compile_definitions(mac_voice_service_without_bar PUBLIC ZHIYI_VOICE_REMOTE)
target_include_directories(mac_voice_service_without_bar PUBLIC
    .. ../include ../overlay/include "${CMAKE_SOURCE_DIR}/server/src" "${ZHIYI_VOICE_TEST_SUPPORT}")
target_link_libraries(mac_voice_service_without_bar PUBLIC cxxime-mac-core zhiyi-platform)
target_link_libraries(mac_voice_service_without_bar PRIVATE nlohmann_json)
add_voice_program(mac_voice_service_race_test service_race_test.cc mac_voice_service_without_bar)
add_test(NAME mac_voice_service_race_test COMMAND mac_voice_service_race_test)
set_tests_properties(mac_voice_service_race_test PROPERTIES TIMEOUT 90)

# Over the real recognizer proxy and the fake worker: a load that hangs, exit while recognizing,
# and the limit on replacing a lost worker.
add_voice_program(mac_voice_service_proxy_test service_proxy_test.cc mac_voice_service_under_test)
target_sources(mac_voice_service_proxy_test PRIVATE ../remote_recognizer.cc)
target_compile_definitions(mac_voice_service_proxy_test PRIVATE
    ZHIYI_FAKE_ASR_WORKER="$<TARGET_FILE:mac_voice_fake_asr_worker>")
add_dependencies(mac_voice_service_proxy_test mac_voice_fake_asr_worker)
add_test(NAME mac_voice_service_proxy_test COMMAND mac_voice_service_proxy_test)
set_tests_properties(mac_voice_service_proxy_test PROPERTIES TIMEOUT 200)

# Keys through mac/core's dispatch and a real SessionManager into the hooks (the dictionary bundle
# of the mac_core tests; skipped without it).
add_voice_program(mac_voice_dispatch_test dispatch_voice_test.cc mac_voice_service_under_test)
target_sources(mac_voice_dispatch_test PRIVATE fake_recognizers.cc)
add_test(NAME mac_voice_dispatch_test COMMAND mac_voice_dispatch_test)
set_tests_properties(mac_voice_dispatch_test PROPERTIES
    FIXTURES_REQUIRED mac_core_data
    ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${CMAKE_BINARY_DIR}/mac-core-test-data"
    TIMEOUT 300
    SKIP_RETURN_CODE 77)

# What the microphone source does with the sound, and its thread rules; no device.
set_source_files_properties(audio_convert_test.mm PROPERTIES
    LANGUAGE CXX
    COMPILE_FLAGS "-x objective-c++ -fobjc-arc")
add_voice_program(mac_voice_audio_convert_test audio_convert_test.mm zhiyi-voice-system)
target_include_directories(mac_voice_audio_convert_test PRIVATE ../system)
target_sources(mac_voice_audio_convert_test PRIVATE fake_overlay.cc)
add_test(NAME mac_voice_audio_convert_test COMMAND mac_voice_audio_convert_test)
set_tests_properties(mac_voice_audio_convert_test PROPERTIES TIMEOUT 90)

# Every object of the two libraries links (the overlay's functions made up); nothing is run.
add_voice_program(mac_voice_service_link_check service_link_check.cc zhiyi-voice-system)
target_sources(mac_voice_service_link_check PRIVATE fake_overlay.cc)
target_link_options(mac_voice_service_link_check PRIVATE
    "LINKER:-force_load,$<TARGET_FILE:zhiyi-voice-system>"
    "LINKER:-force_load,$<TARGET_FILE:zhiyi-voice-service>")
add_test(NAME mac_voice_service_link_check COMMAND mac_voice_service_link_check)

# Both real models over recorded clips (clip_regression_test.cc): skipped without them. The models
# and the clips are never in the repository; their folders come from the environment of the ctest
# run or, when given at configure time, from these cache variables.
set(ZHIYI_VOICE_MODEL_DIR "$ENV{ZHIYI_VOICE_MODEL_DIR}" CACHE PATH
    "Folder with sensevoice/ and qwen3/ for the voice clip test (empty: from the environment at run time)")
set(ZHIYI_VOICE_CLIPS_DIR "$ENV{ZHIYI_VOICE_CLIPS_DIR}" CACHE PATH
    "Folder with NN.m4a and expected.md for the voice clip test (empty: from the environment at run time)")
set(zhiyi_voice_clip_env "")
if(ZHIYI_VOICE_MODEL_DIR)
    list(APPEND zhiyi_voice_clip_env "ZHIYI_VOICE_MODEL_DIR=${ZHIYI_VOICE_MODEL_DIR}")
endif()
if(ZHIYI_VOICE_CLIPS_DIR)
    list(APPEND zhiyi_voice_clip_env "ZHIYI_VOICE_CLIPS_DIR=${ZHIYI_VOICE_CLIPS_DIR}")
endif()
add_voice_program(mac_voice_clip_inprocess clip_inprocess.cc zhiyi-voice-recognizers)
set_target_properties(mac_voice_clip_inprocess PROPERTIES BUILD_RPATH "${ZHIYI_LAYA_ORT_RUNTIME_DIR}")
add_voice_program(mac_voice_clip_test clip_regression_test.cc zhiyi-voice-remote)
target_link_libraries(mac_voice_clip_test PRIVATE "-framework AudioToolbox" "-framework CoreFoundation")
set_target_properties(mac_voice_clip_test PROPERTIES BUILD_RPATH "${ZHIYI_LAYA_ORT_RUNTIME_DIR}")
target_compile_definitions(mac_voice_clip_test PRIVATE
    ZHIYI_ASR_WORKER="$<TARGET_FILE:zhiyi-asr-worker>"
    ZHIYI_CLIP_INPROCESS="$<TARGET_FILE:mac_voice_clip_inprocess>")
add_dependencies(mac_voice_clip_test zhiyi-asr-worker mac_voice_clip_inprocess)

# The whole path with the real models: a clip as the microphone, through the voice service, the
# speech detector and the worker. Skipped as the one above.
add_voice_program(mac_voice_service_clip_test service_clip_test.cc zhiyi-voice-service)
target_sources(mac_voice_service_clip_test PRIVATE fake_overlay.cc)
target_link_libraries(mac_voice_service_clip_test PRIVATE "-framework AudioToolbox" "-framework CoreFoundation")
set_target_properties(mac_voice_service_clip_test PROPERTIES BUILD_RPATH "${ZHIYI_LAYA_ORT_RUNTIME_DIR}")
target_compile_definitions(mac_voice_service_clip_test PRIVATE
    ZHIYI_ASR_WORKER="$<TARGET_FILE:zhiyi-asr-worker>")
add_dependencies(mac_voice_service_clip_test zhiyi-asr-worker)
add_test(NAME mac_voice_service_clip_test COMMAND mac_voice_service_clip_test)
set_tests_properties(mac_voice_service_clip_test PROPERTIES TIMEOUT 900 RUN_SERIAL ON SKIP_RETURN_CODE 77
    ENVIRONMENT "${zhiyi_voice_clip_env}")

add_test(NAME mac_voice_clip_test COMMAND mac_voice_clip_test)
set_tests_properties(mac_voice_clip_test PROPERTIES TIMEOUT 1800 RUN_SERIAL ON SKIP_RETURN_CODE 77
    ENVIRONMENT "${zhiyi_voice_clip_env}")

# "Only my own voice" with the real speaker model and two voices of the system's speech synthesis.
# Skipped without the model, as the clip tests.
set(ZHIYI_OWN_VOICE_MODEL_DIR "$ENV{ZHIYI_OWN_VOICE_MODEL_DIR}" CACHE PATH
    "Folder with the speaker model's two files for the own voice test (empty: from the environment at run time)")
set(zhiyi_own_voice_env ${zhiyi_voice_clip_env})
if(ZHIYI_OWN_VOICE_MODEL_DIR)
    list(APPEND zhiyi_own_voice_env "ZHIYI_OWN_VOICE_MODEL_DIR=${ZHIYI_OWN_VOICE_MODEL_DIR}")
endif()
add_voice_program(mac_voice_own_voice_model_test own_voice_model_test.cc zhiyi-voice-remote)
set_target_properties(mac_voice_own_voice_model_test PROPERTIES BUILD_RPATH "${ZHIYI_LAYA_ORT_RUNTIME_DIR}")
target_compile_definitions(mac_voice_own_voice_model_test PRIVATE
    ZHIYI_ASR_WORKER="$<TARGET_FILE:zhiyi-asr-worker>")
add_dependencies(mac_voice_own_voice_model_test zhiyi-asr-worker)
add_test(NAME mac_voice_own_voice_model_test COMMAND mac_voice_own_voice_model_test)
set_tests_properties(mac_voice_own_voice_model_test PROPERTIES TIMEOUT 600 RUN_SERIAL ON SKIP_RETURN_CODE 77
    ENVIRONMENT "${zhiyi_own_voice_env}")
