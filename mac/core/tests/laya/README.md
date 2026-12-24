<!-- Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only. -->

# mac/core/tests/laya: the context model's units without a model

The parts of `engine/src/laya` that need neither ONNX Runtime nor a model, built as the static library `zhiyi-laya-core`
(`cmake/ZhiyiLayaCore.cmake`). The product links it only with `ZHIYI_LAYA`; without it the engine has the empty `LayaRerank`. The
parts that use ONNX Runtime are tested in [laya_model](../laya_model/README.md).

```sh
ctest --test-dir <build> -R '^laya_' -E laya_model --output-on-failure
```

| Source | What it does | Test |
|---|---|---|
| `text_util` | UTF-8 splitting, tail, length, conversion | `laya_text_util_test` |
| `tokenizer` | `tokenizer.json` (BPE and Unigram), the `tokenizer.bin` cache, `encode` | `laya_tokenizer_test` |
| `slots` | typed syllables as the model's units, `unified_vocab.json` | `laya_slots_test` |
| `model_sentences` | the best rows of the per-slot scores | `laya_model_sentences_test` |
| `ngram` | the word n-gram model: file format, scores, next words | `laya_ngram_test` |
| `continuation_cache.h` | the byte-bounded two-generation cache | `laya_continuation_cache_test` |
| the composer with a scorer (engine) | a scorer decides the sentence; short input, slow model, empty model | `laya_continuation_scorer_test` |
| the library | every symbol resolves | `laya_link_check` |

## How the tests work

* Nothing is downloaded and no real model file is read: every test makes its own files. Expected values are worked out by hand
  or against a brute-force search.
* The files are in a temporary folder whose name has Chinese characters, a space, a ü and an apostrophe, so that a path that is
  not handled as UTF-8 fails.
* `tokenizer_test` and `ngram_test` give the readers damaged files: cut at every length, wrong header fields, sums that wrap.
  Both formats are mapped into memory, so each check stands between a bad file and a crash.
* The bound of the tokenizer's piece cache is read from the system's heap statistics, so it is not measured under a sanitizer.

## Known behaviour

* `tokenizer.bin` is not made again when `tokenizer.json` changes. The engine puts it in a cache folder whose name depends on that
  file (`laya_model/README.md`, "Cache folder").
* `attach` checks the last offset of the vocabulary table, not that the table rises. Only a file changed by hand could have a
  falling one.
* `Ngram::open()` must not be called again on an object that already answered `next_words`: it keeps the old word list. The product
  opens an `Ngram` once.
* Equal states at the edge of the n-gram's beam keep their order because of `std::stable_sort`. Do not replace it with `std::sort`.
* Agreement of the token ids with the Hugging Face tokenizer is not tested.
