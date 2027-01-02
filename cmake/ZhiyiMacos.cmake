# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# The macOS build, included by the top-level CMakeLists.txt: the portable third-party libraries,
# platform/, shared/, engine/ and the dictionary index builder, plus the two libraries of the
# in-process session code (cxxime-ipc-protocol, cxxime-session below) and the control socket
# (cxxime-control-socket, mac/control).

# Optional features. ZHIYI_LAYA: the Laya model on the CPU through ONNX Runtime (below). ZHIYI_TRANSLATION:
# offline translation of the learning mode (engine/src/machine_translation.cc): the library only
# runs a llama-server program that the application ships as Contents/Helpers/llama-server
# (scripts/llama_server_pos), so it needs nothing from llama.cpp to build. ZHIYI_VOICE: voice
# input's recognizers, their worker process and the voice service (mac/voice); it needs ZHIYI_LAYA
# for ONNX Runtime. mac/bridge then adds voice input to the input method (mac/bridge/voice).
option(ZHIYI_LAYA "Laya context reranking (ONNX Runtime, CPU)" OFF)
option(ZHIYI_TRANSLATION "Offline translation (llama.cpp)" OFF)
option(ZHIYI_VOICE "Voice input" OFF)
if(ZHIYI_VOICE AND NOT ZHIYI_LAYA)
    message(FATAL_ERROR "ZHIYI_VOICE needs ZHIYI_LAYA (ONNX Runtime): configure with "
                        "-DZHIYI_LAYA=ON -DLAYA_ORT_DIR=<root>, or -DZHIYI_VOICE=OFF")
endif()

# ZHIYI_LAYA_TRACE, for development only: compiles the engine's debug output of a translation
# (engine/src/laya_trace.h), which prints the typed pinyin and the candidates to stderr when the
# environment variable LAYA_TRACE is set. OFF, the variable does nothing. The packaging scripts
# configure without tests, so a build folder whose cache still has it ON stops them here.
option(ZHIYI_LAYA_TRACE "Debug output that prints typed text (development only)" OFF)
if(ZHIYI_LAYA_TRACE AND NOT CXXIME_BUILD_TESTS)
    message(FATAL_ERROR "ZHIYI_LAYA_TRACE prints typed text and is for development builds (CXXIME_BUILD_TESTS=ON) "
                        "only: configure with -DZHIYI_LAYA_TRACE=OFF")
endif()

# ---- ZHIYI_LAYA: ONNX Runtime ----
#
# LAYA_ORT_DIR is an ONNX Runtime for macOS outside the repository (nothing of it is tracked):
# the root of the NuGet package Microsoft.ML.OnnxRuntime (runtimes/osx-<arch>/native/
# libonnxruntime.dylib, build/native/include) or of a release archive (lib/libonnxruntime.dylib,
# include). Only its headers are used to compile: zhiyi-onnxruntime-headers, with
# ORT_API_MANUAL_INIT (the engine opens the dylib with dlopen, laya/reranker.h load_onnx_runtime;
# every file that includes onnxruntime_cxx_api.h must agree on it). The dylib is copied to
# ZHIYI_LAYA_ORT_DYLIB, <build>/onnxruntime/libonnxruntime.dylib, for the tests (their rpath) and
# for packaging (LAYA_ORT_RUNTIME_FILES): an executable finds it as @rpath/libonnxruntime.dylib,
# so the app needs the rpath @executable_path/../Frameworks and the file in Contents/Frameworks.
# Without ZHIYI_LAYA none of this exists and the engine has the no-op LayaRerank.
if(ZHIYI_LAYA)
    set(LAYA_ORT_DIR "" CACHE PATH
        "ONNX Runtime for macOS (NuGet package root or release archive root); required with ZHIYI_LAYA")
    if(CMAKE_OSX_ARCHITECTURES)
        set(zhiyi_ort_arch "${CMAKE_OSX_ARCHITECTURES}")
    else()
        set(zhiyi_ort_arch "${CMAKE_SYSTEM_PROCESSOR}")
    endif()
    if(NOT zhiyi_ort_arch MATCHES "^(arm64|x86_64)$")
        message(FATAL_ERROR "ZHIYI_LAYA: one architecture at a time (arm64 or x86_64), not '${zhiyi_ort_arch}'")
    endif()
    if(zhiyi_ort_arch STREQUAL "x86_64")
        set(zhiyi_ort_nuget_arch "x64")
    else()
        set(zhiyi_ort_nuget_arch "arm64")
    endif()
    set(zhiyi_ort_include "")
    foreach(candidate "${LAYA_ORT_DIR}/build/native/include" "${LAYA_ORT_DIR}/include")
        if(LAYA_ORT_DIR AND EXISTS "${candidate}/onnxruntime_cxx_api.h")
            set(zhiyi_ort_include "${candidate}")
            break()
        endif()
    endforeach()
    set(zhiyi_ort_dylib "")
    foreach(candidate "${LAYA_ORT_DIR}/runtimes/osx-${zhiyi_ort_nuget_arch}/native/libonnxruntime.dylib"
                      "${LAYA_ORT_DIR}/lib/libonnxruntime.dylib")
        if(LAYA_ORT_DIR AND EXISTS "${candidate}")
            set(zhiyi_ort_dylib "${candidate}")
            break()
        endif()
    endforeach()
    if(NOT zhiyi_ort_include OR NOT zhiyi_ort_dylib)
        message(FATAL_ERROR "ZHIYI_LAYA: no ONNX Runtime for macOS-${zhiyi_ort_arch} in LAYA_ORT_DIR='${LAYA_ORT_DIR}' "
                            "(onnxruntime_cxx_api.h under build/native/include or include, and "
                            "runtimes/osx-${zhiyi_ort_nuget_arch}/native/libonnxruntime.dylib or "
                            "lib/libonnxruntime.dylib). Configure with -DLAYA_ORT_DIR=<that root>, or -DZHIYI_LAYA=OFF.")
    endif()
    add_library(zhiyi-onnxruntime-headers INTERFACE)
    target_include_directories(zhiyi-onnxruntime-headers SYSTEM INTERFACE "${zhiyi_ort_include}")
    target_compile_definitions(zhiyi-onnxruntime-headers INTERFACE ORT_API_MANUAL_INIT)
    set(ZHIYI_LAYA_ORT_RUNTIME_DIR "${CMAKE_BINARY_DIR}/onnxruntime")
    set(ZHIYI_LAYA_ORT_DYLIB "${ZHIYI_LAYA_ORT_RUNTIME_DIR}/libonnxruntime.dylib")
    # Copied again when the source changes (configure_file is re-run then).
    configure_file("${zhiyi_ort_dylib}" "${ZHIYI_LAYA_ORT_DYLIB}" COPYONLY)
    message(STATUS "ZHIYI_LAYA: ONNX Runtime headers ${zhiyi_ort_include}; dylib copied to ${ZHIYI_LAYA_ORT_DYLIB}")
endif()

if(CXXIME_BUILD_TESTS)
    enable_testing()
endif()

# Apple clang on arm64 fuses a*b+c into one operation by default, which MSVC x64 does not do:
# without this, scores could differ from the Windows version in the last bits and reorder ties.
add_compile_options($<$<COMPILE_LANGUAGE:C,CXX>:-ffp-contract=off>)

add_subdirectory(third_party/sqlite3)
add_subdirectory(third_party/nlohmann)
add_subdirectory(third_party/darts-clone)
add_subdirectory(third_party/miniz)
add_subdirectory(platform)
add_subdirectory(shared)
add_subdirectory(engine)
# The reader of downloaded packages and the fingerprint the consent to run a model plugin covers;
# managing the user's skins (zhiyi-skin) and decoding their pictures (the input method).
target_sources(cxxime-shared PRIVATE
    ${CMAKE_SOURCE_DIR}/shared/src/safe_zip.cc
    ${CMAKE_SOURCE_DIR}/shared/src/plugin_package_digest.cc
    ${CMAKE_SOURCE_DIR}/shared/src/skin_decode_mac.cc
    ${CMAKE_SOURCE_DIR}/shared/src/skin_files_mac.cc
    ${CMAKE_SOURCE_DIR}/shared/src/skin_look.cc
    ${CMAKE_SOURCE_DIR}/shared/src/skin_manage.cc)
add_subdirectory(tools/topn_index)
# zhiyi-scheme: checks and compiles an input-scheme pack (the dictionary bundle needs it).
add_subdirectory(tools/zhiyi_scheme)
# zhiyi-table: the shape-code tables' files for the settings program (preview, import, export),
# shipped in the application's Contents/Helpers.
add_subdirectory(tools/zhiyi_table)
# The aux-code data and built-in aux-code scheme packs, built into <build>/auxcode/.
add_subdirectory(data)

# ---- The session code of the server, linked into the input method process ----
#
# cxxime-ipc-protocol: only the data and codecs of ipc/ (the control protocol framing, and the
# lexicon, backup and word list requests and results). The three *_control.cc files also hold
# the Win32 client classes: those, and the Windows include, are wrapped in #ifdef _WIN32, so that
# only the codecs are built here.
#
# cxxime-session: the session code of server/src (SessionManager and its worker threads,
# config_store, config_write_coordinator, phrase_service, user_backup_service,
# lexicon_control_handler, word_list_service, ipc_response_builder, skin_loader,
# aux_code_service and the model plugin host), without voice_*:
# voice_service.cc is built by mac/voice with ZHIYI_VOICE. The translation entry points
# SessionManager calls are machine_translator.cc with ZHIYI_TRANSLATION, and the no-ops of
# machine_translator_stub.cc without it.
#
# Both are part of the default build: every source below compiles and the libraries link
# against the engine, shared and platform libraries with nothing unresolved (prove it with a
# force-loaded link, see platform/README.md).
add_library(cxxime-ipc-protocol STATIC
    ipc/src/context_wire.cc
    ipc/src/control_protocol.cc
    ipc/src/correction_wire.cc
    ipc/src/lexicon_control.cc
    ipc/src/user_backup_control.cc
    ipc/src/word_list_control.cc
)
target_include_directories(cxxime-ipc-protocol PUBLIC ${CMAKE_SOURCE_DIR}/ipc/include)
target_link_libraries(cxxime-ipc-protocol PUBLIC cxxime-shared)
target_link_libraries(cxxime-ipc-protocol PRIVATE nlohmann_json)

add_library(cxxime-session STATIC
    # SessionManager and its two background threads
    server/src/session_manager.cc
    server/src/continuation_worker.cc
    server/src/next_words_worker.cc
    # settings storage, custom phrases, backups and the other worker threads
    server/src/config_store.cc
    server/src/config_write_coordinator.cc
    server/src/phrase_service.cc
    server/src/user_backup_service.cc
    server/src/candidate_preference_save_worker.cc
    server/src/diagnostic_log_maintenance_worker.cc
    # word lists and the lexicon control handler
    server/src/word_list_service.cc
    server/src/lexicon_control_handler.cc
    # the response structs of a request
    server/src/ipc_response_builder.cc
    # user skins (parsed and checked, not drawn) and the aux-code table
    server/src/skin_loader.cc
    server/src/aux_code_service.cc
    # model plugins: the host, one process per plugin behind zhiyi-plugin-guard (mac/plugin_guard)
    server/src/plugin_host.cc
    server/src/plugin_process_mac.cc
    server/src/plugin_manifest.cc
    server/src/plugin_program_mac.cc
    server/src/plugin_ranking.cc
    server/src/plugin_text.cc
    server/src/plugin_trouble.cc
    server/src/own_model.cc
    # what the settings program asks about model plugins (the consent is asked for here)
    server/src/plugin_admin.cc
    # 高级模型 (engine/include/cxxime/uni_model.h): its queue, 混输, 高级选词 and 高级联想, 改错 and 记忆
    server/src/uni_queue.cc
    server/src/uni_scorer.cc
    server/src/steady_notes.cc
    server/src/next_words_scored.cc
    server/src/mixed_session.cc
    server/src/correction_panel_text.cc
    server/src/ui_table.cc
    server/src/correction_service.cc
    server/src/memory_store.cc
    server/src/memory_worker.cc
    # the lines of 改错's panel: the one part of ui/ carried here (nothing in it paints)
    ui/src/popups/correction_layout.cc
    # the voice sample's file, which a backup carries (the model's half: mac/voice)
    engine/src/own_voice.cc
)
set_source_files_properties(engine/src/own_voice.cc PROPERTIES COMPILE_DEFINITIONS ZHIYI_OWN_VOICE_SAMPLE)
# settings/models_util.h: the parts of the Windows models page that need no window.
target_include_directories(cxxime-session PRIVATE ${CMAKE_SOURCE_DIR}/settings)
# Sources are included as "session_manager.h".
target_include_directories(cxxime-session PUBLIC ${CMAKE_SOURCE_DIR}/server/src)
# <cxxime/popups/correction_layout.h>
target_include_directories(cxxime-session PUBLIC ${CMAKE_SOURCE_DIR}/ui/include)
# cxxime/version.h: the version a model plugin is told.
target_include_directories(cxxime-session PRIVATE ${CXXIME_GENERATED_INCLUDE_DIR})
target_link_libraries(cxxime-session PUBLIC cxxime-engine cxxime-shared cxxime-ipc-protocol
                                            zhiyi-platform nlohmann_json)
# The code signature of a program a plugin is started from (plugin_program_mac.cc).
target_link_libraries(cxxime-session PUBLIC "-framework Security" "-framework CoreFoundation")
# The process between the input method and a model plugin; packaged into Contents/Helpers.
add_subdirectory(mac/plugin_guard)
if(ZHIYI_TRANSLATION)
    target_sources(cxxime-session PRIVATE server/src/machine_translator.cc server/src/plugin_translation.cc)
else()
    target_sources(cxxime-session PRIVATE server/src/machine_translator_stub.cc)
endif()

# The portable units of the Laya engine that need no ONNX Runtime (zhiyi-laya-core: always linked
# into the engine). Its own file; needs the engine, platform and nlohmann targets
# above.
if(EXISTS "${CMAKE_SOURCE_DIR}/cmake/ZhiyiLayaCore.cmake")
    include(cmake/ZhiyiLayaCore.cmake)
elseif(ZHIYI_LAYA)
    message(FATAL_ERROR "ZHIYI_LAYA needs cmake/ZhiyiLayaCore.cmake")
endif()

# The control channel over a Unix domain socket (ControlServer, ControlClient and the request
# calls of ipc/include; sources in ipc/src/*_posix.*). Its own CMakeLists.txt holds its test, so
# that nothing else has to list it. Needs cxxime-ipc-protocol above.
if(EXISTS "${CMAKE_SOURCE_DIR}/mac/control/CMakeLists.txt")
    add_subdirectory(mac/control)
endif()

# zhiyi-skin: user skins from the command line, shipped in the application's Contents/Helpers for
# the settings program (mac/bridge/README.md, "User skins"). After mac/control.
add_subdirectory(tools/zhiyi_skin)

# The macOS side of the session code that is new files, not ports (mac/core: the PROCESS_KEY
# dispatch and the engine response decoding the adapter calls), with its own CMakeLists.txt.
if(EXISTS "${CMAKE_SOURCE_DIR}/mac/core/CMakeLists.txt")
    add_subdirectory(mac/core)
endif()

# Voice input (ZHIYI_VOICE): the input method's proxy and voice service, and zhiyi-asr-worker.
if(ZHIYI_VOICE)
    add_subdirectory(mac/voice)
endif()

# Settings changed by an AI app: McpService (in the input method) and the program zhiyi-mcp.
include(cmake/ZhiyiMcp.cmake)

# The command line front end (zhiyi-cli). After mac/core: its --session mode is built when
# cxxime-mac-core exists.
if(EXISTS "${CMAKE_SOURCE_DIR}/platform/cli/CMakeLists.txt")
    add_subdirectory(platform/cli)
endif()

# The Objective-C++ facade of the input method (mac/bridge): zhiyi-bridge and the merged archive
# zhiyi-bridge-bundle for the Swift link. After mac/core.
if(EXISTS "${CMAKE_SOURCE_DIR}/mac/bridge/CMakeLists.txt")
    add_subdirectory(mac/bridge)
endif()

# The tests of the Laya model itself (ZHIYI_LAYA: ONNX Runtime, the real model, the engine's
# LayaRerank). They skip when the model is not given (ZHIYI_LAYA_MODEL_DIR at configure or run
# time, mac/core/tests/laya_model/README.md). After mac/core: one of them uses its dictionary fixture.
if(ZHIYI_LAYA AND CXXIME_BUILD_TESTS AND EXISTS "${CMAKE_SOURCE_DIR}/mac/core/tests/laya_model/CMakeLists.txt")
    add_subdirectory(mac/core/tests/laya_model)
endif()

# What Windows 1.9.5 brought to the engine: these need the engine and voice libraries, not the session code.
if(CXXIME_BUILD_TESTS AND EXISTS "${CMAKE_SOURCE_DIR}/mac/core/tests/engine_195/CMakeLists.txt")
    add_subdirectory(mac/core/tests/engine_195)
endif()

# And what 1.9.6 brought to it.
if(CXXIME_BUILD_TESTS AND EXISTS "${CMAKE_SOURCE_DIR}/mac/core/tests/engine_196/CMakeLists.txt")
    add_subdirectory(mac/core/tests/engine_196)
endif()

# The debug output that prints typed text (ZHIYI_LAYA_TRACE above) is in none of what the product
# is made of: a ctest that reads the built files. Last, so that every target above is known.
if(CXXIME_BUILD_TESTS AND NOT ZHIYI_LAYA_TRACE
        AND EXISTS "${CMAKE_SOURCE_DIR}/mac/core/tests/no_laya_trace/CMakeLists.txt")
    add_subdirectory(mac/core/tests/no_laya_trace)
endif()
