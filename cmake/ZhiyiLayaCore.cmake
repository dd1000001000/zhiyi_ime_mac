# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# zhiyi-laya-core: the portable units of engine/src/laya that need neither ONNX Runtime nor a
# model, as a static library, tested on their own (mac/core/tests/laya). Linked into the product
# only with ZHIYI_LAYA (cmake/ZhiyiMacos.cmake): then cxxime-engine links it and compiles the three
# sources that use ONNX Runtime itself (reranker.cpp, next_words.cpp, laya_rerank.cc;
# engine/CMakeLists.txt), so each source is compiled once. Without ZHIYI_LAYA the engine has the
# no-op LayaRerank and nothing of the product refers to this library.
#
#   text_util   UTF-8 helpers
#   tokenizer   the Hugging Face tokenizer.json reader (BPE and Unigram) and its mapped image
#   slots       typed syllables as the model's units, and unified_vocab.json
#   model_sentences  the best rows of the continuation head's scores
#   ngram       the mapped word trigram model
#
# Needs the targets cxxime-engine (cxxime::MappedFile), zhiyi-platform and nlohmann_json: include
# this file after the add_subdirectory() calls of those. Including it twice is fine.
if(TARGET zhiyi-laya-core)
    return()
endif()
if(NOT TARGET cxxime-engine OR NOT TARGET zhiyi-platform OR NOT TARGET nlohmann_json)
    message(FATAL_ERROR "ZhiyiLayaCore.cmake: add third_party/nlohmann, platform and engine first")
endif()

get_filename_component(ZHIYI_LAYA_CORE_ROOT "${CMAKE_CURRENT_LIST_DIR}/.." ABSOLUTE)
set(ZHIYI_LAYA_CORE_DIR "${ZHIYI_LAYA_CORE_ROOT}/engine/src/laya")

add_library(zhiyi-laya-core STATIC
    ${ZHIYI_LAYA_CORE_DIR}/text_util.cpp
    ${ZHIYI_LAYA_CORE_DIR}/tokenizer.cpp
    ${ZHIYI_LAYA_CORE_DIR}/slots.cpp
    ${ZHIYI_LAYA_CORE_DIR}/model_sentences.cpp
    ${ZHIYI_LAYA_CORE_DIR}/ngram.cpp
)
# The headers are included as <laya/ngram.h> and, inside engine/src/laya, as "text_util.h".
target_include_directories(zhiyi-laya-core PUBLIC "${ZHIYI_LAYA_CORE_ROOT}/engine/src")
target_link_libraries(zhiyi-laya-core PUBLIC cxxime-engine zhiyi-platform)
target_link_libraries(zhiyi-laya-core PRIVATE nlohmann_json)
# The n-gram scores are sums and products of doubles: no fused multiply-add (the same flag as
# cmake/ZhiyiMacos.cmake sets for everything, repeated here so that the target does not depend on
# the order of the includes).
target_compile_options(zhiyi-laya-core PRIVATE
    $<$<COMPILE_LANGUAGE:C,CXX>:-ffp-contract=off>)
