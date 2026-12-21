# mac/core/tests

Tests of the macOS core: `SessionManager` and the control handlers of `server/src`, run in the
process as the input method runs them, with no Cocoa. Build and run (and the sanitizer builds):
`platform/README.md`, "Runtime data" and "Sanitizer builds of the same tests". Everything a test
writes goes under `$TMPDIR` (and `ZHIYI_HOME` points there); nothing touches `~/Library`.

`session_test` and the other basic tests are described in `platform/README.md` and in
`mac/core/CMakeLists.txt`. This file describes the tests below.

## What is here

`plugins/` holds the tests of the plugin host (ctest names `mac_plugin_...`), run from an app bundle
built for them whose host program and guard are signed with the hardened runtime, as plugins need.
The one with the SDK's examples is skipped unless CMake got `-DZHIYI_PLUGIN_SDK_DIR=<the SDK>`.
`mac_plugin_admin_test` holds what the settings program may ask about plugins and that nothing is on
record or runs without a yes to the input method's own question; the same through the whole process
is `zhiyi_bridge_plugin_test` (`mac/bridge/README.md`).

| test (ctest name `mac_core_...`) | what it holds | needs the dictionary bundle |
|---|---|---|
| `worker_test` | `ContinuationWorker` and `NextWordsWorker` on their own: due times and order, a newer job replacing an older one, which waiting session of the next words is served first (the lowest id; written down), `stop()` from every state (idle, waiting for a delayed job, in the middle of a job, from the job's own callback), destroying a worker that never ran, results after the session ended, cancellation, many start/stop/destroy rounds with threads submitting | no |
| `laya_switches_test` | issue #95: `laya.enable` read as `laya.rank` and `laya.compose` (the new keys win, `laya.next_words` keeps its own key, the old key not written), `laya.promote_position` (1 by default, 2 kept, others 1), what each switch alone needs of the model and of the text before the caret (`laya_needs`, `context_budget.h`; the plugin cases only where plugins can run), and where the pick goes (`place_word_pick`, `put_plugin_pick_first`: second under 2, first when it agrees, for a sentence, or when only it spells the input exactly) | no |
| `continuation_test` (+ `fake_laya_rerank.cc`) | `SessionManager`'s background model paths with a test-only model: the long-pinyin refresh (type, model "finishes", the client is told, `REFRESH_CANDIDATES` gives the model's sentence, space commits it), a newer composition, a session that ended, a client that cannot refresh or be told, a model that is not ready, the switches of issue #95 (rank and compose off ask nothing while typing, next words on their own with both off, next words off), `stop_background_continuation()` while the model runs and start again, destruction, start/stop while sessions type; a refresh after the composition is gone forgets the result (a later refresh of the same composition does not compose the page again from it); and for next words: the words, the candidate revision rising with them, the text before the caret with `\r\n` and `\r` reaching the model as `\n`, the number asked for (page size 0, 1, 5, 10, 20 give 1, 1, 5, 10, 10), no decoder, no capability, off, an empty answer, a session that ended, an earlier place, stop, a source that replaces the model, stress. What it does not hold: the shell's own handling of the notification (the input method, `mac/ime`) | yes |
| `text_encoding_test` | the files a user brings: word lists (UTF-8 with and without BOM, UTF-16 LE and BE with and without BOM, GBK, Sogou `.scel`, Rime) and custom phrase files, with characters outside the BMP (surrogate pairs), a lone surrogate, odd lengths, invalid UTF-8, GB18030 four-byte forms (not decoded: the exact words that come out are checked, see below), truncated and mutated `.scel`, random bytes; what comes out is valid UTF-8 and nothing reads outside the file | no |
| `lexicon_control_test` | `handle_lexicon_control_request` (add, replace, delete, query, save, import of a file, disabled words, candidate order with its version, every refusal and its error code), `WordListService` imports of files in every encoding (the words are then typed), its refusals, the limit of 64 lists a language (the 65th refused at preview and at import, Chinese and English, room made by a removal, and six imports at once with room for one: exactly one kept), My words (preview, add, query, a new reading, remove, and their refusals: nothing new, too many lines, a reading that is not pinyin, of another syllable count or already in My words, a word that is not there), and `phrases.ini` as a user may leave it (UTF-8, BOM, UTF-16 LE, GBK, broken bytes) | yes |
| `user_backup_service_test` | `UserBackupService`: export, inspect and import of every component from one world into another; the archive as a file that can be wrong (see below); import is all or nothing; the errors of the files; an export that runs out of room; the size limits (an entry of exactly 64 MiB and of one byte more, a manifest of 64 KiB and one byte more, entries that unpack to exactly 80 MiB together and one byte more, the writer's limits: an entry of 64 MiB and one byte more, entries of 80 MiB and one byte more together); the counts and the summary an import answers (exact, also for the same backup imported again); the settings of this computer (privacy, diagnostics) kept apart from the portable ones, both ways; a backup without word lists and phrases (what an empty World exports) imported with every component asked for; requests at the same time | yes |
| `engine_features_test` | the engine features of Windows 1.9.1 called directly: plain aux-code tables made into packs (#91: `字=码`, Tab, space, code first, Rime header, CSV columns, UTF-8 / BOM / UTF-16 LE and BE / GBK / Big5 made with iconv, prefix codes, the refusals), `chars.tsv` lines with `=` or a space; custom phrases `#[+N]` / `#[-N]` (#92); the settings of #89 and #93 (defaults, ranges, per method); shuangpin's direct aux codes over a made-up dictionary (#93: odd key count, slots, key cap, the gather key, `;`, lead key `/`); the first page's sentences for a last syllable begun or a long input (#89) | the #89 cases (skipped without it) |
| `problem_log_test` | what a refused settings change leaves in `logs/problems.log`: `ConfigStore` given changes that are not valid JSON (a string that does not end, a missing comma, bytes that are not UTF-8, a number too large), as a patch and as a replacement; each is refused with `EILSEQ`, the line ends at the library's `[json.exception.<kind>.<number>]` tag and holds nothing of the change | no |
| `fake_laya_link_check` | proves with `nm` and the linker's map that the executable with the fake model has one `LayaRerank::instance`, the fake's, and that the engine's stub was not linked beside it; and that an executable without the fake has the stub's (so the check can fail) | no (needs the two executables) |
| `no_laya_trace` (`mac_core_no_laya_trace`) | none of the built product libraries, nor the recognizer process, holds the `LAYA_TRACE` debug output, which prints typed text (`engine/src/laya_trace.h`); object files compiled with the output are read as the control (so the check can fail). Not registered with `-DZHIYI_LAYA_TRACE=ON`, the development option that compiles the output in | no (needs the whole build) |

The tests of the portable laya units (`laya/`) have a `CMakeLists.txt` of their own; `CMakeLists.txt`
here adds that directory only when the file exists.

### The fake model (`fake_laya_rerank.cc`, `fake_laya_rerank.h`)

`engine/src/laya_rerank_stub.cc` defines every member of `LayaRerank` for builds without the
model. `fake_laya_rerank.cc` defines the same members, so an executable that lists it never pulls
the stub's object out of the engine library (a static archive member is taken only for an
undefined symbol). Only `mac_core_continuation_test` lists it; every other test has the stub.
The fake is deterministic: while the continuation runs in the background an unseen syllable path
is "missing", the test decides when `compute_continuation` runs (`set_compute_hook`), and a page
composed with the model's scores has its second candidate first and marked recommended. See
`fake_laya_rerank.h` for the controls.

### The files the backup tests make wrong

`user_backup_service_test.cc` has its own zip writer and reader (stored entries) and its own
manifest, so that each flaw is made alone, in an archive made from the parts of a real export with
a manifest that agrees with them. Flaws, each with `inspect` and `import`, checked to answer
`EILSEQ` and to leave the world as it was: empty, text, zeros, no manifest, another format, version
0, 2, -1, 2^32-1, null, a string, no version, no app version, a very long date or app version (and
one of 129 bytes; 128 is read), no list of files,
a SHA-256, size or component name that is not the file's, a component mask with an unknown bit or
without a part the files have, a file listed twice, not listed or not in the archive, a part of a
component missing, an unknown file, names `../x`, `/x`, `a/../../x`, `./x`, `a//b`, other case,
backslashes, a trailing space, a control character, `C:/x`, `~/x`, an empty name, a name in the
central directory with a NUL inside whose local header names the clean path, a directory
entry, a name twice in the archive, a manifest twice, a CRC that is not the data's, a local header
with another name or CRC 0, an encrypted entry, bzip2, an unknown method, a deflate stream that is
not one, an entry that announces 65 MB or 4 GB, an entry of a path nothing knows or of a retired
path that the manifest does not list, contents that are not valid (lexicon, settings,
word lists, phrases: caught by import, not by inspect). Plus: every prefix of a real export, 300
flipped bits (an ignored byte is allowed, but then the backup must read as the same one),
flipped bytes inside every part's data (always seen), random bytes.

### Sanitizers

Run all of them under AddressSanitizer + UBSan and under ThreadSanitizer (`platform/README.md`),
repeatedly for the ones with threads (`ctest --repeat until-fail:20`). UBSan needs the suppression
file next to this README for a known finding of the vendored miniz (below):

```sh
ASAN_OPTIONS=detect_container_overflow=0 \
UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1:suppressions=mac/core/tests/ubsan.supp \
  ctest --test-dir build-mac/asan -R 'mac_core_(worker|continuation|text_encoding|lexicon_control|user_backup_service)' --output-on-failure
TSAN_OPTIONS=halt_on_error=0 ctest --test-dir build-mac/tsan -R 'mac_core_(worker|continuation|lexicon_control|user_backup_service)' --output-on-failure
```

`continuation_test` under ThreadSanitizer takes a few minutes: it is the stress of start/stop.
`lexicon_control_test` (six word list imports at once) and `user_backup_service_test` (requests
at the same time) have threads too.
Every test of this group has a watchdog (`watchdog.h`): a deadlock ends the process with exit
code 2 and a message, not a ctest timeout.

### Warnings

These tests build with `-Wall -Wextra -Werror` except three kinds that headers of the engine have
(`candidate_store.h`: an unused lambda capture; `translator.h`: an unused parameter;
`translation_result.h`: a missing field initializer). They are switched off here
(`ZHIYI_W2_WARNINGS`), not fixed in the engine.

## Behaviour to know about

* **Fixed: use after free in `ContinuationWorker::run()`** (`server/src/continuation_worker.cc`,
  shared with Windows; the behaviour is the same). The worker waited with
  `wait_until(lock, due->second.due)`: `wait_until` reads the time point again after it wakes, and
  when `stop()` had cleared the map the time point lives in, it read freed memory. Only a sanitizer
  sees it (AddressSanitizer: heap-use-after-free, `worker_test` "stop while waiting for a delayed
  job"). The time point is copied before the wait.
* **Open** (each is a choice or a gap, pinned by a test where it is a behaviour):
  * A BOM-less UTF-16 word list is not recognized when a character has a 0 low byte (U+4E00 一,
    the low surrogate of U+1F600 is DE00; any U+xx00): the heuristic that tells UTF-16 from UTF-8
    and GBK wants zero bytes at one parity of the bytes and none at the other, and such a
    character puts zeros at both. With a BOM it is always right. (`text_encoding_test`)
  * GB18030 four-byte forms are not decoded (the decoder is code page 936, as on Windows, in
    `engine/src/word_list_read.cc`; `platform` has a GB18030 decoder that it does not use). Each
    lead byte followed by a byte that cannot follow it becomes `?`, the digits stay: 好 + U+1F600
    (`BA C3 94 39 FC 36`) is kept as the word `好?9?6` with the line's reading. The other lines
    are read exactly. `text_encoding_test` pins this exact text, so a decoder that reads GB18030
    will fail it on purpose. The reader is engine code, shared with Windows.
  * `NextWordsWorker` serves the lowest session id first, not the oldest request
    (`worker_test` "served by session id" says so; change it with the worker).
  * `read_user_backup_archive` takes a manifest `format_version` of 4294967297 or 1.5 as 1
    (a narrowing conversion of nlohmann's `value<unsigned>`), a backup of nothing, and bytes after
    the end of the archive. `test_what_the_reader_accepts_that_it_need_not` writes them down.
  * An import of settings with values of the wrong type (`"page_size": "many"`) succeeds and
    keeps them in the user's `default.json` (the loader ignores them).
  * Two errno values leave `UserBackupService` that `control_error_codes.h` does not list:
    `EISDIR` (a folder as the backup file or as the export's destination) and `ENOTDIR` (a path
    through a file). The Swift side shows an unknown number as a failure with the number, so
    nothing breaks; the table or the service should say it. The test allows exactly these two.
  * The vendored miniz does pointer arithmetic that overflows (`mz_zip_mem_read_func`, an offset
    far out of range, then a copy of 0 bytes) on archives shorter than its scan buffer. UBSan
    reports it once; `ubsan.supp` names it. No byte is read.
  * The counts an import answers mean different things for different parts (the settings
    window shows them as "imported" and "skipped"): the settings count their top-level sections
    as taken every time; a record of the user data (word, order entry, disabled word) counts as
    taken whenever the backup's record replaces the same one (`engine/src/user_data_merge.cc`;
    "skipped" there is a record that could not be taken); a word list kept already counts as
    skipped; custom phrases there already count nowhere. So importing the same backup twice
    answers 9 taken and 1 skipped for the test's World, not "everything skipped". Pinned in
    `test_round_trip_into_another_world`.
  * Dead branch: `handle_lexicon_control_request` answers `EILSEQ` for an import with an empty
    `source_path`, but the decoder refuses such a request first (the handler answers `false`).

## What is not covered

* A real full disk (`ENOSPC`) and a read-only file system (`EROFS`): the "out of room" tests use
  the file size limit (`RLIMIT_FSIZE` with `SIGXFSZ` ignored), which makes `write()` answer `EFBIG`
  the way a full disk answers `ENOSPC`. The code path (a failed write, the temporary file removed,
  the old file kept) is the same; the errno is not.
* `ENOMEM` from allocating a large read, `EBUSY`, `ETIMEDOUT`, `EADDRINUSE`: not provoked here.
  (`ECANCELED` of a stopped settings writer is: an import with settings to apply answers it.)
* The export's own limits through the service: a World with 64 MiB of user data is not made.
  They are tested on `write_user_backup_archive`, the writer the export calls, with entries of
  those sizes (`test_the_total_size_limits`).
* The limit of 64 word lists a language when a backup's lists are merged
  (`merge_word_lists_backup` skips a list then): not provoked; the import of a file is tested.
* The checks of the vendored miniz itself (`third_party`): they are used, not tested.
* A model with ONNX: the fake stands for it. The real laya units are in `laya/`.
