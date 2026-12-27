# Ink engine

## Decision

Margin draws ink with **one custom CoreGraphics renderer** on iOS, iPadOS and macOS.
It lives in `MarginCore/Sources/MarginCore/Ink/`:

| File | Job |
|---|---|
| `StrokeGeometry.swift` | `StrokePoint`s → filled outline `CGPath` (full stroke or live segment), dirty rects |
| `PageEditing.swift` | stroke eraser hit test, pixel eraser, lasso, move/scale |
| `PageRenderer.swift` | paper + PDF page (via the `pdf:` hook, see `docs/pdf-rendering.md`) + elements into any `CGContext`; thumbnails |
| `PageDisplay.swift` | what an open page shows: content, its revision and changed area as one value; which part to draw again; which photos to decode |
| `ColorRGBA+Ink.swift` | palette and `CGColor` conversion |

The app's input views (UIKit/AppKit) collect `StrokePoint`s and call this module to draw.

### Why not PencilKit

- `PKCanvasView` does not exist on native macOS. We would need two ink stacks.
- PencilKit strokes have no stable ids. Stroke-level sync merging and per-page history need ids.
- PencilKit draws all ink as one layer. We can't put text or images between strokes, and we can't cull or tile.
- We only control its brushes and latency a little.

### Trade-offs

- We own latency work that PencilKit gives for free (prediction, low-latency drawing on iPad).
- CoreGraphics fills on the CPU. That is fast enough for pages up to a few thousand strokes (see numbers below). It is not the ceiling for very dense pages or 120 Hz zooming.
- No PencilKit tools (ruler, shape recognition). We build the ones users want.

## Geometry

- Coordinates are page points, origin top-left, y down, the same as `StrokePoint`.
- **Pen:** the width follows pressure, from 0.35 to 1.0 of `Stroke.width`. Ends are round.
- **Pencil:** 0.75 of the pen's width, a softer pressure curve, and 85% alpha.
  Saved strokes also get a pale paper grain clipped to the outline: a fixed noise tile that belongs to the page. The same renderer is used for PDF and thumbnails.
- **Explicit shapes:** line, arrow, rectangle, ellipse, triangle, diamond and rounded rectangle are sampled as ordinary ball-pen strokes. They use existing erase, selection, undo, sync and export paths without new shape fields.
- **Laser:** the canvas owns red glowing segments that fade independently over one second. No document edit is emitted.
- **Highlighter:** constant width with flat (butt) ends. It is filled with at most 50% alpha and the multiply blend mode, so text under it stays readable.
- **Steadying (THE-144):** the samples carry the rounding and jitter of the pen's position, a few tenths of a point. A slow pen puts several samples in one point of line, so a curve through all of them had lumpy edges. `StrokeGeometry.steadied` averages each sample with up to 3 on each side that are within 2.5 pt, then gives back what that took off the curve itself, so small letters keep their size. No sample moves more than 0.3 pt; the ends, and samples further apart, don't move. Only the drawing uses it: `Stroke.points` stay as recorded. The outline, both erasers and PDF export all go through it.
- **Smoothing:** quadratic curves pass through the midpoints between the steadied samples, with those as control points. This never overshoots, and each piece depends on only three of them, which is what makes incremental drawing exact.
- **Outline:** the left and right offsets of the smoothed centreline make one closed shape with round caps. Both sides are curves (cubic Béziers) that touch the pen's circle at each node, not short straight lines, so ink stays smooth at 800 % (`InkQualityTests`).
  - At turns over about 35°, and where the bend is tighter than the pen is wide, the outline is split into runs. Each run's round caps act as round joins.
  - All runs have the same orientation, so the non-zero fill rule merges them with no holes. Fill each path once, so translucent ink doesn't darken where pieces overlap.
- **Bad input:** NaN or infinite points are dropped, and repeated points are merged.
  - 0 points → an empty path.
  - 1 point, or all points the same → a dot (a circle; a square for the highlighter).
- `Stroke.bounds` (half the width of padding) always contains the outline. Culling and hit tests rely on that.

## Live-stroke latency

The goal is that per-frame work doesn't grow with stroke length.

1. **Draw only the newest segment.** As points arrive, the input view adds them to a `LiveInk`. Its `settled` samples are the steadied ones that
   later points can't move (all but the last 6). For those it calls
   `StrokeGeometry.segmentPath(points: settled[max(0, drawn - 2)...], tool:, width:, settled: true)`.
   - Pass a slice of the live array, not a copy. The rule is: when `startIndex == 0` the piece starts at the first point; otherwise it starts at the midpoint of its first two points, which is where the full stroke's curve passes.
   - Each piece continues the previous one exactly. It is drawn `settled`: only up to the midpoint before its last point, which later points can't move.
2. **A tip that is replaced every frame.** The short rest up to the pen (`LiveInk.tail`; it ends exactly at the newest sample, so steadying adds no lag) and `UITouch`'s predicted points are one more piece, thrown away with the next sample. So the live ink is the same curve as the saved stroke, and nothing moves when the pen lifts.
3. **Translucent tools.** Pencil and highlighter pieces would double-blend where they overlap. Draw the live stroke **opaque** into its own layer and set that layer's alpha instead.
4. **Pen-up.** Commit the `Stroke`, drop the live layer, and redraw the dirty rect of the page from the model with `PageRenderer.draw`. The saved stroke is exactly what is shown from then on.
5. **Page tiles.** `PageRenderer.draw(page:content:in:rect:image:)` takes the visible rect in page points and skips elements whose bounds miss it. The app can render tiles (`CATiledLayer` or its own cache) and redraw only dirty rects.
   - `PageDrawing.redrawArea(after:)` decides that area. The edit's own area is used only when the canvas shows the revision just before it; otherwise the elements are compared. Content is shown before its photos are decoded (grey box until then).

**Eraser.** `PageEditing.EraserSession` cuts only the strokes near each new sample and always gives what erasing the whole drag at once gives. Pen-up saves that same result. If the page changed during the drag (sync, another window, an undo), the drag runs again on the current page (`EraserSession.finished`), so a live result never overwrites the change.

The context must map page points with y down. UIKit view contexts already do. On macOS use a flipped `NSView`. `thumbnail` sets up its own flip. Text (CoreText) and images are flipped locally per element.

## Benchmarks

The two benchmarks run in parallel in `swift test`, on an Apple-silicon Mac.

| Benchmark | debug (`swift test`) | release (`swift test -c release -Xswiftc -enable-testing`) |
|---|---|---|
| Stroke eraser hit test: 60-point eraser path vs 5,000 strokes | 80 ms | 2.3 ms |
| Render a full A4 lined page with 2,000 strokes (40 points each) into a 2x bitmap | 114 ms | 40 ms |

Rendering a whole dense page at 40 ms is fine for opening a page and for thumbnails. During zoom and scroll, tiles plus culling keep each frame to a fraction of that.

## Migration path to Metal

The split is deliberate: geometry (`StrokeGeometry`, `PageEditing`) is pure and independent of the renderer. Only `PageRenderer` and the live layer know about CoreGraphics.

1. Keep `StrokeGeometry`'s smoothing and samples. Add an output that writes a triangle strip (left/right offset pairs plus cap fans) instead of a `CGPath`. The sample code is already shared.
2. Write a Metal live-stroke layer first. That is where latency matters most. Committed pages can stay on CoreGraphics tiles.
3. Then move page rendering to Metal with per-stroke vertex buffers cached by stroke id. Stroke ids are stable, so caches survive edits and sync.
4. Keep the CoreGraphics renderer for thumbnails, PDF export and printing. Those need vector output anyway.

The file format does not change: it is our `Stroke` model, never `PKDrawing`.

## Not done yet

- Pen tilt (`altitude`/`azimuth`) is stored but not used for shading yet.
- The lasso scans every stroke, once, at pen-up: 0.1–2 ms on 5,000 strokes, about what building a grid for it would cost (THE-74). The eraser uses a grid (`PageSpatialIndex`).
- The stroke eraser and the pixel eraser test the steadied, smoothed curve that is drawn (ADR-022). Pixel-erase pieces of a stroke with 3+ points store points on that curve, and drawing a piece steadies and smooths it again: a small letter erased at several times can shift by a few tenths of a point. The lasso uses raw points.
- Steadying has fixed sizes in page points, so slow handwriting made 2-4 times larger with the selection's handles shows part of its lumps again.
- Outline paths are rebuilt on every draw. Cache them by stroke id if profiling shows path building matters.
