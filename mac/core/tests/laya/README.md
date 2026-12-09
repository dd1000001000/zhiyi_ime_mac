<!-- Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only. -->

# mac/core/tests/laya: the portable laya units

The units of `engine/src/laya` that need neither ONNX Runtime nor a model, built on macOS as the
static library `zhiyi-laya-core` (`cmake/ZhiyiLayaCore.cmake`) and tested here. The library is
linked into the product only with `ZHIYI_LAYA` (`cmake/ZhiyiMacos.cmake`); without it the engine has
the no-op `LayaRerank`. `reranker.cpp`, `next_words.cpp` and `laya_rerank.cc` (ONNX Runtime) are not
in it (their tests: `mac/core/tests/laya_model`). No test
here reads a model or downloads anything: every file is made by the test, in its own temporary
folder whose name has Chinese characters, a space, a ü and an apostrophe, so that a path that is
not handled as UTF-8 bytes fails.

| Source | What it does | Test |
|---|---|---|
| `text_util` | UTF-8 splitting, tail, length, `replace_all`; `utf8_to_wide` / `wide_to_utf8` | `text_util_test` |
| `tokenizer` | `tokenizer.json` (BPE and Unigram) into a sorted image, the `tokenizer.bin` cache, `encode` | `tokenizer_test` |
| `slots` | typed syllables as the model's units (`slot_units`, erhua), `UnifiedVocab` (`unified_vocab.json`) | `slots_test` |
| `model_sentences` | the best rows of the continuation head's per-slot scores | `model_sentences_test` |
| `ngram` | the mapped word trigram model: file format, scores, next words | `ngram_test` |
| `continuation_cache.h` | the byte-bounded two-generation cache (header only) | `continuation_cache_test` |
| (engine) `SpanScorer` in the composer, `sequential_compose`, the pinyin translator | a scorer decides the sentence, short input, slow model, empty model | `continuation_scorer_test` |
| (the library) | every object linked in with `-force_load`: an unresolved symbol stops the build | `laya_link_check` |

Registered by `mac/core/CMakeLists.txt` (`add_subdirectory(tests/laya)`); the library comes from
`cmake/ZhiyiMacos.cmake`, and `CMakeLists.txt` here includes `cmake/ZhiyiLayaCore.cmake` itself when
nobody did (it can be included twice). Run (the tests are `laya_*` in ctest):

```sh
ctest --test-dir build-mac/release -R '^laya_' --output-on-failure
```

The tests write only under `$TMPDIR`. The two slowest are `tokenizer_test` (a 1 MB image, a reader
thread, 64000 pieces from four threads, 2 x 200000 pieces for the piece-cache bound) and
`continuation_scorer_test` (about 2 s: its scorers sleep to stand for a slow model).

## What was changed in `engine/src/laya`

What does not build or run on macOS, only inside `#ifdef _WIN32` / `#ifndef _WIN32`, and **one
bug fix in shared code** (below):

- `text_util.cpp`: `utf8_to_wide` / `wide_to_utf8` are the ones of `platform/unicode.h` (wchar_t is
  UTF-32 there). `windows.h` is Windows only.
- `tokenizer.cpp`: `tokenizer.json` is read with `platform::read_file` (a size limit of 256 MB, no
  wide-character path); the cache is written with `platform::write_file_atomically` after
  `platform::create_directories` (a temporary file beside it, `F_FULLFSYNC`, `rename`), where Windows
  opens streams on wide-character paths and calls `MoveFileExW`. `cxxime::MappedFile` already had
  a POSIX branch.
- `slots.cpp`: `unified_vocab.json` is read with `platform::read_file` (a limit of 64 MB).
- `ngram.cpp`: a lambda that captured a structured binding (C++20) captures a copy.
- `model_sentences.*`, `continuation_cache.h` and every header: unchanged.

**The one shared fix (Windows compiles it too):** `BpeTokenizer::attach` checked that the `<mask>`
token lies inside the blob with `h->mask_off + h->mask_len > h->blob_size`, a sum of two `uint32_t`
read from `tokenizer.bin`. It wraps: a header with `mask_off = 0xFFFFFFFC` (or `mask_len =
0xFFFFFFFF`) passes the check, and `mask_token_.assign(blob_ + mask_off, mask_len)` then reads
gigabytes past the mapping. `tokenizer_test` (`cache_header_fields`, "mask offset wraps" / "mask
length wraps") crashed on it with `EXC_BAD_ACCESS` in `memmove` (exit 138) before the fix. The sum is
now taken in 64 bits (`h->mask_off + uint64_t{h->mask_len}`), as the added-token check next to it
already was. One line; a valid image is accepted exactly as before.

**Apart from that line, the Windows build compiles the same code as before** (the changes are inside
`#ifndef _WIN32` branches). The Windows build has not been run with these changes.

## Tests: what each one proves

`slots_test`, `ngram_test`, `continuation_cache_test` and `continuation_scorer_test` take their
expected values from the headers and sources they cover; their dictionaries, models, words and
scorers are made up inside each test.

- Tokenizer: the merge rank decides, not the position; the left merge first on a tie; byte
  fallback and `fuse_unk`; Metaspace; added tokens (longest match, `lstrip`, `rstrip`; an added
  token `""` is skipped, or `encode` never ends: a watchdog ends the test after 30 s; an added token
  of a single byte, `#`, is matched like any other; an added token does not take over the id of a
  vocabulary entry of the same text); Unigram's best path and its
  tie rule; the unknown token is the one the model names (Unigram `unk_id`, BPE `unk_token`, tested
  with an id that is not that of `<unk>`), `<unk>` only when it names none, a Unigram model with
  neither is refused; a file without `<bos>`, `<eos>`, `<mask>` or `<pad>` is refused; the cache is
  written beside the JSON, parents created, atomically (a reader polling the path while 25 builds
  write a 1 MB file never sees a part), no temporary file left; a truncated, foreign or old cache
  is rebuilt, and so is one whose **header fields** are wrong one at a time (a section offset not
  8-byte aligned, past the end of the file, a section longer than the file, the `<mask>` or an
  added token outside the blob, the sums that wrap, a Unigram image without scores or `<unk>`, a
  BPE image marked Unigram), while the values just inside each edge are still accepted; a cache
  that cannot be written leaves the tokenizer in memory; a bin is used without the JSON; a file of
  300 MB is refused without being read; a non-ASCII path; four threads over one tokenizer while its
  piece cache is cleared; **the piece cache bound** (cleared when it holds more than 50000 pieces,
  in `bpe_piece` and in `unigram_piece`), seen in the heap: `malloc_zone_statistics` gives the bytes
  of a cached piece over the first 40000 pieces, then the heap is read every 500 pieces up to
  200000: it never holds more than about 50000 pieces' worth, it is first emptied between 49500 and
  51000 pieces, and about 50000 are held at the end. No hook in the product; it is not measured under a
  sanitizer, whose allocator is not the system's (the test prints that it skipped).
- Slots: `slot_units` (full syllables first, then prefixes; only the initial, or `zh ch sh`, before
  the last syllable; any prefix for the last; backing out of a reading that leads nowhere), erhua
  and its mask (slot 31 has a bit, slot 32 has none, a failed reading leaves 0), letter units,
  reading splits; `UnifiedVocab`: unit and letter rows, characters, the allowed-character masks
  (also from six threads on a fresh object), every setting and its default, files it refuses
  (missing, over 64 MB, not JSON, a missing or mistyped key).
- N-gram: a writer of the `.ngram` format in the test; backoff and scores worked by hand; **random
  models against an enumeration of every split** (2400 scores); only the last line and the last 12
  characters of the context; no word crosses from the context into the text; words of at most 8
  characters; the unknown word with and without `<unk>`; the beam of 8, and equal states at its
  edge kept in the order reached; next words (2-6 Han characters and the edges of the range, order
  and ties, `k`, the sum over 4 states, the 3000 most likely and the bigram and trigram followers
  beyond them, first use from eight threads); files cut at every length, wrong magic, counts and
  tables that do not fit, a model of no word, opening again after a failure.
- Continuation cache: bytes per entry (key and value), the limit reached exactly and passed, two
  generations and no more, a found value moving up (also when that starts a new generation), an
  entry over the limit, a replaced key, `clear`, values the caller still holds, the score type.
- Continuation scorer: a scorer decides the composed sentence; the word weight; words and paths it
  cannot score or prepare; the model's time given back to the deadline (composer, sequential search,
  translator); `sequential_compose` (context-dependent characters, beam width, merged states,
  ambiguous joints, words that do not fit, failures); short input left to the dictionary; an empty
  model falling back to the plain sentences with `discard()`; a few model sentences followed by the
  plain ones; pages made with a scorer neither cached nor served from the cache; a request's scorer
  used for that call only.
- Model sentences: worked rows on a made-up head of its own (three slots, seven characters, the sums
  worked out by hand), the writable edge `-1e3`, slots longer and shorter than the character list,
  ties at the edge of `per_slot` (a newcomer equal to the last kept does not take its place; of
  equal characters already kept, the list is ordered by score and then index, largest first, so the
  earlier character is evicted first: the code's rule, the same on Windows), and 300 random cases
  against a brute-force search.

## Redundant checks

No test can tell these apart from their absence: the beam cut of the context's states in
`Ngram::score()` (`run()` cuts the states it starts from again), the `size < 24` check of
`Ngram::open` (so short a file cannot hold its tables), `slot_units` clearing the erhua mask after a
failed reading (a bit is set only on the way back from a success), the `size < sizeof(Header)` check
of `attach` (a shorter file is refused by the next check) and `i + n <= s.size()` in `utf8_chars`.
The lock of `UnifiedVocab::allowed` and the `call_once` of `Ngram::next_words` are seen only by
ThreadSanitizer. The case for equal states at the beam's edge depends on the standard library: with
another library's `std::sort` in place of `std::stable_sort` the same states may be kept.

## Not covered

- `tokenizer.bin` offsets inside the vocabulary table are not checked one by one: `attach` checks the
  last offset against the blob, not that the table rises. A bin written by this code always does
  (it is written atomically and checked by its magic and header), so only a file changed by hand
  could have a falling offset; that is left as it is (Windows has the same code).
- Real tokenizers, the real `.ngram` and `unified_vocab.json`: none is in the repository and none
  is downloaded. Parity of ids with Hugging Face is not tested (the expected ids are worked out by
  hand from the merge ranks and the scores); `laya_cli --parity` is the check on Windows.
- A `tokenizer.bin` is not invalidated when `tokenizer.json` changes (as on Windows): the cache wins.
- `Ngram::open()` on an object that already answered `next_words` keeps its cached unigram list
  (`unigrams_once_` and `top_unigrams_` are not reset): after a second `open()` of a smaller model
  its word ids can be out of range. The product opens an `Ngram` once, so this is left as it is
  (Windows has it too) and no test re-opens after `next_words`.
- `Ngram` results on arm64 and x86-64 may differ in the last bits (`pow`, `log`); the library is
  built with `-ffp-contract=off` like the rest of the macOS build.
