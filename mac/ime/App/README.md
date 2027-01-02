# mac/ime/App: the application shell

AppKit, InputMethodKit and the bridge (`import ZhiyiBridge`). The behaviour is in `../Adapter` (pure Swift);
this folder holds only what has to touch the system. Design: [../README.md](../README.md).

| File | What |
|---|---|
| `main.swift` | Entry point: the command line below, else the `NSApplication` |
| `AppDelegate.swift` | Launch (service, then IMKServer), SIGTERM and SIGINT, termination |
| `ServiceHost.swift` | The engine service: start, stop, sessions, a failed start, an engine lost while running |
| `ProcessExit.swift` | The one way to end the process |
| `AppEnvironment.swift` | What all controllers share: host, window, indicator, menu bar button, settings |
| `ZhiyiInputController.swift` | The `IMKInputController`: glue only, state in `ControllerState` |
| `IMKTextClient.swift`, `CaretFallback.swift` | The client's text over `IMKTextInput`; the pointer in place of a caret rectangle the application did not give |
| `BridgeBackedSession.swift` | `BridgeSession` over `ZYBSession` |
| `PanelCandidateWindow.swift` | `CandidateWindow` over `CandidatePanel.shared` |
| `CorrectionPanel.swift`, `BridgeCorrectionPanel.swift` | The window of 改错, and its link to the service |
| `PanelStatusIndicator.swift` | The small panel by the caret: the language switched to (`style.language_notice`), a failed start |
| `Menu.swift` | The input method menu (tag = `MenuCommand` raw value), the About panel |
| `MenuBar.swift` | The menu bar button (`../README.md`, "Menu bar button") |
| `SystemEvents.swift` | Another application or Space, sleep (`../README.md`, "Closing without a key") |
| `PluginConfirmation.swift` | The window that asks before a model plugin may run. Return, Esc and the close button all mean no |
| `StartFailureAlert.swift` | The notice of a failed start (text: `Adapter/StartFailure.swift`) |
| `Settings.swift` | Runtime JSON to `AdapterSettings` and `CandidateStyle` |
| `Identity.swift` | The identity in `Info.plist` (written by `build_app.sh` from `product.env`) |
| `Log.swift` | `os_log`, static messages only: nothing typed can reach the log |
| `MainThread.swift` | `onMain`: joins the IMK callbacks to the `@MainActor` code |
| `SelfTest*.swift`, `HeadlessTyping.swift` | The test entry points below |

## Command line

The system starts the input method without arguments. For people and scripts:

```
ZhiyiDev --register                     TIS registration (the installer runs it as root, then as the user)
ZhiyiDev --selftest                     engine from the bundle's data: type nihao, see candidates, commit, stop
ZhiyiDev --selftest-window              the AppKit objects, driven but never shown (needs a login session)
ZhiyiDev --selftest-lifecycle           launch and SIGTERM exit in a child process; learning must be on disk
ZhiyiDev --headless-typing [--cases F]  the real adapter over a fake text field, a JSON line per key script
         --data-dir PATH                with --selftest, --selftest-lifecycle and --headless-typing:
                                        dictionaries from PATH instead of the bundle
```

Set `ZHIYI_HOME`, `HOME` and `TMPDIR` to a scratch folder when you run them by hand. The self-tests make a
scratch `ZHIYI_HOME` of their own when there is none; `--headless-typing` refuses to run without it. The key
script syntax is at the top of `HeadlessTyping.swift`; [mac/tools](../../tools/README.md) has an easier way to use
it.

## How the process ends

The context model (a build with `ZHIYI_LAYA`) loads on a thread of the engine, and `exit()` destroys ONNX
Runtime's static objects: a load under way then crashes the process. **So no code of the app calls `exit()`
directly.** `ProcessExit.end` (the command line modes, early errors) and `applicationWillTerminate` (the menu,
SIGTERM, SIGINT, log out) run the engine's exit sequence and then wait for the load.

A load that has not ended after 8 s is left behind: the process flushes stdio and ends with `_exit`, which runs
no destructor. What was learned is on disk already.

`mac/core/tests/laya_model/app_exit_check.py APP WORK_DIR` checks these paths on a built app.

Because of the wait, a `--headless-typing` run reports "model loaded" even when the model was ready only after
the last case. With `ZHIYI_LOG_STDERR` set it writes "headless-typing: the last case is answered" to stderr, so
that a script can tell which came first.

## Not covered by anything here

The IMK glue (`ZhiyiInputController`, the menu action, `IMKServer`) runs only inside an installed input method;
no test in this tree runs it.
