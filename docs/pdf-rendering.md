# PDF import and rendering

The milestone M2 core lives in `MarginCore/Sources/MarginCore/PDF/`, with small hooks in `Storage/` and `Ink/PageRenderer.swift`.

| Piece | Job |
|---|---|
| `PDFSupport` | Open and validate a PDF, page sizes, draw one page into our page space |
| `PDFPageRenderer` | Thread-safe cache of open PDFs; renders tiles and low-res previews |
| `LibraryStore.importPDF(data:title:folderID:)` | New notebook, one page per PDF page |
| `NotebookDocument.insertPDFPages(data:at:)` | Insert a PDF into an open notebook, as one undo step |
| `PageRenderer.draw/thumbnail(... pdf:)` | Draws the PDF page between the paper and the ink |

## Import

1. **Validate first, write second.** `CGPDFDocument` must open. It must not need a password: we try an empty password first, so PDFs with only print or copy limits are accepted. It must have at least one page. Failures throw `PDFError` (`.unreadable`, `.passwordProtected`, `.noPages`) before anything is written. If a write fails partway, the half-made package is deleted.
2. **Store the bytes once, unchanged.** The PDF is saved as `assets/<sha256>` through the same dedupe as other assets. Pages point at it with `PDFPageRef(assetID:, pageIndex:)`. The original file is never modified, so its hash stays the same after annotating (tested).
3. **No rendering at import.** We read only the page tree and each page's crop box and `/Rotate`. Page size = crop box, with width and height swapped for 90° or 270°. Page files are not created; an empty page has no file.

**Rotate page (ADR-028).** "Rotate page" never touches the PDF. It sets `PDFPageRef.rotation` (clockwise quarter turns on top of the page's own `/Rotate`), swaps the page size for odd turns, and turns the ink, text, images and links on the page. `PDFSupport.draw(_:rotation:in:)` concatenates `PageRotation.transform` and then draws as before, so tiles, previews, thumbnails, the PDF export and OCR of the PDF page all show it turned.

**Undo.** `insertPDFPages` records one `batch` undo entry. Undo removes all the pages, redo brings them back. A batch is all or nothing: if one step fails, the steps already done are rolled back. Undoing then redoing empty pages writes no page files.

**Dedupe is per notebook.** Assets live inside each notebook package (ADR-001). Importing the same PDF into two notebooks stores it twice. A shared library-level asset store would fix that, but it changes the package layout, so it waits for the sync design.

## Rendering

### Why not PDFKit in core

`MarginCore` must not import UIKit or AppKit, and PDFKit pulls them in. `PDFView` is also a whole viewer with its own scrolling and drawing. We need PDF drawn under our own ink, in our own tiles. CoreGraphics `CGPDFDocument` covers drawing and works the same on iOS and macOS. Text extraction for search (milestone M3) can use `CGPDFScanner`. Alternatively the app layer can use PDFKit only for selection and outline, by reading the same asset file.

### Coordinates

Everything uses page points, origin top-left, y down, the same as ink. `PDFSupport.draw(page, in:)` draws the page into `(0, 0, shownSize)`. It flips locally and applies `getDrawingTransform(.cropBox, …)`, which handles `/Rotate` and the crop box offset. Then it clips to the crop box, so content outside it never leaks into edge tiles. Tests check this with a coloured marker on a cropped, rotated page.

### Cache and memory

- `PDFPageRenderer` keeps an LRU of up to 4 open `CGPDFDocument`s, keyed by asset id.
- Each one is opened from the package's asset file with `NSData(contentsOf:options: .alwaysMapped)`, which memory-maps the file. So a 200 MB PDF costs address space, not RAM, and pages are read from disk only when they are drawn.
- CoreGraphics caches decoded fonts and images inside an open document. The only way to free them is to close the document. Call `removeAll()` on a memory warning and when a notebook closes.
- `document(_:at:)` returns the document itself, not a `CGPDFPage`, because a page doesn't keep its document alive. `PageRenderer.draw` holds the document while drawing.

### Threading

- `PDFPageRenderer` is `Sendable`, so you can call it from any thread or task.
- One lock guards only the LRU. Drawing happens outside the lock and in parallel, even on the same document. This is the classic `CATiledLayer` pattern: 20 tiles take 12 ms one after another and 5.5 ms in parallel.
- If CoreGraphics ever turns out to be unsafe here, the fix is a lock per document (marked `ponytail:` in the code).
- `LibraryStore.importPDF` is synchronous on the main actor. It hashes and writes the whole file. For a 200 MB file that measures about 70 ms of SHA-256 plus about 100 ms of writing (release). Move it off the main actor if big imports cause hitches.

### Tiles and previews

- `renderTile(ref, assetURL:, rect:, scale:)` draws any page rectangle at `scale` pixels per point, onto opaque white. The result is `ceil(rect.size × scale)` pixels.
- `tileRects(pageSize:scale:)` returns the standard grid of 512 px tiles. Ask for the same rects every time and the tiles can be cached and reused.
- `preview(ref, assetURL:, maxPixelSize:)` draws the whole page at low resolution, for placeholders and thumbnails.
- Sizes over 8192 px, zero sizes, or sizes that are not finite throw `.invalidRenderSize`, so a bad zoom value can't crash or allocate gigabytes.
- PDF tiles contain the PDF only. Ink is drawn on a separate layer with `PageRenderer.draw(... rect:)`, so a new stroke never re-rasterises the PDF.
- `PageRenderer.thumbnail(... pdf:)` draws paper, then the PDF, then the ink, for the page sidebar and the library cover.

## How the app should schedule work

1. **Visible pages ± 2.** Only these get tiles. Pages further away keep at most a preview, and pages far away keep nothing.
2. **Low-res first.** When a page comes into view, show its preview at once (about 0.4 ms each at 256 px; draw it scaled up as the placeholder). Then queue the tiles for the current zoom, visible tiles first, centre outwards.
3. **Re-render when zoom settles.** While pinching, scale the existing tiles. When the zoom stops (about 150 ms with no change), render tiles at the new scale, rounded to a step such as 1, 1.5, 2, 3, 4, 6 or 8. Rounding means small zoom changes reuse the cache, and 8× covers "zoom to 800 % without blur". Swap old tiles out only when new ones are ready.
   *As built:* the app's two `CATiledLayer`s (PDF and ink) do this themselves. Their detail levels are powers of two up to 128× the layer's own scale (`CanvasLayers.detailBias` 7, `levelsOfDetail` 8), and the layer's transform holds fit width × zoom, so at the editor's 800 % cap (about 18× on a 13-inch iPad, 34× on a full-width 5K Mac window) each 512 px tile is drawn at the next level up, never upscaled. A screenful costs the same number of tiles at any zoom. `ZoomBenchmarks.benchmarkZoom800TileRerender` (MARGIN_BENCH) times one screenful at 800 %.
4. **Concurrency.** Use a small pool of background tasks (about 2–4) and cancel tiles that scroll out of view before they start. Cache tiles by `(assetID, pageIndex, scale step, tile index)` with a byte budget (for example 150 MB). Use `NSCache` or an LRU, and empty it on memory warning together with `PDFPageRenderer.removeAll()`.
5. **Thumbnails progressively.** Render the sidebar's visible thumbnails first, then the rest in the background. Keep them small (256 px is about 200 KB raw each, so 500 pages is about 96 MB raw). Keep only the visible ones plus a budget, not all 500.

## Benchmarks

Measured on an Apple-silicon Mac with a generated 500-page US Letter PDF (966 KB, 30 lines of text and a few shapes per page). Tests run in parallel, so treat these as rough numbers.

| Benchmark | debug (`swift test`) | release (`-c release -Xswiftc -enable-testing`) |
|---|---|---|
| Import 500-page PDF (validate, hash, write, 500 `PageInfo`s) | 6.8 ms | 6.8 ms |
| First 512 px tile at 2×, page 1 (cold, includes opening the PDF) / warm | 2.0 / 0.7 ms | 1.6 / 0.9 ms |
| First 512 px tile at 2×, page 400 (cold) / warm | 1.2 / 0.5 ms | 1.4 / 0.8 ms |
| 20 tiles 512 px at 2×: serial / 4+ threads | 11.7 / 5.5 ms | 12.3 / 5.5 ms |
| 256 px previews: first 12 / all 500 | 7.6 / 204 ms | 7.1 / 213 ms |
| Memory (`phys_footprint`, test run alone) after 500 previews, all kept | +21 MB | +21 MB |

**The rendering work is in CoreGraphics**, so the debug and release numbers are almost the same.

**These are best-case numbers.** The generated PDF is just vector text and shapes. Real scanned PDFs, with large JPEG or JBIG2 images on each page, decode much more slowly. The milestone M2 target is a real 500-page, 200 MB PDF on an iPad. We still need to measure that on a device: first page visible in under 300 ms, and memory under 400 MB while flinging.

**The memory figure is lower than the raw bitmap size (96 MB), and we don't know why yet.** It is not the memory compressor: compressed memory grows by 0 MB. Plan memory budgets using the raw size (width × height × 4 bytes per image), not the measured figure.

**Large files.** For a 200 MB file, import costs about 170 ms of hashing and writing on top of the import time above.
