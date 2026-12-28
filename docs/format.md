# Margin file formats

Margin keeps your notes in plain files that any program can read. There are two formats:

| Format | What it is for | Stable? |
|---|---|---|
| **Export bundle** (`<title>.marginexport/`) | Taking notes out of Margin: backups, scripts, other apps, moving to another library. | **Yes.** This is the promise. Read this one. |
| **Notebook package** (`<uuid>.margin/`) | How the app stores a notebook on disk. | Versioned, documented, but shaped by sync and history. It can change between app versions. |

A third flattened format, **PDF export**, is described at the end.

Code: `MarginCore/Sources/MarginCore/Export/` (bundle and PDF), `Models/` and `Storage/` (package). `Models/` holds the types that are written to files or synced, so a change there needs care; what the screens keep for themselves is in `UIState/`. Decision record: ADR-011 in `decisions.md`. The golden test fixture `MarginCore/Tests/MarginCoreTests/Fixtures/Sample.marginexport/` is a complete, real bundle and is the worked example below.

## Conventions (both formats)

- **Units:** points, 1/72 inch, the same unit PDF uses.
- **Coordinates:** each page has its own space. Origin at the **top-left** corner of the page, **x to the right, y down** (like SVG and screen coordinates, unlike raw PDF). A page runs from (0, 0) to (width, height).
- **Rectangles** in the export are `[x, y, width, height]` with (x, y) the top-left corner.
- **Colours** are sRGB with 8 bits per channel and straight (not premultiplied) alpha. The export writes them as `"#RRGGBBAA"` hex strings (uppercase); `AA` = `FF` is opaque.
- **Ids** are UUIDs, written as uppercase strings (`"00000000-0000-4000-8000-000000000021"`). Element ids are unique within a notebook and never change when an element is edited.
- **Asset ids** are the lowercase hex SHA-256 of the file's bytes (64 characters). The same file is stored once.
- **Draw order:** arrays of elements are in draw order. The first element is drawn first (at the bottom); the last is on top. One exception: highlighter strokes are drawn first, right above the page and under everything else, except where they lie on photos or sticky notes (text with `fillColor`) that come before them in the array: that part is drawn just above the photo or note, and only there.
- **Numbers:** float values are written in their shortest exact form (`0.1`, not `0.10000000149011612`). Ink samples are 32-bit floats: parsing a number as a 64-bit double and narrowing it to float32 gives the exact recorded value.

## Export bundle, format 1

### Layout

```
<title>.marginexport/
  manifest.json          the notebook and the list of assets
  pages/1.json           page 1 (page numbers start at 1, no zero padding)
  pages/2.json
  …
  pages/<pageCount>.json
  assets/<sha256>        images, audio, and the original PDFs (when the export included them)
  audio.json             optional: audio recordings and when each stroke was written in them
  cards.json             optional: flashcards and their review schedule
```

The folder's type is `com.nairsh.margin.export`, a package: with Margin installed, Files and Finder show it as one document that opens in Margin (Finder: Show Package Contents). It stays an ordinary folder on disk.

Build every path yourself from `pageCount` and asset ids. Never read a path from inside a file.

### `manifest.json`

| Key | Type | Meaning |
|---|---|---|
| `format` | string | Always `"margin-export"`. |
| `formatVersion` | int | `2`. See [Versioning](#versioning-and-what-to-ignore). |
| `app` | string | The app that wrote it, e.g. `"Margin 1.0 (1)"`. Informational. |
| `exportedAt` | string | ISO 8601 UTC with milliseconds, e.g. `"2026-10-29T20:53:20.250Z"`. |
| `pageCount` | int | Number of page files. Margin imports a bundle with 0 pages as a notebook with one blank page, in `defaultPageSize` and `defaultPaper`. |
| `notebook.id` | UUID | The notebook's id in the library it came from. |
| `notebook.title` | string | |
| `notebook.createdAt`, `notebook.modifiedAt` | string | ISO 8601, like `exportedAt`. |
| `notebook.coverColor` | colour | |
| `notebook.favorite` | bool | |
| `notebook.tags`, `notebook.folders` | [string] | Names, sorted. |
| `notebook.defaultPageSize` | `{width, height}` | Size used for new pages. |
| `notebook.defaultPaper` | paper | Paper used for new pages (see below). |
| `assets[]` | | Every asset any page refers to, sorted by `id`. |
| `assets[].id` | string | SHA-256 (also the file name). |
| `assets[].kind` | string | `"pdf"`, `"image"` (PNG, JPEG, HEIC, … read the bytes to tell) or `"audio"` (a recording in `audio.json`; M4A/AAC as recorded, read the bytes to tell). Audio is always included. |
| `assets[].byteCount` | int, optional | Missing when the file wasn't on the exporting device. |
| `assets[].included` | bool | `true` when `assets/<id>` is in the bundle. PDFs can be left out on purpose. |
| `unreadablePages` | [int], optional | Page numbers whose page file couldn't be read on the exporting device (damaged). Those pages are in the bundle, blank, with `"unreadable": true`. Missing = none. Added in format 1 without a bump (ADR-023). |

### `pages/<n>.json`

| Key | Type | Meaning |
|---|---|---|
| `formatVersion` | int | `2`, like the manifest. |
| `number` | int | Page number, same as `<n>`. |
| `id` | UUID | Page id. |
| `size` | `{width, height}` | Page size in points. |
| `paper` | paper | Background template. |
| `pdf` | `{asset, pageIndex, rotation?}`, optional | The page sits on page `pageIndex` (**zero-based**) of the PDF asset. `rotation` (format 2): clockwise quarter turns, 1 to 3, that the user added with "Rotate page"; missing = 0. See [PDF pages](#pdf-pages). |
| `tags` | [string] | The page's own tag names, sorted. Not inherited from the notebook. |
| `bookmark` | string, optional | Set when the page is bookmarked: the bookmark's title, `""` for an untitled bookmark. Missing = not bookmarked. |
| `unreadable` | bool, optional | `true` when the page's ink couldn't be read on the exporting device, so `elements` is empty. Paper, size, PDF, tags and links are still the page's own. Missing = readable. Margin imports such a page blank and names it to the user. |
| `links[]` | | Tappable areas that jump somewhere. |
| `links[].id` | UUID | |
| `links[].rect` | rect | The tappable area on this page. |
| `links[].target` | | `notebookID` (UUID), `notebookTitle` (string, optional), `pageID` (UUID, optional; missing = the whole notebook), `pageNumber` (int, optional, set when the target page is in this notebook), `rect` (rect, optional: where to scroll to). |
| `elements[]` | | What is drawn on the page, in draw order. |

**Paper** is `{pattern, spacing, lineColor, backgroundColor}`. `pattern` is `"blank"`, `"lined"`, `"grid"`, `"dotted"`, `"cornell"`, `"checklist"` or `"music"`. `spacing` is the distance between lines or dots in points (for `"music"`, three times the gap between staff lines).

### Elements

Every element has `type` and `id`. The other keys depend on the type.

**`"stroke"`** (ink):

| Key | Type | Meaning |
|---|---|---|
| `tool` | string | `"pen"`, `"pencil"` or `"highlighter"`. |
| `penStyle` | string | `"fountain"`, `"ball"` or `"brush"`. Used only when `tool` is `"pen"`. |
| `lineStyle` | string | `"dashed"` or `"dotted"`. Missing = a solid line. |
| `color` | colour | |
| `width` | float | Maximum width in points. Pressure scales it down (see the width model). |
| `points` | [[float]] | One sample per entry: `[x, y, pressure, altitude, azimuth, t]`. |
| `startedAt` | string, optional | When the stroke began (ISO 8601 with milliseconds), on the same clock as audio recordings. Missing for ink written before M7 or on a build that doesn't record it. Used to replay ink with audio. |

A sample's values:

- `x`, `y`: page points.
- `pressure`: 0…1. `1` for input without pressure (finger, mouse).
- `altitude`: radians, π/2 (1.5707963) = pen perpendicular to the screen.
- `azimuth`: radians, the direction the pen points.
- `t`: seconds since the stroke started.

These are the raw pen samples, not the drawn outline. A reader that writes bundles may give only `[x, y]` (or any prefix); missing values default to pressure 1, altitude π/2, azimuth 0, t 0.

A value that is not a finite number is written as the string `"NaN"`, `"Infinity"` or `"-Infinity"`. Such samples come from faulty input and are never drawn; skip a sample whose `x` or `y` isn't a number.

**`"text"`** (a typed text box): `frame` (rect), `text` (string, `\n` for line breaks), `fontSize` (points), `color`. Optional `fillColor` (colour) fills the frame before drawing text; missing means no fill. Sticky notes start with a 180 pt square frame. This additive export field is omitted for ordinary text. The text is set in the system font, wrapped to the frame's width, starting at its top-left. The frame's height is a hint: draw every line even if it runs past it.

Optional `runs` (rich text, ADR-030; omitted for plain text) styles parts of the text. Each run has `start` and `length`, counted in **UTF-16 code units** of `text` (as in JavaScript strings and NSString), plus any of: `bold`, `italic`, `underline`, `strikethrough` (true when set), `font` (a font family name; use your system font if you don't have it), `fontSize` (points), `color` and `highlight` (colours; the highlight fills behind the characters' line height), `align` (`"left"`, `"center"`, `"right"`, `"justified"`; a paragraph takes the value of its first character). Runs are sorted and don't overlap. Missing fields use the element's `fontSize` and `color`, regular weight, left aligned. Drop a run that falls outside the text. Bullets are ordinary text (`"• "`).

**`"image"`**: `frame` (rect; the image is stretched to fill it) and `asset` (an asset id).

### Width model (how Margin draws a stroke)

You can draw strokes any way you like. To match Margin, follow `MarginCore/Sources/MarginCore/Ink/StrokeGeometry.swift`:

1. Drop samples whose `x` or `y` isn't finite, and samples less than 0.05 pt from the previous one.
2. **Radius per sample.** `w = width`, `p = pressure` clamped to 0…1:

   | Tool | Radius |
   |---|---|
   | pen, fountain | `w/2 × (0.35 + 0.65 p)` |
   | pen, ball | `w/2` |
   | pen, brush | `w/2 × (0.28 + 0.72 p²)` |
   | pencil | `w/2 × 0.75 × (0.5 + 0.5 p)` |
   | highlighter | `w/2` |

3. **Steadying.** This takes out the pen's rounding and jitter; `points` in the file are not changed by it.
   - Each sample is averaged with up to 3 pairs around it (the k-th before and the k-th after, nearest first), until one of a pair is 2.5 pt away or more. The sample itself counts 1, each of a pair `(1 − d²/6.25)²`, where `d` is the distance to the further one. The first and last sample stay.
   - What that took off each sample (sample − average) is averaged the same way, with the same weights, and added back.
   - A sample moves at most 0.3 pt, and stays inside the box around it and the 3 samples on each side.
4. **Smoothing.** The centreline runs from the first sample through quadratic Bézier curves: each inner steadied sample is a control point, and the curve goes through the midpoints between neighbouring ones. It ends at the last sample. The radius is interpolated the same way.
5. **Outline.** Pen and pencil: offset the centreline by the radius on both sides and fill it (non-zero rule), with round caps. Margin splits the outline at turns sharper than 35° and where the bend is tighter than the pen is wide, and gives each piece round caps, so hairpins look round. The sides are curves, not short straight lines. Highlighter: a constant-width line with butt caps and round joins. A single sample is a dot (a square for the highlighter).
6. **Colour.**
   - pen: the colour as is;
   - pencil: alpha × 0.85;
   - highlighter: **multiply** blend mode, alpha capped at 0.5 (alpha × `min(1, 0.5 / (a/255))`), so text underneath stays readable. On dark paper (`0.299 r + 0.587 g + 0.114 b` under 128, or a PDF page of which more than half is darker than middle grey) it is **screen** instead, except on a photo or sticky note.

### Paper (how Margin draws the background)

Drawn first, under everything (see `PageRenderer.drawPaper`):

- Fill the page with `backgroundColor`.
- Lines are 0.75 pt wide, in `lineColor`. Dots have a radius of 1 pt. Nothing is drawn when `spacing` < 2.
- **lined:** horizontal rules every `spacing`, starting at `3 × spacing` from the top (a 3-row header), plus a vertical margin rule at `x = 3 × spacing` in `#EB9696FF`.
- **grid:** horizontal and vertical lines every `spacing`, starting at `spacing`.
- **dotted:** a dot at every grid crossing, starting at (`spacing`, `spacing`).
- **cornell:** the lined rules (no margin rule), plus a vertical cue-column line at `x = 0.3 × width` from `y = 3 × spacing` down to the summary line, plus a summary line across the page at `y = 0.8 × height`.
- **checklist:** the lined rules (no margin rule), plus a square tick box of side `0.6 × spacing` in each row below the header: for every rule at `y ≥ 4 × spacing`, the box's left edge is at `x = spacing` and it is centred vertically between that rule and the one above.
- **music:** five-line staves. Staff tops are every `3 × spacing`, starting at `3 × spacing`; the lines of a staff are `spacing / 3` apart. A staff is drawn only if all five lines fit on the page. Lines run from `x = spacing` to `x = width − spacing`.

### `audio.json` (optional)

Present only when the notebook has audio recordings. Compact JSON, sorted keys.

| Key | Type | Meaning |
|---|---|---|
| `formatVersion` | int | `2`. Refuse a higher one, like the manifest. |
| `recordings[]` | | Live recordings, oldest first. |
| `recordings[].id` | UUID | |
| `recordings[].asset` | string | The audio asset id (`assets/<asset>`, kind `"audio"`). |
| `recordings[].startedAt` | string | When the first audio sample was captured, ISO 8601 with milliseconds. |
| `recordings[].duration` | float | Seconds of audio, without the pauses. |
| `recordings[].title` | string, optional | The person's name for the recording. |
| `recordings[].pauses[]` | optional | Where recording was paused, in order: `at` (seconds into the audio) and `length` (seconds it stood still). |
| `recordings[].strokes[]` | | The strokes written during this recording, sorted by `at` (then `page`, then `id`). |
| `recordings[].strokes[].page` | int | Page number (as in `pages/<n>.json`). |
| `recordings[].strokes[].id` | UUID | The stroke's element id on that page. |
| `recordings[].strokes[].at` | float | Seconds into the recording when the stroke began (0…`duration`). |

`at` is the stroke's `startedAt` minus the recording's `startedAt` and the pauses before it, clamped to the recording. A stroke written during a pause is at the place of the pause. A stroke up to 0.2 s outside a recording still belongs to it (pinned to the start or end). When two recordings overlap, a stroke belongs to the later-started one. `strokes` is derived from the strokes' `startedAt`, for readers' convenience. Margin's importer reads only `asset`, `startedAt`, `duration`, `title` and `pauses` (and gives the recording a new id); stroke times come from each stroke's own `startedAt`. So a hand-written bundle may leave `strokes` empty. A recording whose audio file isn't included is dropped on import.

### `cards.json` (optional)

Present only when the notebook has flashcards. Compact JSON, sorted keys.

| Key | Type | Meaning |
|---|---|---|
| `formatVersion` | int | `2`. Refuse a higher one. |
| `cards[]` | | Live cards, oldest first (by `createdAt`, then `id`). |
| `cards[].id` | UUID | |
| `cards[].front`, `cards[].back` | string | The question and the answer (`back` may be empty). |
| `cards[].createdAt` | string | ISO 8601 with milliseconds. |
| `cards[].source` | `{page, rect?}`, optional | Where the card came from: a page number and the highlighted area (rect). Missing when the card has no source or its page is no longer in the notebook. |
| `cards[].review` | | The SM-2 schedule: `due` (date), `interval` (days, 0 = new or relearning), `ease` (≥ 1.3), `repetitions` (successful reviews in a row), `lapses`, optional `lastReviewedAt` (date). |

Margin's importer gives cards new ids, points `source` at the new page, and keeps the schedule. It clamps out-of-range numbers (negative counts or intervals, an ease under 1.3) and refuses a card whose dates don't parse.

Per-device settings (`settings.json`: the AI switches and the spellcheck dictionary) belong to a library and a device, not to a notebook, so they are not in the bundle.

### PDF pages

When a page has `pdf`, the PDF page is drawn on top of the paper and under the elements. Its **crop box** fills the page: the page `size` is the crop box size, with width and height swapped when the PDF page has `/Rotate` 90 or 270. Content outside the crop box is not shown. PDF space is y-up from the bottom-left, so flip it to the page's top-left, y-down space. The PDF asset is the untouched original file.

**Turned pages (`pdf.rotation`, format 2, ADR-028).** "Rotate page" turns the PDF page `rotation` quarter turns clockwise on top of its own `/Rotate`, and the page `size` is already swapped for odd values. Draw the PDF page as above into its unturned size `(w, h)` (the crop box after `/Rotate`), then map each point `(x, y)` of that drawing to the page: 1 → `(h − y, x)`, 2 → `(w − x, h − y)`, 3 → `(y, w − x)`. The elements are already in the turned page's coordinates; nothing else changes. A turn on a page without `pdf` leaves no trace in the bundle: its elements and size were simply turned.

### Versioning and what to ignore

- `formatVersion` goes up only for a change an old reader would misread. A reader must refuse a bundle with a higher `formatVersion` than it knows. Version 2 added `pdf.rotation`: a version 1 reader would draw a turned PDF page upright on a page whose width and height were swapped. Margin writes 2 into every bundle, page file and side file.
- New keys and new element types can appear without a version bump. **Ignore keys you don't know, and skip elements whose `type` you don't know, and assets whose `kind` you don't know.** Margin builds from before M7 do this with audio: they skip `"audio"` assets and ignore `audio.json` and `cards.json`, so a bundle imported there arrives without its recordings and flashcards. Older builds also ignore `unreadable` and `unreadablePages` (the page is simply blank). An unknown `tool` reads as `"pen"`, an unknown `penStyle` as `"fountain"`, and an unknown paper `pattern` as `"blank"`.
- **Writing a bundle for Margin to import:** every key in the tables above is required, except `pdf`, `bookmark`, `unreadable`, `unreadablePages`, `assets[].byteCount`, the optional link target keys and the per-type element keys that don't apply. A stroke needs `color`, `width` and `points` (`tool` and `penStyle` default to pen and fountain). A text box needs `frame` and `text` (`fontSize` defaults to 17 and `color` to black). An image needs `frame` and `asset`. Element ids are required but replaced on import, so any UUID will do. Every file must be a regular file inside the bundle; a symbolic link that points outside it is refused.
- `id`s in a bundle are the ids in the library it came from. Margin's importer gives every notebook, page, element and link a new id, so the same bundle can be imported twice.
- The importer matches tags by name (ignoring case, accents and surrounding spaces) and creates missing ones. Links to pages in the same notebook follow the new page ids; links to other notebooks keep their ids. It refuses asset ids that aren't a 64-character lowercase hex SHA-256, re-hashes asset files rather than trusting their names, and drops a `pdf` whose file isn't included (the page keeps its size).

### Worked example

From the fixture: page 1 of a notebook with a fountain-pen stroke, a highlighter stroke, a text box and an image (number arrays are put on one line here; the real file is compact JSON with sorted keys):

```json
{
  "elements": [
    {
      "color": "#000000FF",
      "id": "00000000-0000-4000-8000-000000000021",
      "penStyle": "fountain",
      "points": [
        [72, 72, 0.25, 1.2, 0.5, 0],
        [80.5, 75.25, 0.5, 1.2, 0.5, 0.008],
        [96.125, 74, 0.75, 1.1, 0.6, 0.016]
      ],
      "tool": "pen",
      "type": "stroke",
      "width": 2
    },
    {
      "color": "#FFE6006E",
      "id": "00000000-0000-4000-8000-000000000022",
      "penStyle": "fountain",
      "points": [
        [70, 120, 1, 1.5707963, 0, 0],
        [200, 121, 1, 1.5707963, 0, 0]
      ],
      "tool": "highlighter",
      "type": "stroke",
      "width": 12
    },
    {
      "color": "#D72828FF",
      "fontSize": 17,
      "frame": [72, 160, 240, 40],
      "id": "00000000-0000-4000-8000-000000000023",
      "text": "Hello, Margin",
      "type": "text"
    },
    {
      "asset": "6b7fa434f92a8b80aab02d9bf1a12e49ffcae424e4013a1c4f68b67e3d2bbcd0",
      "frame": [72, 220, 100, 100],
      "id": "00000000-0000-4000-8000-000000000024",
      "type": "image"
    }
  ],
  "formatVersion": 2,
  "id": "00000000-0000-4000-8000-000000000011",
  "links": [
    {
      "id": "00000000-0000-4000-8000-000000000301",
      "rect": [400, 700, 120, 30],
      "target": {
        "notebookID": "00000000-0000-4000-8000-000000000001",
        "notebookTitle": "Sample",
        "pageID": "00000000-0000-4000-8000-000000000012",
        "pageNumber": 2
      }
    }
  ],
  "number": 1,
  "paper": { "backgroundColor": "#FFFFFFFF", "lineColor": "#A8C4E6FF", "pattern": "lined", "spacing": 24 },
  "size": { "height": 841.89, "width": 595.28 },
  "tags": ["Exam"]
}
```

Reading it: the first stroke starts 1 inch (72 pt) from the left and top edges. It is black, up to 2 pt wide, and drawn with a fountain pen, so at pressure 0.25 its radius is `2/2 × (0.35 + 0.65 × 0.25) ≈ 0.51` pt. The highlighter's colour `#FFE6006E` is yellow at alpha 110/255, multiplied over the page. The link's tappable area sits near the bottom of the page and jumps to page 2.

A complete reader in Python that turns every page's strokes into an SVG (SVG is y-down too, so no flip is needed):

```python
import json, sys
from pathlib import Path

bundle = Path(sys.argv[1])
manifest = json.loads((bundle / "manifest.json").read_text())
assert manifest["format"] == "margin-export" and manifest["formatVersion"] <= 2  # 2 only adds pdf.rotation (ignored here)

for n in range(1, manifest["pageCount"] + 1):
    page = json.loads((bundle / "pages" / f"{n}.json").read_text())
    w, h = page["size"]["width"], page["size"]["height"]
    svg = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}">']
    for e in page["elements"]:
        if e["type"] != "stroke":
            continue  # text, image, and any type this script doesn't know
        rgba = bytes.fromhex(e["color"][1:])
        line = " ".join(f"{p[0]},{p[1]}" for p in e["points"])  # p = [x, y, pressure, altitude, azimuth, t]
        svg.append(f'<polyline points="{line}" fill="none" stroke-width="{e["width"]}" stroke-linecap="round" '
                   f'stroke="rgb({rgba[0]},{rgba[1]},{rgba[2]})" stroke-opacity="{rgba[3] / 255:.3f}"/>')
    svg.append("</svg>")
    (bundle.parent / f"page-{n}.svg").write_text("\n".join(svg))
    print(f"page {n}: {w}x{h} pt, {sum(e['type'] == 'stroke' for e in page['elements'])} strokes")
```

Run on the fixture it prints `page 1: 595.28x841.89 pt, 2 strokes` and `page 2: 612x792 pt, 0 strokes`.

## Notebook package (on disk)

The app's own storage. Prefer the export bundle for anything that must keep working across app versions. Details and reasons: ADR-001 (layout), ADR-005 (versions), `sync.md`, `history.md`, `organisation.md`.

```
<library root>/
  library.json              folders, tags, smart folders (version 3)
  Templates/                optional: the user's own papers, `<sha256>.pdf` (one page each) and `templates.json` with their names (ADR-036)
  library.corrupt-<ms>.json optional: a damaged library.json, kept when it was repaired (ADR-032). A notebook.json is kept the same way
  index.bin                 cache of notebook summaries: ignore, it can be rebuilt
  search.sqlite             search cache: ignore
  settings.json             this device's preferences: AI switches, spellcheck words (not synced)
  .sync/                    sync bookkeeping: ignore (see below)
  Notebooks/
    .incoming-<UUID>/       a notebook being built from sync records; removed at launch
    .duplicate-<UUID>/      a copy being made; removed at launch
    <NOTEBOOK-UUID>.margin/
      notebook.json         the notebook and its ordered page list; no ink
      pages/<PAGE-UUID>.json  one page's elements; a missing file means an empty page (binary since ADR-031, see below)
      pages/<PAGE-UUID>.delta optional: elements appended since the page file was written (ADR-031)
      assets/<sha256>       imported PDFs, images and audio recordings, never changed
      audio.json            optional: audio recordings (metadata; the audio is an asset)
      study.json            optional: flashcards and their review schedule
      history/              per-page version history (history.md): ignore
      undo.json             this device's undo and redo stacks (ADR-017): local only, never synced or exported; ignore. One JSON object, and while the notebook is open one more line per save with what changed
```

### `library.json`

`{version, folders, tags, smartFolders, sync}`. Refuse a `version` above **3**.

- `folders[]`: `{id, name, parentID?, color?, symbol?, createdAt, modifiedAt?, deletedAt?}`. `tags[]`: `{id, name, color?, deletedAt?}`. `smartFolders[]`: `{id, name, query, createdAt, modifiedAt, deletedAt?}`. **Skip entries with a `deletedAt`.** A folder whose parent is deleted, missing or part of a loop shows at the top level.
- `sync` (version 3, ADR-015): `{folders, tags, smartFolders, localTwinsSeparated?}`: the first three map an item id to its per-field stamps; `localTwinsSeparated` is true once this library's own same-named items were stamped apart (`sync.md`). **Ignore it.** Version 2 files have no `sync` block; Margin reads them and writes version 3 when it loads them.

### `.sync/` (sync bookkeeping, `sync.md`)

All written atomically; none is needed to read notes.

- `pending.json`, `clock.json`: records waiting to be sent, and the hybrid clock.
- `launches.json`: one stamp for each of this device's last 512 launches, for undo; the first entry (replica 0) says up to when that isn't known.
- `deletes.json`: record keys waiting to be deleted on the server (ADR-015).
- `chunks.json`: each page's open ink chunk, as an array.
- `purged.json`: purge tombstones, a sorted array of `{id, purgedAt, s, seen}`. `seen` maps each record of the notebook (`"<kind>/<name>"`) to the newest stamp the purger held from each replica (ADR-016). An entry without `seen` (ADR-015 builds, which wrote `seenFields`, `seenPages`, `seenChunks`) reads as "saw nothing". A notebook listed here is gone for good. If the file can't be read, Margin builds no notebooks from other devices and never overwrites it.
- `cloud/`: the CloudKit adapter's engine state, system-fields cache, `inbox/` (fetched records not merged yet, at most 20,000 records or 512 MiB) and `spill/`.

### `notebook.json`

Check `formatVersion` first and refuse anything above the version you know (currently **7**: format 5 added `pdfBacking.rotation`, ADR-028; format 6 added the optional `fillColor` on a text element, ADR-029; format 7 added the optional `runs` on a text element, ADR-030; Margin writes 7 into every notebook it saves). Keys:

- `id`, `formatVersion`, `title`.
- `pages`: the live pages, **in page order**. Each has:
  - `id`, `size` `{width, height}`, `paper` `{pattern, spacing, lineColor, backgroundColor}`, `isInfiniteCanvas` (reserved, always false);
  - optional `pdfBacking` `{assetID, pageIndex, rotation?}` (zero-based; `rotation` = clockwise quarter turns 1 to 3 added by "Rotate page", missing = 0, drawn as in [PDF pages](#pdf-pages); `size` is already swapped);
  - `createdAt`, `modifiedAt`;
  - optional `tagIDs` (sorted UUIDs) and `links` (`{id, rect, target: {notebookID, pageID?, rect?}}`);
  - optional `bookmark` (string; `""` = bookmarked without a title, missing = not bookmarked).
- `defaultPageSize`, `defaultPaper`, `coverColor`.
- `folderIDs`, `tagIDs`: UUIDs. Look up names in `library.json` (`folders[]`, `tags[]`, each `{id, name, …}`), and **ignore entries with a `deletedAt`**.
- `isFavorite`, `createdAt`, `modifiedAt`, optional `lastOpenedAt` (as of the last save; `index.bin` has the newer date of a notebook that was only read since), optional `deletedAt` (set = in Recently Deleted).
- `sync`: merge state, including pages in the page trash (`sync.trashedPages`). **Ignore it** to see what the user sees.

### `pages/<PAGE-UUID>.json`

**Since ADR-031 the app writes this file in a binary form** (it starts with the bytes `MRGP`), and appends new elements to `pages/<PAGE-UUID>.delta` between full saves. Neither is meant to be read by other tools: use the `.marginexport` bundle above. Older notebooks still hold the JSON described below, and the app reads both.

`{pageID, elements, sync}`. `elements` are the live elements in draw order. `sync` holds merge stamps and removed elements (`sync.removed`): **ignore it**.

Each element is an object with `type` plus that type's fields:

- `stroke`: `id`, `tool`, `penStyle` (missing = `"fountain"`), `lineStyle` (`"dashed"` or `"dotted"`; missing = solid), `color` `{r, g, b, a}` (0…255), `width`, `points`, optional `startedAt` (a date, see below; missing on older ink).
- `text`: `id`, `frame`, `text`, `fontSize`, `color`, optional `fillColor` `{r, g, b, a}` (a sticky note's paper; missing = none, format 6), optional `runs` (format 7; as in the export, except colours are `{r, g, b, a}` and `false` flags are omitted).
- `image`: `id`, `frame`, `assetID`.

Differences from the export:

- **Rects** (`frame`, link `rect`) are `[[x, y], [width, height]]`.
- **Colours** are `{r, g, b, a}` objects.
- **Dates** are seconds since 2001-01-01T00:00:00Z (Apple's reference date), as JSON numbers.
- **`points`** is base64 of a packed buffer: 1 version byte (`1`), then 6 little-endian float32 per sample, in the same order as the export: x, y, pressure, altitude, azimuth, t. So 24 bytes per sample. In Python: `raw = base64.b64decode(s); assert raw[0] == 1; samples = list(struct.iter_unpack("<6f", raw[1:]))`.

Everything else (coordinates, units, the width model, paper and PDF drawing) is as in the export.

### `audio.json` and `study.json` (M7 sidecars)

Both are `{"format": 1, "items": [...]}` with sorted keys and items sorted by id. A missing file means no items. Refuse a higher `format`; Margin never overwrites such a file. Each item carries `stamps` (hybrid-clock sync stamps, one per field) and an optional `deletedAt` tombstone: **skip items with `deletedAt`** to see what the user sees. Details: `study-ai.md`, ADR-013.

- `audio.json` items: `recording` `{id, assetID, startedAt, duration, pauses}` (`startedAt` a date, `duration` seconds, `pauses` optional: `[{at, length}]` in seconds), `title` (optional), `deletedAt`, `stamps` (`created`, `title`, `deleted`).
- `study.json` items: `card` `{id, front, back, source?, createdAt}` (`source` = `{pageID, rect?}`), `review` `{due, interval, ease, repetitions, lapses, lastReviewedAt?}` (SM-2; `interval` in days), `deletedAt`, `stamps` (`front`, `back`, `source`, `review`, `deleted`).

### `settings.json` (library root)

`{"ai": {"aiEnabled": bool, "cloudAllowed": bool}, "userDictionary": [string]}`. Per device, not synced, not exported. A missing key reads as `false` / empty; an unreadable file reads as the defaults (AI off).

## PDF export

`NotebookExporter.exportPDF` writes a flattened PDF of a whole notebook or a range of pages, one PDF page per notebook page, at the page's size. Each page is drawn as Margin shows it:

1. The paper.
2. For a PDF page, the original PDF page, embedded as vectors, so its text stays selectable and searchable.
3. The elements on top, also as vectors: ink as filled outlines (the width model above), text as real text, images at their resolution.

Tags and pressure data are not in the PDF; use the bundle for those.

**Links and outline** (ADR-025, `Export/PDFNavigation.swift`):

- **Page links.** A link whose target is a page *in the exported range* becomes a link annotation (`/Subtype /Link`) over its anchor rect. It jumps to a named destination on the target page: the top-left corner of the link's target rect, or the top of the page when the link has none. Model rects are y-down page points; the PDF gets them y-up (`y = pageHeight − maxY`). Left out: links to pages outside the range, links to a whole notebook, and links to other notebooks (those only mean something in the source library; the bundle keeps them). Anchors with no area or non-finite numbers are skipped. Margin links have no web URLs, so the PDF has none.
- **Outline** (the bookmarks sidebar). One entry per bookmarked page in the range, in page order, titled with the bookmark or "Page N" when it is untitled (N is the page's number in the notebook, as the editor shows it, also for a range). For pages drawn on an imported PDF that has its own outline, that outline is added too, keeping its nesting: an entry whose page isn't exported (or that points out of the PDF, like a web link) is dropped and its children take its place. PDF entries keep their own order; bookmarks are slotted in by page, before a PDF entry on the same page. Several imported PDFs follow each other in the order their first page appears. Destinations are whole pages.
- CoreGraphics writes both (`addDestination`, `setDestination(_:for:)`, `CGPDFContextSetOutline`).

A page whose file is damaged fails the export, unless the caller passes `onUnreadablePage`: then that page is written with only its paper and PDF background, and its page number (in the whole notebook, also for a range) is reported, so the App can say "Pages 4 and 9 couldn't be read and are blank." (ADR-023).
