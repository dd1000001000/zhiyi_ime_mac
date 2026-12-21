# Voice input window (macOS)

The bar of voice input (`docs/voice-input.md`). It replaces
`server/src/voice_overlay.cc` of the Windows build; the C functions of
`include/zy_voice_overlay.h` have the shape of `class VoiceOverlay` in
`server/src/voice_overlay.h`. `../voice_overlay_mac.cc` calls them for the voice service.

```
include/            zy_voice_overlay.h (C and C++), module.modulemap (module ZhiyiVoiceOverlayC)
Sources/            Text, State, Layout (no AppKit); View, Panel, Controller, CInterface
Tests/              test runner (no XCTest), off-screen renderer, a C++ caller of the interface
golden/hashes.txt   SHA-256 of the 76 snapshot scenes, one section per macOS build and CPU
build_and_test.sh
```

## Build and test

```sh
mac/voice/overlay/build_and_test.sh                          # output in build-mac/voice-overlay
mac/voice/overlay/build_and_test.sh /some/dir --png-dir /some/png
mac/voice/overlay/build_and_test.sh /some/dir --update-golden
OVERLAY_SWIFT_FLAGS="-O -sanitize=thread" mac/voice/overlay/build_and_test.sh /some/dir
```

No window is ordered on the screen (the C interface is tested with a presenter that only records;
the one real panel made by the tests is never presented) and no microphone is touched. A login
session with a window server is expected; running without one was not tried. The tests read
`server/src/voice_ui.h` (message order), `server/src/voice_bar_text.cc` with `data/ui.*.json`
(strings) and `data/themes.json`.

The bar's words follow Windows 1.9.0's `voice_bar_text(ime_ui_table(ui.language))`: Simplified
(`ui.zh-CN.json`), Traditional (`ui.zh-TW.json`, for zh-TW / zh-HK / zh-MO / zh-Hant) or English;
`auto` follows the system's first preferred language. Chinese text is drawn with the CoreText
language `zh-Hans` or `zh-Hant`, so Traditional gets Traditional glyph forms.

## Using it

* **Swift build.** Add `mac/voice/overlay/Sources/*.swift` to the input method's sources and
  `-I mac/voice/overlay/include` to its `swiftc` command (`mac/package/build_app.sh`).
* **C++.** Include `zy_voice_overlay.h`. The functions are defined by the Swift objects, so
  every binary that links C++ code calling them must link those too (a C++-only test needs fakes).
* **Mapping of `VoiceOverlay`.** `start` / `stop` and the destructor: `zy_voice_overlay_start` /
  `_stop`. `update_config(config)`: `config->ui_language`; the colours of
  `config->preset_color_schemes[config->theme]` (see the header for the six fields; NULL gives
  light or dark by the system's appearance, which then differs from the candidate window);
  `config->font_name`. `show_partial` takes UTF-8, so no wide string is needed. `Message` values
  are the same numbers; `ZY_VOICE_MESSAGE_MICROPHONE_ASK` is for the permission request.
* **Caret.** Call `zy_voice_overlay_set_anchor` with the caret rectangle and the client's window
  level before the voice key is handled. Without it the bar goes to the screen with the keyboard
  focus (`NSScreen.main`).
* **Window.** None is made unless `zy_voice_overlay_enable_window()` was called before
  `zy_voice_overlay_start` (`ZYBSystemVoiceDevices`, the running input method). Without it every
  call is accepted and nothing is shown.
* **Stop button.** The function is called on the main thread (the session calls it needs are main
  thread only).

## Differences from Windows

* The strings are the `voice.bar_*` ones of `data/ui.*.json`, except "microphone access is off",
  which names the page of this system, and the two new messages: the permission request and secure
  input (`ZY_VOICE_MESSAGE_SECURE_INPUT`), which the voice hooks show when they refuse or drop a
  recording.
* A message's bar is up to 700 points wide (Windows: 560), so that the longest one is not cut.
* A plugin's name in the label while it recognizes is shortened until the line fits the bar.
* The text while speaking is cut between grapheme clusters, so emoji sequences, flags and
  combining marks stay whole (Windows keeps only surrogate pairs whole). Line breaks become spaces.
* The window is exactly the bar and has the system's window shadow, not a drawn one.
* Level: the status bar level, or one above the client's window when that is higher. It joins all
  spaces and full-screen spaces.
* Without a theme it is `moon_light` or `moon_dark` by the system's appearance.
* A font family that is not installed (the configuration's "Microsoft YaHei UI") gives the system
  font. The candidate window's Windows-to-Mac face mapping is not applied.
* A click that arrives after the state left "listening", before the window was redrawn, is dropped.
* The waveform's smoothed levels restart on a new state only, not on each new text.
* "Increase contrast" is not followed (nor does the Windows bar follow high contrast).

## Not covered by the tests

No test looks at a real screen: the tests call the view's mouse methods directly and check the
panel's properties. Not checked: ordering over full-screen applications, Stage Manager, Spotlight
and a second display, that a real click on the stop button reaches the view without disturbing the
client's field, hover and the pointing-hand cursor in an inactive process, and following a change
between light and dark. The deployment target is macOS 14.0.
