# Candidate window (macOS)

The candidate window of the macOS input method: layout, colours and window placement as pure
Swift, and a non-activating `NSPanel` that draws them. It replaces `ui/` of the Windows build
(`theme.cc`, `layout.cc`, `window_position.cc`, the layout and preedit parts of
`candidate_window.cc`, and the drawing of `d2d_renderer.cc`).

```
Sources/Layout/   pure: Foundation + CoreGraphics value types, no AppKit, no fonts, no windows
Sources/AppKit/   CandidatePanel, CandidatePanelView, CoreText measurement, the font cache
Tests/            test runner and tests of Sources/Layout (no XCTest)
Snapshot/         off-screen renderer of CandidatePanelView, pixel tests, golden hashes, font tests
build_and_test.sh builds and runs the layout tests (and type-checks the AppKit part)
```

## Build and test

Only `xcrun` and the macOS SDK are needed (Xcode, or its command line tools): no Xcode project, no
XCTest, no SwiftPM.

```sh
mac/candidate/build_and_test.sh              # output in build-mac/candidate (git-ignored)
mac/candidate/build_and_test.sh /some/dir    # another build directory
```

It runs two commands, which can be run by hand from the repository root:

```sh
SDK="$(xcrun --sdk macosx --show-sdk-path)"
FLAGS="-sdk $SDK -swift-version 6 -target arm64-apple-macosx14.0 -warnings-as-errors"

# 1. the AppKit part must type-check (Snapshot/ builds and runs it)
xcrun --sdk macosx swiftc $FLAGS -typecheck mac/candidate/Sources/Layout/*.swift mac/candidate/Sources/AppKit/*.swift

# 2. layout + tests, then run (the argument is the repository root: two tests read data/*.json)
xcrun --sdk macosx swiftc $FLAGS -Onone -o build-mac/candidate/candidate-tests \
    mac/candidate/Sources/Layout/*.swift mac/candidate/Tests/*.swift
build-mac/candidate/candidate-tests "$PWD"
```

Exit status 0 when every test passes. If `test/mac/candidate/*.swift` exists (local, git-ignored
tests) the script compiles it in with `-D HAS_LOCAL_TESTS`, and `Tests/main.swift` then calls
`registerLocalTests()`.

The sources are meant to be compiled into the input method's own Swift module (all types are
internal); both Swift 5 and Swift 6 language modes compile.

## What is where

| File | Port of | Contents |
|---|---|---|
| `Layout/JSONValue.swift` | | A JSON reader that keeps key order (themes.json is read in file order) |
| `Layout/Theme.swift` | `theme.cc`, colour code of `config.cc` | `RGBColor` (0xBBGGRR), `Theme`, `SchemeColors` fallback chain, `ThemeCatalog`, high-contrast palette |
| `Layout/CandidateStyle.swift` | `LayoutConfig`, style keys of `config.cc` | `CandidateStyle`, `LayoutConfig`, automatic width limit |
| `Layout/CandidateModels.swift` | `candidate*.h`, `render_context.h` | input types, labels, glosses, `TextMeasuring` |
| `Layout/CandidateLayout.swift` | `layout.cc` | horizontal and vertical rows; `TextExtentMeasuring`, the row height for fallback glyphs |
| `Layout/FontNames.swift` | | `FontNameMapper`: Windows face names to macOS families |
| `Layout/PanelGlass.swift` | | (macOS only) the glass look: the surface chosen by `DisplayOptions`, the appearance of a theme, the scrim, the veils, `Theme.forGlass()`, the corner radius per path |
| `Layout/SkinLook.swift` | `skin_look.h` | `skin_look` of the runtime configuration: pictures, shadow, colours with alpha; `Theme.applying` |
| `Layout/SkinGeometry.swift` | `skin_placement.cc`, `skin_layers.cc`, `skin_images.cc` | nine slices, where decorations and the shadow go and when they hide, the shadow's pixels |
| `Layout/PreeditLayout.swift` | `candidate_window.cc` | the preedit line inside the window: gaps, corrected keys, the cursor, scrolling |
| `Layout/ExpandedPanel.swift` | `expanded_panel.h` (engine), `expanded_layout.h` | the expanded panel's view from the engine (`ExpandedPanelInput`), its actions (`ExpandedPanelAction`), limits, the engine's count of a comment's width |
| `Layout/ExpandedLayout.swift` | `expanded_layout.cc` | the open panel: cells in columns, spans, labels on the highlight's row, the translation band, scrolling, the button and the scroll bar |
| `Layout/WindowLayout.swift` | `candidate_window.cc` | whole window: size, page buttons, the panel's button, hover and click; `CandidateWindowMemory`, what the window keeps between frames |
| `Layout/WindowPlacement.swift` | `window_position.cc` | below / above the caret, screen clamping, the panel's rows by the caret, caret rectangle fallback |
| `Layout/Sparkle.swift` | `sparkle.h`, `update_sparkle` / `tick_sparkle` | the recommendation star's shape over its 0.9 s animation, and when it plays |
| `AppKit/AppKitText.swift` | | `CandidateFontCache` (mapper + font descriptors), `AppKitTextMeasurer`, system high-contrast colours |
| `AppKit/CandidatePanel*.swift` | `d2d_renderer.cc`, window procedure | `CandidatePanel`, `CandidatePanelView` |
| `AppKit/PanelBackdrop.swift` | | the panel's content view: the material (NSGlassEffectView or NSVisualEffectView) behind the drawing view, made once |
| `AppKit/SkinPictures.swift` | `skin_images.cc`, `skin_painter_impl.cc` | decoding (limits, no links, EXIF), composing and caching a skin's pictures under the crash guard; `SkinPass`, what a skin decides in a layout |
| `AppKit/SkinOverlays.swift` | `skin_layers.cc` | the two click-through child windows: shadow and decorations behind the box, decorations in front |
| `AppKit/DisplayOptionsObserver.swift` | | "Reduce transparency" and "Increase contrast" as `DisplayOptions`, and the notification of a change |

## Using it

```swift
// once, and on every configuration change
let style = CandidateStyle(config: JSONValue.parse(runtimeConfigJSON)!)   // style, layout, theme
let catalog = ThemeCatalog(json: themesJSONData) ?? ThemeCatalog()        // data/themes.json
CandidatePanel.shared.configure(style: style, catalog: catalog)
CandidatePanel.shared.onCandidateSelected = { index in /* page position, 0-based */ }
CandidatePanel.shared.onPageRequested = { direction in /* .previous / .next */ }
CandidatePanel.shared.onCandidateHovered = { index in /* Int? */ }

// per key
CandidatePanel.shared.update(page: page, pageCurrent: 1, pageTotal: 1,
                             preedit: PreeditInput(text: ..., cursor: ...))  // UTF-8 byte offsets
CandidatePanel.shared.show(caretRect: rect, clientWindowLevel: Int(window.level.rawValue))
CandidatePanel.shared.hide()
CandidatePanel.shared.resetPlacement()    // new input context
```

`caretRect` is what `IMKTextInput.attributes(forCharacterIndex:lineHeightRectangle:)` returns, in
screen coordinates. `resolveCaretRect(cursorIndex:rectForIndex:)` asks again for earlier characters
when an application answers with a zero rectangle.

A window with neither candidates nor a preedit should be hidden by the caller (the Windows window
drew the product name there).

## Decisions and differences from Windows

* **Units.** Everything is in points; one Windows pixel at 100% scaling is one point. Nothing is
  scaled by a DPI. Text sizes are converted the way Windows does at 96 dpi, `MulDiv(points, 96, 72)`
  (a 14 point font is 19 points tall), so the proportions of the margins, gaps and fonts stay those
  of the Windows window (`FontSpec.init(name:typographicPoints:)`). Change that one function to
  make the text smaller or larger.
* **Whole numbers.** Text measurements are rounded up to whole points before use, so rectangles
  are whole numbers as in the GDI layout and text is never clipped by a rounded-down rectangle.
* **y axis.** Layout space has its origin at the top left, y down, like the Windows window
  (the view is flipped). Placement uses AppKit's screen space, y up, window origin at the bottom
  left: "below the caret" is a smaller y.
* **Placement bounds.** The screen is the one the caret overlaps most (by frame). The window is
  placed and clamped inside that screen's *visible* frame (`NSScreen.visibleFrame`, passed as
  `usable:` to `CandidatePlacementTracker.place`): the Dock (level 20) and the menu bar (level 24)
  are drawn over a floating panel (level 3), so a window clamped to the whole frame, as Windows
  does with the monitor rectangle under the topmost taskbar, would be hidden behind them. A caret
  near the Dock therefore flips the window above the line. `CandidatePanel.usableAreas()` is the
  one place to change this.
* **Screen width.** The width limit of the layout (80 % of the screen, at most 960) uses the width of
  the usable area of the caret's screen (`layoutScreenWidth` with `usable:`, the visible frame, as
  Windows 1.8.3 uses the work area); `show` and `move` lay out again when the caret goes to a screen of
  another width. A skin's decorations are hidden by the same area.
* **Scroll wheel.** The wheel and the trackpad turn the page (`PageScrollAccumulator`: a classic
  wheel notch is one step, a precise device gathers 20 points per step, momentum is ignored, down is
  the next page). While the expanded panel is open a step moves the highlight by one candidate
  instead (`ExpandedPanelAction.step`, given to `onExpandedPanelAction`), as Windows 1.8.3 does with
  its wheel. Windows has no other wheel handling; the paging is a macOS addition. The step size is a
  first guess and needs a feel test on a real trackpad.
* **Mode indicator.** `calculateIndicatorOrigin` gives the position of the 中 / 英 panel with the same
  rules (no side memory).
* **No jitter.** The side (above / below) is kept while the window fits there, also when the
  window is hidden and shown again; it is forgotten by `resetPlacement()` and when the caret
  goes to another screen. Results are snapped to device pixels.
* **Fonts.** The configuration still says "Microsoft YaHei UI". `FontNameMapper`
  (`Layout/FontNames.swift`, pure) turns a Windows face into a macOS *family*, in this order: a family
  of exactly that name that is installed (a user who has Microsoft YaHei, or typed "Menlo"); the first
  installed counterpart of a known Windows face (Microsoft YaHei UI / YaHei / DengXian to PingFang SC,
  SimSun to Songti SC, SimHei to Heiti SC, KaiTi to Kaiti SC, FangSong to STFangsong, Segoe UI and the
  other Latin UI faces to the system font, Segoe UI Emoji to Apple Color Emoji, Segoe UI Symbol to Apple
  Symbols, Consolas to Menlo, Arial to Arial, and the Traditional Chinese, Japanese and Korean faces);
  otherwise PingFang SC, then Hiragino Sans GB, then the system font. "Light" and "Semibold" variants
  keep their weight. The machine is asked through one closure (`CandidateFontCache` gives it the
  families of CoreText's font manager, read once and again after `invalidate()`); the tests give a set.
  The font is made from a font descriptor *by family*: `NSFont(name:)` wants a face name
  ("PingFangSC-Regular"), so a Mac face name that is not a Windows name is used as typed. The cache
  does not notice fonts that are installed later: call `CandidateFontCache.shared.invalidate()` (the
  panel does not yet). Measurement and drawing use the same fonts. The macOS settings overlay
  (`mac/package/default.mac.json`) names PingFang SC; the mapper makes the Windows name work too.
* **Row height and fallback glyphs.** One row is one line of the candidate font high, as on
  Windows, unless a candidate (or comment, or translation) has glyphs that reach lower than that line:
  an emoji, a symbol, Myanmar or Khmer text drawn by a fallback font, any of them in a Latin font such
  as Menlo. `AppKitTextMeasurer.drawnHeight` measures the ink with CoreText
  (`TextExtentMeasuring`), and `rowHeight` in `CandidateLayout.swift` makes all rows of the page that
  tall, so the text rectangles, which are also the clip rectangles of the view, hold the glyphs. A page
  of plain Chinese keeps the old row height exactly. Not fixed: glyphs that reach *above* the top or
  *left* of the line (Thai vowel marks, stacked combining marks, Tibetan; also emoji in a Latin font
  below about 9 points). The view draws each text at the top left corner of its rectangle and clips to
  it, so no rectangle can hold them; the cure is in `CandidatePanelView.drawText` (draw with CoreText
  at a baseline and clip to a rectangle larger than the text rectangle), not in the layout.
* **Hover colour, divider, cursor** are the Direct2D ones. The corner radius of the window and of
  the highlights is the Direct2D one (the radius, not the GDI diameter).
* **Recommendation star.** As on Windows, when the page shows a newly recommended word the star
  pops in with a turn and twinkles once (0.9 s, a frame every 30 ms), then stays still; the same
  word on a later page does not play again. With the system's "Reduce motion" the star is at rest at
  once (an addition: the Windows window does not read that setting). The layout does not change.
  Not ported: the soft glow behind the star and the blue-to-purple fill of a star that is not
  highlighted (it is plain purple here).
* **Glass.** The window and the 中 / 英 indicator (`mac/ime/App/PanelStatusIndicator.swift`) are glass:
  a material under a scrim, which is the theme's background colour at 0.60 (light themes) or 0.50 (dark
  themes) opacity (`PanelGlass`, a first value to be tuned by eye). There is no option for it. Details:
  * *Material.* macOS 26 and later: `NSGlassEffectView`, style `.regular`, the drawing view as its
    content view (compiled only with an SDK that has it, `#if compiler(>=6.2)`, and used where
    `#available(macOS 26.0, *)`). macOS 14 and 15 (and macOS 26 with an older SDK): `NSVisualEffectView`,
    material `.menu`, behind the window, state active, its corners cut by a stretchable mask image.
    `PanelBackdrop` makes the container and both hosts once with the panel (never per keystroke) and
    only moves the drawing view from one host to the other when the display options change. The drawing
    view always has the size of the container; the panel's `invalidateShadow()` after every layout is kept.
  * *Appearance.* The panel takes `aqua` or `darkAqua` from the luminance of the theme's background
    (light theme: light material, whatever the system is), not from the system.
  * *Selection.* The built-in look keeps its solid accent pill (see below). Any other colour scheme gets a
    soft veil (black 10 % on a light theme, white 19 % on a dark one) instead of the solid pill, the hover
    half of that, the word and the label in the text colour and the comment and gloss in a stronger grey
    (halfway to the text colour); its recommended row keeps a blue-to-purple wash, stronger when selected.
  * *Radius.* 12 on the glass path, the configured 4 on the opaque path.
  * *Reduce transparency and Increase contrast* (`NSWorkspace.accessibilityDisplayShouldReduceTransparency`
    / `...ShouldIncreaseContrast`) give exactly the drawing of the Windows build: opaque, the radius of the
    configuration, the system appearance, and with Increase contrast the system colours. The panel reads
    them at every layout and listens to `accessibilityDisplayOptionsDidChangeNotification`
    (`DisplayOptionsObserver`), so a change shows at once, without a restart. The indicator reads them each
    time it shows.
  * *Contrast.* Measured with the real panel over a black, white, red and blue window and a busy
    picture on macOS 27 (glass path; the visual effect path, forced, gave the same order): on the free
    window the grey gloss has at least 3.75:1 and the text at least 7.9:1; on the selected row the
    stronger grey has at least 3.6:1 (3.0 without it, 2.6 under the dark theme on a bright desktop). Without a material at all (the window as transparent as the scrim leaves it) the
    grey gloss of a light theme over a black desktop would be 2.1:1, so the numbers depend on the
    material lifting a dark desktop; that has not been seen on any system but macOS 27.
  * **Not verified on macOS 14, 15 and 26.** The glass path was written against the headers of the
    macOS 27 SDK and run on macOS 27 only; the `NSVisualEffectView` host was run on macOS 27 too (forced),
    which says nothing of how macOS 14 and 15 draw `.menu`. The fallbacks are written carefully
    (`#available`, an SDK without `NSGlassEffectView` still compiles) but nobody has seen them on those
    systems.
* **Built-in look** (`moon_light` / `moon_dark` without a skin, as Windows 1.8.0): the colours of
  `data/themes.json` and `GlassColors` of the Windows build, labels at 80 % and comments at 74 % of the
  candidate size on its baseline, the solid accent pill on glass and without it. The Mac glass and radius
  stay.
* **Preedit line** (Windows 1.8.3). No box around the part being converted: it is set off by
  `preedit_boundary_gap` on each side where there is text beside it, and the four
  `preedit_highlight_*` keys and the scheme's `preedit_active_*` colours are read no more. Keys the
  engine corrected (`PreeditInput.correctedStart` / `correctedEnd`, issue #64) are drawn at half the
  preedit colour's alpha and struck through (with "Increase contrast", every key is in the preedit
  colour and the corrected ones keep only their line). A line wider than the window scrolls so that
  its end, or the cursor, shows, with an ellipsis at the left (#61). The line is as tall as a row and
  the cursor is 80 % of the text high, centred on it.
* **Translations in the horizontal layout** (Windows 1.8.3). Under each candidate, from its label, all
  senses, wrapped at ten lines' width of the gloss font (a sense's label stays with its word, the dot
  with the word before it, Chinese breaks anywhere); every box of the page is as tall as the longest. In
  learning mode (a `learning` target in the configuration) one line is kept from the start, and the
  lines never shrink while the window shows, so the window does not jump as one types.
* **Expanded panel** (Windows 1.8.3, issue #69; horizontal only). While the engine allows it the bar
  keeps 16 points for a chevron button after the page buttons, whether the button shows or not (#81).
  Open, the window shows the page as row 0 and the candidates after it in five columns of equal cells
  (6 units each, a unit the width the engine counts for half a Chinese character, at least
  `expanded_cell_min_width`), a long candidate over two or more cells and cut in the middle with its
  last character kept; numbers only on the highlight's row; up to five rows, scrolled with the highlight,
  a scroll bar beside the rows; in learning mode the highlight row's translations in a band under it.
  The panel keeps its width, its rows and its side of the caret while it is open, and takes fewer rows
  (at least two) where the screen has no room for five. `CandidatePanel.update(..., expanded:)` takes
  the engine's view; `onGlobalCandidateSelected` and `onExpandedPanelAction` give back a click on a
  candidate after the page and the button, wheel and step actions.
* **Aux codes.** The code at the end of the typed text is coloured; one that matches nothing is in the
  error colour, the candidates are grey and none is highlighted; with "Increase contrast", where colour
  may not tell, a cross follows the code.
* **Skins** (`docs/skins.md`). The panel draws the box (background picture, highlight picture, icon) and
  owns two child windows for what lies around it. A skin has no material unless it asks (`glass`), no
  system window shadow, and nothing of it under "Increase contrast". Pictures are decoded when the skin
  is taken, between the engine's crash-guard calls; so is the first drawing of each part.
* **Not ported:** the DPI code, GDI renderer, high-contrast detection through Win32 (replaced by
  "Increase contrast", `HighContrastPalette.current`), dragging the window, owner windows, the
  minimised-window and DWM cloaking handling. The closed horizontal bar does not wrap
  to a second line in the Windows window either: a candidate that does not fit ends the row and
  `row0Count` tells how many of the page are shown (`rows.count` also counts the open panel's cells).
* **Preedit cursor width** is 2 points: Windows reads the system caret width, which macOS has not.
* **Level.** The panel goes one above the client window's level and never below `.floating`.

## Snapshot tests (`Snapshot/`)

```sh
mac/candidate/Snapshot/build_and_test.sh                 # about 30 s; 67 tests, nothing on the screen
mac/candidate/Snapshot/build_and_test.sh /tmp/dir --png-dir /tmp/png   # also write every scene as PNG
mac/candidate/Snapshot/build_and_test.sh /tmp/dir --update-golden      # rewrite this platform's hashes
mac/candidate/Snapshot/mutations.sh                      # break the product code on a copy, see what catches it (65 mutations, minutes)
```

`SnapshotRenderer` makes a `CandidatePanelView`, gives it a layout, and calls its `draw(_:)` with a
Core Graphics bitmap context (sRGB, premultiplied RGBA, 2x or 1x, grayscale font smoothing fixed, a
transparent 8 point margin around the window). It creates no `NSApplication`, no `NSWindow` and no
`NSPanel` and orders nothing front (a test checks that the process has no window), so it runs
without touching the screen. Scenes (`SnapshotScenes.swift`) are built the way the panel builds
them: `calculateCandidateWindowLayout` with `AppKitTextMeasurer`, the colours from `data/themes.json`.

The matrix is vertical / horizontal x moon_light / moon_dark / high contrast (a fixed palette: white on
black with a cyan highlight) x plain / comment / gloss / emoji / long text / preedit line / page
buttons: 42 scenes, and 10 more (fallback glyphs at 8, 14 and 24 points, Segoe UI, SimSun and Consolas
as the font name, the 1x scale, a middle page), 14 with an aux code (matching and not), 12 with
corrected keys or a scrolled preedit line, and 17 of the expanded panel (closed, open, scrolled and
learning in the three themes, open under a preedit line, and four on the glass path). The assertions,
all on pixels:

* the margin around the window is fully transparent, the corner is rounded off, the border pixel has
  the border colour, free space has the background colour;
* the highlighted row has the highlight colour (at least half of its pixels) and the other rows the
  background; every label, text, comment and gloss rectangle holds ink; ink is only inside those
  rectangles (the rounded corners aside); the free part of the window (away from rows, page buttons
  and the preedit part) is exactly the background;
* the glyphs of every element, drawn alone without a clip, fit its rectangle at the top, left, right
  and bottom; and a copy of the layout with every text rectangle 24 points wider and taller (same
  origins) draws the *same pixels*, so nothing was clipped at the right or bottom edge;
* emoji rows contain coloured pixels; the preedit line has no box (the background shows around the
  part being converted), a cursor of the right colour and the divider line; corrected keys are faded
  and struck through; a scrolled line starts with the ellipsis and ends with the last key inside the
  margin; the panel's chevron points down when closed and up when open, in the page arrow colour, and
  its scroll bar has a thumb darker than the track, lower when scrolled; labels show on the highlight's
  row only; the page buttons draw a glyph inside their rectangle, the previous
  button in the disabled colour on the first page and the next in its colour (red / green / blue test
  theme);
* the system high-contrast colours (`HighContrastPalette.systemColors`) differ between Aqua and Dark
  Aqua, and are opaque; the AppKit measurer's `drawnHeight` covers the ink of 12 sample strings in 5
  fonts at 3 sizes; rendering twice gives the same hash.

**Glass scenes** (`GlassSnapshotTests.swift`, 40 more scenes): the harness cannot render a material
(`NSGlassEffectView` and `NSVisualEffectView` need a window and the compositor), so the view draws on the
glass path over a fixed colour, clipped to the window outline, as the material is, and the view's own
drawing is laid over it as a layer of its own, as in the window. The fixed colours (`SceneBackdrop`) are what
the glass of macOS 27 turned a black, white, red and blue desktop into, measured once with the real panel;
`busy` is stripes of the four. They are stand-ins for the pictures, the hashes and the contrast checks, not a
model of any system's material. The scenes: both orientations x light / dark theme x every content over
the blue one, the gloss content over each of the five, and recommended rows (selected and not). The
checks are those of the opaque scenes, with the expected colours laid over the stand-in (window colour,
border, selected row, free zone, ink, clipping), the corner radius (12 against 4), the selection (the
solid pill in the built-in look, a veil with dark text under another scheme name), the contrast of every text role over
each stand-in (text 4.5:1, grey gloss and page buttons 3:1, also on the selected and the hovered row and
under the recommendation wash), a part that is drawn again does not double the scrim, and a view that goes
back to the opaque path draws what a new one does. The container (`PanelBackdrop`) is tested without a
window: the opaque container holds the content alone; the visual effect host (forced, as on macOS 14 and 15)
has material `.menu`, behind-window blending, state active and a stretchable mask, and the content has the
container's size after every resize; the Liquid Glass host is checked in a child process of the runner
(`--liquid-glass-check`), because making an `NSGlassEffectView` creates the `NSApplication`, which this
process must not have. `DisplayOptionsObserver` is tested with a notification center of its own. The
decisions (appearance by luminance, scrim, veils, fallback, radius) are also unit tests in `Tests/GlassTests.swift`.

**Skinned scenes** (`SkinSnapshotTests.swift`, 15): the configurations the engine gives for the two
templates and for a skin with every kind of picture, the box drawn by the view between the pictures of the
two child windows, composed as they lie on the screen. Checked on pixels: pictures, shadow, decorations and
their hiding, no seam in a nine-sliced picture, no clear pixel in the box, "Increase contrast", glass, the
crash guard, decoding limits and EXIF turns. The child windows themselves and the panel's relayout are
checked in a child process (`--skin-window-check`) with a parent far off screen that is never ordered in.

Golden hashes (`golden/hashes.txt`) are SHA-256 of the pixels of all 150 scenes. Glyph rasterisation
belongs to the OS, so the file has one section per "macOS build, architecture, font of the default
name" and a scene is only compared when this machine has a section; otherwise the test prints that
it compared nothing and the pixel assertions still run. `--update-golden` writes this platform's
section and no other. The glass scenes were added on one build only: on a machine whose build has
another section, nothing is compared (each section was last written on one machine). The 1.8.3 drawing
(no preedit box, horizontal translations, the expanded panel) was written into one section only; the
other sections still hold the 1.8.0 hashes of the scenes it changed and fail there until they are
written again with `--update-golden` on such a machine. `SNAPSHOT_SWIFT_FLAGS="-O -sanitize=thread"` builds the suite under ThreadSanitizer (the
font cache test runs 8 threads). Most of the mutations of `mutations.sh` are caught without the
golden hashes; red/blue swapped in `RGBColor(bgr:)` only by the hashes, because the pixel assertions
take their expected colours from the same theme. Not known: how the
hashes behave on Intel, or on another machine with the same build (a different font set changes the
section key only when the PingFang SC family is missing).

What the snapshots do **not** cover: the real `NSPanel` on screen (level, shadow, non-activation, ordering over
full-screen apps), placement on real screens, mouse hover and clicks (the view's hover state is
private; hover colours are not drawn), the star's animation on a real screen (the frames are drawn
into bitmaps; the hover colours of the glass path are tested as colours only), the Retina edge colours of a real window
(the renderer draws into an sRGB bitmap with font smoothing off; a window uses the display profile and
the user's smoothing setting), fonts other than the system's (no Microsoft YaHei, SF Mono), dark and
light *system* appearance of the window (the colours come from the theme, not from the appearance), the
material itself (the glass scenes draw over a stand-in colour: how the glass looks, and the contrast
that comes from it, was only seen on macOS 27, in screenshots of the real panel), the glass path on macOS
14, 15 and 26, and whether the look is *right*: the pixel tests say the drawing is consistent and unclipped, not that
it is pretty. Use `--png-dir` and look at the pictures.

## On a real screen

With an installed input method, candidates, paging, selection and placement by the caret work in
Notes, TextEdit, Typora and Pages, and typing works in a browser, Terminal and WeChat. Not checked on
a real screen: hover without activation, the colours of the Retina edges, the panel over full-screen
applications and Spotlight, the row height for fallback glyphs and the font mapping.

The glass look (see "Glass" above) was driven with the real `CandidatePanel` and the real indicator in a
scratch program, not as an installed input method, on macOS 27: glass over a black, white, red, blue and a
busy window in both themes, the display options turned on and off while the window showed (by posting the
notification and giving the panel its own reader of the options, not by changing the system setting),
a keystroke while it showed, the visual effect host forced. Not checked at all: macOS 14, 15 and 26, the
system setting itself, the glass over a full-screen application, the window shadow with the glass, and
how it reads for someone who looks at it every day.
