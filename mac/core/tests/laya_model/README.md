<!-- Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only. -->

# mac/core/tests/laya_model: the context model on macOS

`-DZHIYI_LAYA=ON` builds the context model into the engine. It runs on the CPU through ONNX Runtime; there is no graphics card and
no CoreML path. `ZHIYI_LAYA` is **OFF** by default: the engine then has an empty `LayaRerank`, and nothing of this folder is built.

- [Build and run](#build-and-run)
- [How the engine opens ONNX Runtime](#how-the-engine-opens-onnx-runtime)
- [The arm64 workaround](#the-arm64-workaround)
- [Cache folder](#cache-folder)
- [Ending the process while a model loads](#ending-the-process-while-a-model-loads)
- [The tests](#the-tests), [Not proven, and known behaviour](#not-proven-and-known-behaviour)

## Build and run

```sh
cmake -S . -B build-mac/laya -DCMAKE_OSX_SYSROOT=macosx -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
      -DCMAKE_C_COMPILER=/usr/bin/cc -DCMAKE_CXX_COMPILER=/usr/bin/c++ -DCXXIME_BUILD_TESTS=ON \
      -DZHIYI_LAYA=ON -DLAYA_ORT_DIR=<ONNX Runtime for macOS>
cmake --build build-mac/laya -j8
ZHIYI_LAYA_MODEL_DIR=<folder with laya.feather.onnx> ZHIYI_NGRAM_PATH=<zh.ngram> \
    ctest --test-dir build-mac/laya -R '^laya_model_' --output-on-failure
```

- **`LAYA_ORT_DIR`** is the root of the NuGet package `Microsoft.ML.OnnxRuntime` or of a release archive; 1.24.4 for osx-arm64 is what
  is used. Configure stops without the header or the library for the architecture being built, and refuses a universal build.
- **`ZHIYI_LAYA_MODEL_DIR`** is the folder with `laya.feather.onnx`, `tokenizer.json`, `unified_vocab.json` and `next_rows.json`.
- **`ZHIYI_NGRAM_PATH`** is optional; the n-gram parts are skipped without it.

Neither the model nor ONNX Runtime is in the repository. Where they come from is in
[docs/macos/build.md](../../../../docs/macos/build.md). A test that was not given what it needs exits 77 (skipped) and says why. The two
model variables may be set in the environment or when CMake configures.

## How the engine opens ONNX Runtime

Nothing links `libonnxruntime.dylib`. `laya::load_onnx_runtime` (`engine/src/laya/reranker.h`) opens it the first time a model is
really there to load: `dlopen("@rpath/libonnxruntime.dylib")`, then `OrtGetApiBase`, then the API version of the headers. A failure is
recorded with its reason, the model counts as failed, and typing goes on without it. The library is never closed.

For the app this means:

- the executable has the rpath `@executable_path/../Frameworks`, and the file is `Contents/Frameworks/libonnxruntime.dylib`, under
  exactly that name;
- the hardened runtime matters: without it a folder in `DYLD_LIBRARY_PATH` would win over the rpath. The packaged app has it
  (`mac/package/signing.sh`); the test programs here do not.

Relative paths in `laya.model_dir` and `laya.ngram` start at the app's `Contents/Resources`, at the executable's folder outside a
bundle, or at `ZHIYI_RESOURCE_DIR` when it is set.

## The arm64 workaround

ONNX Runtime 1.24.4 on arm64 crashes while it creates the session, in the prepacking of `MatMulNBits` with `accuracy_level` 4 and no
zero points. The shipped model (zhen-feather-1225) has 119 such nodes. On arm64 the engine therefore reads the model into memory, sets
these attributes to `accuracy_level` 1, and creates the session from memory (`laya::matmulnbits_int8_compute_to_fp32`). Windows computes
these nodes in int8 and the Mac in fp32, so results can differ in rounding.

`session.disable_prepacking` also avoids the crash but makes next words more than twice as slow. Other optimization levels,
`mlas.disable_kleidiai`, LUT GEMM and bf16 still crash. With a new ONNX Runtime, try whether the workaround can go.

## Cache folder

The engine keeps the tokenizer's compact form in `<user data>/local/laya-cache/<key>/tokenizer.bin`. The key is made from the size and
time of `tokenizer.json`, the runtime's version and the CPU. The packed copy of the model that the code can also cache is not used with
the shipped kind of model.

## Ending the process while a model loads

A model loads on a thread of its own, and `exit()` destroys ONNX Runtime's static objects: a load under way then crashes. So
`cxxime::finish_model_loads_for_exit(limit)` (`laya_rerank.h`) waits for the loads and starts no new one. **It must be called before
`exit()`.** An `atexit` handler would run too late, because ONNX Runtime registers more static objects while it loads. When the limit
passes, end the process with `_exit`. The app's side is in [mac/ime/App/README.md](../../../ime/App/README.md), "How the process ends".

`app_exit_check.py` checks a built app. It is not a ctest:

```sh
mac/core/tests/laya_model/app_exit_check.py <the app built with the model> <a folder to make>
```

It holds the load by giving the app a model folder with a FIFO in place of one file, then ends the app in each of its ways, once with the
load let go and once with it held for good. It needs a login session.

## The tests

| Test | What it holds |
|---|---|
| `laya_model_reranker_test` | the arm64 change on the real model; clear word choices, sentences and next words; the same answers after a reload, from a non-ASCII path, from several threads; the cache folder's key |
| `laya_model_rerank_test` | `LayaRerank` with the shipped relative paths; four threads at once |
| `laya_model_runtime_{none,garbage,foreign,null_base,old,counting,real}` | what happens when ONNX Runtime is missing, damaged, foreign or too old; opened once by eight threads; a configuration change during a load. The stand-ins come from `fake_onnxruntime.c` |
| `laya_model_session_test` | typing through `SessionManager`: the model's word first, a sentence that arrives after a pause, shuangpin, jyutping without its n-gram, next words, a missing model folder |
| `laya_model_session_no_runtime_test` | the same typing when ONNX Runtime cannot be found |
| `laya_model_exit_{waits,hang,change}` | the wait at exit: a held load, one that never ends, a second load after the first |
| `laya_model_latency_test` | prints P50 and P95 times; it asserts none of them |

A new model may change the expected words. They are in `reranker_test.cc` and `session_test.cc`.

Traps:

- **Time limits.** A load takes about a second in a Release build and minutes under ThreadSanitizer. `LAYA_MODEL_TEST_LOAD_MS` changes the
  limit, `LAYA_MODEL_TEST_THREADS_ONLY=1` leaves out the parts that load again, and `LAYA_MODEL_TEST_ROUNDS` sets the rounds of the thread
  test.
- **Failed loads** are noticed in the engine's log, because `LayaRerank::stats()` keeps an earlier load's result. So each test starts
  `LogWatch` first thing in `main`.
- **Leftovers.** ctest runs each test through `run_in_fresh_tmp.sh`, which fails a test that leaves files in `TMPDIR`.
  `LAYA_MODEL_TEST_KEEP=1` keeps them.
- **FIFO.** A writer that opens and closes before the blocked reader runs on can lose the end of file on macOS. The test holds the
  writing end for 300 ms.

## Not proven, and known behaviour

Known:

- With `laya.rank` and `laya.compose` on and no model, candidates from the sixth on can differ from those with both off. This comes from how
  the composer lists candidates.
- ThreadSanitizer does not see inside ONNX Runtime, only the engine's side of each call.
- `LayaRerank::stats()` keeps `model_failed` of the last finished load across a configuration change. A test that waits for a load to fail
  must watch the log lines instead (`LogWatch`).

Not proven:

- x86_64: its code paths are compiled only for that architecture and have not been built.
- How often the Mac's answers equal those of Windows on a large set of sentences.
- A load stuck late, inside the creation of the session; the held load is an early one.
- An `exit()` that a system library calls by itself.
