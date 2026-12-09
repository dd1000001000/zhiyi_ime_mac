# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# The built files in FILES hold neither the name of the environment variable LAYA_TRACE nor the
# "[trace]" mark of its output. Each object file in CONTROL (compiled with the output) holds both,
# so that a check that finds nothing is known to be able to find them.
#
# Run by ctest (CMakeLists.txt here): cmake "-DFILES=a|b" "-DCONTROL=c|d" -P this
foreach(variable FILES CONTROL)
    if(NOT DEFINED ${variable} OR "${${variable}}" STREQUAL "")
        message(FATAL_ERROR "${variable} is not set")
    endif()
    string(REPLACE "|" ";" ${variable} "${${variable}}")
endforeach()

set(needles "LAYA_TRACE" "[trace]")

# The needles found in a file, as bytes (hexadecimal, so that no byte of a binary is special).
function(needles_in file out)
    if(NOT EXISTS "${file}")
        message(FATAL_ERROR "not built: ${file} (build everything before ctest)")
    endif()
    file(READ "${file}" content HEX)
    set(found)
    foreach(needle IN LISTS needles)
        string(HEX "${needle}" hex)
        string(FIND "${content}" "${hex}" at)
        if(NOT at EQUAL -1)
            list(APPEND found "${needle}")
        endif()
    endforeach()
    set(${out} "${found}" PARENT_SCOPE)
endfunction()

foreach(file IN LISTS CONTROL)
    needles_in("${file}" found)
    foreach(needle IN LISTS needles)
        string(FIND "${found}" "${needle}" at)
        if(at EQUAL -1)
            message(FATAL_ERROR "the control ${file} lacks \"${needle}\": the check cannot be trusted")
        endif()
    endforeach()
endforeach()

set(bad)
foreach(file IN LISTS FILES)
    needles_in("${file}" found)
    if(NOT found STREQUAL "")
        string(APPEND bad "\n  ${file}: ${found}")
    endif()
endforeach()
if(bad)
    message(FATAL_ERROR "debug output that prints typed text is in the product (guard it with "
                        "laya_trace_enabled(), engine/src/laya_trace.h):${bad}")
endif()

list(LENGTH FILES count)
message(STATUS "no LAYA_TRACE output in ${count} built files")
