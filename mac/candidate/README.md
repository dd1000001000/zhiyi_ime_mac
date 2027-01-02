# Candidate window (macOS)

Layout, colours and window placement as pure Swift, and a non-activating `NSPanel` that draws them. It is
the Mac's counterpart of the Windows `ui/`. The sources are compiled into the input method's own Swift
module, so all types are internal.

```
Sources/Layout/   pure: Foundation and CoreGraphics value types, no AppKit, no fonts, no windows
Sources/AppKit/   the panel and its view, text measurement, the font cache, skins' pictures and overlays
Tests/            tests of Sources/Layout, with their own small runner
Snapshot/         draws the view off screen: pixel tests, golden hashes, font tests
```

## Build and test

Needs only Xcode or its command line tools; no Xcode project, no XCTest.

```sh
mac/candidate/build_and_test.sh [dir]             # layout tests; also type-checks the AppKit part
mac/candidate/Snapshot/build_and_test.sh [dir]    # pixel tests, about 30 s; nothing appears on the screen
mac/candidate/Snapshot/mutations.sh               # breaks a copy of the code and shows which test notices; slow
```

Without `dir` the output goes to `build-mac/`. Local tests in `test/mac/candidate/*.swift` (git-ignored) are
compiled in when they exist.

## Using it

```swift
// once, and on every configuration change
let style = CandidateStyle(config: JSONValue.parse(runtimeConfigJSON)!)   // style, layout, theme
let catalog = ThemeCatalog(json: themesJSONData) ?? ThemeCatalog()        // data/themes.json
CandidatePanel.shared.configure(style: style, catalog: catalog)
CandidatePanel.shared.onCandidateSelected = { index in /* position on the page, from 0 */ }
CandidatePanel.shared.onPageRequested = { direction in /* .previous / .next */ }
CandidatePanel.shared.onCandidateHovered = { index in /* Int? */ }
CandidatePanel.shared.onGlobalCandidateSelected = { index in /* a cell of the expanded panel */ }
CandidatePanel.shared.onExpandedPanelAction = { action in /* the panel's button or the wheel */ }

// per key
CandidatePanel.shared.update(page: page, pageCurrent: 1, pageTotal: 1,
                             preedit: PreeditInput(text: ..., cursor: ...))  // UTF-8 byte offsets
CandidatePanel.shared.show(caretRect: rect, clientWindowLevel: Int(window.level.rawValue))
CandidatePanel.shared.hide()
CandidatePanel.shared.resetPlacement()    // new input context
```

* `caretRect` is what `IMKTextInput.attributes(forCharacterIndex:lineHeightRectangle:)` returns.
  `resolveCaretRect(cursorIndex:rectForIndex:)` asks again for earlier characters when an application
  answers with a zero rectangle.
* The caller decides when to hide (`mac/ime/README.md`, "Composition model" 3). A window without candidates but
  with a preedit is right: it shows the typed line.

## Where to find things

| Subject | File in `Sources/Layout` |
|---|---|
| Colours, colour schemes, high contrast | `Theme.swift` |
| Style and layout settings read from the runtime configuration | `CandidateStyle.swift` |
| Input types, labels, translations, one-line text | `CandidateModels.swift` |
| Rows, horizontal and vertical; row height | `CandidateLayout.swift` |
| The preedit line in the window | `PreeditLayout.swift` |
| 混输: the view of the line and its hint words; where its parts go | `MixedView.swift`, `MixedLayout.swift` |
| The expanded panel: the engine's view, its layout | `ExpandedPanel.swift`, `ExpandedLayout.swift` |
| The whole window: size, buttons, hover and click | `WindowLayout.swift` |
| Placement by the caret | `WindowPlacement.swift` |
| Glass | `PanelGlass.swift` |
| Skins: `skin_look`, slices, decorations, shadow | `SkinLook.swift`, `SkinGeometry.swift` |
| Windows font names to macOS families | `FontNames.swift` |
| Wheel and trackpad; the recommendation star; a JSON reader that keeps key order | `ScrollPaging.swift`, `Sparkle.swift`, `JSONValue.swift` |

| Subject | File in `Sources/AppKit` |
|---|---|
| The panel and its drawing view | `CandidatePanel.swift`, `CandidatePanelView.swift` |
| Text measurement, the font cache, system high-contrast colours | `AppKitText.swift` |
| The material behind the view | `PanelBackdrop.swift` |
| Decoding and caching a skin's pictures; the windows for what lies around the box | `SkinPictures.swift`, `SkinOverlays.swift` |
| Changes of the system's display options and appearance | `DisplayOptionsObserver.swift`, `AppearanceObserver.swift` |

## Decisions and their reasons

### Geometry

* **Units.** Everything is in points; one Windows pixel at 100 % is one point. Text sizes are converted as
  Windows does at 96 dpi (a 14 point font is 19 points tall), so the proportions stay those of Windows.
  `FontSpec.init(name:typographicPoints:)` is the one place to change that.
* **Whole numbers.** Measurements are rounded up, so no text is clipped by a rounded-down rectangle.
* **Axes.** Layout space has y down; placement uses AppKit's screen space, y up.
* **Visible frame.** The window is placed inside `NSScreen.visibleFrame`, not the whole screen, because the
  Dock and the menu bar are drawn over a floating panel. Its widest size is 80 % of that width, at most 960.
* **No jitter.** The side (above or below the caret) is kept while the window fits there, also when it is
  hidden and shown again. `resetPlacement()` or another screen forgets it.
* **Level.** One above the client window's level, never below `.floating`.

### Text

* **One line per row.** Each run of line breaks in a candidate is drawn as a space (`CandidateItem.onOneLine`);
  AppKit would start a new line. What is committed keeps its line breaks.
* **Fonts.** The configuration may hold a Windows face name. `FontNameMapper` takes an installed family of
  exactly that name, else the known macOS counterpart, else PingFang SC, Hiragino Sans GB or the system
  font. Fonts are made by *family*, because `NSFont(name:)` wants a face name. A font installed later is not
  noticed until `CandidateFontCache.shared.invalidate()`; the panel does not call it.
* **Row height.** One line of the candidate font, unless a glyph from a fallback font (emoji, symbols,
  Myanmar, Khmer) reaches lower; then all rows of the page grow. Not solved: glyphs that reach *above* or
  *left* of the line (Thai vowel marks, stacked marks, Tibetan) are clipped. The cure belongs in
  `CandidatePanelView.drawText`, not in the layout.
* **Preedit line.** The part being converted is set off by gaps, without a box. Keys the engine corrected are
  faded and struck through. A line wider than the window scrolls, with an ellipsis at the left.
* **Aux codes.** The code at the end of the typed text is coloured; one that matches nothing is in the error
  colour, and no candidate is highlighted.
* **Translations in the horizontal layout** stand under each candidate, wrapped at ten lines' width. In
  learning mode their lines never shrink while the window shows, so it does not jump as one types.

### Expanded panel (horizontal layout only)

The page is row 0; the candidates after it follow in five columns, up to five rows, scrolled with the
highlight. The panel keeps its width, rows and side while it is open. The closed bar always keeps room for
the button, so its width does not change when the button appears.

### The line of 混输

`CandidatePanel.update(mixed:mixedTexts:)` draws the line above the page, in place of the preedit: the typed
letters, the sentence, a hint row, and the words of a group while they are listed. It comes in every method while
the words of a sentence are edited, in Zhuyin as text alone. In the hint row `trouble` (a plugin that does not
work) takes the place of the notice, except `.loading` and `.starting`; one wider than the window loses its middle. The positions of
`CandidateMixedView` count UTF-16 units; one inside a character is taken to its edge.

* A long line wraps between two groups where it can. The room beside the focused group is always kept, so
  moving the focus moves no word to another row.
* The window gets no narrower until the line ends.
* The marks of changed words go after `playground.uni.mixed.changed_ms`; the same marks do not come back.
* The panel's accessibility label is the sentence while the line shows.
* A click on a group is reported to `onMixedGroupSelected`; without a handler the sentence takes no clicks, as
  on Windows.

### Scrolling

The wheel and the trackpad turn the page; with the expanded panel open they move the highlight. The
trackpad's step, 20 points, is a first guess. Turning the page with the wheel is a Mac addition.

### Glass

The window and the notice of a failed start (`mac/ime/App/PanelStatusIndicator.swift`) are a material under a
translucent layer of the theme's background colour. There is no setting for it.

* From macOS 26 the material is `NSGlassEffectView`, before that `NSVisualEffectView` (`.menu`). Both hosts
  are made once with the panel, never per key.
* The panel's light or dark appearance follows the theme's background, not the system.
* The built-in look keeps its solid highlight; other colour schemes get a translucent one.
* **"Reduce transparency" and "Increase contrast"** switch to an opaque window at once, without a restart;
  "Increase contrast" also uses the system colours. Information shown by colour alone gets a mark: a cross
  after an aux code that matches nothing.
* Contrast on macOS 27, measured with the real panel over dark, light and busy windows: text at least 7.9:1,
  grey translations at least 3.6:1. This depends on the material lifting a dark desktop. **macOS 14, 15 and
  26 have not been seen.**

### Skins

[docs/skins.md](../../docs/skins.md) describes the format. The panel draws the box; two click-through child
windows draw what lies around it. A skin has no material unless it asks for it (`glass`), and nothing of it
shows under "Increase contrast". Pictures are decoded and first drawn between the engine's crash-guard
calls (`mac/bridge/README.md`, "User skins").

### Recommendation star

It plays once (0.9 s) when a page shows a newly recommended word. With "Reduce motion" it is still.

## Snapshot tests

The renderer calls the view's `draw(_:)` with a bitmap context. It makes no window (a test checks this). The
scenes cover both orientations, the themes and high contrast, aux codes, corrected keys, the expanded panel,
glass, skins and the line of 混输.

* **Pixel checks** find clipped text, ink outside its rectangle, wrong colours and too little contrast.
* **Golden hashes** (`Snapshot/golden/hashes.txt`) compare whole pictures. Glyphs belong to the system, so the
  file has a section per macOS build and font set, and nothing is compared where there is no section for this
  machine. The test says which.
* After a deliberate change of the drawing, look at the pictures with `--png-dir <folder>`, then rewrite this
  machine's section with `--update-golden`. The other sections then fail on their machines until they are
  rewritten there; the one of build 26B131 is out of date in this way.
* A material cannot be rendered off screen, so the glass scenes draw over fixed colours that stand for it.
* `SNAPSHOT_SWIFT_FLAGS="-O -sanitize=thread"` builds the suite under ThreadSanitizer.

They do not show whether the look is pretty, how the glass looks, hover, or how the real panel behaves over
full-screen applications.
