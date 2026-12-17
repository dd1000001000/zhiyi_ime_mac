# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Makes the dictionary bundle the session test reads (the first run takes about a minute):
#   cmake -DSOURCE_DIR=... -DOUTPUT_DIR=... -DTOPN_BUILDER=... -DSCHEME_TOOL=... -DPYTHON=...
#         -P prepare_test_data.cmake
# The same steps as "Runtime data" in platform/README.md, and themes.json for ConfigStore. The
# bundle is made again whenever an input changed: .complete holds the stamp of the inputs (the list
# of mac/package/dictionary_inputs.sh, which build_app.sh uses for the app's dictionaries, the files
# copied below and this script). A bundle kept from older data would hide engine bugs (letter
# words, the shuangpin tables of a newer compiler).

# The bundle is made in a private folder next to OUTPUT_DIR and renamed into place when it is
# complete, so that a reader (another ctest run on the same build folder, a test that starts late)
# never sees a bundle that is half made, and a second maker never deletes the folder that the first
# one is writing to: the old way (remove OUTPUT_DIR, make the files in it, write .complete last) did
# both when two runs started together, and every test that read the bundle then failed at its next
# open of a dictionary.

set(COPIED_FILES default.json punctuation.json english.words.tsv uv_chars.tsv themes.json)
execute_process(
    COMMAND /bin/bash -c ". \"$1/mac/package/dictionary_inputs.sh\" && zy_dictionary_stamp \"$1\" \"$2\" \"$3\""
            stamp "${SOURCE_DIR}" "${TOPN_BUILDER}" "${SCHEME_TOOL}"
    RESULT_VARIABLE stamp_result
    OUTPUT_VARIABLE input_stamp
    ERROR_VARIABLE stamp_error
    OUTPUT_STRIP_TRAILING_WHITESPACE)
if(NOT stamp_result EQUAL 0 OR input_stamp STREQUAL "")
    message(FATAL_ERROR "the stamp of the dictionary inputs failed (${stamp_result}): ${stamp_error}")
endif()
set(stamp_text "${input_stamp}")
foreach(name ${COPIED_FILES})
    file(SHA256 "${SOURCE_DIR}/data/${name}" copied_hash)
    string(APPEND stamp_text " ${name}=${copied_hash}")
endforeach()
file(SHA256 "${CMAKE_CURRENT_LIST_FILE}" script_hash)
string(APPEND stamp_text " script=${script_hash}")
string(SHA256 STAMP "${stamp_text}")

# The stamp of the bundle at `dir`, or "" when it has none.
function(bundle_stamp dir out)
    set(value "")
    if(EXISTS "${dir}/.complete")
        file(READ "${dir}/.complete" value)
        string(STRIP "${value}" value)
    endif()
    set(${out} "${value}" PARENT_SCOPE)
endfunction()

bundle_stamp("${OUTPUT_DIR}" existing)
if(existing STREQUAL STAMP)
    message(STATUS "dictionary bundle up to date in ${OUTPUT_DIR}")
    return()
endif()
if(NOT existing STREQUAL "")
    message(STATUS "dictionary inputs changed: making the bundle in ${OUTPUT_DIR} again")
endif()
if(NOT PYTHON)
    message(FATAL_ERROR "python3 was not found: it is needed to make the dictionary bundle")
endif()

string(RANDOM LENGTH 10 ALPHABET "abcdefghijklmnopqrstuvwxyz0123456789" suffix)
set(STAGE_DIR "${OUTPUT_DIR}.partial-${suffix}")
file(REMOVE_RECURSE "${STAGE_DIR}")
file(MAKE_DIRECTORY "${STAGE_DIR}")
execute_process(
    COMMAND ${CMAKE_COMMAND} -E env PYTHONDONTWRITEBYTECODE=1
            "${PYTHON}" scripts/prepare_dictionary_bundle.py
            --data-dir data --output-dir "${STAGE_DIR}" --topn-builder "${TOPN_BUILDER}"
            --scheme-tool "${SCHEME_TOOL}"
    WORKING_DIRECTORY "${SOURCE_DIR}"
    RESULT_VARIABLE result
    OUTPUT_VARIABLE output
    ERROR_VARIABLE output)
if(NOT result EQUAL 0)
    file(REMOVE_RECURSE "${STAGE_DIR}")
    message(FATAL_ERROR "prepare_dictionary_bundle.py failed (${result}):\n${output}")
endif()
foreach(name ${COPIED_FILES})
    file(COPY "${SOURCE_DIR}/data/${name}" DESTINATION "${STAGE_DIR}")
endforeach()
file(WRITE "${STAGE_DIR}/.complete" "${STAMP}\n")

# Publish: a rename of the whole folder. When another maker was first, its bundle stays (the files
# are the same ones; a reader may already have them open) and ours is thrown away. A folder that is
# there without this stamp (an interrupted older maker, or a bundle of older inputs) is replaced.
execute_process(COMMAND ${CMAKE_COMMAND} -E rename "${STAGE_DIR}" "${OUTPUT_DIR}"
                RESULT_VARIABLE renamed OUTPUT_QUIET ERROR_QUIET)
bundle_stamp("${OUTPUT_DIR}" published)
if(NOT renamed EQUAL 0 AND NOT published STREQUAL STAMP)
    file(REMOVE_RECURSE "${OUTPUT_DIR}")
    execute_process(COMMAND ${CMAKE_COMMAND} -E rename "${STAGE_DIR}" "${OUTPUT_DIR}"
                    RESULT_VARIABLE renamed OUTPUT_QUIET ERROR_QUIET)
endif()
if(EXISTS "${STAGE_DIR}")
    file(REMOVE_RECURSE "${STAGE_DIR}")
endif()
bundle_stamp("${OUTPUT_DIR}" published)
if(NOT published STREQUAL STAMP)
    message(FATAL_ERROR "could not put the dictionary bundle in place at ${OUTPUT_DIR} (${renamed})")
endif()
message(STATUS "dictionary bundle made in ${OUTPUT_DIR}")
