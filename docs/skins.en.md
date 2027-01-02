# Skins

**English** | [中文](skins.md)

A skin changes how the **candidate window** looks: colors, spacing, font, a background picture, a
picture for the selected candidate, an icon on the preedit line, a shadow and small pictures around
the window. The settings window, the input method's menus, the voice input bar and the font size are
not affected. A skin is data only (one JSON file and a few pictures); it contains no code.

The format is the one of the Windows version: the same skin folder or `.zip` works on both.

## Using a skin

In Settings > Skins, under "Choose a skin":

- **Change the skin**: pick a skin and press "Use" (or double-click it); the candidate window changes
  at once. "Zhiyi Light" and "Zhiyi Dark" are built in and cannot be renamed or deleted.
- **Follow the system**: with "Follow the system's light / dark appearance" on, the buttons become
  "Use in light mode" and "Use in dark mode"; choose one skin for each.
- **Import…**: choose the skin's `.zip`. When you already have a skin of that name, replace it or keep
  both. Press "Use" after importing.
- **Rename…**: at most 40 characters; only the name shown changes. **Delete**: the folder goes to the
  Trash and can be put back.
- **Refresh**: read the skins again after changing the folder yourself. **Open skins folder**: opens it
  in the Finder.

Where a skin gives spacing and corner sizes, they win over your settings; the font size stays yours.
When the chosen skin is missing, the built-in look is used.

Skins you install are in `~/Library/Application Support/ZhiyiIME/skins/` (in the new place if you
changed the data location). The folder name is the skin's id (lower-case a-z, digits and `. _ -`, at
most 64 characters). The export on the Dictionary page takes them along; importing a backup keeps a
skin this Mac already has under the same id.

Pictures in a skin may be under copyright; check where they come from before sharing or using them.

## The command line tool

`zhiyi-skin` is inside the application. It does the same, and checks skins you make:

```sh
skin="/Library/Input Methods/ZhiyiIME.app/Contents/Helpers/zhiyi-skin"

"$skin" import ~/Downloads/paper.zip    # check and install
"$skin" list                            # the installed skins, * marks the one in use
"$skin" apply paper                     # use it
"$skin" reset                           # back to the built-in look
```

| Command | What it does |
| --- | --- |
| `new <path or id> [--template basic\|figure]` | New skin from a template. A bare id goes into your skins folder; write `./id` for the current folder |
| `validate <folder or id> [--json] [--strict]` | Check `skin.json` and the pictures |
| `apply <folder, id, @light or @dark>` | Use the skin in light and dark mode alike; a folder from elsewhere is copied into your skins folder first |
| `import <zip or folder> [--id id] [--replace\|--rename]` | Check and install into your skins folder (a zip, a skin folder or a `skin.json`). A taken id fails by default and suggests a free one; `--replace` moves the old skin to the Trash, `--rename` picks a free id |
| `remove <id> [--reset]` | Move one of your skins to the Trash; one in use needs `--reset` (back to the built-in look first) |
| `rename <id> <name>` | Change the skin's display name (`skin.json` is not touched) |
| `reset [--light\|--dark]` | Back to a built-in look; without the option the current light / dark stays |
| `list [--json]` | The two built-in looks (`@light`, `@dark`) and the installed skins |
| `where` | Your skins folder |
| `help` | Usage |

Exit codes: 0 fine (warnings allowed), 1 warnings with `--strict`, 2 error. Only `apply`, `import`,
`remove`, `rename`, `reset` and `new` with a bare id change your data. `import` takes only
`skin.json`, PNG / JPEG pictures and short notes (`.md`, `.txt`); other files are never written to
disk. `remove` and `import --replace` only move a folder to the Trash. `apply` needs the input
method to be running. When it replaces an earlier copy of a skin with the same id, the replaced
files are kept in `skins/.<id>.previous/`.

## Making a skin

1. `"$skin" new ./my-skin` makes one from a template (add `--template figure` for the one with a
   figure).
2. Edit `skin.json` and the pictures.
3. `"$skin" validate ./my-skin` checks it.
4. `"$skin" apply ./my-skin` uses it; type and look. Repeat 2 to 4 after changes.

There is no `preview` command on macOS (Windows has one): you see a skin only by using it.

The `AGENTS.md` in each template is written for AI coding agents: let the agent work in the skin's
folder.

## skin.json

UTF-8, at most 64 KB. The machine-readable format:
[data/skins/spec/skin.v1.json-schema.json](../data/skins/spec/skin.v1.json-schema.json).
Unknown keys give a warning and are ignored. Lengths are in DIP; on a Mac one DIP is one point
(two pixels on a Retina display).

```json
{
  "schema_version": 1,
  "name": "Paper and ink",
  "base": "moon_light",
  "candidate": {
    "colors": { "background": "#FDF8EE", "text": "#3A3027", "highlight_background": "#B8651B",
                "highlight_text": "#FFFFFF" },
    "geometry": { "corner_radius": 10, "padding": { "x": 12, "y": 10 } },
    "shadow": { "color": "#00000030", "blur": 12, "offset": [0, 3] },
    "layouts": { "vertical": { "geometry": { "min_width": 200 } } }
  }
}
```

### Top level

| Key | Meaning |
| --- | --- |
| `schema_version` | Required, `1` |
| `name` | Required, at most 40 characters |
| `name_en`, `version`, `author`, `description`, `license`, `$schema` | Optional |
| `base` | The built-in theme that supplies colors you do not give: `moon_light` (default) or `moon_dark`. Choosing the skin also sets the candidate window's light / dark mode to it. The colors are the opaque ones of these two themes, not the glass of the present built-in look |
| `glass` | Optional. `true` puts the candidate window on the system's translucent material, as the built-in look; the opacity of `colors.background` is how strong the tint over it is (an opaque color gives 70% in light mode, 75% in dark mode). With "Reduce transparency" there is no material and the box is opaque in the colors of `base`. Default `false` |
| `candidate` | The look of the candidate window (below) |

Merge order: `candidate` → `candidate.layouts.horizontal` / `vertical` (by candidate layout).
Objects merge key by key, other values and arrays replace, `null` removes (back to the default).

A skin is one look, with no light / dark variants (the old `variants` key is ignored with a warning).
For both a light and a dark look make two skins; the dark one has `"base": "moon_dark"` and gives
every color it uses. Then turn on "Follow the system's light / dark appearance" on the Skins page and
choose one for each.

### candidate

- `font`: `{ "family": "name", "fallback": ["other", …] }`, the first one installed on this Mac;
  the size stays. Windows font names (`Microsoft YaHei`, `KaiTi`, `Consolas`) are not macOS fonts:
  for a skin that should suit both, add Mac families to `fallback` after the Windows ones
  (`PingFang SC`, `Songti SC`, `Kaiti SC`, `Menlo`).
- `colors`: `#RGB`, `#RRGGBB`, `#RRGGBBAA` or `transparent`. **The alpha comes last** (`#RRGGBBAA`),
  not Android's `#AARRGGBB`: `#80FF0000` here is fully transparent (alpha `00`) and shows nothing.
  `validate` warns when a color that paints text or a background (`background`, `text`, `label`,
  `comment`, `preedit_text`, `highlight_*`, `hover_background` and so on) has alpha `00`; write
  `transparent` if that is what you want. `validate` does not check contrast: look at every color
  combination while typing (the text must read on light and dark parts alike).
  - Box: `background`, `border`
  - Candidates: `text`, `label` (numbers), `comment` (comments and translations)
  - Selected: `highlight_background`, `highlight_text`, `highlight_label`, `highlight_comment`
  - Preedit line: `preedit_text`, `preedit_separator`, `preedit_caret`. The legacy fields
    `preedit_active_background` and `preedit_active_border` are accepted but no longer drawn.
  - Other: `hover_background`, `divider`, `page_arrow`, `placeholder_text`, `recommend_start`,
    `recommend_end` (the sparkle, wash and gradient of the recommended candidate; take them from
    the skin's accent color, not the default blue and purple)
- `geometry` (what you leave out follows the user's layout): `corner_radius` 0–32, `border_width`
  0–4, `padding` {x, y} 0–300, `preedit_gap` 0–40, `candidate_gap` / `row_gap` / `label_gap` 0–60,
  `highlight_padding` {x, y} 0–24, `highlight_corner_radius` 0–16, `min_width` 0–2000, `max_width`
  0–4000 (0: automatic). `row_gap` is the gap between rows in the vertical layout and between the
  rows of the panel that Down opens in the horizontal layout.
- `expanded`: the panel of more candidates that Down opens in the horizontal layout. Its one
  key is `cell_min_width` (0–400 DIP, the narrowest cell; a cell always holds its number and three Chinese characters,
  the width when left out or 0). The
  vertical layout has no such panel, so write it under `layouts.horizontal`, for example
  `"layouts": {"horizontal": {"expanded": {"cell_min_width": 72}}}`. The panel takes its colors,
  corners and so on from the horizontal candidate box.
- `background_image`: `{ src, scale, slice, opacity }`. `slice` is the nine-slice
  `[top, right, bottom, left]` in image pixels; opposite sides may not add up to more than the
  image (for a picture 192 pixels wide, 96 on the left and right is the largest valid value; 100
  gives "the slices are larger than the image"). **Without `slice` the whole picture is stretched
  over the box**, corners and all (`validate` warns). `scale` is image pixels per DIP (1–4; 2 for
  art drawn at twice the size); a missing or wrong `scale` is not reported, the picture is just
  drawn at its pixel size and its frame is several times thicker than designed. Also give an opaque
  `colors.background` close to the picture: some places draw colors only. How the picture is drawn
  (worth knowing when you draw and tune it) is under "Details of pictures" below.
- `highlight_image`: `{ src, scale, slice }`, for the selected candidate, also when it is the
  recommended one (the recommendation then shows as a light wash and a star on the picture).
- `preedit_icon`: `{ src, scale, width, height, gap }`, left of the preedit line (at most 64 DIP). The window of mixed typing
  has no preedit line and does not show it.
- `shadow`: `{ color, blur 0–32, offset [x, y] (±16) }`.
- `decorations`: pictures around the box, at most 8 (below).

### Decorations

| Key | Meaning |
| --- | --- |
| `id`, `src` | Required |
| `scale`, `width`, `height` | One of width and height keeps the ratio; both: contained in that size |
| `anchor` | A point of the box: `top-left` `top` `top-right` (default) `left` `center` `right` `bottom-left` `bottom` `bottom-right` |
| `pivot` | The point of the picture put on the anchor; default the outer opposite (`top-right` gives `bottom-right`: the picture sits above the box) |
| `offset` | `[x, y]`, ±1000; a decoration may reach at most 800 beyond the box. The **areas** of all the decorations of one layout (width × height of each, in DIP²) add up to at most 1000×1000 = one million: three of 600×600 fail at the third, two do not. A given `width` / `height` is the size the picture is contained in, the ratio is kept: a square picture given as 700×500 is 500×500 |
| `layer` | `top` (default, over the box) or `back` (behind it) |
| `opacity` | 0–1 |
| `layouts` | A subset of `["horizontal", "vertical"]` |
| `placements` | A subset of `["below_caret", "above_caret"]`: shown when the window is below / above the caret |
| `caret_overlap` | `hide` (default): not drawn when it would cover the line being typed; `keep`: drawn anyway |

**By default a decoration never covers the line being typed.** Without `caret_overlap` (or with
`hide`) a decoration that would cover it is not drawn. The candidate window is usually **below** that
line, so a decoration above the box (the default anchor) is then hidden. "Covers that line" compares
heights only: a decoration whose top-to-bottom range touches the typed line (plus 2 pixels each way)
is hidden, **whatever its left-right position**, even far from the caret; the band is as wide as the
screen (a decoration beside the box whose height range touches the typed line is hidden as well).
Put a picture beside or below the box: the `figure` template stands its figure beside the box,
bottom-aligned with it (`anchor` `bottom-right`, `pivot` `bottom-left`, `offset` `[4, 0]`, 56 DIP high,
lower than the box), so it shows whether the window is below or above the caret and never covers
the typed line. Covering the line is an explicit choice: `caret_overlap: keep` draws the decoration
anyway, for example a figure standing on the box's top edge (`anchor` `top-right`, `pivot`
`bottom-right`, `offset` `[-12, 6]`), whose feet then cover the right end of the typed line.
`placements` can give another position for "window above the caret". When there is no reliable
caret position, decorations are hidden. They never take clicks and never move the window, and they
are never flipped or shifted to avoid a screen edge: a decoration that reaches the edge is **cut**
there, and is hidden only when it lies wholly off the screen.

### Details of pictures

- **The corner radius and the border are drawn over the picture.** The background picture is first
  cut to `corner_radius`, then the `border_width` line is drawn on top. A skin made from a template
  carries `corner_radius` 10, `border_width` 1 and a shadow with blur 12 until you change them; what
  `geometry` leaves out follows the user's layout settings, which may also have a radius and a
  border. The result: the picture's corners are cut and a pale line runs along its edge. To show the
  picture whole (a frame with notches, say), set `corner_radius` and `border_width` to 0.
- **With opacity below 1 the transparent parts of the picture are filled with `colors.background`**
  (the `base` theme's color when there is none), so the whole box turns opaque and looks more solid,
  not more see-through. With opacity 1 nothing is painted under the picture and its transparent
  parts show the desktop.
- **The shadow follows the outline of the background picture**: its alpha as the box shows it
  (nine-sliced, faded onto `colors.background` when `opacity` is below 1, corners cut to
  `corner_radius`), moved by `offset` and blurred. A part at least half opaque counts as the box: it
  casts a full shadow and none shows through it, as with a translucent box color; clearer parts cast
  less, down to nothing. A notch or hole in the picture has no rectangle behind it: the desktop, and
  the shadow of the picture's own edge, show through. Without a background picture the shadow is the
  box's rounded rectangle.
- **The page arrows are part of the content**: in a vertical window the `< >` arrows are a row below
  the candidates, and the whole `padding.y` stays free below them (in a horizontal window they sit at
  the end of the candidate row). `padding` and the picture's frame width (`slice` divided by `scale`)
  are independent: give each side of `padding` at least the frame width, plus `highlight_padding`
  (the selected pill reaches that far beyond the text), or the selected pill and the text overlap the
  frame. The templates' default padding (12 / 10) is smaller than a thick frame; raise it yourself.
- **The box is as tall as its contents** and has no minimum height; for a taller one use a larger `padding` `y`. In the
  horizontal layout, learning mode keeps lines for translations; when they are not needed the candidates are centred in
  them and the highlight is not stretched.
- **One text color has to suit the whole picture**: where the picture is much lighter or darker, some
  text is always hard to read. Check each color combination over light and dark documents, including
  the selected row, the preedit line and the page arrows.
- **PNG alpha is straight** (not premultiplied). The RGB under transparent pixels should match the
  nearby edge colors: black RGB shows as a dark fringe on semi-transparent edges. `validate` checks
  none of this, and does not warn that a decoration is an opaque PNG or a JPEG (a JPEG has no
  alpha: it is drawn as a rectangle).
- **EXIF orientation is honoured** (values 1–8, in a JPEG's EXIF segment or a PNG's `eXIf` chunk):
  the picture is drawn upright, the way photo viewers show it, and its width and height are those of
  the turned picture everywhere (`slice`, the decoration's own size, `validate`, the size limits). ICC profiles and gAMA are ignored. An APNG shows its first frame only.
- When `width` and / or `height` is given, a decoration or `preedit_icon` does not use `scale` (the
  size comes from the given sides and the picture's ratio alone).
- `candidate.layouts.<layout>` goes inside `candidate` (at the top level it is an unknown key); its
  `decorations` **replace the whole list**, so each entry needs its full `id` and `src`: an entry with
  only an `offset` gives "an image path src is required".

### Pictures and limits

PNG or RGB JPEG (no CMYK or grayscale JPEG), each at most 4 MB and 2048×2048, at most 16 picture
files and 32 MB decoded per skin. `validate`, `apply`, `import` and the input method read every
picture used completely: for a PNG every chunk checksum is checked and the pixel data is inflated
in full and checked against the size; for a JPEG the segments and scan data must be whole and end
with the end-of-image marker (the scan data itself is not decoded). A cut-off or damaged picture is an error naming the picture. A skin folder or zip may hold at most 200 files and 64 MB in all. A file over 4 MB makes
the import fail even when `skin.json` does not use it; the error names the file. A `.webp` or
`.gif` path gets the path-format error ("an image path must be relative ... .png/.jpg/.jpeg"), not
an image-type error; the totals (too many pictures, too many bytes decoded) have no JSON pointer.
Paths are relative inside the skin folder (letters, digits,
`._@-`, `/` separators); no `..`, drive letters or links.

## Behavior on macOS

- A skinned window is drawn without the system window shadow; its shadow is the skin's `shadow`.
  The shadow and the decorations are two extra windows behind and in front of the box that take no
  clicks and never the keyboard focus.
- With "Increase contrast" (System Settings, Accessibility, Display) no skin colors, pictures,
  shadow or decorations are used; the skin's sizes and font still apply. With "Reduce transparency"
  a `glass` skin is opaque.
- After you change the skin in use, `zhiyi-skin apply` (or saving any setting) reads it again. While
  its files have errors, the version read before stays in use until the input method restarts; then
  the built-in theme is used.
- The result of loading is written to `local/skin_status.json` in the data folder
  (`~/Library/Application Support/ZhiyiIME/`, or the one you chose).
- If the input method's process ended while the skin's pictures were being decoded or first drawn,
  only its colors and sizes are used after the next start; changing the pictures tries again.
