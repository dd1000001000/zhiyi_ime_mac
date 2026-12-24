# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# zhiyi-bridge: the Objective-C++ implementation of ZhiyiBridge.h (mac/bridge/*.mm) over
# cxxime-mac-core and cxxime-session. Included by cmake/ZhiyiMacos.cmake when it exists.
#
# With ZHIYI_VOICE two more libraries (mac/bridge/voice), neither of which zhiyi-bridge links:
#   zhiyi-bridge-voice         voice input over the voice service, with devices given to it.
#   zhiyi-bridge-voice-system  ZYBSystemVoiceDevices: the microphone, its permission, the voice
#                              bar. Both are in the bundle; a program gets them from it only by
#                              calling ZYBSystemVoiceDevices.
#
# Two targets:
#   zhiyi-bridge         the static library of the *.mm files (links the C++ libraries, so a
#                        C++ executable or test can use it by name).
#   zhiyi-bridge-bundle  ONE static archive, libzhiyi-bridge-bundle.a, with the bridge objects and
#                        every library under it (engine, shared, platform, session, sqlite3 ...),
#                        for the Swift link, which is a plain swiftc call (mac/ime/README.md,
#                        "Build model"): swiftc -I mac/bridge ... libzhiyi-bridge-bundle.a -lc++.
#
# The sources are *.mm files collected here, so adding one needs a re-run of cmake only. The
# project's languages are C and CXX: the files are compiled as CXX with -x objective-c++ (and ARC),
# which keeps /usr/bin/c++ the only compiler; OBJCXX is not enabled, because CMake would look for
# it on PATH.

file(GLOB ZHIYI_BRIDGE_SOURCES CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/*.mm")
if(NOT ZHIYI_BRIDGE_SOURCES)
    message(STATUS "mac/bridge: no *.mm sources yet; zhiyi-bridge is not built")
    return()
endif()

set_source_files_properties(${ZHIYI_BRIDGE_SOURCES} PROPERTIES
    LANGUAGE CXX
    COMPILE_FLAGS "-x objective-c++ -fobjc-arc")

add_library(zhiyi-bridge STATIC ${ZHIYI_BRIDGE_SOURCES})
# ZhiyiBridge.h is public (Swift imports it through module.modulemap in this folder); private
# headers of the bridge are next to the sources.
target_include_directories(zhiyi-bridge PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(zhiyi-bridge PUBLIC cxxime-mac-core cxxime-session cxxime-mcp-service)
# The control server of the input method process (ZYBControl.mm; mac/control). PUBLIC: the private
# header ZYBInternal.h, which the bridge tests include, includes control_server.h.
target_link_libraries(zhiyi-bridge PUBLIC cxxime-control-socket)
target_link_libraries(zhiyi-bridge PRIVATE "-framework Foundation")
target_compile_options(zhiyi-bridge PRIVATE -Wall -Wextra -Wnullability-completeness)
# Whether the engine has the context model (ZYBCore.mm: the log when the settings need the model; zyb::laya_model_built).
if(ZHIYI_LAYA)
    target_compile_definitions(zhiyi-bridge PRIVATE ZYB_LAYA_MODEL_BUILT=1)
else()
    target_compile_definitions(zhiyi-bridge PRIVATE ZYB_LAYA_MODEL_BUILT=0)
endif()

# Voice input (zyb_voice.h). Without ZHIYI_VOICE nothing of mac/voice is built or linked.
set(ZHIYI_BRIDGE_VOICE_ARCHIVES)
set(ZHIYI_BRIDGE_VOICE_DEPENDS)
if(ZHIYI_VOICE)
    target_compile_definitions(zhiyi-bridge PRIVATE ZYB_VOICE_BUILT=1)

    add_library(zhiyi-bridge-voice STATIC voice/voice_feature.cc)
    target_include_directories(zhiyi-bridge-voice PUBLIC
        ${CMAKE_CURRENT_SOURCE_DIR} ${CMAKE_CURRENT_SOURCE_DIR}/voice
        # The headers of the voice service: a program links zhiyi-voice-service itself (or the
        # test's build of the same sources over its fakes).
        $<TARGET_PROPERTY:zhiyi-voice-service,INTERFACE_INCLUDE_DIRECTORIES>
        ${CMAKE_SOURCE_DIR}/server/src)
    target_link_libraries(zhiyi-bridge-voice PUBLIC cxxime-mac-core cxxime-mac-voice-key)
    target_compile_options(zhiyi-bridge-voice PRIVATE -Wall -Wextra -Werror -Wno-unused-parameter
        -Wno-unused-lambda-capture -Wno-missing-field-initializers)

    set_source_files_properties(voice/system_devices.mm PROPERTIES
        LANGUAGE CXX
        COMPILE_FLAGS "-x objective-c++ -fobjc-arc")
    add_library(zhiyi-bridge-voice-system STATIC voice/system_devices.mm)
    target_link_libraries(zhiyi-bridge-voice-system PUBLIC
        zhiyi-bridge zhiyi-bridge-voice zhiyi-voice-system)
    target_compile_options(zhiyi-bridge-voice-system PRIVATE -Wall -Wextra)

    set(ZHIYI_BRIDGE_VOICE_ARCHIVES
        "$<TARGET_FILE:zhiyi-bridge-voice-system>" "$<TARGET_FILE:zhiyi-bridge-voice>"
        "$<TARGET_FILE:cxxime-mac-voice-key>" "$<TARGET_FILE:zhiyi-voice-system>"
        "$<TARGET_FILE:zhiyi-voice-service>" "$<TARGET_FILE:zhiyi-voice-remote>")
    set(ZHIYI_BRIDGE_VOICE_DEPENDS zhiyi-bridge-voice-system zhiyi-bridge-voice
        cxxime-mac-voice-key zhiyi-voice-system zhiyi-voice-service zhiyi-voice-remote)
else()
    target_compile_definitions(zhiyi-bridge PRIVATE ZYB_VOICE_BUILT=0)
endif()

# The merged archive. `libtool -static` takes the archives of the whole link closure; the list is
# taken from the targets at generate time, so a new library under zhiyi-bridge is included by
# itself. System libraries and frameworks are not archives and are not in it: the Swift link line
# names -lc++ and the frameworks (mac/ime/README.md).
set(ZHIYI_BRIDGE_BUNDLE "${CMAKE_BINARY_DIR}/libzhiyi-bridge-bundle.a")
# With ZHIYI_LAYA the engine also links the portable Laya units (zhiyi-laya-core,
# cmake/ZhiyiLayaCore.cmake), so their archive is part of the closure. ONNX Runtime is not: the
# engine opens it with dlopen (mac/core/tests/laya_model/README.md).
set(ZHIYI_BRIDGE_LAYA_ARCHIVES)
set(ZHIYI_BRIDGE_LAYA_DEPENDS)
if(ZHIYI_LAYA)
    set(ZHIYI_BRIDGE_LAYA_ARCHIVES "$<TARGET_FILE:zhiyi-laya-core>")
    set(ZHIYI_BRIDGE_LAYA_DEPENDS zhiyi-laya-core)
endif()
# Everything under the bridge but voice input.
set(ZHIYI_BRIDGE_BASE_ARCHIVES
    "$<TARGET_FILE:zhiyi-bridge>"
    "$<TARGET_FILE:cxxime-mac-core>" "$<TARGET_FILE:cxxime-session>"
    "$<TARGET_FILE:cxxime-mcp-service>" "$<TARGET_FILE:cxxime-settings-model>"
    "$<TARGET_FILE:cxxime-control-socket>"
    "$<TARGET_FILE:cxxime-ipc-protocol>" "$<TARGET_FILE:cxxime-engine>"
    "$<TARGET_FILE:cxxime-shared>" "$<TARGET_FILE:zhiyi-platform>"
    "$<TARGET_FILE:sqlite3>" "$<TARGET_FILE:miniz>" ${ZHIYI_BRIDGE_LAYA_ARCHIVES})
set(ZHIYI_BRIDGE_BASE_DEPENDS zhiyi-bridge cxxime-mac-core cxxime-session cxxime-mcp-service
    cxxime-settings-model cxxime-control-socket
    cxxime-ipc-protocol cxxime-engine cxxime-shared zhiyi-platform ${ZHIYI_BRIDGE_LAYA_DEPENDS})
add_custom_command(
    OUTPUT "${ZHIYI_BRIDGE_BUNDLE}"
    COMMAND ${CMAKE_COMMAND} -E rm -f "${ZHIYI_BRIDGE_BUNDLE}"
    COMMAND xcrun --sdk macosx libtool -static -o "${ZHIYI_BRIDGE_BUNDLE}"
            ${ZHIYI_BRIDGE_BASE_ARCHIVES} ${ZHIYI_BRIDGE_VOICE_ARCHIVES}
    DEPENDS ${ZHIYI_BRIDGE_BASE_DEPENDS} ${ZHIYI_BRIDGE_VOICE_DEPENDS}
    VERBATIM)
add_custom_target(zhiyi-bridge-bundle ALL DEPENDS "${ZHIYI_BRIDGE_BUNDLE}")

# The bridge test (mac/bridge/tests): an Objective-C++ program over zhiyi-bridge and the test
# dictionary bundle of mac/core (the fixture mac_core_data).
if(CXXIME_BUILD_TESTS AND EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/CMakeLists.txt")
    add_subdirectory(tests)
endif()
