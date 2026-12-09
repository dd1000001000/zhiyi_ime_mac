# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# cmake -DNM=<nm> -DPROGRAM=<file> -P no_devices_check.cmake
# Fails when the program holds, or asks the system for, anything that could open a microphone, ask
# for its permission or show the voice bar.
execute_process(COMMAND ${NM} ${PROGRAM} OUTPUT_VARIABLE symbols RESULT_VARIABLE status ERROR_QUIET)
if(NOT status EQUAL 0 OR symbols STREQUAL "")
    message(FATAL_ERROR "no symbols read from ${PROGRAM}")
endif()
set(found)
foreach(name make_microphone_source make_system_voice_environment ZYBSystemVoiceDevices
             zy_voice_overlay_enable_window AVAudioEngine AVCaptureDevice)
    if(symbols MATCHES "${name}")
        list(APPEND found ${name})
    endif()
endforeach()
if(found)
    message(FATAL_ERROR "${PROGRAM} refers to: ${found}")
endif()
message(STATUS "no microphone, permission or voice bar code")
