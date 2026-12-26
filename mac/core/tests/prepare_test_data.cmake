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

set(COPIED_FILES default.json punctuation.json english.words.tsv uv_chars.tsv themes.json zhuyin_layouts.json
    words.zh-Hans.tsv words.zh-Hant.tsv mixed_english.tsv ui.en-US.json ui.zh-CN.json ui.zh-TW.json)
# The Traditional data that is made from files of the repository alone (issue #62; session_test's
# Traditional, Zhuyin and 粵拼 cases): pinyin-hant, zhuyin's tones, 粵拼 and the OpenCC tables of the
# 字形. Not the built-in shape tables (Cangjie, Quick, Array): their sources are downloaded
# (mac/release/fetch_inputs.sh --only hant), so the tests of those tables stay with the app's
# checks. Nor Traditional's Wubi, which no test here types.
set(HANT_INPUTS pinyin-hant.dict.db.zip pinyin-hant.regions.tsv zhuyin-tones.bin jyutping.dict.db.zip
    jyutping.schema.json yue_colloquial.txt)
set(OPENCC_TABLES STPhrases.txt STCharacters.txt TSPhrases.txt TSCharacters.txt TWVariants.txt HKVariants.txt)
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
foreach(name ${COPIED_FILES} ${HANT_INPUTS})
    file(SHA256 "${SOURCE_DIR}/data/${name}" copied_hash)
    string(APPEND stamp_text " ${name}=${copied_hash}")
endforeach()
foreach(name ${OPENCC_TABLES})
    file(SHA256 "${SOURCE_DIR}/data/opencc/${name}" copied_hash)
    string(APPEND stamp_text " opencc/${name}=${copied_hash}")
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
# The Traditional data (HANT_INPUTS above), with the same functions as --with-hant, and the
# manifest written again so that it lists them (write_dictionary_manifest takes every file there).
execute_process(
    COMMAND ${CMAKE_COMMAND} -E env PYTHONDONTWRITEBYTECODE=1
            "${PYTHON}" -c [=[
import os, sys
sys.path.insert(0, os.path.join(os.getcwd(), "scripts"))
import prepare_dictionary_bundle as p
data, out, topn = os.path.abspath("data"), sys.argv[1], sys.argv[2]
p.prepare_hant_pinyin_dictionary(data, out, topn)
p.prepare_zhuyin_tones(data, out)
p.prepare_jyutping_dictionary(data, out, topn)
p.write_dictionary_manifest(out)
]=] "${STAGE_DIR}" "${TOPN_BUILDER}"
    WORKING_DIRECTORY "${SOURCE_DIR}"
    RESULT_VARIABLE result
    OUTPUT_VARIABLE output
    ERROR_VARIABLE output)
if(NOT result EQUAL 0)
    file(REMOVE_RECURSE "${STAGE_DIR}")
    message(FATAL_ERROR "the Traditional data of the test bundle failed (${result}):\n${output}")
endif()
foreach(name ${COPIED_FILES})
    file(COPY "${SOURCE_DIR}/data/${name}" DESTINATION "${STAGE_DIR}")
endforeach()
file(MAKE_DIRECTORY "${STAGE_DIR}/opencc")
foreach(name ${OPENCC_TABLES})
    file(COPY "${SOURCE_DIR}/data/opencc/${name}" DESTINATION "${STAGE_DIR}/opencc")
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
