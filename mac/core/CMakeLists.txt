# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# cxxime-mac-core: what the macOS input method calls around SessionManager (the PROCESS_KEY
# dispatch of the server and the decoding of its answers, process_key_dispatch.h). Portable C++17
# with no Cocoa, so that it builds and tests without the shell. Included by cmake/ZhiyiMacos.cmake.

add_library(cxxime-mac-core STATIC process_key_dispatch.cc list_tools.cc)
target_include_directories(cxxime-mac-core PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(cxxime-mac-core PUBLIC cxxime-session)

# The voice key as an input box reads it (voice_key.h), for a build with voice input only.
if(ZHIYI_VOICE)
    add_library(cxxime-mac-voice-key STATIC voice_key.cc)
    target_include_directories(cxxime-mac-voice-key PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
    target_link_libraries(cxxime-mac-voice-key PUBLIC cxxime-engine cxxime-shared zhiyi-platform)
    target_compile_options(cxxime-mac-voice-key PRIVATE -Wall -Wextra -Werror -Wno-unused-parameter
        -Wno-unused-lambda-capture -Wno-missing-field-initializers)  # as the engine headers need
    if(CXXIME_BUILD_TESTS)
        # Every binding and gesture of the voice key, with a made-up clock.
        add_executable(mac_voice_key_test tests/voice_key_test.cc)
        target_link_libraries(mac_voice_key_test PRIVATE cxxime-mac-voice-key)
        add_test(NAME mac_voice_key_test COMMAND mac_voice_key_test)
        set_tests_properties(mac_voice_key_test PROPERTIES TIMEOUT 60)
    endif()
endif()

if(CXXIME_BUILD_TESTS)
    # The answers of the engine decoded as the Windows server and text service do, on made-up
    # answers (no dictionaries).
    add_executable(mac_core_decode_test tests/dispatch_decode_test.cc)
    target_link_libraries(mac_core_decode_test PRIVATE cxxime-mac-core)
    add_test(NAME mac_core_decode_test COMMAND mac_core_decode_test)

    # The default switch keys of the macOS port (Ctrl+; for the style key, Ctrl+Space not taken),
    # and the fallback of a bad "shortcuts" block. No dictionaries.
    add_executable(mac_core_shortcut_defaults_test tests/shortcut_defaults_test.cc)
    target_link_libraries(mac_core_shortcut_defaults_test PRIVATE cxxime-mac-core)
    target_compile_definitions(mac_core_shortcut_defaults_test PRIVATE
        ZHIYI_DEFAULT_JSON="${CMAKE_SOURCE_DIR}/data/default.json")
    add_test(NAME mac_core_shortcut_defaults_test COMMAND mac_core_shortcut_defaults_test)

    # Issue #95: the three context switches (laya.rank, laya.compose, laya.next_words; laya.enable
    # migrated), what each needs of the model and of the text before the caret, and where the pick goes
    # (laya.promote_position). No dictionaries.
    add_executable(mac_core_laya_switches_test tests/laya_switches_test.cc)
    target_link_libraries(mac_core_laya_switches_test PRIVATE cxxime-mac-core)
    target_compile_definitions(mac_core_laya_switches_test PRIVATE
        ZHIYI_DEFAULT_JSON="${CMAKE_SOURCE_DIR}/data/default.json")
    add_test(NAME mac_core_laya_switches_test COMMAND mac_core_laya_switches_test)

    # What a refused settings change leaves in problems.log: the error's tag, nothing that was in
    # the change. No dictionaries.
    add_executable(mac_core_problem_log_test tests/problem_log_test.cc)
    target_link_libraries(mac_core_problem_log_test PRIVATE cxxime-mac-core)
    target_compile_definitions(mac_core_problem_log_test PRIVATE
        ZHIYI_DEFAULT_JSON="${CMAKE_SOURCE_DIR}/data/default.json"
        ZHIYI_THEMES_JSON="${CMAKE_SOURCE_DIR}/data/themes.json")
    add_test(NAME mac_core_problem_log_test COMMAND mac_core_problem_log_test)
    set_tests_properties(mac_core_problem_log_test PROPERTIES TIMEOUT 60)

    # The aux-code tables, one for each scheme in use, read on the service's own thread. No
    # dictionaries.
    add_executable(mac_core_aux_code_service_test tests/aux_code_service_test.cc)
    target_link_libraries(mac_core_aux_code_service_test PRIVATE cxxime-mac-core)
    add_test(NAME mac_core_aux_code_service_test COMMAND mac_core_aux_code_service_test)
    set_tests_properties(mac_core_aux_code_service_test PROPERTIES TIMEOUT 120)

    # Everything the session libraries need is in the libraries: every object of each is linked
    # into one executable, so that an unresolved symbol stops the build.
    add_executable(mac_core_link_check tests/link_check.cc)
    target_link_libraries(mac_core_link_check PRIVATE cxxime-mac-core)
    target_link_options(mac_core_link_check PRIVATE
        "LINKER:-force_load,$<TARGET_FILE:cxxime-mac-core>"
        "LINKER:-force_load,$<TARGET_FILE:cxxime-session>"
        "LINKER:-force_load,$<TARGET_FILE:cxxime-ipc-protocol>"
        "LINKER:-force_load,$<TARGET_FILE:cxxime-engine>"
        "LINKER:-force_load,$<TARGET_FILE:cxxime-shared>"
        "LINKER:-force_load,$<TARGET_FILE:zhiyi-platform>")
    add_test(NAME mac_core_link_check COMMAND mac_core_link_check)

    # SessionManager and the dispatch code over the real dictionaries: the bundle is made once
    # under the build directory (platform/README.md, "Runtime data"; about a minute).
    find_program(ZHIYI_TEST_PYTHON python3)
    set(ZHIYI_TEST_DATA_DIR "${CMAKE_BINARY_DIR}/mac-core-test-data")
    add_test(NAME mac_core_test_data
        COMMAND ${CMAKE_COMMAND} -DSOURCE_DIR=${CMAKE_SOURCE_DIR} -DOUTPUT_DIR=${ZHIYI_TEST_DATA_DIR}
                -DTOPN_BUILDER=$<TARGET_FILE:topn_builder>
                -DSCHEME_TOOL=$<TARGET_FILE:cxxime-scheme-tool> -DPYTHON=${ZHIYI_TEST_PYTHON}
                -P ${CMAKE_CURRENT_SOURCE_DIR}/tests/prepare_test_data.cmake)
    set_tests_properties(mac_core_test_data PROPERTIES FIXTURES_SETUP mac_core_data TIMEOUT 900)

    add_executable(mac_core_session_test tests/session_test.cc)
    target_link_libraries(mac_core_session_test PRIVATE cxxime-mac-core)
    add_test(NAME mac_core_session_test COMMAND mac_core_session_test)
    set_tests_properties(mac_core_session_test PROPERTIES
        FIXTURES_REQUIRED mac_core_data
        ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
        TIMEOUT 900
        SKIP_RETURN_CODE 77)

    # The Wubi rows of private use characters (no glyph: an empty cell, "gggg") are left out of
    # the answers of Dict::lookup, on the same bundle.
    add_executable(mac_core_wubi_private_use_test tests/wubi_private_use_test.cc)
    target_link_libraries(mac_core_wubi_private_use_test PRIVATE cxxime-mac-core)
    add_test(NAME mac_core_wubi_private_use_test COMMAND mac_core_wubi_private_use_test)
    set_tests_properties(mac_core_wubi_private_use_test PROPERTIES
        FIXTURES_REQUIRED mac_core_data
        ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
        TIMEOUT 900
        SKIP_RETURN_CODE 77)

    # The macOS DictionaryMonitor notices a file that was replaced by another with the same size
    # and the same modification time (its signature has the inode). No dictionaries.
    add_executable(mac_core_dictionary_monitor_test tests/dictionary_monitor_test.cc)
    target_link_libraries(mac_core_dictionary_monitor_test PRIVATE cxxime-mac-core)
    add_test(NAME mac_core_dictionary_monitor_test COMMAND mac_core_dictionary_monitor_test)
    set_tests_properties(mac_core_dictionary_monitor_test PROPERTIES TIMEOUT 120)

    # Dictionaries replaced by a new inode (a clone renamed over the path) while the process has
    # them mapped and keeps typing, and the negative control: shortened in place, the process dies
    # with SIGBUS. On its own copy of the bundle (clonefile), so it joins the same data fixture.
    add_executable(mac_core_dict_replace_test tests/dict_replace_test.cc)
    target_link_libraries(mac_core_dict_replace_test PRIVATE cxxime-mac-core)
    add_test(NAME mac_core_dict_replace_test COMMAND mac_core_dict_replace_test)
    set_tests_properties(mac_core_dict_replace_test PROPERTIES
        FIXTURES_REQUIRED mac_core_data
        ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
        TIMEOUT 900
        SKIP_RETURN_CODE 77)

    # A new generation of the dictionaries put in place while they are being loaded: a set opened
    # once (descriptors) is one generation, never a mix of the old manifest and new files. Made-up
    # files in its own temporary folder: no dictionary bundle, so it needs no fixture.
    add_executable(mac_core_dictionary_manifest_race_test tests/dictionary_manifest_race_test.cc)
    target_link_libraries(mac_core_dictionary_manifest_race_test PRIVATE cxxime-mac-core)
    target_compile_options(mac_core_dictionary_manifest_race_test PRIVATE -Wall -Wextra -Werror)
    add_test(NAME mac_core_dictionary_manifest_race_test COMMAND mac_core_dictionary_manifest_race_test)
    set_tests_properties(mac_core_dictionary_manifest_race_test PROPERTIES TIMEOUT 300)

    # ---- More tests of the core (mac/core/tests/README.md) ----

    # Warnings are errors in these tests. Three kinds are switched off because engine headers have
    # them: an unused lambda capture (candidate_store.h), an unused
    # parameter (translator.h) and a missing field initializer (translation_result.h).
    set(ZHIYI_W2_WARNINGS -Wall -Wextra -Werror -Wno-unused-lambda-capture -Wno-unused-parameter
                          -Wno-missing-field-initializers)

    # ContinuationWorker and NextWordsWorker on their own: no dictionaries, no model.
    add_executable(mac_core_worker_test tests/worker_test.cc)
    target_link_libraries(mac_core_worker_test PRIVATE cxxime-mac-core)
    target_compile_options(mac_core_worker_test PRIVATE ${ZHIYI_W2_WARNINGS})
    add_test(NAME mac_core_worker_test COMMAND mac_core_worker_test)
    set_tests_properties(mac_core_worker_test PROPERTIES TIMEOUT 300)

    # SessionManager's background model paths (the long-pinyin refresh, next words) over the
    # dictionaries, with the test-only model: this executable lists fake_laya_rerank.cc, which
    # defines every LayaRerank member the engine's stub does, so the stub is never linked into it
    # (fake_laya_link_check.cmake proves it with nm and the linker's map).
    add_executable(mac_core_continuation_test tests/continuation_test.cc tests/fake_laya_rerank.cc)
    target_link_libraries(mac_core_continuation_test PRIVATE cxxime-mac-core)
    target_compile_options(mac_core_continuation_test PRIVATE ${ZHIYI_W2_WARNINGS})
    target_link_options(mac_core_continuation_test PRIVATE
        "LINKER:-map,${CMAKE_CURRENT_BINARY_DIR}/mac_core_continuation_test.map")
    add_test(NAME mac_core_continuation_test COMMAND mac_core_continuation_test)
    set_tests_properties(mac_core_continuation_test PROPERTIES
        FIXTURES_REQUIRED mac_core_data
        ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
        TIMEOUT 900
        SKIP_RETURN_CODE 77)

    # One LayaRerank::instance in the executable with the fake, the stub's object not linked in,
    # and the stub's in an executable without it (so that the check can fail).
    if(CMAKE_NM)
        set(ZHIYI_NM "${CMAKE_NM}")
    else()
        find_program(ZHIYI_NM nm)
    endif()
    if(ZHIYI_NM)
        add_test(NAME mac_core_fake_laya_link_check
            COMMAND ${CMAKE_COMMAND} -DNM=${ZHIYI_NM} -DFAKE=$<TARGET_FILE:mac_core_continuation_test>
                    -DPLAIN=$<TARGET_FILE:mac_core_session_test>
                    -DMAP=${CMAKE_CURRENT_BINARY_DIR}/mac_core_continuation_test.map
                    -P ${CMAKE_CURRENT_SOURCE_DIR}/tests/fake_laya_link_check.cmake)
    endif()

    # The engine features of Windows 1.9.1 called directly: plain aux-code tables (#91, every format
    # and encoding), custom phrases a number of days away (#92), the settings of #89 and #93,
    # shuangpin's direct aux codes over a made-up dictionary (#93), and the first page's sentences
    # over the bundle's dictionaries (#89).
    add_executable(mac_core_engine_features_test tests/engine_features_test.cc)
    target_link_libraries(mac_core_engine_features_test PRIVATE cxxime-mac-core iconv)
    target_include_directories(mac_core_engine_features_test PRIVATE ${CMAKE_SOURCE_DIR}/engine/src)
    target_compile_definitions(mac_core_engine_features_test PRIVATE ZHIYI_SOURCE_DATA="${CMAKE_SOURCE_DIR}/data")
    target_compile_options(mac_core_engine_features_test PRIVATE ${ZHIYI_W2_WARNINGS})
    add_test(NAME mac_core_engine_features_test COMMAND mac_core_engine_features_test)
    set_tests_properties(mac_core_engine_features_test PROPERTIES
        FIXTURES_REQUIRED mac_core_data
        ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
        TIMEOUT 900
        SKIP_RETURN_CODE 77)

    # Windows 1.9.3's typing through the dispatch: aux codes inside the input, one character corrected,
    # tab_key "lock", Space without candidates, phrases that end in the gather key.
    add_executable(mac_core_typing_codes_test tests/typing_codes_test.cc)
    target_link_libraries(mac_core_typing_codes_test PRIVATE cxxime-mac-core)
    target_compile_options(mac_core_typing_codes_test PRIVATE ${ZHIYI_W2_WARNINGS})
    add_test(NAME mac_core_typing_codes_test COMMAND mac_core_typing_codes_test)
    set_tests_properties(mac_core_typing_codes_test PROPERTIES
        FIXTURES_REQUIRED mac_core_data
        ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
        TIMEOUT 900
        SKIP_RETURN_CODE 77)

    # Rime import_tables, word lists in other encodings typed after their import, a table with more than
    # 31 code keys, fuzzy pinyin at a second start.
    add_executable(mac_core_imports_test tests/imports_test.cc)
    target_link_libraries(mac_core_imports_test PRIVATE cxxime-mac-core)
    target_compile_options(mac_core_imports_test PRIVATE ${ZHIYI_W2_WARNINGS})
    add_test(NAME mac_core_imports_test COMMAND mac_core_imports_test)
    set_tests_properties(mac_core_imports_test PROPERTIES
        FIXTURES_REQUIRED mac_core_data
        ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
        TIMEOUT 900
        SKIP_RETURN_CODE 77)

    # Four fixes of Windows 1.9.3: zhuyin's tones, a Traditional table's temporary pinyin, default.json
    # changed by hand, the red heart. ZHIYI_TEST_HANT_TABLES_DIR (an app's data folder with the Traditional
    # tables) adds the built-in tables.
    add_executable(mac_core_fixes_193_test tests/fixes_193_test.cc)
    target_link_libraries(mac_core_fixes_193_test PRIVATE cxxime-mac-core)
    target_compile_options(mac_core_fixes_193_test PRIVATE ${ZHIYI_W2_WARNINGS})
    add_test(NAME mac_core_fixes_193_test COMMAND mac_core_fixes_193_test)
    set_tests_properties(mac_core_fixes_193_test PROPERTIES
        FIXTURES_REQUIRED mac_core_data
        ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
        TIMEOUT 900
        SKIP_RETURN_CODE 77)

    # An old settings file with "classic" and other settings no longer read, and jyutping without its n-gram.
    add_executable(mac_core_translators_test tests/translators_test.cc)
    target_link_libraries(mac_core_translators_test PRIVATE cxxime-mac-core)
    target_compile_options(mac_core_translators_test PRIVATE ${ZHIYI_W2_WARNINGS})
    add_test(NAME mac_core_translators_test COMMAND mac_core_translators_test)
    set_tests_properties(mac_core_translators_test PROPERTIES
        FIXTURES_REQUIRED mac_core_data
        ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
        TIMEOUT 900
        SKIP_RETURN_CODE 77)

    # Windows 1.9.4: one word of a sentence is changed, zhuyin by word, every ending commits what is shown,
    # Traditional's own shuangpin scheme, over the dictionaries.
    add_executable(mac_core_word_editing_test tests/word_editing_test.cc)
    target_link_libraries(mac_core_word_editing_test PRIVATE cxxime-mac-core)
    target_compile_options(mac_core_word_editing_test PRIVATE ${ZHIYI_W2_WARNINGS})
    add_test(NAME mac_core_word_editing_test COMMAND mac_core_word_editing_test)
    set_tests_properties(mac_core_word_editing_test PROPERTIES
        FIXTURES_REQUIRED mac_core_data
        ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
        TIMEOUT 900
        SKIP_RETURN_CODE 77)

    # Windows 1.9.6: an input state for each application (app_memory), and the word lists with alternatives in
    # them, from the file to the settings program's requests (word_followers).
    foreach(name app_memory word_followers)
        add_executable(mac_core_${name}_test tests/${name}_test.cc)
        target_link_libraries(mac_core_${name}_test PRIVATE cxxime-mac-core)
        target_compile_options(mac_core_${name}_test PRIVATE ${ZHIYI_W2_WARNINGS})
        add_test(NAME mac_core_${name}_test COMMAND mac_core_${name}_test)
        set_tests_properties(mac_core_${name}_test PROPERTIES
            FIXTURES_REQUIRED mac_core_data
            ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
            TIMEOUT 900
            SKIP_RETURN_CODE 77)
    endforeach()

    # The keys of the second and the third candidate (issue #98), over the dictionaries.
    add_executable(mac_core_select_keys_test tests/select_keys_test.cc)
    target_link_libraries(mac_core_select_keys_test PRIVATE cxxime-mac-core)
    target_compile_options(mac_core_select_keys_test PRIVATE ${ZHIYI_W2_WARNINGS})
    add_test(NAME mac_core_select_keys_test COMMAND mac_core_select_keys_test)
    set_tests_properties(mac_core_select_keys_test PROPERTIES
        FIXTURES_REQUIRED mac_core_data
        ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
        TIMEOUT 900
        SKIP_RETURN_CODE 77)

    # The text before the caret as the models get it: where it is cut, how much of it. No dictionaries.
    add_executable(mac_core_context_steps_test tests/context_steps_test.cc)
    target_link_libraries(mac_core_context_steps_test PRIVATE cxxime-mac-core)
    target_compile_options(mac_core_context_steps_test PRIVATE ${ZHIYI_W2_WARNINGS})
    add_test(NAME mac_core_context_steps_test COMMAND mac_core_context_steps_test)
    set_tests_properties(mac_core_context_steps_test PROPERTIES TIMEOUT 300)

    # The encodings of the files a user brings (word lists, .scel, phrase files). No dictionaries.
    add_executable(mac_core_text_encoding_test tests/text_encoding_test.cc)
    target_link_libraries(mac_core_text_encoding_test PRIVATE cxxime-mac-core)
    target_compile_options(mac_core_text_encoding_test PRIVATE ${ZHIYI_W2_WARNINGS})
    add_test(NAME mac_core_text_encoding_test COMMAND mac_core_text_encoding_test)
    set_tests_properties(mac_core_text_encoding_test PROPERTIES TIMEOUT 300)

    # The lexicon control requests, the word lists and the custom phrases file over a running
    # SessionManager (the encodings of the files, the error codes against control_error_codes.h).
    add_executable(mac_core_lexicon_control_test tests/lexicon_control_test.cc)
    target_link_libraries(mac_core_lexicon_control_test PRIVATE cxxime-mac-core)
    target_compile_options(mac_core_lexicon_control_test PRIVATE ${ZHIYI_W2_WARNINGS})
    target_compile_definitions(mac_core_lexicon_control_test PRIVATE
        ZHIYI_ERROR_CODES_H="${CMAKE_SOURCE_DIR}/ipc/include/cxxime/control_error_codes.h")
    add_test(NAME mac_core_lexicon_control_test COMMAND mac_core_lexicon_control_test)
    set_tests_properties(mac_core_lexicon_control_test PROPERTIES
        FIXTURES_REQUIRED mac_core_data
        ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
        TIMEOUT 900
        SKIP_RETURN_CODE 77)

    # UserBackupService: export, inspect and import over a running SessionManager and the settings
    # writer; the archive as a file that can be wrong; the errors of the files; the codes against
    # control_error_codes.h.
    add_executable(mac_core_user_backup_service_test tests/user_backup_service_test.cc)
    target_link_libraries(mac_core_user_backup_service_test PRIVATE cxxime-mac-core)
    target_compile_options(mac_core_user_backup_service_test PRIVATE ${ZHIYI_W2_WARNINGS})
    target_compile_definitions(mac_core_user_backup_service_test PRIVATE
        ZHIYI_ERROR_CODES_H="${CMAKE_SOURCE_DIR}/ipc/include/cxxime/control_error_codes.h")
    add_test(NAME mac_core_user_backup_service_test COMMAND mac_core_user_backup_service_test)
    set_tests_properties(mac_core_user_backup_service_test PROPERTIES
        FIXTURES_REQUIRED mac_core_data
        ENVIRONMENT "ZHIYI_TEST_DATA_DIR=${ZHIYI_TEST_DATA_DIR}"
        TIMEOUT 1800
        SKIP_RETURN_CODE 77)

    # The offline translator against a fake llama-server (mac/core/tests/translation).
    if(ZHIYI_TRANSLATION AND EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/translation/CMakeLists.txt")
        add_subdirectory(tests/translation)
    endif()

    # 高级模型 and the llama-server process, against a fake one (mac/core/tests/uni_model).
    add_subdirectory(tests/uni_model)
    # Its functions (改错, 混输, 高级选词, 高级联想, 记忆) with a made-up model (mac/core/tests/uni_functions).
    add_subdirectory(tests/uni_functions)

    # The model plugin host and what it accepts, with made-up plugins (mac/core/tests/plugins).
    add_subdirectory(tests/plugins)
    # User skins: management, pictures, loader, the shell's look, zhiyi-skin (mac/core/tests/skins).
    add_subdirectory(tests/skins)
    # Input-scheme packs: the scheme manager's commands of zhiyi-scheme (mac/core/tests/schemes).
    add_subdirectory(tests/schemes)

    # The tests of the portable laya units (mac/core/tests/laya, with a CMakeLists.txt of its own
    # that makes its libraries and tests).
    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/laya/CMakeLists.txt")
        add_subdirectory(tests/laya)
    endif()
endif()
