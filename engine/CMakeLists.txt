project(cxxime-engine CXX)

add_library(cxxime-engine STATIC
    src/composition_state.cc
    src/word_gap.cc
    src/commit_learning.cc
    src/composition_presentation.cc
    src/context.cc
    src/pinyin_segment_paths.cc
    src/pinyin_segmentor.cc
    src/pinyin_resource.cc
    src/pinyin_scheme.cc
    src/pinyin_user_code.cc
    src/dict.cc
    src/dict_user_data.cc
    src/dict_span_query.cc
    src/mapped_file.cc
    src/dict_wubi_query.cc
    src/extension_lexicon.cc
    src/listed_words.cc
    src/import_text.cc
    src/mixed_word_list.cc
    src/word_list_read.cc
    src/word_list_resolve.cc
    src/table_source.cc
    src/table_compiler.cc
    src/table_files.cc
    src/table_word_code.cc
    src/table_words.cc
    src/user_data_file.cc
    src/profile_stats.cc  # issue #78
    src/memory_finder.cc  # 记忆 of 高级模型
    src/memory_rules.cc
    src/memory_words.cc
    src/disabled_system_lexicon.cc
    src/user_lexicon.cc
    src/user_lexicon_state.cc
    src/user_lexicon_query.cc
    src/user_data_merge.cc
    src/candidate_preference.cc
    src/manual_candidate_order.cc
    src/wubi_prefix_index.cc
    src/spellings_index.cc
    src/fuzzy_pinyin.cc
    src/typo_suppressions.cc
    src/syllabifier.cc
    src/reading_match.cc
    src/pinyin_composer.cc
    src/pinyin_path_filter.cc
    src/composition_aux.cc
    src/slot_aux.cc
    src/direct_aux.cc
    src/pinyin_partial_candidates.cc
    src/pinyin_translator.cc
    src/page_key.cc
    src/pinyin_processor.cc
    src/wubi_translator.cc
    src/wubi_processor.cc
    src/wubi_edit.cc
    src/wubi_input_policy.cc
    src/table_keys.cc
    src/table_reverse.cc
    src/config.cc
    src/input_methods.cc
    # 混输 (mixed_input.h)
    src/mixed_keys.cc
    src/mixed_align.cc
    src/mixed_fuzzy.cc
    src/told_words.cc
    src/word_counts.cc
    src/mixed_input.cc
    src/expanded_panel.cc  # issue #69
    src/key_segments.cc
    src/engine_mixed.cc
    src/word_editing.cc
    src/config_skin.cc
    src/glossary.cc
    src/candidate_placement.cc
    src/method_traits.cc
    src/table_choice.cc
    src/zhuyin_layout.cc  # issue #62 Z1 (data line)
    src/zhuyin_input.cc
    src/zhuyin_processor.cc
    src/yue_colloquial.cc  # issue #62 J2
    src/custom_phrases.cc
    src/phrase_template.cc
    src/word_followers.cc
    src/script_convert.cc
    src/hant_forms.cc
    src/aux_code.cc
    src/scheme_package.cc
    src/scheme_chars.cc
    src/aux_table_import.cc  # issue #91: plain aux-code tables as scheme packs
    src/shuangpin_compiler.cc
    src/shuangpin_pack.cc
    src/plugin_rank.cc
    src/word_scores.cc
    src/text_correction.cc  # 改错 of 高级模型
    src/engine_choice.cc
    src/plugin_sentences.cc
    src/model_provider.cc
    src/context_budget.cc
    src/steady_text.cc
    src/u_mode.cc
    src/uv_mode_processor.cc
    src/v_mode.cc
    src/engine.cc
    src/engine_diagnostics.cc
    src/candidate_tiers.cc
    src/later_pages.cc
    src/engine_runtime.cc
    src/ascii_composer.cc
    src/short_code_cache.cc
    src/output_composer.cc
    src/punctuation.cc
    src/auto_pair.cc
    src/symbol_processor.cc
    src/symbol_table.cc
)

target_include_directories(cxxime-engine PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}/include
)

target_link_libraries(cxxime-engine PUBLIC
    cxxime-shared
    nlohmann_json
)

# ---- Laya context reranking (ONNX Runtime, CPU) ----
# libonnxruntime.dylib is opened with dlopen when a model is loaded, so executables that link the
# engine but never load a model (tests, tools) start without it. LayaRerank only calls into ONNX
# Runtime after checking that the model files exist and the library can be loaded.
target_sources(cxxime-engine PRIVATE src/english_lexicon.cc src/english_candidates.cc src/english_learning.cc
    src/english_sentence_lane.cc
    src/experience_log.cc
    # The candidate search (lattice/lattice.h); with the n-gram, which is in zhiyi-laya-core (below), so in every build.
    src/lattice/syllables.cc
    src/lattice/word_index.cc
    src/lattice/keyboard.cc
    src/lattice/spelling_table.cc
    src/lattice/spelling_rules.cc
    src/lattice/zhuyin_spellings.cc
    src/lattice/word_chart.cc
    src/lattice/sentence_search.cc
    src/lattice/readings.cc
    src/lattice/page_order.cc
    src/lattice/lattice.cc
    # ... and the candidate pages made from it.
    src/lattice_source.cc
    src/lattice_page.cc
    src/engine_lattice.cc
    src/engine_lattice_models.cc
    src/engine_lattice_zhuyin.cc)
target_include_directories(cxxime-engine PRIVATE ${CXXIME_GENERATED_INCLUDE_DIR} src)
# Voice input's sources (ZHIYI_VOICE) are built by mac/voice, twice: the proxy for the input
# method, the real recognizers for zhiyi-asr-worker.
target_link_libraries(cxxime-engine PUBLIC zhiyi-platform)
# The LAYA_TRACE output (src/laya_trace.h): development only, off by default.
if(ZHIYI_LAYA_TRACE)
    target_compile_definitions(cxxime-engine PRIVATE ZHIYI_LAYA_TRACE)
endif()
# Offline translation (machine_translation.h) and 高级模型 (uni_model.h): llama-server over HTTP on 127.0.0.1.
# Sockets, posix_spawn and libproc are in libSystem: nothing more to link. ZHIYI_TRANSLATION only decides whether the
# session code uses the translator (cmake/ZhiyiMacos.cmake).
target_sources(cxxime-engine PRIVATE src/machine_translation.cc src/machine_translation_posix.cc
    src/llama_process.cc src/uni_model.cc src/next_words_page.cc src/laya/next_words.cpp)
# The portable units of the Laya engine (cmake/ZhiyiLayaCore.cmake, which links this library back: a cycle of static
# libraries, which CMake repeats on the link line). uni_model.cc uses text_util.h also without ZHIYI_LAYA.
target_link_libraries(cxxime-engine PUBLIC zhiyi-laya-core)
# The cycle puts both archives on the link line twice; Apple's linker searches archives
# until nothing more resolves anyway, and only warns that it ignores the repetition.
target_link_options(cxxime-engine INTERFACE "LINKER:-no_warn_duplicate_libraries")
if(ZHIYI_LAYA)
    # The Laya model on the CPU (cmake/ZhiyiMacos.cmake, mac/core/tests/laya_model/README.md).
    # The portable units come from zhiyi-laya-core (above); the
    # three that use ONNX Runtime are compiled here. Nothing links libonnxruntime.dylib: it is
    # opened with dlopen("@rpath/libonnxruntime.dylib") when a model is loaded
    # (laya/reranker.h load_onnx_runtime), so an executable without it, or without the rpath,
    # runs with LayaRerank not ready.
    target_sources(cxxime-engine PRIVATE
        src/laya_rerank.cc
        src/laya/reranker.cpp
        src/laya/reranker_compose.cpp
        src/laya/decoder_composer.cpp
    )
    target_link_libraries(cxxime-engine PRIVATE zhiyi-onnxruntime-headers)
    set(LAYA_ORT_RUNTIME_FILES "${ZHIYI_LAYA_ORT_DYLIB}" CACHE INTERNAL
        "ONNX Runtime dylib to ship in Contents/Frameworks (opened as @rpath/libonnxruntime.dylib)")
else()
    # Without the model: the no-op LayaRerank, and of next_words.cpp only place_marks, which next_words_page.cc uses.
    set_source_files_properties(src/laya/next_words.cpp PROPERTIES COMPILE_DEFINITIONS ZHIYI_LAYA_MARKS_ONLY)
    target_sources(cxxime-engine PRIVATE src/laya_rerank_stub.cc)
    set(LAYA_ORT_RUNTIME_FILES "" CACHE INTERNAL "ONNX Runtime dylib to ship in Contents/Frameworks (none without ZHIYI_LAYA)")
endif()
