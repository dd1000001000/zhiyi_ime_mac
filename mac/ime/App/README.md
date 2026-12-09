# mac/ime/App: the application shell

AppKit, InputMethodKit and the bridge (`import ZhiyiBridge`). The behaviour is in `../Adapter`
(pure Swift); this folder holds what has to touch the system. Design: `../README.md`.

| File | What |
|---|---|
| `main.swift` | Entry point: `--register`, `--selftest*`, `--headless-typing`, else the `NSApplication` |
| `AppDelegate.swift` | Launch (service, then IMKServer), SIGTERM/SIGINT, `applicationShouldTerminate`, `applicationWillTerminate` |
| `ServiceHost.swift` | The engine service: start, stop, sessions, the failed-start notice and reason, an engine lost while running |
| `ProcessExit.swift` | The one way to end the process: waits for a context model that is still loading |
| `AppEnvironment.swift` | What all controllers share: host, window, indicator, menu bar button, registry, settings |
| `MenuBar.swift` | The status item, the selected input source, the screen's notices and the engine states for `../Adapter/MenuBarIndicator.swift` (`../README.md` "Menu bar button") |
| `SystemEvents.swift` | NSWorkspace's notices (another application or Space, sleep) as `SystemChange` values (`../README.md` "Closing without a key") |
| `ZhiyiInputController.swift` | The `IMKInputController`: glue only, state in `ControllerState` |
| `IMKTextClient.swift` | `TextClient` over `IMKTextInput` (marked text attributes, caret rectangle) |
| `PanelCandidateWindow.swift` | `CandidateWindow` over `CandidatePanel.shared`, with the handler owner rule |
| `StartFailureAlert.swift` | The system notice of a failed start (its text: `Adapter/StartFailure.swift`) |
| `PanelStatusIndicator.swift` | `StatusIndicator`: a small non-activating panel, about 0.8 s; position from `calculateIndicatorOrigin` (mac/candidate) |
| `Menu.swift` | The input method menu (tag = `MenuCommand` raw value), the About panel |
| `Settings.swift` | Runtime JSON to `AdapterSettings` and `CandidateStyle`; the theme catalog |
| `Identity.swift` | The identity read from Info.plist (written by `build_app.sh` from `product.env`) |
| `Log.swift` | `os_log`, static messages only: nothing typed can reach the log |
| `MainThread.swift` | `onMain`: joins the unannotated IMK callbacks to the `@MainActor` code |
| `BridgeBackedSession.swift` | `BridgeSession` over `ZYBSession`: the answers converted one to one |
| `SelfTest*.swift`, `HeadlessTyping.swift` | The test entry points below |

## Command line

The system starts the input method without arguments. For people and scripts:

```
ZhiyiDev --register                     TIS registration (the installer runs it as root, then as the user)
ZhiyiDev --selftest                     engine from the bundle's data: type nihao, see candidates, commit, stop
ZhiyiDev --selftest-window              the AppKit objects, driven but never shown (needs a login session)
ZhiyiDev --selftest-lifecycle           launch and SIGTERM exit in a child process, learning must be on disk
ZhiyiDev --headless-typing [--cases F]  the real adapter over a fake text field, JSON line per key script
         --data-dir PATH                with the three above: dictionaries from PATH instead of the bundle
```

`--selftest` and `--selftest-lifecycle` need a scratch user folder: they make one (`ZHIYI_HOME`) unless
the caller set it. Set `ZHIYI_HOME`, `HOME` and `TMPDIR` to a scratch folder when you run them by hand.
`--headless-typing` refuses to run without `ZHIYI_HOME`. The key script syntax is at the top of
`HeadlessTyping.swift`.

## How the process ends

The context model (a build with `ZHIYI_LAYA`) loads on a thread of the engine, and `exit()` destroys
ONNX Runtime's static objects: a load under way then crashes the process (status 139). So no code of
the app calls `exit()` directly. `ProcessExit.end` (the command line modes, the early error exits)
and `applicationWillTerminate` (`terminate:`: the menu, SIGTERM, SIGINT, log out) wait for the load
first, after the engine's exit sequence. The app installs no signal handler that calls `exit()`.

A load that has not ended after 8 s is left behind: the process flushes stdio and ends with
`_exit`, which runs no destructor. The learning is on disk already.

Because of that wait, a `--headless-typing` run says "model loaded" even when the model was ready only
after the last case. With `ZHIYI_LOG_STDERR` set it writes "headless-typing: the last case is
answered" to stderr, so that a script can tell which came first (`Tests/headless/check.sh --set laya`
requires the model to be loaded before that line).

`mac/core/tests/laya_model/app_exit_check.py APP WORK_DIR` checks the exit paths of a built app with the
model against a load that the script holds open. An `exit()` that a system framework calls by itself,
without `terminate:`, is not covered by anything.

## Not covered by anything here

The IMK glue (`ZhiyiInputController`, the menu action, `IMKServer`) runs only inside an installed input
method; no test in this tree runs it. What has not been checked on a running system is marked
"Not checked" in `../README.md`.
