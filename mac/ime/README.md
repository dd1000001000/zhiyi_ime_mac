# mac/ime: the macOS input method shell

The part between macOS and the engine: it takes keys from InputMethodKit (IMK), gives them to the engine as Windows
virtual keys, and shows the answers in the application and in the candidate window.

This document, `mac/bridge/ZhiyiBridge.h`, `mac/package/product.env` and the Swift files that say "CONTRACT FILE" are the
shell's contract. Code and tests refer to its headings and to the numbers of its rules: keep them.

| To find | Read |
|---|---|
| where things are, how it is built | [Layout](#layout), [Build model](#build-model) |
| start, exit, which thread | [Thread model](#thread-model) |
| what happens to a key | [Key model](#key-model), [Translation table](#translation-table), [Default shortcuts](#default-shortcuts-on-macos) |
| marked text, commits, focus, next words | [Composition model](#composition-model), [Closing without a key](#closing-without-a-key), [Secure input](#secure-input) |
| the menu and the menu bar | [Menu](#menu), [Menu bar button](#menu-bar-button), [Languages](#languages-and-traditional) |
| features | [Learning mode](#learning-mode-and-the-offline-translator), [Voice input](#voice-input) |
| replacing files that are in use | [Dictionary reload and the data folder](#dictionary-reload-and-the-data-folder) |
| tests | [Tests](#tests), [Key checklists](#key-behaviours-against-the-windows-documentation), [Not checked](#not-checked) |

## Layout

```
mac/bridge/            Objective-C++ facade over the engine (its README)
mac/candidate/         the candidate window: Layout/ (pure) and AppKit/ (its README)
mac/package/           identity (product.env), app bundle, installer (its README)
mac/ime/
  Adapter/             pure Swift: no AppKit, no InputMethodKit, no ZhiyiBridge
    InputAdapter.swift     the behaviour: keys, composition, focus, voice
    KeyMap.swift           key codes and flags to Windows virtual keys (contract)
    ModifierTracker.swift  which modifier went down or up
    MarkedTextBuilder.swift, ContextReader.swift
    Correction.swift       改错: which text is taken, and the one replacement
    CorrectionWindow.swift what the window of 改错 shows, its row and sizes
    BridgeSession.swift    the engine as Swift values (contract)
    TextClient.swift       the application's text input (contract)
    CandidateWindow.swift  the candidate window and the panel by the caret (contract)
    LanguageNotice.swift   how the language by the caret looks (issue #128)
    MenuBarIndicator.swift, VoiceInput.swift, SystemChange.swift, StartFailure.swift
    ActiveAdapterRegistry.swift  which adapter owns the window
  App/                 AppKit, InputMethodKit and the bridge; glue only (App/README.md)
  Tests/               unit tests, Tests/Scenario/, Tests/headless/, Tests/voice/
  check_contract.sh    type-checks the contract files and the bridge header
```

`Adapter/` does not know AppKit so that all behaviour can be tested with a made-up client, engine and window. New behaviour
belongs there, not in `App/`.

## Build model

`mac/package/build_app.sh` builds the app ([docs/macos/build.md](../../docs/macos/build.md)). What it does:

1. **CMake** builds the target `zhiyi-bridge-bundle`: `<build>/libzhiyi-bridge-bundle.a`, one archive with the bridge, the engine and all
   they need. Compilers are `/usr/bin/cc` and `/usr/bin/c++`, never an LLVM from `PATH`; deployment target 14.0, arm64.
2. **One `swiftc` call**, no Xcode project, in Swift 6 mode with warnings as errors: `Adapter/*.swift`, `App/*.swift` and
   `mac/candidate/Sources/*/*.swift` are one module, linked with the archive. `-I mac/bridge` is how `import ZhiyiBridge` is found.
3. **The bundle**: dictionaries and settings go to `Contents/Resources/<data>/`. `mac/package/default.mac.json` is laid over
   `data/default.json` when packaging, not at run time.

* **Identity.** Names and identifiers are only in `mac/package/product.env`; the app reads them from its `Info.plist`. Nothing in Swift or C++
  spells them.
* **`ZHIYI_HOME`** replaces the home folder for the user data. It is for tests and runs by hand; an input method started by the system does
  not have it. Set `ZHIYI_HOME`, `HOME` and `TMPDIR` to a scratch folder for every run by hand.
* **Control channel.** Only the running input method passes `ZhiyiControlChannel` to the bridge, which then serves the settings program
  ([mac/bridge/README.md](../bridge/README.md)). Self-tests and `--headless-typing` bind no socket.

## Thread model

* **Everything that touches the engine or AppKit is on the main thread.** `Adapter/` and the bridge classes are `@MainActor`.
  `enqueueConfigPatch` and `runtimeConfigJSON` are the two calls allowed from any thread.
* **No key handler waits** for a reload, a settings write or a disk write. The long calls are the service's `start` (some hundred
  milliseconds) and `stop`, both made by the app's lifecycle.
* Background threads are all inside the service. They reach Swift only through `candidatesDidChange` and `configDidChange`, on the main
  queue, never from inside another call.
* After `configDidChange` the app reads all settings again; nothing is cached across it.

**Start.** `applicationDidFinishLaunching` starts the service, then creates the `IMKServer`. When the start fails:

* the `IMKServer` is still created and every key passes to the application;
* a small panel by the caret says once that Zhiyi failed to start, and a system notice names the step, the files and the error code
  (`Adapter/StartFailure.swift`). Paths are shown, never logged;
* the next session request after 10 s (`ServiceHost.retryInterval`) tries again. The data folder may have been missing or half copied.

**Exit.** SIGTERM and SIGINT call `NSApp.terminate`. `applicationShouldTerminate` takes the menu bar button away, closes the adapters and
stops the service, which blocks until everything is saved. How the process may end is in [App/README.md](App/README.md).

**Permissions.** No event monitor, no event tap, no Accessibility or Input Monitoring permission. Keys come from IMK alone.

## Key model

IMK delivers `keyDown` and `flagsChanged`, never a key up. At `activateServer` the controller asks the client for the
`com.apple.keylayout.ABC` layout, so that characters match positions. The controller only converts the event; the adapter decides.

`handleKeyDown` works in this order. "Pass" means that the application gets the key (`false`).

1. **Rebind** to this client; the adapter that was active before yields.
2. **Secure input**: an open composition is dropped, not committed; next words close; pass. The engine gets no key.
3. **Stale composition** check (Composition model 5). Next words shown at a selection that has moved are closed.
4. **Command** in the flags: an open composition is committed (the highlighted candidate, not the letters); next words close; a pending
   tap is cancelled; pass. The engine has no Command bit.
5. **A key with no virtual key** (keypad =, Fn, Eisu, Kana, unknown): the same as 4. Without the commit the application's own text would
   replace the marked text while the engine keeps a composition nobody sees. For a key that goes on, the context is sent now (Composition
   model 8).
6. **Key up first.** For a new press, send the key's *up* and then its *down*; for an auto-repeat only the down. The engine tells a held key
   from a new press by the up in between, and a non-modifier key up cancels a pending Shift or Control tap. An up sent *after* the down
   would break the repeat guard. The engine uses the same rule to stop a held Backspace where the pinyin ends, so that it does not eat the
   text before it.
7. **Key down**, with the modifiers (Option is the engine's Alt; the Caps Lock state is on every key, so that it takes a capital for Shift or
   the lock, not both), whether it is an auto-repeat (a held 混输 key switches once), whether the window is visible, how
   many candidates it shows, whether it draws the expanded panel, and the text around the caret when wanted (below).
8. **`invalidSession`**: drop the marked text, make a new session and send the key again, once.
9. **Apply the answer** and return whether it was eaten. `.toggleShape` and `.togglePunct` count as eaten: the engine has switched
   already, so do not switch again. A key that fails while text is marked is eaten too, because Return or Space reaching the application
   would send the wrong thing; Esc still ends the composition.
10. **Language notice** (`style.language_notice`, off by default; issue #128): when the user switched the language, show 中, 英, 繁 or 混 by the
   caret for `style.language_notice_ms` (0.8 s). Not for Caps Lock nor for another script of 混输, not over a composition or next words. An
   application that does not say where its caret is is asked four times more, 45 ms apart (fewer when the notice is short); then it is shown
   where the pointer was at the first question, and stays there. The pointer is no place for the candidate window or a composition. The next
   key down, the setting switched off, another input box, the candidate window and every way out end it. The menu bar button always shows the language and Caps Lock.

**A key the engine did not see.** The engine takes back what a commit taught when the next key is Backspace. After a key of steps 4 or 5,
or a press of Command alone (a menu shortcut sends no `keyDown`), the adapter sends one `VK.noKey` before the next key, so that Backspace
after Cmd+A does not count as "the next key". While next words are shown it waits one key longer for a digit, Esc, an arrow, Tab or Space.
Command pressed alone also keeps what was learned, because it looks like a menu shortcut.

**Modifiers** (`handleFlagsChanged`). Shift, Control and Option changes go to the engine as key downs and ups; it recognizes a tap itself.
Always returns `false`.

* Changes made while Command is down are withheld, down and up. Otherwise Cmd+Shift+something taken by the menu would look like a lone
  Shift tap and switch the language.
* Caps Lock is sent as one key *down* for every change of the lock. The answer is applied in full, also when it ends the composition.
* **Tap limits.** The shell adds two rules: a press longer than 0.5 s, or one during which the selection moved (Shift+click) or a mouse
  button was pressed (`mouseClicks`, a counter of the system that needs no permission), is no tap. There is no timer; the check happens at
  the release. The engine itself times only a key that picks a candidate, by `shortcuts.hold_ms`: for that key the shell waits as long when
  `hold_ms` is above 0.5 s.
* A shortcut the system takes (Control+arrow) shows only its Control here. A change of the Space or of the application while Control is held
  ends the tap; one that comes after the release does not.
* A held Shift or Control that the user meanwhile used for a click on a candidate, the menu or the menu bar button is told with `noteShortcut`,
  so that its release neither picks a candidate nor changes the language.
* The answer to a release may bring text: `shortcuts.select_second_third` = `shift` or `ctrl` picks the second and third candidate with it.
* **Cancelling a tap** is a key up of `VK.noKey`. It is sent at activation and deactivation, a Command change, a key with no virtual key,
  the tap limits, a change of the Space or of the application, and a selection moved under a composition.

**Character movement.** Option+Left and Option+Right go to the engine as its Ctrl+Left and Ctrl+Right while full pinyin, shuangpin or 粵拼 is
typed (`KeyMap.characterMoveModifiers`). On a Mac Option moves by words, and Ctrl+arrow switches Spaces.

**The expanded panel** (`style.layout` horizontal with `style.expand_on_down`): its keys are all the engine's. The window gets the engine's
view with every answer and calls back with `globalCandidateClicked(index:)` and `expandedPanelAction(_:)`.

**Text around the caret** (`EngineKey.caret`). Nothing is read in secure input or in a terminal.

* *Auto pair* (`punctuation.auto_pair`): a key that types a symbol sends the characters before and after the caret, and the answer may
  move the caret. IMK cannot set the selection, and the system's text views leave it alone after an empty insertion (macOS 27.3), so the
  character the caret goes behind is cut (made marked text, which can be removed) and typed again (`TextClient.retype`), and the result is checked. The first
  pair in an application is the try; where it fails the closing bracket is taken back, a closing symbol that should be stepped over is typed,
  and nothing is paired there any more.
  Backspace right after a pair deletes both halves.
* *Space before an English word* (`engine.auto_space`): the letter that starts a composition sends the character before the selection.

**Caps Lock.** The input method declares `TICapsLockLanguageSwitchCapable`. With the system setting that switches to ABC with Caps Lock, a tap
changes the input source and only a long press locks capitals, as in Apple's Pinyin.

### Translation table

By position, with ANSI key codes; the controller never looks at characters.

Letters: A 0, S 1, D 2, F 3, H 4, G 5, Z 6, X 7, C 8, V 9, B 11, Q 12, W 13, E 14, R 15, Y 16,
T 17, O 31, U 32, I 34, P 35, L 37, J 38, K 40, N 45, M 46 -> 'A'..'Z' (0x41..0x5A) of the letter.
Digits (key code -> digit): 18 -> 1, 19 -> 2, 20 -> 3, 21 -> 4, 23 -> 5, 22 -> 6, 26 -> 7, 28 -> 8,
25 -> 9, 29 -> 0; the VK is '0'..'9' (0x30..0x39).

| kVK | key | VK | | kVK | key | VK |
|---|---|---|---|---|---|---|
| 24 | = + | OEM_PLUS 0xBB | | 123 | Left | LEFT 0x25 |
| 27 | - _ | OEM_MINUS 0xBD | | 124 | Right | RIGHT 0x27 |
| 30 | ] } | OEM_6 0xDD | | 125 | Down | DOWN 0x28 |
| 33 | [ { | OEM_4 0xDB | | 126 | Up | UP 0x26 |
| 39 | ' " | OEM_7 0xDE | | 115 | Home | HOME 0x24 |
| 41 | ; : | OEM_1 0xBA | | 119 | End | END 0x23 |
| 42 | \ \| | OEM_5 0xDC | | 116 | Page Up | PRIOR 0x21 |
| 43 | , < | OEM_COMMA 0xBC | | 121 | Page Down | NEXT 0x22 |
| 44 | / ? | OEM_2 0xBF | | 117 | Forward Delete | DELETE 0x2E |
| 47 | . > | OEM_PERIOD 0xBE | | 114 | Help (Insert) | INSERT 0x2D |
| 50 | ` ~ | OEM_3 0xC0 | | 36 | Return | RETURN 0x0D |
| 10 | ISO extra key | OEM_102 0xE2 | | 76 | keypad Enter | RETURN 0x0D |
| 93 | JIS Yen | OEM_5 0xDC | | 48 | Tab | TAB 0x09 |
| 94 | JIS underscore | OEM_102 0xE2 | | 49 | Space | SPACE 0x20 |
| 95 | JIS keypad comma | SEPARATOR 0x6C | | 51 | Delete (Backspace) | BACK 0x08 |
| 65 | keypad . | DECIMAL 0x6E | | 53 | Escape | ESCAPE 0x1B |
| 67 | keypad * | MULTIPLY 0x6A | | 71 | keypad Clear | CLEAR 0x0C |
| 69 | keypad + | ADD 0x6B | | 75 | keypad / | DIVIDE 0x6F |
| 78 | keypad - | SUBTRACT 0x6D | | 81 | keypad = | (none, pass through) |

Keypad digits: 82 -> NUMPAD0 0x60, 83 1, 84 2, 85 3, 86 4, 87 5, 88 6, 89 7, 91 8, 92 9 (0x61..0x69).
F keys: F1 122, F2 120, F3 99, F4 118, F5 96, F6 97, F7 98, F8 100, F9 101, F10 109, F11 103,
F12 111 -> 0x70..0x7B; F13 105, F14 107, F15 113, F16 106, F17 64, F18 79, F19 80, F20 90 ->
0x7C..0x83. No code: Fn 63, Eisu 102, Kana 104, volume and media keys, anything else -> nil.
Modifier key codes (flagsChanged only, never in `virtualKey(forKeyCode:)`): Command 55 (left) /
54 (right), Shift 56 / 60, Caps Lock 57, Option 58 / 61, Control 59 / 62, Fn 63. They map to
LSHIFT 0xA0 / RSHIFT 0xA1, LCONTROL 0xA2 / RCONTROL 0xA3, LMENU 0xA4 / RMENU 0xA5, LWIN 0x5B / RWIN
0x5C (Command; never sent), CAPITAL 0x14.

Down or up of a modifier: the device-dependent bit of that physical key (`.leftShift` ...) when
`flags` or `previous` has any device-dependent bit, else the device-independent flag of its family.
This tells "left Shift still down while right Shift goes up" apart. Not checked: whether every
application's IMK path keeps the device bits (the Windows-style left/right ascii_switch_key
settings depend on it); when they are absent the fallback treats the family flag as the key.

Number-row keys with Shift (`!` `@`): the engine receives VK '1' with the Shift bit, as on Windows
(it knows the punctuation of the key).

### Default shortcuts on macOS

The defaults are in the C++ `Config` (`engine/include/cxxime/config.h`, `#if defined(__APPLE__)`), not in `default.mac.json`, so that a broken
`shortcuts` block falls back to the same values. Only the style key differs from Windows, because Ctrl+Space is the system's "Select the
previous input source" and never arrives.

| Action | Default | Config key |
|---|---|---|
| Next language | tap Shift; the letters typed so far are committed first | `ascii_composer.switch_key.Shift_L` / `Shift_R` |
| Capitals | Caps Lock = `code` (set in `default.mac.json`): the letters are committed first, so that a switch to ABC does not lose them | `ascii_composer.switch_key.Caps_Lock` |
| Next input style; in English the word style | Ctrl+; | `shortcuts.english_style` |
| Chinese / English punctuation | none (Ctrl+. in settings of older versions) | `shortcuts.punct_toggle` |
| Full / half width | none (Shift+Space in settings of older versions) | `shortcuts.shape_toggle` |
| Second, third candidate | none; `semicolon_quote`, `shift` or `ctrl` (left, right) | `shortcuts.select_second_third` |
| 混输 and back | Control+Option+M | `shortcuts.mixed` (`disabled`: none) |
| 改错 | Control+Option+G | `shortcuts.correct` |
| Language as a combination, voice | none | `shortcuts.ascii_toggle`, `shortcuts.voice_input` |

* **Command can never be bound**: the engine has no bit for it.
* **Option and Control combinations** that are no shortcut go to the application when nothing is typed, and are swallowed while a composition is open.
  No default uses Option alone, because it types symbols. Taps of Option and Control do nothing
  unless bound (`switch_key`, `select_second_third`).
* Ctrl+Space can be set by hand, but works only when the system's own shortcut is off. Also avoid Ctrl+Option+Space, Ctrl+arrows and Ctrl+`.
* Control+Option is also VoiceOver's modifier: with VoiceOver on, its own commands take Control+Option+M and G. Choose other keys then.
* `shortcuts.activate_ime` is for Windows only.

Tests: `mac/core/tests/shortcut_defaults_test.cc`, `Tests/KeyMapTests.swift`, `KeyDownTests.swift`, `ModifierTests.swift`.

## Composition model

One adapter's state: `isComposing` (marked text is open), `markedLength` (UTF-16), whether next words are shown or awaited, the last status and
the client.

1. **Marked text is never empty while composing.** When there is nothing to show it is `MarkedText.placeholder` (U+3000), because some
   applications take Backspace and arrows when there is no marked text.
2. **An answer is applied in one step**, in this order:
   a. `commitText`: `insertText`, which also ends the marking;
   b. composing: `setMarkedText`, skipped when nothing changed;
   c. no longer composing, and nothing was committed: `clearMarkedText`;
   d. the window: with candidates or next words it is updated and shown at the marked text's first character (IMK answers the caret rectangle
      reliably only there), else at an earlier caret, else at the pointer;
   e. the language notice (Key model, 10).
3. **What the marked text shows.**
   * `style.preedit_type` `composition` (default): the typed line in runs, `.converted`, `.focused` (thick underline), `.plain`. Aux codes that match
     nothing are a run of their own, `.error` (dotted red underline, where the application draws it).
   * `preview`: the converted text and the highlighted candidate; the typed line is shown in the window. Zhuyin always uses `composition`,
     because its sentence and caret are seen only there. So does a sentence whose words are edited (`KeyOutput.sentence`).
   * **Without candidates the composition, its marked text and the window stay**, and the window shows the typed line: a code that matches nothing,
     letters no candidate has. The window is hidden in two cases only: a `compositionOnly` answer (English begun with Shift+letter that no word fits, Zhuyin with its list
     shut), and text that is converted to its end (locked with Tab, nothing typed after it). In both it stays where the marked text would not show the
     typing: in an application that shows no marked text, and with the placeholder of `preview`.
   * Line breaks of a phrase are shown as spaces; the commit keeps them.
4. **Ending the composition from outside.**
   * `commitComposition` (another input source, deactivation): what the engine highlights is committed; the letters only when there is no candidate.
   * `cancelComposition`: the marked letters are removed.
   * `deactivate` and `yieldFocus` (another adapter became active): as `commitComposition`, then the focus is given up.
   * Because the controller asks for `flagsChanged`, IMK does not commit on a click elsewhere. Rule 5 and
     [Closing without a key](#closing-without-a-key) replace that.
5. **Stale composition**: the application changed the text or the caret behind the input method. `isCompositionStale` runs at every entry point:
   keys, modifiers, activation, commit, clicks, paging, refresh, menu. It is stale when the marked range is gone or has another length, when the
   selection lies outside it, or when its text is not what was marked.

   **Applications report these things wrongly or not at all, so each sign counts only where the client has shown that it can be trusted**:
   * a range only when it was reported right after the first marked text;
   * the selection only when it differs from the one reported right after the last change (some editors always report the same one, and one
     chat program reports a selection that grows with the marked text);
   * the text only when the client gave back exactly what was marked, each time. It is never read in secure input or in a terminal
     (`ContextReader.terminalBundleIdentifiers`).

   Ending it: the engine forgets the composition, nothing is committed or learned, and what is still marked is settled by the first rule that fits:
   * no marked range: nothing is inserted or removed;
   * the application rewrote the text itself: that text stays as ordinary text;
   * the length is what was marked: the letters *this adapter* marked become ordinary text. In secure input and for `cancelComposition` they are
     removed instead;
   * anything else: nothing is touched.

   The adapter lets go of the composition before it calls the client, so a call back from inside `insertText` finds nothing to end twice.
6. **Focus.** `activate` claims the registry, makes a session when needed (`ServiceHost.clientCapabilities`), calls `focusIn` and forgets the window's
   placement. Applications that never call `activateServer` work because every key rebinds.
7. **Clicks and paging.** A click sends the index and the revision of the page shown; `staleCandidate` shows the engine's page and picks nothing.
   The page buttons send Page Up and Page Down as keys.
8. **The input box and its text.** Every key, modifier, voice key and menu command first asks whether secure input is on, whatever is switched on
   and in every language. A password field is reported to the engine once as private, without its text, and the first key after it lifts that.
   Before a key that may start text input, with nothing composed, at most `contextReadUnits` UTF-16 units before the caret are read (256 with the
   shipped settings, never more than 1024). With 0 units nothing is read and the box is reported with an empty text. Never in secure input or in a
   terminal, which is reported once as a box whose text is unknown, so that 高级模型 works there; plugins get nothing from it.
   `EngineKey.typedMayBeLogged` is true only when the box was asked for this word and is not private: only then may the diagnostic log
   (`diagnostics.trace_mode`) hold the code. `Log.geometry` writes nothing in secure input.
9. **Next words** (`laya.next_words`, [docs/next-words.md](../../docs/next-words.md)). The engine computes them on a worker and tells the shell later:
   * after a commit by a key, or a picked next word, the adapter *awaits* them; `candidatesDidChange` then brings the page. Commits from
     `commitComposition`, the menu or a click on a candidate bring none;
   * the page is shown by the caret without marked text. The keys are the engine's: digits pick, the arrows move a highlight, Tab types the first
     or the highlighted word, Space the highlighted one, Esc closes. Left or Right pressed twice at the end is the application's, as
     is every key the engine leaves;
   * **words nobody saw must not be picked.** The engine stores them before the notice arrives. So while they are awaited, a digit or Esc
     first makes the engine forget them. Before an auto-repeat this is done with `commitComposition`, which keeps the engine's note that the key is
     down;
   * where the engine sees no key (Command, a click, secure input, another client, the menu, a moved selection) the adapter closes them itself
     (`closeNextWords`);
   * without a caret rectangle they are not shown, and the engine is told to forget them;
   * **words that come late** are for the place of their commit. The caret is asked right after the commit was inserted and again when the
     words come; when it has moved, or the input box is another one, they are not shown and the engine forgets them. It counts only when it was
     where the commit must have left it (`noteAwaitedPlace`): an application that tells its selection late or not at all is not judged.
10. **Input target** (`reportsInputTarget`, off by default): the application's bundle identifier is given to the engine at activation. The window title is
    never read.
11. **Menu commands** ([Menu](#menu)). Another method or pinyin style puts what is typed in as it is typed: the engine answers with the text
    (`ZYBClientCapabilityMethodCommit`, `StatusOutput.committed`), and the adapter applies it after every such call, also when one choice makes two.
    A choice of English's words or letters commits first. The method in use, or one the settings refuse, changes nothing.
12. **An input state for each application** ([below](#an-input-state-for-each-application)).

## Menu

`menu()` builds the menu from `ZYBService.menuItems(for:includeSettings:)`. The tag of each item is its `MenuCommand` raw value, because the
sender IMK gives the action may not be the item.

设置… / Settings… opens `Contents/Helpers/ZhiyiSettings.app` (`Menu.swift`, `SettingsLauncher`):

* the app must really be inside the bundle (a symbolic link out of it is refused), be executable, and have the identifier
  `<input method>.settings`. Its `Info.plist` is read each time, because an upgrade replaces the app under the running process;
* when it cannot be used the item is grey and the reason is logged once;
* a running instance from this folder is brought to the front, a stopped one is launched. A copy elsewhere is not touched.

Tests: `mac/package/tests/settings_menu/`, run by `build_app.sh`. They launch nothing.

## Menu bar button

An `NSStatusItem` of the input method's process, there only while Zhiyi is the selected input source. There is no setting to turn it off.
`Adapter/MenuBarIndicator.swift` has the behaviour, `App/MenuBar.swift` the system parts. Only `main.swift` turns it on, so no test puts anything in
the menu bar.

| | |
|---|---|
| Shows | "A" with Caps Lock on, else 繁, 中 or 英; in 混输 混, or with one script 英 or 繁 with a line beneath (a template picture); 知 when the engine is not running |
| Tooltip | "知意 - " / "Zhiyi - " and the four states |
| Click | Switches between the languages |
| Right click, Control-click | The input method's menu |

* **A click is the language key** (`setLanguage(.next)`): what is typed is committed, and next words close. In 混输 it does nothing, as Shift: only
  the menu and the key of 混输 lead out of it. Over a password field a composition is dropped first.
* **Whose states**: with an input state for each application those of the input box that has the focus, else of a session of the button's own.
* **When it appears**: the system's notice of the selected input source, not activation, so that it does not flicker between applications.
* **Keeping it right**: the adapter tells when an answer changes the status, and the button looks every 0.25 s while it is shown, because Caps Lock
  with no input box sends nothing. There is no timer while it is hidden or the displays sleep.
* **Caps Lock**: when the engine's state differs from the system's, the button corrects the engine, except while a composition is open.

## An input state for each application

`languages.memory_scope` = `app` (issue #134; by default there is one state for all). The engine keeps the states; the adapter says whose they are:

* **The application** is the client's bundle identifier (`setApplicationIdentifier`), told to a session before anything else and again when the
  client is of another one, whatever the setting is. The engine keeps only a hash. A web application has an identifier of its own.
* **Another client**: `focusOut` first, so that a language switched to in a private box does not go along; then the identifier, whether the box is
  private, and the status. A status read like this is stored and never announced by the language notice.
* **A private box** is told before its status is read and before any choice of the menu. Nothing in it is remembered. After it the status is read again.
* **The menu** sends the checked language, Wubi and the English style too: what is shown may stand in for a choice that cannot be used now, and only the
  engine knows. Punctuation and width are sent only when they differ.
* The setting takes effect at once: the active adapter reads its status again.

## Languages and Traditional

* **One input source.** The bundle declares one input mode, Simplified (`<bundle>.Hans`), which the Caps Lock switch to ABC needs. Traditional is a
  language inside Zhiyi, reached with Shift or the menu once it is ticked in the settings. The system's selected source does not follow the engine; the
  menu bar button shows the language in use.
* **Shift** goes to the next ticked language; with one ticked it does nothing. The menu offers the ticked languages and methods.
* **Zhuyin, 粵拼 and the tables** are read by key position through the US virtual keys, so they work with any keyboard layout.

`--headless-typing` has the menu names `traditional`, `englishletters`, `zhuyin`, `jyutping`, `cangjie5`, `cangjie3`, `quick3`, `array30` and `mixed`.

### Calls in the middle of one another

A question to the application (its marked range, a text, a rectangle) waits for the answer, and InputMethodKit can hand over the next
key while it waits. So an answer may be older than the composition it is compared with. The rules in `InputAdapter`:

* What the user or the system does (a key, a click, an activation, the menu) runs at once and moves `callSerial`.
* What comes by itself (a candidate refresh, the watch, the voice poll) never starts in the middle of such a call. A refresh is taken after
  it; one that was overtaken judges nothing by its old answers and is begun again.
* What the adapter remembers changes before the application is told (`setMarkedText`, `insertText`). After each such call it goes on only
  when nothing newer was marked (`markedSerial`).

Known limit: a key that comes while the key before it still asks the application reaches the engine first, so the two letters change places.

## 混输

Chinese and English in one line. The engine has the line, its keys and its words; here:

* The marked text is always the line (`preview` does not apply), and the candidate window is there while the line is open, with candidates or without:
  it shows the line and its hints (`KeyOutput.mixed`, `CandidateWindowContent.mixed`).
* An answer may commit the old line and begin a new one, also the answer of a refresh. The commit goes in first (Composition model 2).
* The keypad's digits have codes of their own (0x60 to 0x69) and start a line; the main row's digits pick from a list. Option and an arrow goes to the
  engine as it is.
* Its key (`shortcuts.mixed`, Control+Option+M; Windows 1.9.6) goes to the engine like any other. Where 混输 cannot be used the engine leaves it to the
  application. In 混输 the ordinary language keys do nothing.
* The text before and after the caret is read by numbers of its own (`mixedContextReadUnits`, `mixedAfterCaretUnits`), under the rules of Composition
  model 8. The text after the caret is that behind the selection.
* Words are clicked as candidates are; the line itself takes no clicks.

**Changing one word of a sentence** (Windows 1.9.4, `ZYBClientCapabilityWordEditing`) uses the same line in ordinary pinyin, shuangpin, 粵拼 and Zhuyin:
Up on the first candidate marks a word, and the window has the line, in Zhuyin with neither letters nor hints, and with
candidates only when its list is open (the engine sends some with a shut list too). A held Up that arrives at the first
candidate must not mark one: the engine knows it by the key ups of Key model 6.

## 改错

`InputAdapter` ("改错"), `Correction.swift`, `App/CorrectionPanel.swift`. The shortcut is `shortcuts.correct` (Control+Option+G), an ordinary key while
改错 is off.

1. **The text**: the selection; with none the last sentence before the caret, or all of what voice input has just put in, until another key. It is read
   twice and must be the same. An application that gives only the end of what was asked for (Chromium knows some 100 characters around the
   selection) is taken at that. Not in secure input or a terminal; there, and when something is typed or recorded, the window only says so,
   clear of the candidates.
2. **The window** is a panel that never takes the focus. The engine decides what its keys do; an auto-repeat of a key it used goes nowhere, except an
   arrow while it is open. Any other key closes it and does its own work. It closes when the selection moves (asked every 0.12 s), and with the focus.
3. **Writing**: the selection and the text must be what they were. All edits are one `insertText(_:replacementRange:)`, from the first edit to the end
   of the text, or the whole selection, so that one undo takes it back and the caret is behind the text. The new text takes one format: links and fonts
   in it can be lost. Where a range is known to be followed (`caretMoves`, `richTextBundleIdentifiers`) only the part from the first edit to the last
   is replaced. A picture in the text (U+FFFC) is never replaced.
4. **Whether it was taken** is seen by reading again, for up to a second, since Chromium shows the old text for a moment. Meanwhile Enter goes nowhere,
   Esc closes the window, and any other key closes it and does its own work. After that the window says that nothing was replaced. An application that
   put the text in at the caret instead is not written to again without a selection (`ignoresRanges`, until the input method restarts); the text it put
   in the first time stays and has to be undone by hand.

## Closing without a key

A click elsewhere, a scroll, another application or a closing window send no event here. Two sources stand in for them, and neither needs a
permission:

* **The watch**: while a window is on screen the adapter asks the client every 0.1 s for its marked range, its selection and the line rectangle.
  Two looks in a row must agree. The rules are those of the stale check, without reading the text.
* **The system's notices** (`App/SystemEvents.swift`): another application or Space, a hidden or ended client, sleep, another login session.

| What happened | What the adapter does |
|---|---|
| The marked text is gone | The composition ends; nothing is inserted or removed |
| The caret is outside the marked text, or its length changed | Only the window goes; the next key settles the composition (Composition model 5). Settling at once would pull the caret back from where the user clicked |
| Next words, and the selection moved | They close |
| The client stops answering, or secure input comes on | The window goes; next words close |
| Scrolled, or the window moved | The candidate window follows; next words stay where they are |
| A notice of the system | The window and the indicator go, next words and a recording are dropped. The composition is left to IMK |

**The way back.** An application may only be late, so for 5 s after the watch took a window down it keeps looking and shows it again when all is
right. A window taken down by a notice stays down until a key or a modifier goes down.

**Limits.** A click that changes neither the selection nor the marked text leaves the window up. An application that reports nothing cannot be
judged. The questions are synchronous calls on the main thread; how long a hung application can block one is not known.

## Secure input

While `IsSecureEventInputEnabled()` is true, no text is read and no key goes to the engine, so nothing typed can be learned or logged. The engine is
told once that the box is private. An open composition is dropped rather than committed: the focus may already be in a password field. The window of
改错 closes, and its shortcut only says that it does not work there.

## Learning mode and the offline translator

The behaviour is the engine's ([docs/learning-mode.md](../../docs/learning-mode.md)). What the shell adds:

* **Language packs** are `<user data folder>/glossary/<source>-<target>.gloss`. The engine maps them, so a new one must be renamed over the old one
  ([below](#dictionary-reload-and-the-data-folder)). An app built with translation carries `zh-en` and `en-zh`.
* **The translator** is in the app only when it was built with `ZHIYI_LLAMA_SERVER` (`mac/package/build_app.sh`). A late translation arrives as
  `candidatesDidChange`: the page is fetched again, and neither the composition, the page nor the highlight changes. The model and the server are
  described in [mac/core/tests/translation/README.md](../core/tests/translation/README.md).

`check.sh --set m6` types with small packs and starts no translator. The translator has its own check, which needs an app built with it and no model:

    ZHIYI_TRANSLATOR_SERVER=<build>/mac/core/tests/translation/mac_translation_fake_llama_server \
        mac/ime/Tests/headless/check.sh /path/to/ZhiyiDev.app --set translator

Without the variable a run says "translator check NOT RUN". Before a release run it once with the real `llama-server` and
`ZHIYI_TRANSLATOR_MODEL=<the .gguf>`.

## Voice input

Only in a build with `ZHIYI_VOICE`, and off until `voice.enable`. The service is described in [mac/voice/README.md](../voice/README.md).

**Who may touch the microphone.** Only `App/main.swift`, on the path of the running input method, passes `ZYBSystemVoiceDevices()`. Self-tests, headless
runs and tests start without devices and have no voice input at all.

**The voice key** is `shortcuts.voice_input`, and any modifier bound to `toggle_voice`. The shell reads it itself and sends press, release and cancel
codes.

| | `voice.key_mode` `tap` | `hold` |
|---|---|---|
| Modifier | a tap starts, a tap stops | records from `shortcuts.hold_ms` until released; another key drops the recording |
| Combination | a press starts, a press stops | the same: IMK delivers no key up, so a combination cannot be held |

While a modifier may be held, the adapter compares with the keyboard's state every 30 ms, so that a release that never arrives still ends the recording.
With a voice plugin chosen, a press that may start a recording also reports the input box, under the rules of Composition model 8. The plugin adds
nothing to `contextReadUnits`: when no other feature needs text, none is read.

**The result** is marked text when the user ended the recording, and is inserted at once when a pause ended it or when the client reports no marked range.

| Then | |
|---|---|
| Backspace or Esc | deleted; the key is consumed |
| Return | kept; the key is consumed, so no message is sent |
| any other key, moving the caret, deactivation | kept, then the key as usual |
| secure input | removed |

A recording is dropped by deactivation, another input box, secure input, and the system's notices above. A click in the same application does not drop it,
unless the application then calls `commitComposition:`, which does.

**The text while speaking** (`voice.text_in_box`, off by default) is marked text in the input box instead of text on the voice bar, for recognizers that
have one. It is never typed: the final text takes its place, and every other end of the recording removes it.

* It is shown only at a caret, with nothing composed and no other marked text, in a client that reports its selection and the marked range. Otherwise,
  and once the caret has left it, the text goes on the voice bar for the rest of the recording.
* An application that ends the marking on a click keeps the text as if it were typed. The adapter removes exactly that text, when the length of the
  document shows that it is still there, and leaves the caret where the user put it. Where the application does not tell the length, the text stays.
* The press of Command removes the text, so that a shortcut of the application's menu, which sends no `keyDown`, does not find it; it is shown again
  after the release. A key without a virtual key finds it removed too, and the next poll shows it again.

## Dictionary reload and the data folder

**A reload keeps the open composition** (`Engine::apply_runtime_state`; Windows drops it). The dictionary monitor reloads when
`dictionary_manifest.json` changes.

* Kept: the letters and the cursor, the words already picked, the page and the highlight's place. The candidates are asked of the new dictionaries, so
  the words on the page may differ.
* Dropped: inline English, and a composition whose letters would now mean something else (another shuangpin scheme, another input mode, a missing Wubi
  dictionary).
* The same rule decides a settings change: a page size keeps the composition, a changed scheme ends it. The aux code goes when its settings change; the
  pinyin stays.
* The session is swapped by the reload thread or by the next key, whichever takes its lock first. No key is lost or delayed. Clicks on the old page are
  refused.

**Mapped files: write a new file and rename it, never write in place.** The engine maps dictionaries and packs. Shortening a mapped file makes the next read
raise SIGBUS, which ends the input method in every application. A rename leaves the old contents alone until the last user is done. So every program that
replaces such a file must write a temporary file beside it and rename it (`write_file_atomically`; `ditto`, `rsync` and `install` also make new files).

* `dev_install.sh` copies the app beside the target and renames.
* The package cannot rely on how the system's installer writes, so `preinstall` sets the old app's files aside and leaves a copy in their place for the
  installer to write over. `postinstall` ends the old process when the new files are there ([mac/package/README.md](../package/README.md)).
* The monitor also notices a file replaced by one of the same size and time, because it looks at the inode.

Tests: `platform_test`, `mac_core_dict_replace_test`, `mac_core_dictionary_monitor_test`, `mac/package/check_scripts.sh`.

## Tests

```sh
mac/ime/Tests/build_and_test.sh [dir]             # the adapter against made-up client, engine and window; a fuzz test
mac/ime/Tests/Scenario/build_and_test.sh [dir]    # a second suite with its own fakes
mac/ime/check_contract.sh
mac/ime/Tests/headless/check.sh /path/to/ZhiyiDev.app    # the key checklists on a built app (next section)
mac/ime/Tests/voice/build_and_check.sh <build> <dir>     # voice input, 混输 and 改错 with a made-up microphone and model (a ZHIYI_VOICE build)
```

* The two suites were written separately on purpose. A change of behaviour usually needs both.
* Neither links the bridge: they do not show that the engine behaves as the fakes do. In particular the fake's rule for which commits bring next
  words is written by hand from `session_manager.cc`; check it when that rule changes. The real engine is behind `--selftest` and the headless checks.
* `Tests/RegressionTests.swift` has one test for each defect that was fixed. Local tests in the git-ignored `test/mac/ime/` are compiled in when present.

## Key behaviours against the Windows documentation

Every key goes to the same engine as on Windows. The checklists in `Tests/headless/` type each case through the real adapter and engine of a **built app**
and compare the result with an expected file.

    mac/ime/Tests/headless/check.sh APP.app                              # every set
    mac/ime/Tests/headless/check.sh APP.app --set m3 --match 'rq|sj'     # one set, only the cases that match
    mac/ime/Tests/headless/check.sh APP.app --update                     # rewrite the expected files; review the diff
    mac/ime/Tests/headless/check_selftest.sh                             # check.sh itself; needs no app

| Set | What |
|---|---|
| `base` | groups 1-17: what each key does |
| `m3` | group 18: what the window shows; punctuation, phrases, page size, aux codes, a model plugin that does not run |
| `m6` | group 19: learning mode |
| `hant` | Traditional, Zhuyin and 粵拼; skipped on an app without the Traditional data |
| `laya` | the context model loads and answers; skipped on an app without it |
| `translator`, `voice` | only by name or with their variables (above) |

Each case runs in its own process with an empty user folder, because the engine learns. The expected files depend on the bundled dictionary: after a
dictionary change use `--update`. An app with the n-grams (what is published) and one without them order candidates differently, so each has its own expected
files (`*.ngram.expected.txt`, `*.expected.txt`): update with both. The header of `check.sh` describes the directives (`@config`, `@file`, `@clock`) and the exit statuses. The phrase files in
`fixtures/` must keep their exact bytes (`fixtures/.gitattributes`).

| # | Behaviour |
|---|---|
| 1 | Shift tap: next language, letters committed first; the other `switch_key` styles; left and right told apart; Control and Option taps do nothing |
| 2 | Caps Lock: capitals, letters committed first; a second press returns |
| 3 | Ctrl / Option combinations pass when idle and are eaten while composing; Command is never taken |
| 4 | Tab / Shift+Tab move the highlight; with `tab_key` `lock` Tab locks it (18m) |
| 5 | Up / Down move the highlight and turn the page at its edge; Left / Right move the cursor; the expanded panel |
| 6 | Home / End / Forward Delete edit the typed line |
| 7 | Page Up / Page Down turn the page; `-` `=` by default, `,` `.` when set; never `[` `]` |
| 8 | Digits select; 0 only with ten candidates; keypad digits stay digits |
| 9 | Return commits the letters |
| 10 | Esc cancels |
| 11 | Backspace edits; a held one stops where the pinyin ends |
| 12 | Space commits the highlight; without candidates it keeps what was typed (18n) |
| 13 | Punctuation, pairs, the `/` menu, U and V mode |
| 14 | Shift+letter starts English (its window: 18q); the automatic space |
| 15 | Shift+Space and Ctrl+. toggle and are eaten. Ctrl+. in English also returns to Chinese |
| 16 | A held key: only downs; a toggle fires once |
| 17 | Command, keys without a virtual key, F keys, secure input |
| 18 | a punctuation keys; b emoji and English words; c date, time and weekday; d phrase files; e preview; f page size; g labels and page buttons; h typed apostrophe; i learning after a shortcut; j shuangpin's direct aux codes; k an unfinished last syllable; l aux codes inside a sentence and correcting one character; m Tab lock; n no candidates; o phrases of several lines; p a plugin that does not run; q the words of Shift+letter English; r two typing errors at once; s the language notice; t the letters as a candidate; u sentences in Wubi; v the capitals of aux codes |
| 19 | Learning mode: translations, Ctrl+digit, swapped keys, the space |
| 20 | Second and third candidate by `;` `'`, Shift or Ctrl (section 15 of the file) |
| 21 | Another method with something typed: it goes in as typed (section 16 of the file) |
| 22 | An input state for each application; the key of 混输 without a model (sections 17 and 18) |

Behaviour of the engine that a checklist records and that may look like a bug:

* Deleting can leave an apostrophe first (`'an`): there are no candidates, and Space keeps the text.
* 18c: shuangpin's `rq` reads as 日期 and lists the date forms first, without 日期 itself. That is why 18c does not type it in shuangpin.
* In `preview`, a composition without a candidate has U+3000 as its marked text; the letters are only in the window.
* `style.candidate_count` is read by nothing; the page size is `engine.page_size`, at most 10 on a page.

Different from Windows on purpose: the tap limits, the style key Ctrl+;, Option+arrows, and a menu bar button that does not show width and punctuation.

## Not checked

Nobody has confirmed these on a running system. IMK and the window server cannot be tested here.

* Which device bits (left or right modifier) IMK delivers in every application. Without them the two sides count as one key.
* What of a Caps Lock tap reaches the input method when the system switches sources with it; auto-repeat with the accent popup; F keys.
* Whether applications report a moved selection, a dropped marking and a scrolled line quickly, and give back marked text exactly.
* The order of the system's notices and `deactivateServer:`; what closing a window sends.
* Whether `openApplication` from the input method always brings the settings window to the front.
* The menu bar button after a restart, with Control-click, fast user switching and sleep.
* The voice bar over the various kinds of applications, and whether clicking its stop button makes one commit the composition.
* The look of the start failure notice.
* Whether every application reports its own bundle identifier, web applications above all, and where the language notice stands by the pointer.
* 改错 in real applications: which take a replacement range, whether one undo takes it back, and whether VoiceOver speaks the window's words.
