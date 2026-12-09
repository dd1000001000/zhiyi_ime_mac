# Offline translator tests (`ZHIYI_TRANSLATION`)

Configure with `-DZHIYI_TRANSLATION=ON -DCXXIME_BUILD_TESTS=ON`; then `ctest -R translation`.
Nothing here needs llama.cpp, a model or a network: `fake_llama_server.cc` takes llama-server's
arguments, listens on 127.0.0.1 and does what `<model>.behaviour` says (load slowly, never get
ready, hang, crash, answer chunked), writing what it was given to `<model>.log`.

| test | what |
|------|------|
| `mac_core_translation_test` | paths and `translator.json`; arguments, environment, descriptors and signals of the child; prompts and request bodies; line breaks of the text before the caret as spaces in the prompts; start failures; cancel; hung server; another process on the port; idle unload (also of a server slow to die), a page answered in part, one candidate that is never answered, what `unload()` forgets, crash, back-off after a failed start and after lost pages, quick stop, model update, threads; a parent that is killed or exits |
| `mac_core_translation_fixtures_test` | the prompts sent equal those of a fixture file byte for byte; the file is not part of the repository, and the test is skipped without it |
| `mac_core_translation_session_test` | typing through `SessionManager` and `MachineTranslator::instance()` in a made-up application bundle; needs the dictionary bundle |

One test can be run alone: `mac_core_translation_test translator_quick_stop`.

The input method's side is `mac/bridge/tests/zhiyi_bridge_translation_test.mm` (late translations on
an open page, the callback's thread, stopping, a data folder move), and, with a built app,
`mac/ime/Tests/headless/translator_check.py`. `ctest` does not run that one: run it with
`mac/ime/Tests/headless/check.sh APP.app --set translator` and `ZHIYI_TRANSLATOR_SERVER` set to the
stand-in built here (`mac/ime/README.md` "Learning mode and the offline translator").

**Lost pages** (`server/src/machine_translator.cc`, macOS). When a page gets no HTTP answer, a
running server is asked one trial word (`你好`, with the page's time limit). A page is lost when the
server is gone or does not answer that either (hung, too slow or crashing server): it ends the
server. The first one is only that: the next page starts a new server. A second one in a row on the same device is held like a failed start: no new server for five
minutes, then one try. An answered page forgets the count, and `unload()` forgets both.

**What is remembered** (macOS). A candidate the server answered, also with nothing to show. A
candidate that got no answer while others of its page did is not remembered: the page is fetched
again for the others, and it is asked again then. If it is then alone, gets no answer and the
server answers the trial word, it is left aside (same device, text before and target) for as long as
the back-off, five minutes, and the server stays. Several candidates that all get no answer are not
left aside: they are asked again on the next showing. `unload()` (the engine stops, the data folder
moves) forgets every translation, as a restarted Windows server does. The idle unload keeps them.

The fake honours `ZHIYI_PARENT_PID` itself, so `parent_ends` shows that the translator passes it,
not that the patched llama-server obeys it (`scripts/llama_server_pos`).

## What the other parts of the port use

**Model files** (the downloader). `cxxime::mt::translator_directory()` is
`<user data folder>/translator/`:

    translator.json       {"version": N, "dir": "v<N>", "model": "<file>.gguf",
                           "prompt": "zhiyi-mt-1", "name": "<shown>"}
    v<N>/<file>.gguf

The manifest's `runtime` entry is ignored. Put the model in its version folder first, then replace
`translator.json` in one rename. A running input method loads a new version on the next page that
needs translating. Folders of old versions may be removed at any time (a running server keeps the
file it opened).

**Server program** (packaging). `Contents/Helpers/llama-server` of the input method, executable,
signed with the app; configure with `-DZHIYI_TRANSLATION=ON`. It is started as

    llama-server -m <model> --device MTL0|none -ngl 99|0 [-t N] -np 10 -c 5120 --cache-ram 0
                 --host 127.0.0.1 --port <p> --no-webui --offline --log-disable

with `LLAMA_API_KEY` and `ZHIYI_PARENT_PID` in a small environment, `/dev/null` as 0, 1 and 2.
It must listen itself (the translator checks that the process it started holds the connection).

**Settings.** `learning.translator` (bool) and `learning.translator_device`: `"metal"` or `"cpu"`;
any other value starts nothing. `cxxime::mt::find_installed()` says whether both the model and the
program are there (it also works from an application nested in `Contents/Helpers`, whose process
must have the same user data folder set). A trial translation is `cxxime::mt::LlamaServer`:
`start(installed, device, &error)`, `translate()`, `stop()`; `cancel()` from another thread ends
either early.

**Input method** (bridge). `MachineTranslator::instance()` (`server/src/machine_translator.h`):
`set_callback` — called on the translator's thread when translations arrived; have the sessions
that refresh fetch their page again, and do not wait for the main thread in it; `unload()` when
the engine is stopped (also before the data folder moves). `mac/bridge` does this
(`ZYBCore.mm`).
