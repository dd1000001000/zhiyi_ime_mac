# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# The test-only model (fake_laya_rerank.cc) replaces the engine's stub (laya_rerank_stub.cc), it
# does not join it: in the executable that lists the fake there is exactly one definition of
# LayaRerank::instance, it is the fake's, and the stub's object file was never pulled from its
# archive. And, so that the check can fail: an executable without the fake does have the stub's.
#
# Run by ctest (mac/core/CMakeLists.txt, mac_core_fake_laya_link_check):
#   cmake -DNM=<nm> -DFAKE=<exe with the fake> -DPLAIN=<exe without> -DMAP=<linker map of FAKE> -P this
foreach(variable NM FAKE PLAIN MAP)
    if(NOT DEFINED ${variable} OR "${${variable}}" STREQUAL "")
        message(FATAL_ERROR "${variable} is not set")
    endif()
endforeach()

# The symbols an executable defines (external, defined, not demangled so that the text is stable).
function(defined_symbols exe out)
    execute_process(COMMAND "${NM}" -g -U "${exe}" OUTPUT_VARIABLE text RESULT_VARIABLE status ERROR_VARIABLE err)
    if(NOT status EQUAL 0)
        message(FATAL_ERROR "nm failed on ${exe}: ${err}")
    endif()
    set(${out} "${text}" PARENT_SCOPE)
endfunction()

function(count_matches text pattern out)
    string(REGEX MATCHALL "${pattern}" found "${text}")
    list(LENGTH found count)
    set(${out} ${count} PARENT_SCOPE)
endfunction()

# _ZN6cxxime10LayaRerank8instanceEv: the member LayaRerank::instance(), defined (T) once.
set(instance_pattern "[0-9a-f]+ [Tt] __ZN6cxxime10LayaRerank8instanceEv")
set(fake_pattern "[0-9a-f]+ [Tt] __ZN9fake_laya")

defined_symbols("${FAKE}" fake_symbols)
count_matches("${fake_symbols}" "${instance_pattern}" fake_instances)
count_matches("${fake_symbols}" "${fake_pattern}" fake_markers)
if(NOT fake_instances EQUAL 1)
    message(FATAL_ERROR "${FAKE} defines LayaRerank::instance ${fake_instances} times, expected 1")
endif()
if(fake_markers LESS 1)
    message(FATAL_ERROR "${FAKE} has no symbol of the fake (fake_laya::...): the model in it is not the fake")
endif()

# The linker's map: the fake's object is in, the stub's is not.
file(READ "${MAP}" map_text)
string(FIND "${map_text}" "fake_laya_rerank.cc.o" fake_object)
string(FIND "${map_text}" "laya_rerank_stub.cc.o" stub_object)
if(fake_object EQUAL -1)
    message(FATAL_ERROR "the map ${MAP} does not list fake_laya_rerank.cc.o")
endif()
if(NOT stub_object EQUAL -1)
    message(FATAL_ERROR "the map ${MAP} lists laya_rerank_stub.cc.o: the stub was linked beside the fake")
endif()

# The control: without the fake, the one definition is the stub's, and nothing of the fake is there.
defined_symbols("${PLAIN}" plain_symbols)
count_matches("${plain_symbols}" "${instance_pattern}" plain_instances)
count_matches("${plain_symbols}" "${fake_pattern}" plain_markers)
if(NOT plain_instances EQUAL 1)
    message(FATAL_ERROR "${PLAIN} defines LayaRerank::instance ${plain_instances} times, expected 1 (the stub's)")
endif()
if(NOT plain_markers EQUAL 0)
    message(FATAL_ERROR "${PLAIN} has symbols of the fake: the fake must stay out of the other tests")
endif()

message(STATUS "one LayaRerank::instance in each: the fake's in ${FAKE}, the stub's in ${PLAIN}; "
               "laya_rerank_stub.cc.o is not in the map of the fake")
