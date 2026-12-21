<!-- Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only. -->

# mac/core/tests/laya_model: the Laya model on macOS

`-DZHIYI_LAYA=ON` builds the Laya model into the engine on macOS. It runs on the CPU through ONNX
Runtime. There is no DirectML and no CoreML execution provider. `ZHIYI_LAYA` stays **OFF** by
default, and with it OFF nothing changes: the engine keeps the no-op `laya_rerank_stub.cc` and an
empty `LAYA_ORT_RUNTIME_FILES`, and no file of this folder is built.

The tests here use the real model. Neither the model nor ONNX Runtime is in the repository: both
come from outside, given by environment or CMake cache variables. A test that needs something it
was not given exits 77, which ctest reports as skipped, and prints why.

## Build and run

```sh
cmake -S . -B build-mac/laya -DCMAKE_OSX_SYSROOT=macosx -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
      -DCMAKE_C_COMPILER=/usr/bin/cc -DCMAKE_CXX_COMPILER=/usr/bin/c++ -DCXXIME_BUILD_TESTS=ON \
      -DZHIYI_LAYA=ON -DLAYA_ORT_DIR=<ONNX Runtime for macOS>
cmake --build build-mac/laya -j8
ZHIYI_LAYA_MODEL_DIR=<folder with laya.feather.onnx> ZHIYI_NGRAM_PATH=<zh.ngram> \
    ctest --test-dir build-mac/laya -R '^laya_model_' --output-on-failure
```

- **`LAYA_ORT_DIR`** is the root of the NuGet package `Microsoft.ML.OnnxRuntime`, or of a release
  archive. Tested with 1.24.4, osx-arm64. It must have `onnxruntime_cxx_api.h` and
  `libonnxruntime.dylib` for the architecture being built; configure stops otherwise. Configure
  copies the dylib to `<build>/onnxruntime/libonnxruntime.dylib`: the tests' rpath points there, and
  packaging takes it from `LAYA_ORT_RUNTIME_FILES`.
- **`ZHIYI_LAYA_MODEL_DIR`** is the folder with `laya.feather.onnx`, `tokenizer.json`,
  `unified_vocab.json` and `next_rows.json`.
- **`ZHIYI_NGRAM_PATH`** is the word n-gram. It is optional: the n-gram parts are skipped without it.
- The model and n-gram variables can be set in the environment of the ctest run, or as CMake cache
  variables at configure time.
- The session and latency tests also need mac/core's dictionary fixture, `mac_core_data`. ctest
  provides it.

## How the engine opens ONNX Runtime

Nothing links `libonnxruntime.dylib`. The engine opens it the first time a model is really there
to load. This is `laya::load_onnx_runtime` in `engine/src/laya/reranker.h`:

1. `dlopen("@rpath/libonnxruntime.dylib", RTLD_NOW | RTLD_LOCAL)`. The executable's rpaths are
   searched, never the current directory. dyld still honours `DYLD_LIBRARY_PATH`, and searches it
   *before* the rpaths, unless the process is restricted (hardened runtime without the
   allow-dyld-environment-variables entitlement, setuid). A folder in `DYLD_LIBRARY_PATH` wins
   over the executable's own rpath; with the hardened runtime (`codesign -o runtime`) it is ignored;
   `DYLD_FALLBACK_LIBRARY_PATH` is never searched for an `@rpath` name. The packaged app has
   the hardened runtime (`mac/package/signing.sh`), so the environment of its process cannot hand
   it another `libonnxruntime.dylib`; the test programs built here have not.
2. `dlsym("OrtGetApiBase")`.
3. `GetApi(ORT_API_VERSION)`, where `ORT_API_VERSION` is 24 for the headers built against.
4. `Ort::InitApi`. The C++ API is compiled with `ORT_API_MANUAL_INIT`.

Each failure gives a reason. Either `LayaRerank` (`missing_model_file`) or the `Reranker`
constructor records it, and the model is then *failed*: every entry point leaves the candidates
as they are, and typing goes on. The library is never closed. This is how the Windows build
delay-loads `onnxruntime.dll`.

In the app this means:

- The executable needs the rpath `@executable_path/../Frameworks`.
- The file must be in `Contents/Frameworks` under exactly the name `libonnxruntime.dylib`. Its
  install name, `@rpath/libonnxruntime.1.24.4.dylib`, does not matter, because nothing links it.

Relative `laya.model_dir` (`"laya"`) and `laya.ngram` (`"ngram/zh.ngram"`) paths resolve under the
resources (`platform/paths.h` `kResources`). That is `<bundle>.app/Contents/Resources/`, or the
executable's folder outside a bundle, or `ZHIYI_RESOURCE_DIR` when it is set. Windows resolves
them under the server executable's folder.

### The arm64 workaround

ONNX Runtime 1.24.4 on arm64 crashes while creating the session: SIGSEGV in
`SQ4BitGemmPackQuantBDataAndBlkSum` (sqnbitgemm_neon), during prepacking. It happens for
`MatMulNBits` with `accuracy_level` 4 (int8 compute) and no zero points; `laya.feather.onnx`
(zhen-feather-1212) has 119 such nodes, as zhen-feather-1206 had. Without the change 1206 still
crashed; that was not tried again with 1212.

On arm64, `cpu_session` reads the model into memory and rewrites each of these attributes to
`accuracy_level` 1 (fp32 compute). This is `laya::matmulnbits_int8_compute_to_fp32`, a one-byte
change to the protobuf varint. The session is then created from memory. Models without such a node
are opened by path, as before.

Other ways around it:

| Alternative | Result |
|---|---|
| `session.disable_prepacking` | no crash, but next words take more than twice as long |
| `mlas.disable_kleidiai` | still crashes |
| other optimization levels | still crash |
| LUT GEMM | still crashes |
| bf16 fastmath | still crashes |

fp32 compute differs from Windows' int8 compute only in rounding. How much that changes the
answers was **not** measured against Windows (see below).

## What changed in the engine

The macOS parts are behind `#ifdef _WIN32` / `#ifndef _WIN32` or in CMake.
Windows compiles some changes too, among them **one shared bug fix** (below), `LAYA_TRACE` asked
through `laya_trace_enabled()` in `laya_rerank.cc`, and a bounds check in `laya/tokenizer.cpp` that
now adds in 64 bits.

- **`engine/CMakeLists.txt`.** With `ZHIYI_LAYA` it compiles the three ONNX Runtime sources and
  links `zhiyi-laya-core`. Those two static libraries link each other, so
  `-no_warn_duplicate_libraries` silences ld's warning about the repetition. Without `ZHIYI_LAYA`
  it is as before.
- **`reranker.cpp`:**
  - opens ONNX Runtime with `load_onnx_runtime`;
  - creates every CPU session with `cpu_session`;
  - builds the cache key from the runtime's version and the CPU's identity. On arm64 the CPU's
    identity is its brand string and features from `sysctl`; on x86_64 it is `cpuid`;
  - has no graphics card provider: it throws with a reason;
  - reads `rl_agent_config.json` by UTF-8 path.
- **`next_words.cpp`:** reads `next_rows.json` with `zhiyi::platform::read_file`, limited to 64 MB.
- **`laya_rerank.cc`:**
  - logs with `zhiyi::platform::debug_log`;
  - checks files with `zhiyi::platform::file_exists`;
  - resolves relative paths against the resources;
  - checks for ONNX Runtime with `load_onnx_runtime` instead of `LoadLibraryExW`.
- **The shared fix, in `laya_rerank.cc`.** When the configuration changed while a model was
  loading, the loader thread returned with `loading` still set, and no model was ever loaded again
  until the process restarted. Now it clears `loading`. Windows has the same bug; this one-line fix
  applies there too. `runtime_test` "real" checks it.

## The tests

| ctest name | What it proves |
|---|---|
| `laya_model_reranker_test` | See [laya_model_reranker_test](#laya_model_reranker_test) below |
| `laya_model_rerank_test` | `LayaRerank` with the shipped *relative* paths under the resources (`ZHIYI_RESOURCE_DIR` set to a folder of symbolic links): the model and the n-gram load; a relative folder the resources lack fails cleanly; a key's choice, next words and an English word. Four threads at once: keys, next words, English, and a configuration with the model off. Every answer equals the one-thread answer, and the model stays loaded |
| `laya_model_runtime_{none,garbage,foreign,null_base,old,counting,real}` | See [laya_model_runtime_*](#laya_model_runtime_) below |
| `laya_model_session_test` | Typing through `SessionManager` with the real dictionaries and model. Seven keystroke word choices: the model's word is first, recommended, and committed by space. In four of them the dictionary alone puts another word first (公式, 水饺, 涨幅, 输血). Four long-pinyin pauses where the dictionary alone puts a wrong sentence first: the sentence the model's decoder wrote reaches the client by notify and refresh, first and recommended. Four more the dictionary already gets right stay first, three of them marked as the model's; the fourth, 保护环境, is the only candidate for the whole input, so nothing marks it. Their pages (and the shuangpin ones below) are fetched once every background pass of their keys is done: another session types a long input whose last key comes under a context no pass has read, and its telling comes after every earlier job (one worker, first due first). Waiting for a telling of the session itself would not do: when an earlier key's pass already wrote the last key's sentences (the dictionary's completion 保护环境 for "baohuh" carries the whole spelling), the last key's page has them at once and has no pass of its own, so whether anything is told depends on timing. The test refreshes after every notification, as the shell does, because the earlier keys' background passes may notify first. In shuangpin two long sentences ending in the keys of "jiao hua" do not come out ending in 换 (huan). Next words after a commit include 不错. After 你吃饭了吗 the next words hold ？ (zhen-feather-1212 offers punctuation marks) and exactly one mark with `laya.next_marks_per_page` 1, none with 0. With the model folder missing, the first five candidates are the dictionary's, none is recommended, and nothing is notified |
| `laya_model_session_no_runtime_test` | The same typing with the real model folder but no rpath, so ONNX Runtime cannot be found. The pages are the dictionary's, and typing and committing go on |
| `laya_model_exit_{waits,hang,change}` | See [laya_model_exit_*](#laya_model_exit_) below: the process ends while the model loads |
| `laya_model_latency_test` | P50 and P95 over 200 runs. Prints the numbers and checks only that every run answered. `RUN_SERIAL` |

### laya_model_reranker_test

- The arm64 patch:
  - on a synthetic protobuf;
  - on the real model, where exactly 119 bytes change, each from 4 to 1.
- The model loads with slots, the composition decoder and the next-word decoder, on the CPU.
- Seven word choices with P > 0.9, for example 今天的 → 天气.
- Four long-pinyin sentences the decoder composes come first by a margin, for example 我觉得 +
  jintiantianqihenhao → 今天天气很好.
- Next words: after 今天天气 the decoder's own list of words has 怎么样 first and 不错 in it; the list
  with the n-gram mixed in is not empty.
- Results are bit-exact across:
  - a reload;
  - five load/unload cycles;
  - a non-ASCII path that goes through a symbolic link.
- One thread against four threads: within 1e-3.
- `LAYA_MODEL_TEST_THREADS_ONLY=1` leaves out the one-thread, non-ASCII and reload parts. The
  ThreadSanitizer runs use it, because each load takes minutes there.
- Two threads on one model, and two models at once: bit-exact. `LAYA_MODEL_TEST_ROUNDS` sets the
  number of rounds (default 20).
- The cache key (arm64): a copy of `tokenizer.json` with a set time (to the nanosecond) and links to
  the other files; the `Reranker` with `cache_dir` makes exactly one folder `laya.cache/<key>/`
  holding `tokenizer.bin`, and `<key>` equals the key computed in the test the way the engine is
  meant to compute it: FNV-1a over `<file name>|<size>|<mtime ns>|` of the model file and of
  `tokenizer.json`, then the loaded runtime's version string, then the CPU identity from `sysctl`
  (the brand string and six `hw.optional.arm.FEAT_*` values). A second load uses the same folder
  and maps the tokenizer from it. The tokenizer's time one nanosecond later gives a second folder
  with that key. (The mirror in the test duplicates the engine's code on purpose: a part dropped
  from the engine's key no longer matches it.)

### laya_model_runtime_*

One executable per case, each built with its own rpath. The stand-in dylibs come from
`fake_onnxruntime.c`. The cases:

| Case | What the rpath finds |
|---|---|
| `none` | no library |
| `garbage` | a text file with the library's name |
| `foreign` | a library without `OrtGetApiBase` |
| `null_base` | a library whose `OrtGetApiBase` gives NULL |
| `old` | a library whose `GetApi(24)` gives NULL |
| `counting` | a library that counts its `OrtGetApiBase` calls (each takes 50 ms) and accepts every API version |
| `real` | the real ONNX Runtime |

In the refused cases (every case except `real`):

- the reason is named, and the same reason comes back when asked again;
- the `Reranker` constructor throws "ONNX Runtime: …";
- in `none` only: a stand-in `libonnxruntime.dylib` in the current directory is not opened, because
  only the rpaths are searched;
- `LayaRerank` reports *failed* at once;
- every entry point leaves the candidates untouched. This holds with a dummy model folder and with
  the real one.

In `counting`: eight threads call `load_onnx_runtime` at once after a barrier; all succeed, and
`OrtGetApiBase` was called once in all (the static mutex: without it the calls overlap and count
8); three more calls leave it at 1 (the `loaded` flag). The stand-in is never used for a model.

With the real runtime:

- the library is not opened while the model is disabled or its folder is missing;
- broken model files fail cleanly;
- a configuration change during a load (the shared fix) still ends with the model loaded.

### laya_model_exit_*

The model loads on a thread of its own, and `exit()` destroys ONNX Runtime's static objects. Before
the fix the loader thread was detached, and a process that ended during a load crashed (SIGSEGV; the
built app's `--selftest` did so more often than not). Outside Windows the loader threads are now kept,
and `cxxime::finish_model_loads_for_exit(limit)` waits for them and starts no new one
(`laya_rerank.h`). The wait has to come **before** `exit()` is called. An `atexit` handler registered
ahead of the load would run too late: ONNX Runtime registers static objects for destruction when it
is opened and many more during the load.

`exit_test.cc` holds a load with a model folder of links whose `rl_agent_config.json` is a FIFO, so
the load is under way for as long as the test wants, and no case lets `exit()` run under a load.

| Case | What is checked |
|---|---|
| `waits` | the wait returns only after the held load; a static object made after the load began is destroyed after it too; a later `preload` of another folder starts no loader |
| `hang` | a load that never ends: the wait gives up after its limit and says so, again when asked again; the process ends with `_exit` |
| `change` | the model folder changes during a load, so that a second loader follows the first: the wait is for the one that runs |

`laya_model_util.h`'s `finish()` calls the same wait, so no test of this folder ends under a load.

One trap, in the test only: on macOS, a FIFO writer that opens and closes before the blocked reader
has run on can lose the end of file, and the reader then waits in `read()` for good (rarely, on a
loaded machine). The test holds the writing end for 300 ms.

### app_exit_check.py (the built app)

```sh
mac/core/tests/laya_model/app_exit_check.py <the app built with the model> <a folder to make>
```

Not a ctest: it needs the built app. It holds the app's load the same way and checks the ways the
process ends (`--selftest` with and without `ZHIYI_HOME`, `--headless-typing`, and `terminate:`
through `--lifecycle-child`): once with the load let go (the process waits for it and ends with
status 0), once never let go (it ends by itself after `ProcessExit.modelLoadLimit`, with status 0
and its whole output). `terminate:` needs a login session. Without `ZHIYI_HOME` the self-test makes
its folder in the user's temporary folder, which `TMPDIR` does not move.

Waits for a load are bounded by `kLoadMs` (10 minutes; `LAYA_MODEL_TEST_LOAD_MS` overrides it),
and waits for the background model by `kBackgroundMs` (2 minutes), in `laya_model_util.h`. A
Release load takes about a second. Under ThreadSanitizer a load takes minutes, so the ctest
`TIMEOUT` is 1800 s.

A load that **fails** ends the wait at once (`wait_for_model`). `stats()` cannot say so (see "Not
proven"), so every test starts `LogWatch` first thing in `main`: it sets `ZHIYI_LOG_STDERR`, points
stderr at a pipe, forwards everything to the real stderr and keeps the lines. The wait stops as
soon as a `[laya] failed to load model from …` or `[laya] disabled: …` line appears after the mark
taken before the load was asked for; the part then returns (the session and latency tests would
otherwise wait `kBackgroundMs` for each answer of a model that is not there). At exit stderr is put
back and the pipe drained.

The mark is synchronised with the pipe: `mark()` writes a marker line to stderr and returns the
position where the reader thread finds it (the marker is not forwarded). The number of lines read so
far would not do: a `disabled:` line of an earlier part that is still in the pipe would then count as
a failure of the next load. `runtime_test` checks this in every case ("the log mark": 100 rounds of a
failure line written just before the mark, looked at 10 ms later, must never count; a line written
after the mark must).

All tests write only under `$TMPDIR`, and remove what they made there when they exit normally:
every `make_temp_dir` folder, and `world_support`'s `root()` in the session and latency tests
(`remove_at_exit`; `LAYA_MODEL_TEST_KEEP=1` keeps them). `runtime_test` and `rerank_test` point
`ZHIYI_HOME` at a temporary folder, because `LayaRerank` keeps the model's cache under the local
data.

ctest runs every test through `run_in_fresh_tmp.sh`, which gives it a new empty `TMPDIR`, fails a
test that passed (or was skipped) but left anything there, names what was left, and then removes the
folder in every case. So a test that is killed, or that leaves its folders, leaves nothing in the
caller's `TMPDIR` either. `LAYA_MODEL_TEST_KEEP=1` turns the check off and keeps the folder (its path
is printed). Running a test binary directly, without ctest, has no such check.

## Latency

`laya_model_latency_test` prints the P50 and P95 times of the model alone (a key with a cold and a
warm context, the decoder's background sentence, next words) and of typing with the model off and on. The
numbers depend on the machine and its load: they are measured and printed, never asserted. The time
until a long pinyin's page covers the background thread's whole pass: the translation again with the
model's lattice scorer, the continuation, and the notification.

## Not proven

- **Windows is neither built nor run.** The changes to what Windows compiles, the loading fix among
  them, are not compiled or tested there.
- **x86_64 is not tested.**
  - The x86_64 code paths (`cpuid` in the cache key; no patch, so models are opened by path) are
    compiled only for that architecture, which these tests have not been built for.
  - Configure picks `runtimes/osx-x64`, but no such build is tested.
  - A universal build (two architectures) is refused at configure time.
- **Parity with Windows was not measured.** On arm64 the 119 `MatMulNBits` run with fp32 compute
  instead of int8. The fixed cases above give the expected answers, but the ≥ 98% agreement with
  Windows on a benchmark set was not measured. The workaround should be dropped once ONNX Runtime
  fixes the crash.
- **ThreadSanitizer cannot see inside ONNX Runtime.** The library is not instrumented, so TSan sees
  only our side of every call: the engine's locks, `LayaRerank`'s state, and the threads that call
  in. A race inside ONNX Runtime would not be reported.
- **`LayaRerank::stats()` keeps the last finished load's `model_ready` / `model_failed` across a
  configuration change.** This quirk is pre-existing and shared with Windows. It was not changed.
  Because of it a wait cannot use `model_failed` to stop early (an earlier part's failure is still
  there), so the waits watch the engine's log instead (below).
- **With `laya.rank` and `laya.compose` on and no model, candidates from the sixth on can differ from those with
  them off.** This comes from how the composer lists candidates, and it is pre-existing.
  `session_test` compares only the first five.
- **The prepacked copy of the model is not used with the shipped model.** `laya.feather.onnx` is a
  unified model (`unified_vocab.json` beside it), and the `Reranker` constructor never serves a
  unified model from the prepacked cache (ONNX Runtime 1.23 / 1.24 crash on the saved graph; see the
  comment there): its weights are packed on the heap. What the cache folder `laya.cache/<key>/` holds
  for it is the tokenizer's compact image, `tokenizer.bin`. The prepacked path (`laya.onnx` +
  `laya.data`) runs only for a non-unified model, and none is tested.
- **The cache key's model file is the engine's default `laya.int8g.onnx`, which is not shipped.** The
  key then takes the standard library's answers for a missing file (size `uintmax_t(-1)`, the
  minimum time), so in practice it changes with `tokenizer.json`, the runtime and the CPU only. That
  is enough for `tokenizer.bin`; it is how the engine already works on Windows, and was not changed.
- **`-no_warn_duplicate_libraries` only silences a linker warning.** Nothing tests it.
- **The app.** `mac/package/build_app.sh` now builds it with the model when `LAYA_ORT_DIR` and
  `ZHIYI_LAYA_MODEL_DIR` are given (rpath, `Contents/Frameworks/libonnxruntime.dylib`, the model and
  n-gram under `Contents/Resources`; see `mac/package/README.md`), and the headless checks load the
  model from the built bundle. How the app ends while the model loads is checked by
  `app_exit_check.py` (above).
- **The end of the process.** A load that never ends is stood in for by one held at the FIFO, which
  is early in the load: that `_exit` (not `exit`) is needed for a load stuck later, inside session
  creation, is not shown by a test. An `exit()` that a system library calls on its own, without
  `terminate:`, is not covered. Of the app's exits, `--register` and the early error exits of
  `--selftest-lifecycle` are not checked with a held load. Nothing of this runs on Windows, where the
  loader is detached as before.
