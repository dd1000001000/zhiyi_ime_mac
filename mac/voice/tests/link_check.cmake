# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# The input method's voice library has none of the real recognition, the worker's has it (so that
# the check can fail). -DNM= -DREMOTE=<the library> -DREAL=<the library>
foreach(library REMOTE REAL)
    execute_process(COMMAND ${NM} -C ${${library}} OUTPUT_VARIABLE symbols_${library} RESULT_VARIABLE failed
                    ERROR_QUIET)
    if(failed)
        message(FATAL_ERROR "cannot read ${${library}}")
    endif()
endforeach()
# Only qwen_asr.cc defines these.
foreach(mark "qwen_log_mel" "QwenRecognizer::Impl::run_encoder" "QwenRecognizer::Impl::decode")
    if(symbols_REMOTE MATCHES "${mark}")
        message(FATAL_ERROR "${REMOTE} holds ${mark}: the input method would link the recognizer itself")
    endif()
    if(NOT symbols_REAL MATCHES "${mark}")
        message(FATAL_ERROR "${REAL} has no ${mark}: this check no longer proves anything")
    endif()
endforeach()
# Only the proxy starts processes; only the real SenseVoice reads the model's metadata.
if(NOT symbols_REMOTE MATCHES "posix_spawn" OR symbols_REAL MATCHES "posix_spawn")
    message(FATAL_ERROR "the proxy is not where it is expected")
endif()
if(symbols_REMOTE MATCHES "metadata_floats" OR NOT symbols_REAL MATCHES "metadata_floats")
    message(FATAL_ERROR "SenseVoice's own code is not only in ${REAL}")
endif()
