# Voice input window (macOS)

The bar shown while the user speaks ([docs/voice-input.md](../../../docs/voice-input.md)). The C functions of
`include/zy_voice_overlay.h` have the shape of `class VoiceOverlay` in `../voice_overlay_mac.h`;
`../voice_overlay_mac.cc` calls them for the voice service.

```
include/            zy_voice_overlay.h (C and C++), module.modulemap (module ZhiyiVoiceOverlayC)
Sources/            Text, State, Layout (no AppKit); View, Panel, Controller, CInterface
Tests/              test runner (no XCTest), off-screen renderer, a C++ caller of the interface
golden/hashes.txt   hashes of the snapshot scenes, one section per macOS build and CPU
```

## Build and test

```sh
mac/voice/overlay/build_and_test.sh [dir]                    # without dir: build-mac/voice-overlay
mac/voice/overlay/build_and_test.sh /some/dir --png-dir /some/png    # also write the pictures
mac/voice/overlay/build_and_test.sh /some/dir --update-golden        # rewrite this system's hashes
OVERLAY_SWIFT_FLAGS="-O -sanitize=thread" mac/voice/overlay/build_and_test.sh /some/dir
```

No window appears and no microphone is touched. On a macOS build without a section in `golden/hashes.txt` the
hashes are not compared (the output says so); the pixel checks still run.

The tests read `server/src/voice_ui.h`, `server/src/voice_bar_text.cc`, `data/ui.*.json` and `data/themes.json`,
so a changed message there can fail them.

## Using it

* **Swift build.** Add `Sources/*.swift` to the input method's sources and `-I mac/voice/overlay/include` to
  `swiftc` (`mac/package/build_app.sh` does).
* **C++.** The functions are defined by the Swift objects, so a program that links code calling them must link
  those too. A C++-only test needs fakes.
* **Window.** None is made unless `zy_voice_overlay_enable_window()` is called before `zy_voice_overlay_start`.
  Only the running input method does that; otherwise every call is accepted and nothing is shown.
* **Caret.** Call `zy_voice_overlay_set_anchor` before the voice key is handled. Without it the bar goes to the
  screen with the keyboard focus.
* **Messages** have the numbers of `VoiceOverlay::Message`, plus two of the Mac: the permission request and
  secure input. `zy_voice_overlay_show_trouble` shows a text of the caller's in the place of the message's words
  (what is wrong with a voice plugin).
* **Seconds left.** `zy_voice_overlay_show_time_left` may be called on the recorder's thread. The next
  `zy_voice_overlay_show_listening` clears it.
* **Stop button.** Its function is called on the main thread. A click that arrives after the state left
  "listening" is dropped.

## Behaviour

* **Language**: Simplified, Traditional or English by the interface language; `auto` follows the system's first
  preferred language. Traditional text is drawn with Traditional glyph forms.
* **Colours** are those of the chosen colour scheme; without one, light or dark by the system.
* **Font**: a family that is not installed gives the system font. The candidate window's mapping of Windows font
  names is not used here.
* **Width**: a message may be up to 700 points wide. A text given in its place gets at most a bar of 560 and is cut in
  its middle. A plugin's name is shortened until the line fits. Text is
  cut between whole characters, so emoji sequences stay whole.
* **Seconds left**: at the stop button, with the room of the number 10, so nothing moves while they count. The
  waveform is short then, and the text while speaking gives way.
* **Level**: the status bar level, or one above the client's window when that is higher. It joins all spaces and
  full-screen spaces.
* "Increase contrast" is not followed.

## Not covered by the tests

How the bar looks on a real screen: the order over full-screen applications, Stage Manager, a second display, a
real click on the stop button, and a change between light and dark while it shows.
