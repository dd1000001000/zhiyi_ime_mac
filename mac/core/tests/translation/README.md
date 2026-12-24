# Offline translator: tests and contract (`ZHIYI_TRANSLATION`)

The translator asks a small local model for candidates the language pack has no translation for. The model runs in
`llama-server`, a child process on 127.0.0.1. What users see is in
[docs/learning-mode.md](../../../../docs/learning-mode.md).

## Tests

Configure with `-DZHIYI_TRANSLATION=ON -DCXXIME_BUILD_TESTS=ON`, then `ctest --test-dir <build> -R translation`. Nothing
needs llama.cpp, a model or a network: `fake_llama_server.cc` takes the server's arguments and does what
`<model>.behaviour` says (load slowly, hang, crash), writing what it was given to `<model>.log`.

| Test | What |
|---|---|
| `mac_core_translation_test` | paths, arguments and environment, prompts, every way a server can fail, idle unload, stopping, a parent that is killed. One case alone: `mac_core_translation_test translator_quick_stop` |
| `mac_core_translation_fixtures_test` | the prompts equal those of a fixture file byte for byte; skipped without the file, which is not in the repository |
| `mac_core_translation_session_test` | typing through `SessionManager`; needs the dictionaries of `mac_core_data` |

The input method's side is `zhiyi_bridge_translation_test` and, for a built app, `mac/ime/Tests/headless/check.sh APP.app
--set translator` with `ZHIYI_TRANSLATOR_SERVER` set to the stand-in built here.

The stand-in obeys `ZHIYI_PARENT_PID` by itself, so these tests show that the variable is passed, not that the patched
`llama-server` obeys it (`scripts/llama_server_pos`).

## Files and settings

The downloaded model is in `<user data folder>/translator/`:

    translator.json       {"version": N, "dir": "v<N>", "model": "<file>.gguf",
                           "prompt": "zhiyi-mt-1", "name": "<shown>"}
    v<N>/<file>.gguf

Put the model in its version folder first, then replace `translator.json` in one rename. A running input method loads the new
version on the next page that needs translating. Folders of old versions may be removed at any time.

`learning.translator` turns it on; `learning.translator_device` is `"metal"` or `"cpu"`, and any other value starts nothing.
`cxxime::mt::find_installed()` says whether both the model and the program are there.

## The server program

`Contents/Helpers/llama-server`, signed with the app, started as

    llama-server -m <model> --device MTL0|none -ngl 99|0 [-t N] -np 10 -c 5120 --cache-ram 0
                 --host 127.0.0.1 --port <p> --no-webui --offline --log-disable

with `LLAMA_API_KEY` and `ZHIYI_PARENT_PID` in a small environment and `/dev/null` as 0, 1 and 2. It must listen itself: the
translator checks that the process it started holds the connection.

## Failures and what is remembered

* **A lost page.** When a page gets no answer, the server is asked one trial word. If that is not answered either, the server
  is ended and the next page starts a new one. A second lost page in a row counts as a failed start: no new server for five
  minutes, then one try.
* **One candidate without an answer**, while others of its page got one, is asked again when the page is shown again. If it
  then fails alone, it is left aside for five minutes and the server stays.
* **Answers are remembered**, also empty ones. The idle unload keeps them; `unload()` forgets everything.

## For the input method

`MachineTranslator::instance()` (`server/src/machine_translator.h`): the callback runs on the translator's thread. Have the
sessions fetch their page again, and never wait for the main thread in it. Call `unload()` when the engine is stopped, also
before the data folder moves. `mac/bridge/ZYBCore.mm` does this.
