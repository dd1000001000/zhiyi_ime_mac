# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Makes the dictionary bundle the session test reads, once (the first run takes about a minute):
#   cmake -DSOURCE_DIR=... -DOUTPUT_DIR=... -DTOPN_BUILDER=... -DSCHEME_TOOL=... -DPYTHON=...
#         -P prepare_test_data.cmake
# The same steps as "Runtime data" in platform/README.md, and themes.json for ConfigStore. Delete
# OUTPUT_DIR to make it again after the data changed (not while a test run uses it).

# The bundle is made in a private folder next to OUTPUT_DIR and renamed into place when it is
# complete, so that a reader (another ctest run on the same build folder, a test that starts late)
# never sees a bundle that is half made, and a second maker never deletes the folder that the first
# one is writing to: the old way (remove OUTPUT_DIR, make the files in it, write .complete last) did
# both when two runs started together, and every test that read the bundle then failed at its next
# open of a dictionary.

if(EXISTS "${OUTPUT_DIR}/.complete")
    message(STATUS "dictionary bundle already in ${OUTPUT_DIR}")
    return()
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
foreach(name default.json punctuation.json english.words.tsv uv_chars.tsv themes.json)
    file(COPY "${SOURCE_DIR}/data/${name}" DESTINATION "${STAGE_DIR}")
endforeach()
file(WRITE "${STAGE_DIR}/.complete" "ok\n")

# Publish: a rename of the whole folder. When another maker was first, its bundle stays (the files
# are the same ones; a reader may already have them open) and ours is thrown away. A folder that is
# there without .complete is what an interrupted older maker left; it is replaced.
execute_process(COMMAND ${CMAKE_COMMAND} -E rename "${STAGE_DIR}" "${OUTPUT_DIR}"
                RESULT_VARIABLE renamed OUTPUT_QUIET ERROR_QUIET)
if(NOT renamed EQUAL 0 AND NOT EXISTS "${OUTPUT_DIR}/.complete")
    file(REMOVE_RECURSE "${OUTPUT_DIR}")
    execute_process(COMMAND ${CMAKE_COMMAND} -E rename "${STAGE_DIR}" "${OUTPUT_DIR}"
                    RESULT_VARIABLE renamed OUTPUT_QUIET ERROR_QUIET)
endif()
if(EXISTS "${STAGE_DIR}")
    file(REMOVE_RECURSE "${STAGE_DIR}")
endif()
if(NOT EXISTS "${OUTPUT_DIR}/.complete")
    message(FATAL_ERROR "could not put the dictionary bundle in place at ${OUTPUT_DIR} (${renamed})")
endif()
message(STATUS "dictionary bundle made in ${OUTPUT_DIR}")
