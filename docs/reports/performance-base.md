# Margin performance base report

Status: research baseline, not a plan of record. Built from five research reports and checked against the code at commit `9ae0c4b` (read-only clone `margin-perf-system`). Date: 2026-12-20.

Inputs:

| Short name | File | Machine | IDs |
|---|---|---|---|
| v1 | `margin-research-reports/performance-v1.md` | none (code reading, ADR numbers) | F1–F28 |
| ink | `margin-research-reports/mba/perf-ink.md` | M4 MacBook Air (Mac16,13) | I1–I20 |
| storage | `margin-research-reports/mba/perf-storage.md` | M4 MacBook Air (Mac16,13), macOS 27.2.1 | ST-S1–ST-S19 |
| library | `margin-research-reports/perf-library.md` | M1 Pro MacBook Pro (MacBookPro18,1), 16 GB | N1–N10 (plus F16–F24 re-checked) |
| system | `margin-research-reports/perf-system.md` | M1 Pro MacBook Pro (MacBookPro18,1) | SY-S1–SY-S15 |

All timings are release builds (`swift test -c release` or equivalent) unless marked "debug".

---

## 1. Summary

Margin's drawing core is in good shape. Live ink, stroke geometry, the stroke eraser and undo are all well under a frame. The real problems are around the ink, not in it. First, whole-file saves run on the main thread when the user switches tabs, edits notebook details or receives a sync slice. On a dense page that is 78 ms, about nine dropped frames. Second, coarse SwiftUI observation turns every edit or autosave into O(page) or O(library) work for views that did not change. Third, every save rewrites whole files: the page file, `notebook.json`, `undo.json` and `index.json`. Fourth, a few render paths have no culling: text boxes, the pixel-eraser preview and the lasso. Most fixes are small and local. Only three need a format or architecture change: a chunked page file, sync off the main thread, and a finer observation model. None of the top 10 needs the format to change. All the numbers come from Macs. The iPad numbers still need Instruments (section 7).

### Top 10

"Measured gain" is the largest measured cost the change removes, on the named machine. "Inferred" means the number is derived from measured parts but was not measured end to end.

| Rank | ID | Change | Area | User-visible effect | Measured gain | Effort | Data-safety risk | Sources |
|---|---|---|---|---|---|---|---|---|
| 1 | P1 | Awaited background save instead of `document.save()` on tab switch, close, metadata edits and `saveAll` | Save | No freeze when switching notebooks or starring an open notebook | 78.3 ms main-thread block removed per switch on a 5k-stroke page (M4); 16.6 ms at 1k; 7.4 ms at 150×30 (M1 Pro) | M | Medium: the save must finish before the document is dropped | F10, ST-S2, ST-S17, SY-S4 |
| 2 | P2 | Cull text boxes by fitted frame per tile and cache framesetters | Ink / render | Text-heavy pages fill in at once when scrolling or zooming; faster thumbnails | 28.9 ms to ~1 ms per tile at 200 boxes (M4; target Inferred) | S | None (draw only) | F3, I6 |
| 3 | P3 | Canvas gets the changed IDs and dirty rect from the edit instead of diffing two full dictionaries | Canvas | Shorter pen-up hitch on dense pages; split view stays under a frame | 3.99 ms per stroke at 5k×100 (M4); 1.74–2.05 ms at 1k×100 (M1 Pro); doubles in split view | S | Low (a wrong rect gives stale tiles, never data loss) | F1, I1, I2, SY-S1 |
| 4 | P4 | Cache sorted library projections (`notebooks`, folder and tag counts) and drop the root `onChange` sort | Library | No stutter when autosave lands; sidebar stays smooth with many notebooks | ~50 ms per autosave at 2,000 notebooks (4–6 sorts × 10 ms, M1 Pro, Inferred count); sidebar 161 ms for 8 folders + 8 tags | S | None | F19, N1, SY-S7, ST-S19 |
| 5 | P5 | Key `PageView` and `PageThumbnail` tasks on that page's own revision, not the global one | Editor | Less CPU and battery per stroke; fewer redundant thumbnail jobs | Removes O(visible pages) actor hops, SQLite `words()` queries and O(pages) scans per edit (each <1 ms, Inferred total) | S | Low (stale view only) | F4, F24, N3, N4, SY-S3 |
| 6 | P6 | Write `notebook.json` only when page structure or metadata changes; append-log `undo.json` | Save | Shorter saves, less flash wear and battery | `undo.json` is ~20 ms of a 25 ms save after 200 moves (1.42 MB); `notebook.json` is 290 KB per save on a 500-page notebook (M4) | M | Medium: changes crash-recovery order | F11, ST-S3, ST-S4, SY-S8 |
| 7 | P7 | Incremental pixel-eraser preview (cut only new samples) with a uniform-grid spatial index | Ink | Pixel eraser keeps up on dense pages | 70 ms per 59-sample drag at 5k strokes (1.19 ms per sample and growing) (M4) | M | Medium: preview and commit must give the same pieces and IDs | F6, F9, I5, I10, I11, I12 |
| 8 | P8 | Coalesce `index.json` writes off main; do not rewrite `notebook.json` on open | Library | Faster open and star/rename at large library sizes | `openNotebook` 32.6 ms down to ~0.3 ms at 2,000 notebooks (M1 Pro); `setFavorite` 34.4 ms | S | Low: `index.json` is a rebuildable cache | F20, ST-S5, ST-S6, N7 |
| 9 | P9 | Schedule OCR: coalesce, re-OCR only changed regions, respect Low Power and thermal state | Search / energy | Less battery drain while writing | 284–661 ms of Vision CPU per page per pause (M1 Pro), off main | M | None (search index only) | F16, N2, N10 |
| 10 | P10 | Memory budget: byte-budget caches, purge on memory warning, release background tabs | Memory | Fewer iPad jetsam kills with many tabs open | Tiles ~30 MB per canvas (Inferred); image cache up to 58.6 MB; dense All Pages browse ~610 MB (M1 Pro) | M | Low: never evict dirty pages | F22, F23, F25, I18, N5, N6, SY-S5, SY-S11 |

![Gain vs effort](img/perf-gain-vs-effort.svg)

---

## 2. How to read this

**Machines.** The M4 (Mac16,13) is a fanless MacBook Air with a faster core than the M1 Pro (MacBookPro18,1). For single-threaded work such as JSON coding and sorting, the M4 ran 20–40% faster on matching fixtures: page encode at 1k×100 was 11.2 ms on M4 vs 16.1 ms on M1 Pro. Neither machine is an iPad. An A14/A15 iPad is probably 1.5–2.5× slower than the M4 on one core and has much less RAM. Treat every ms here as a lower bound for older iPads (Inferred).

**Measured vs Inferred.** Measured means a benchmark printed the number. Inferred means it was worked out from code reading or by adding measured parts, for example "4–6 sorts × 10 ms". Each finding is tagged.

**Fixture names.** "5k×100" means 5,000 strokes of 100 points each. "150×30" means 150 strokes of 30 points.

**Unified IDs.** P-numbers are used from here on. Source IDs are kept so readers can trace them back.

| P | Short name | Sources |
|---|---|---|
| P1 | Background saves on switch, close, metadata edits | F10, ST-S2, ST-S17, SY-S4 |
| P2 | Text-box culling and framesetter cache | F3, I6 |
| P3 | Edit-driven canvas dirty rect; no full diff; configure only on change | F1, I1, I2, I3, I9, SY-S1 (diff part) |
| P4 | Cached library projections | F19, N1, SY-S7, ST-S19 |
| P5 | Per-page reload keys for `PageView` and `PageThumbnail` | F4, F24, N3, N4, SY-S2, SY-S3 |
| P6 | Smaller per-save side files (`notebook.json`, `undo.json`) | F11, ST-S3, ST-S4, SY-S8 |
| P7 | Incremental pixel eraser and grid index | F6, F9, I5, I10, I11, I12 |
| P8 | Coalesced `index.json`, no touch write on open | F20, ST-S5, ST-S6, N7 |
| P9 | OCR scheduling and energy policy | F16, N2 (OCR part), N10 |
| P10 | Memory budget and tab lifetime | F22, F23, F25, I18, N5, N6, SY-S5 (lifetime), SY-S11, SY-S14 |
| P11 | Typing path: hidden text ID instead of filtering `shown` | F5, I7, I8 |
| P12 | Sync build and apply off main | F14, ST-S9, ST-S10, ST-S12, ST-S14 |
| P13 | Chunked binary page file | ST-S1, I17, SY-S11 (encoder note) |
| P14 | Observation split of `EditorState` and `NotebookDocument` | F26, F27, F28, SY-S1, SY-S12 |
| P15 | Faster committed-ink renderer (CG state batching, then Metal or per-stroke layers) | F2, I4 |
| P16 | Search worker that indexing cannot block | F17, SY-S6, N8 |
| P17 | Sync tracker without whole-array copies | F13, ST-S11, SY-S2 |
| P18 | Lasso via grid index and bounds cull | F8, I14, I19 |
| P19 | Keep `ThumbnailCache` when the editor closes | SY-S5 (cache part) |
| P20 | Debounce tool-options `UserDefaults` write; quiet ticker and poll | F28 (options), SY-S9 |
| P21 | One launch index pass | F18, F21, N2 |
| P22 | Search revision churn | N8, N9 |
| P23 | History GC and `versions.json` | F12, ST-S7, ST-S8, ST-S15 |
| P24 | Tombstone growth | F15, ST-S13 |
| P25 | Live layer and tile hop | F7, I13, I16, I20 |
| P26 | Selection transform bounds | I15 |
| P27 | Build settings and cross-module inlining | SY-S13 |
| P28 | Duplicate notebook off main | ST-S16 |
| P29 | Detached load tasks not cancelled | SY-S10 |
| P30 | `library.json` and `.sync` bookkeeping rewrites | ST-S18 |
| P31 | Signposts and benchmarks as a gate | SY-S15, v1 measurement plan |

---

## 3. System overview

```mermaid
flowchart LR
  subgraph Main["Main thread (MainActor)"]
    IN[Pencil / touch input] --> LIVE[Live ink layer<br/>CAShapeLayer per event]
    LIVE -->|pen up| ES[EditorState<br/>~60 observed fields]
    ES --> DOC[NotebookDocument.apply<br/>tracked + SyncTracker]
    DOC -->|revision bump| PV[PageView x visible<br/>.task id revision]
    PV --> PC[PlatformCanvas.configure<br/>setNeedsLayout always]
    PC --> CL[CanvasLayers.update<br/>guard then 2-dict diff]
    DOC --> TH[PageThumbnail x visible<br/>.task id revision]
    DOC -->|switch, close, metadata| SSAVE[[document.save sync<br/>78 ms at 5k]]
    LIB[LibraryStore summaries] --> ROOT[Root onChange notebooks<br/>4-6 full sorts]
    ROOT --> SREF[search.refresh]
    SYNC[[SyncPort.applySlice<br/>merge + save on main]]
  end
  subgraph BG["Background threads"]
    TILE[CATiledLayer tiles<br/>PageRenderer 512 px]
    BSAVE[saveInBackground<br/>whole page JSON rewrite]
    IDX[index.json writer]
    OCR[SearchWorker actor<br/>Vision OCR whole page]
  end
  CL --> TILE
  DOC -->|2 s idle| BSAVE
  BSAVE --> LIB
  BSAVE --> IDX
  SREF --> OCR
  classDef hot fill:#D55E00,color:#fff,stroke:#000;
  classDef warm fill:#E69F00,color:#000,stroke:#000;
  class SSAVE,SYNC,ROOT hot;
  class CL,PV,TH,TILE,BSAVE,OCR warm;
```

Red marks main-thread blocks of 50 ms or more. Orange marks per-edit O(page) or O(library) work, or heavy background CPU.

![Cost vs content size](img/perf-scaling.svg)

---

## 4. Component by component

Each component covers what it does, its big-O, the numbers, the findings and a fix sketch. Paths are relative to the repo root at `9ae0c4b`.

### 4.1 Input and live ink

- **What:** `PlatformCanvas` receives touches. `CanvasLayers` adds one `CAShapeLayer` per input event and merges them every 66 layers. Pen-up hands the stroke to the document.
- **Big-O:** O(1) per event, plus an O(n²) path copy over the gesture during merges (I13).
- **Numbers (M4):** geometry is 0.0014 ms per append. Laser and presenter are off the hot path (I20).
- **Findings:** P25 (F7, I13, I16) is low priority. One main-queue hop per tile and a generation bump per preview are small (Inferred).
- **Fix:** a ring of reusable layers and an incremental path append. Do this only after Instruments shows frame drops during long strokes.

### 4.2 Committed tile rendering

- **What:** a `CATiledLayer` with 512 px tiles, drawn on background threads by `PageRenderer.draw` (`MarginCore/Sources/MarginCore/Ink/PageRenderer.swift:20-41`). Strokes are culled by bounds at `:35`.
- **Big-O:** O(strokes intersecting the tile × points) for the fill. Outlines are cheap.
- **Numbers (M4, one 512 px tile at 2×):**

  | Page | Tile time |
  |---|---|
  | 100×40 | 0.35 ms |
  | 1k×40 | 2.22 ms |
  | 5k×40 | 9.74 ms |
  | 1k×200 | 10.6 ms |
  | 5k×200 | 45.9 ms |

  - A full fit-width page at 1k×40 takes 11.9 ms with the pen and 39.3 ms with the pencil.
  - Zooming in makes tiles cheaper: 0.35 ms at 8 px/pt.
- **Findings:**
  - I4 (P15): pen-up on a dense page redraws 1–4 tiles at 10–46 ms each. The cost is the CoreGraphics fill.
  - F2 is corrected. An outline costs 0.003–0.058 ms, so a path cache saves less than 10–20%.
- **Fix:**
  - Short term: batch CoreGraphics state changes by colour and width, and draw only the dirty rect.
  - Long term (L): per-stroke `CAShapeLayer`s for recent strokes, or a Metal renderer. Decide only after an iPad trace shows that tile fill-in latency is what users actually see.

### 4.3 Text boxes

- **What:** `PageRenderer.drawText` (`PageRenderer.swift:184-196`) creates a new `CTFramesetter` and `CTFrame` for every box, on every tile.
- **Code check:** `for element in content.elements where element.isText || element.bounds.intersects(visible)` at `PageRenderer.swift:35` draws every text box on every tile. The comment admits it: "ponytail: lays out every box per tile".
- **Big-O:** O(boxes × text length) per tile.
- **Numbers (M4):**
  - A tile with no boxes on it costs 1.48 ms with 10 boxes elsewhere on the page, 7.27 ms with 50 and 28.9 ms with 200.
  - At 50 boxes the font matters: system 6.17 ms, Helvetica Neue 8.16 ms, Comic Sans 7.39 ms.
  - `fittingHeight` costs 0.13–0.34 ms (M4) and 0.17–0.21 ms (M1 Pro).
- **Findings:** P2 (F3, I6) is confirmed.
- **Fix:** cull with the fitted frame, outset by a few points (the comment's worry about text drawing past its frame is handled by the outset), and cache the framesetter per box keyed on text, runs and width. Target: under 1 ms per tile at 200 boxes.

### 4.4 Eraser and lasso

- **What:**
  - Stroke eraser: hit test per sample.
  - Pixel eraser: `CanvasLayers.eraseLive` (`App/Platform/CanvasLayers.swift:215-236`) re-cuts every touched stroke with the whole sweep on every sample. The comment there admits it: "ponytail: redoes the cut for touched strokes each frame".
  - Lasso: ray-casting over every point.
- **Big-O:**
  - Stroke eraser: O(strokes) per sample.
  - Pixel eraser: O(touched strokes × sweep length) per sample, so a drag is O(n²) overall.
  - Lasso: O(points × polygon edges).
- **Numbers (M4):**
  - Stroke eraser: 0.013 / 0.057 / 0.225 ms per sample at 1k / 5k / 20k strokes.
  - Pixel-eraser drag: 70 ms for 59 samples at 5k (14.4 ms at 1k).
  - Lasso: 0.88 ms (1k, 50-gon), 4.22 ms (5k, 50-gon), 20.3 ms (5k, 300-gon).
  - Move and scale: 0.07–0.09 ms. `doc.apply` of 300 moves: 5.96 ms.
- **Findings:** P7 and P18. The stroke eraser is fine (I10). The pixel eraser and the lasso are not.
- **Fix:**
  - A uniform grid (for example 64 pt cells) maintained by `NotebookDocument` per page.
  - The pixel-eraser preview cuts only against the new sweep segment and keeps the earlier pieces.
  - The commit must still produce exactly the preview's pieces, with stable IDs for the pieces. See section 9.

### 4.5 Canvas update and diffing

- **What:** `PlatformCanvas.configure` (`App/Platform/PlatformCanvas.swift:159-175`) always calls `setNeedsLayout()` at `:173`. `layoutSubviews` (`:176-180`) then calls `CanvasLayers.update` (`CanvasLayers.swift:161-211`). That method resets layer transforms, then guards at `:192` with `content != previousContent || page != previousPage`. If the content changed, it builds two `[UUID: CanvasElement]` dictionaries at `:195-196` and compares every element.
- **Code check:** the guard runs before the diff. A canvas whose content did not change pays only the `!=` check. `NotebookDocument.loadContent` returns the cached value (`NotebookDocument.swift:118`), so unchanged pages hand back the same array buffer and the check costs almost nothing.
- **Big-O:** O(elements) for the edited canvas. Near O(1) for the others.
- **Numbers:**
  - Diff: 3.99 ms at 5k×100 (M4), 0.78 ms at 1k×100 (M4), 1.74–2.05 ms at 1k×100 (M1 Pro).
  - Equality of distinct but equal arrays: 0.27 ms at 1k×100 (M1 Pro). Sharing the stroke point buffers makes it near zero (M4).
- **Findings:** P3. SY-S1 is corrected: the diff does not run on every visible canvas for every edit (section 6).
- **Fix:**
  - `NotebookDocument` already knows the inserted and removed IDs (`NotebookDocument.swift:646-660`). Publish them with the revision.
  - The canvas then invalidates only those bounds.
  - Make `PlatformCanvas` `Equatable` on a content token, so SwiftUI skips `configure`.

![Main-thread budget per event](img/perf-edit-budget.svg)

### 4.6 Editor state and observation

- **What:** `EditorState` is one `@Observable` with about 60 fields. `NotebookDocument.notebook` holds the whole `pages` array. `EditorView`'s body reads dozens of properties and rebuilds `editorCommands`, a closure dictionary (`App/Editor/EditorView.swift:397-421`), on every run.
- **Big-O:** each edit invalidates every view that read `document.notebook` or `revision`, which is O(views).
- **Numbers (M1 Pro):**
  - Observation fan-out: 0.55 µs with 1 observer, 75 µs with 200.
  - Registration: 0.74 µs.
  - Each change to tool options JSON-encodes all options to `UserDefaults` at `App/Editor/EditorState.swift:86-88`: 136–143 µs.
- **Findings:**
  - P14 (L).
  - P20 (S).
  - SY-S2/P17: `tracked` copies `notebook` at `NotebookDocument.swift:573`, then `updatePage` mutates `pages`, which forces a copy-on-write of the whole `PageInfo` array on each edit (O(pages)).
- **Fix:**
  - Short term: debounce the options write, and take `pages.map(\.id)` out of `EditorView`'s `.onChange` at `EditorView.swift:199`.
  - Long term: split into `ToolState`, `EditSession`, `DocumentSession`, `PagesModel` and `LibraryIndex` (SY target architecture), so a stroke only wakes the canvas of the page that changed.

### 4.7 Page views and thumbnails

- **What:**
  - `PageView` runs `.task(id: "\(editor.revision)-\(active)")` at `App/Editor/PageView.swift:128-149`. On every edit, every visible page re-runs `loadContent`, `ImageAssetCache.load` and `search.words`.
  - `loadContent(for:)` runs `listed()`, an O(pages) scan, before the cache check (`NotebookDocument.swift:117-118`).
  - `PageThumbnail` (`EditorView.swift:1428-1444`) is keyed on `page.modifiedAt` and `editor.revision`, so every visible thumbnail re-runs too.
- **Big-O:** O(visible pages + visible thumbnails) of tasks and actor hops per edit, plus O(pages) scans each.
- **Numbers:**
  - `words()`: 0.04–0.07 ms (M1 Pro).
  - One thumbnail render: 7.6 ms (150×30) and 46.3 ms (1k×30) at 256 px (M1 Pro).
- **Findings:**
  - P5 is confirmed.
  - F24 is partly confirmed. Thumbnails fill the document cache through `loadContent`. `trimCache` (`EditorState.swift:556-564`) runs only when a `PageView` appears or disappears, so the cache stays bounded once the user scrolls but can grow while only the page grid is shown.
  - Library tiles use `firstPageSnapshot` (`App/Library/NotebookTile.swift:15`) and never touch the document cache.
- **Fix:**
  - Key each task on that page's own revision (`page.modifiedAt` already works for that).
  - Fetch `words()` only when VoiceOver is running.
  - Check the cache before `listed()`.

### 4.8 Save pipeline

- **What:**
  - `NotebookDocument.save()` (`NotebookDocument.swift:1020-1027`) is synchronous on the main actor. `saveInBackground()` (`:1032-1046`) encodes and writes on a detached task.
  - `NotebookWriter.write` (`MarginCore/Sources/MarginCore/Storage/NotebookWriter.swift:93-165`) runs under one lock. It writes dirty page files at `:136`, `notebook.json` at `:140` and `undo.json` at `:142-144`, then deletes.
- **Callers of synchronous save:**
  - Tab switch: `App/AppSession.swift:344`.
  - Leaving the editor: `:483`. On the back button, `EditorView.swift:520` first awaits `saveNow()` in the background, so this later synchronous save is usually free.
  - Metadata edit of an open notebook: `LibraryStore.swift:509-512`.
  - `saveAll`: `:468-474`.
  - Sync slice: `SyncPort.swift:178`.
  - Sync conflict: `:81`.
- **Code check:** `save()` does not wait for `pendingSave`. If a background write is in flight, the main thread blocks on the writer lock until it finishes (SY-S4 confirmed).
- **Big-O:** O(page size) per dirty page per save. The whole file is always rewritten.
- **Numbers (M4):**
  - 10-stroke add: 2.5 ms on a 100-stroke page, 16.6 ms at 1k and 78.3 ms at 5k (17.9 MB written).
  - Encode is 56.2 ms of the 78.3 ms.
  - Write amplification per one-stroke save is ~50×, ~500× and ~2,500× at 100, 1k and 5k strokes.
  - On M1 Pro, a one-stroke save at 150×30 takes 7.41 ms on main.
  - A manual encoder is 7.4× faster than `JSONEncoder` (M1 Pro, SY row 10).
- **Findings:**
  - P1: main-thread saves.
  - P13: format, L.
  - P6: side files.
- **Fix:**
  - P1: replace each synchronous call with `await saveInBackground()`. Keep the document alive until that finishes.
  - P13, later: a chunked page file (fixed-size element chunks with a small manifest) or a hand-written binary codec. That cuts per-save writes to the changed chunk.

![Write amplification](img/perf-write-amplification.svg)

### 4.9 Undo and history

- **What:**
  - `undo.json` holds up to 200 ops within an 8 MiB budget (`NotebookDocument.swift:19`, `:65`). It is rewritten in full whenever `undoDirty` is true (`:998`), which is after every edit on a notebook with sync metadata. The comment at `:1001` admits it: "ponytail: whole-file rewrite per save".
  - History packs and `versions.json` are small.
- **Numbers (M4):**
  - `undo.json` is 1.42 MB after 200 moves and costs ~20 ms of a 25 ms save. It reached 3.99 MB in the growth test.
  - History pack 913 B. `versions.json` 776 B.
- **Findings:**
  - P6: undo.
  - P23: GC is O(records × refs) per removal (`NotebookWriter.swift:283`, `PageHistory.swift:338`). Inferred, and small at today's sizes.
  - F12 is corrected by ST-S15: warm capture is not 8–24 ms in release.
- **Fix:** append undo ops to a log and compact on close. Keep `undo.json` separate from `notebook.json`, as ADR-017 requires.

### 4.10 `notebook.json` and `index.json`

- **What:**
  - Every element edit calls `notebook.updatePage(info)` (`NotebookDocument.swift:655` → `MarginCore/Sources/MarginCore/Models/Notebook.swift:87-91`), which sets `modifiedAt`. The snapshot sets `notebookDirty = hasUnsavedChanges` (`NotebookDocument.swift:1060`), so `notebook.json` is rewritten on every save.
  - `index.json` is rewritten in full in two places. After a background save, `didSaveInBackground` (`LibraryStore.swift:351-358`) writes it off main. In `didSave` → `saveIndex` (`:334-339`, `:526-529`), used by open with touch, metadata edits and synchronous saves, it is written synchronously on main.
- **Numbers:**
  - `notebook.json` is 290,614 B for 500 pages (M4).
  - `index.json` is 145.7 KB at 300 notebooks (M4) and 1,144 KB at 2,000 (M1 Pro).
  - `openNotebook` with touch: 10.7 ms vs 5.3 ms without, for a 500-page notebook (M4); 32.6 ms vs ~0.3 ms at 2,000 notebooks (M1 Pro).
- **Findings:** P6 and P8.
- **Fix:**
  - Store `modifiedAt` per page in the page file, or accept a stale value in `notebook.json` until close.
  - Write `notebook.json` only when the page list or notebook metadata changes.
  - Coalesce `index.json` writes into one debounced background write.
  - Keep `lastOpenedAt` in the index only.

### 4.11 Sync

- **What:**
  - `SyncTracker` stamps each edit and persists `.sync/pending.json`, `clock.json`, `deletes.json` and `chunks.json` before every save.
  - `SyncPort.applySlice` (`SyncPort.swift:145-195`) runs on the main actor (`LibraryStore` is `@MainActor`, `LibraryStore.swift:122`), merges, and calls `doc.save()` at `:178`.
  - CKSyncEngine is not active in unsigned builds, so this only affects signed builds and tests today.
- **Numbers (M4):**
  - Tracker: 1.05 ms per edit on a 5k page.
  - `outgoingRecords` for 67 keys: 179.5 ms (4.26 MB).
  - No-op `applyIncoming`: 106.3 ms.
  - 20-stroke slice on a 1k page: 57.2 ms.
  - Fresh-device materialise: 39.2 ms.
  - Synchronous decode of a 5k page: 70 ms on main.
- **Findings:** P12 (L), P17, P24.
- **Fix:**
  - Build records and run the merge on a background actor that owns a snapshot. Hand the result back to main and save it in the background.
  - Do not start until the sync convergence test (`replicasConvergeUnderRandomEditsAndDelivery`) covers both orders.

### 4.12 Launch

- **What:**
  - `session.load()` reads `index.json` (or rebuilds it from the packages).
  - The root `.onChange(of: session.library.notebooks)` (`App/MarginApp.swift:80-84`) then calls `search.refresh`, which cancels and restarts any in-flight index pass after a 2 s debounce (`App/SearchController.swift:118-140`). Any summary change during launch therefore restarts indexing (N2).
- **Numbers (M1 Pro):**
  - Load via index: 1.53 / 7.83 / 49.25 ms at 50 / 300 / 2,000 notebooks.
  - Full rebuild: 15.8 / 89.6 / 596.5 ms.
- **Findings:** P21 (F21, N2).
- **Fix:** refresh only when the set of notebook IDs or their `modifiedAt` actually changes, and resume indexing instead of restarting it.

### 4.13 Library model

- **What:** `LibraryStore.notebooks` (`LibraryStore.swift:211-213`) is a computed property: it filters and sorts all summaries on every read. `notebooks(inFolder:)` (`:242-248`) calls it again. The sidebar calls it once per folder row and once per tag row (`App/Library/LibrarySidebar.swift:141`, `:176`). `pruneTabs` and `refreshDue` call it too (`AppSession.swift:188`, `:491`).
- **Big-O:** O(N log N) per read, times (folders + tags + root observers) per change.
- **Numbers (M1 Pro):**

  | Measure | 50 notebooks | 300 | 2,000 |
  |---|---|---|---|
  | `notebooks` | 0.16 ms | 0.91 ms | 9.99 ms |
  | Sidebar-like workload (8 folders + 8 tags) | 2.64 ms | 14.8 ms | 161 ms |
  | `dueCounts` | 1.0 ms | 4.8 ms | 33 ms |

  The system report measured `notebooks` at 0.80 ms at 300, which agrees.
- **Findings:** P4 is confirmed in the code. The sidebar figure scales with the user's own folder and tag count, so 8 + 8 is only an example.
- **Fix:** keep a sorted array and per-folder and per-tag counts, updated in `didSave` and in metadata changes. Expose them as stored observed properties.

### 4.14 Search and OCR

- **What:**
  - One `SearchWorker` actor (`App/SearchController.swift:7`) owns a SQLite FTS5 index protected by one `NSLock` (`MarginCore/Sources/MarginCore/Search/SearchIndex.swift:83`).
  - The handwriting hash base64-encodes every stroke (`MarginCore/Sources/MarginCore/Search/SearchIndexer.swift:97`) and then runs SHA-256.
  - OCR re-runs Vision on the whole page whenever the hash changes.
- **Numbers (M1 Pro):**
  - Index build: 0.43–0.45 ms per page.
  - Query p50: 1.24 ms at 1k pages and 12.25 ms at 10k.
  - `matchingPages`: 22.5 ms at 10k.
  - Hash: 0.3–1.8 ms. Raw bytes instead of base64 strings bring 3.44 ms down to 1.29 ms.
  - OCR: 284–661 ms per page.
  - A query during re-index is not blocked (0.51 ms). A serial actor that does 50 ms of synchronous work delays the next call by 52.5 ms.
- **Findings:**
  - P9.
  - P16 (Inferred blocking under OCR).
  - P22.
  - F17 is corrected: `words()` is cheap, and the cost is the per-edit calls (P5).
- **Fix:**
  - Hash the raw codec bytes.
  - Re-OCR only the dirty region.
  - Queue OCR on a separate actor from queries.
  - Back off in Low Power Mode and at serious thermal state.

### 4.15 Thumbnails and caches

- **What:**
  - `ThumbnailCache` clears everything once it reaches 80 entries (`App/Library/NotebookTile.swift:18`, `:25`).
  - `ImageAssetCache` clears everything at 8 entries (`App/ImageImport.swift:71`).
  - `EditorView.onDisappear` calls `ThumbnailCache.shared.removeAll()` (`EditorView.swift:224`), so every return to the library re-renders all covers.
- **Numbers (M1 Pro):**
  - A thumbnail is 182 KB, so 80 of them use ~14.6 MB.
  - A 12 MP image decodes in 31.7 ms to 7.3 MB at 1600 px. Eight decodes take 261 ms and use 58.6 MB.
- **Findings:** P10 and P19.
- **Fix:**
  - An LRU with a byte budget (for example 32 MB thumbnails and 64 MB images on iPad), purged on memory warning.
  - Do not clear thumbnails when the editor closes. Key entries by `modifiedAt` so stale ones never hit.

### 4.16 Memory and tabs

- **What:**
  - `AppSession.tabEditors` holds a strong `EditorState` for each open tab (`AppSession.swift:255`), and each keeps its document, page cache and canvases.
  - The memory-warning handler (`MarginApp.swift:85-89`) clears only the active editor's PDF renderer and `ThumbnailCache`.
- **Numbers:**
  - Heap per page: 191 KB (150×30) and 1,249 KB (1k×30) (M1 Pro). The system report measured 126.7 KB per page.
  - All Pages browse of 500 pages: ~93 MB for typical pages and ~610 MB for dense ones.
  - Tiles: ~30 MB per canvas at fit width, so 5 canvases need ~100–150 MB (Inferred).
  - `SearchWorker.known`: 2 MB.
- **Findings:** P10 (I18, N5, N6, SY-S14).
- **Fix:**
  - On memory warning, trim every tab's page cache to its dirty pages, drop canvas tiles off screen, and clear the image cache.
  - Release tabs that have been in the background for N minutes, after an awaited save.

### 4.17 Build settings

- **What:** XcodeGen defaults: `-O` with whole-module optimisation, no explicit settings for the package, and no `@inlinable` in MarginCore.
- **Numbers (M1 Pro):** a cross-module `bounds` read costs 6.3 ns, against 1.24 ns for a local read.
- **Findings:** P27 is small. It only matters inside the inner loops of the renderer and hit tests.
- **Fix:** mark hot small accessors in `Stroke` and `CanvasElement` `@inlinable`, or move the hot loops into MarginCore. Do not enable `-Ounchecked`.

### 4.18 Energy

- **What:** the main costs are:
  - OCR after every pause (P9).
  - The per-edit task storm (P5).
  - The thumbnail re-render (P5, P19).
  - The audio ticker, tool-options writes and the storage poll (SY-S9, P20).
  - Full-file writes (P6, P13).
- **Findings:** no Low Power Mode or thermal awareness (N10).
- **Fix:** an `EnergyPolicy` in MarginCore that the App feeds with `ProcessInfo` thermal and power state. OCR, due scans and covers consult it.

---

## 5. System level

**Threading model (today).**
- Main thread: all model state (`@MainActor` `NotebookDocument`, `LibraryStore`, `SyncTracker`), every synchronous save, sync apply and record build, `index.json` on metadata paths, and library sorts.
- Off main: tile drawing (CATiledLayer), background saves, OCR and search (actor), and thumbnails (actor).
- Rule to adopt: no JSON encode or decode, file write, SHA or Vision work on main. Main only snapshots state and applies results.

**Observation granularity.** There are three coarse roots:
- `EditorState`: all tool, UI and selection state.
- `NotebookDocument.notebook`: page list and metadata.
- `LibraryStore.summaries`.

Any change wakes every reader. Measured fan-out is cheap (75 µs for 200 observers). What costs is the work each woken body does: sorts, `pages.map`, task restarts and the canvas compare. The order of fixes:
1. Stop doing O(N) work in bodies (P4, P5).
2. Narrow keys (P3, P5).
3. Only then split the objects (P14).

**Caching layers.**

| Layer | Holds | Eviction today | Target |
|---|---|---|---|
| Document page cache | Decoded `PageContent` | `trimCache` on page visibility | Same, plus a memory-warning trim to dirty pages |
| Canvas tiles | CATiledLayer bitmaps | None | Purge off-screen tiles on warning |
| `ThumbnailCache` | 256 px images | Clear-all at 80 and on editor close | Byte-budget LRU |
| `ImageAssetCache` | Decoded images | Clear-all at 8 | Byte-budget LRU |
| PDF renderer | Pages per canvas | `removeAll` on warning (active editor only) | All editors |
| `SearchWorker.known` | Decoded notebooks | Never | Drop on warning |

**I/O pipeline (target).** Edits go to the document, and the document marks pages dirty. A single background save actor coalesces dirty state every 2 s and on lifecycle events. It writes changed page chunks (P13 later), then `notebook.json` only if the structure changed, then the undo log append, then one coalesced `index.json` write. Every caller that must "save now" awaits the same task. No caller encodes on main.

**Target architecture (from SY, adjusted):**
- `ToolState`, `EditSession` (selection, text draft), `DocumentSession` (the document and its save actor), `PagesModel` (page list, per-page revision tokens) and `LibraryIndex` (sorted projections and counts).
- The canvas observes only its page's token and its dirty rect.

**Order to get there without risking data:**
1. Measurement first: signposts and benchmarks as gates (P31).
2. Pure view-side fixes with no data path: P2, P3, P4, P5, P19, P20.
3. Save-path fixes that keep today's file format and write order: P1, P8, then P6.
4. Memory and lifetime: P10.
5. Concurrency of sync and search: P12, P16, behind the convergence tests.
6. Observation split: P14.
7. Format work last: P13, with a migration and a reader for both formats.

---

## 6. Corrections to the first pass

| v1 item | Verdict | Evidence |
|---|---|---|
| F1 canvas deep-compares the page twice | Corrected | The guard at `CanvasLayers.swift:192` returns early for unchanged content. Same-buffer equality is ~0 ms (I1). The cost is the 2-dictionary diff, only on the changed canvas: 3.99 ms at 5k×100 (M4). |
| F2 path cache for outlines | Dropped | An outline is 0.003–0.058 ms. Fill dominates (I4). |
| F3 text boxes laid out on every tile | Confirmed | `PageRenderer.swift:35`. 28.9 ms per tile at 200 boxes (I6). |
| F4 per-edit reload storm | Confirmed | `PageView.swift:128` and `EditorView.swift:1434` are keyed on the global `revision`. |
| F5 typing does O(page) work | Partly corrected | Typing writes to `textDraft` only (`EditorState.swift:237`). The page content does not change, so there is no diff or tile redraw per keystroke. What remains is the `shown` filter copy and an equality check (I7). The ink plan's "7–29 ms tile redraws per keystroke" is overstated. |
| F6 eraser preview | Confirmed and narrowed | Stroke eraser fine (I10). Pixel eraser O(n²) per drag (I11, `CanvasLayers.swift:215-236`). |
| F7 one live layer per event | Confirmed, low | I13. |
| F8, F9 lasso and no spatial index | Confirmed | 20.3 ms at 5k, 300-gon (I14). |
| F10 full-page rewrite and synchronous saves | Confirmed with one fix | Sync saves at `AppSession.swift:344` and `:483`, `LibraryStore.swift:509-512` and `:468-474`. `EditorView.swift:520` awaits `saveNow()` first, so its later synchronous save is usually free. |
| F11 `undo.json` rewrite | Confirmed | ~20 ms per save at 1.42 MB (ST-S3). `NotebookDocument.swift:998`. |
| F12 history warm capture 8–24 ms | Corrected | That was debug. In release, history is tiny and the save is 74–78 ms with no warm-up gain (ST-S15). |
| F13 sync tracking copies pages | Confirmed | `tracked` keeps `before = notebook` at `:573`, and `updatePage` then forces a copy-on-write of the pages array. 1.05 ms per edit at 5k (ST-S10). |
| F14 sync merge on main with save | Confirmed | `SyncPort.swift:178`. 57.2 ms per slice (ST-S12). |
| F15 tombstones | Confirmed (doc) | ST-S13. |
| F16 handwriting hash plus whole-page OCR | Confirmed, re-weighted | Hash 0.3–1.8 ms. OCR 284–661 ms dominates (library). |
| F17 search contention and `words()` | Corrected | `words()` is 0.04–0.07 ms. A query during re-index is not blocked (0.51 ms). Blocking under OCR is Inferred. |
| F18 per-save reconcile | Confirmed | `MarginApp.swift:80-84` → `SearchController.refresh` on each summary change. |
| F19 library computed properties | Confirmed | `LibraryStore.swift:211-213`. Per sidebar row at `LibrarySidebar.swift:141`, `:176`. |
| F20 open and touch writes on main | Confirmed | `LibraryStore.swift:441-445`. |
| F21 launch extra work | Confirmed | N2. |
| F22, F23 caches clear-all | Confirmed | `NotebookTile.swift:18`, `:25`. `ImageImport.swift:71`. |
| F24 thumbnails fill the document cache | Partly corrected | True for the editor's `PageThumbnail`. Bounded by `trimCache` on the next page-visibility change. Library tiles do not use the document cache. |
| F25 PDF tile memory | Confirmed (Inferred) | Only the active editor's renderer is cleared on warning. |
| F26 `EditorView` invalidation | Confirmed | `canUndo` at `EditorView.swift:408` and `:538`. `pages.map(\.id)` `.onChange` at `:199`. |
| F27 `DocumentMoreMenu` built twice, `AnyView` | Not re-measured | Kept under P14, low. |
| F28 `EditorState` granularity, `options` didSet | Confirmed | `EditorState.swift:86-88`. 0.14 ms per change (SY). |

New findings not in v1:
- ST-S1 to ST-S19, I4, I6 sizing, I11, I14, I18, N1 to N10, SY-S5, SY-S10 and SY-S13.
- The biggest of these:
  - ST-S2 / SY-S4: synchronous save also on metadata edits and sync.
  - ST-S4: `notebook.json` is rewritten on every save.
  - N1: root `onChange` sorts.

---

## 7. Disagreements and open questions

**Resolved by reading the code:**

1. **Is the canvas diff paid on every visible canvas for every edit? No.**
   - System (M1 Pro) timed the dictionary diff on unchanged content at 1.74–2.05 ms and multiplied it by three canvases, giving ~6 ms per edit and 12 ms in split view.
   - Its benchmark (`bench-system/Tests/BenchTests/BenchTests.swift:367-377`) runs the diff loop directly and skips the guard at `CanvasLayers.swift:192`.
   - In the app, unchanged canvases return at the guard. Ink (M4) is right.
   - The diff is paid once per changed canvas: on the edited page, and on each extra pane that shows the same page.
2. **Equality of distinct but equal arrays: 0.0000 ms (ink) vs 0.27 ms (system).**
   - Both are correct for their fixtures. Ink's copy shared the stroke point buffers, so Swift's buffer-identity fast path applied. System decoded a fresh copy, so every point was compared.
   - In the app, `shown` (`PageView.swift:36-47`) shares buffers, so ink's number applies to typing. A page reloaded from disk would pay system's number.
3. **5k page decode: 70.2 ms (storage) vs 60 ms (ink), both on M4.**
   - The generators differ: the page is 17.34 MB vs 16.7 MiB, with different point jitter.
   - Use ~60–70 ms per 17 MB as the range.
4. **Page encode at 1k×100: 11.2 ms (M4) vs 16.1 ms (M1 Pro).**
   - The fixtures match, so the gap is the machine: the M4's faster single core.
5. **One-stroke save: 2.5 ms (M4, 100×100 page) vs 7.41 ms (M1 Pro, 150×30).**
   - The fixtures and machines differ, and the system save went through `doc.save()` with tracker persistence and `notebook.json`.
   - Not a contradiction, but neither number is a good predictor for an iPad.
6. **`openNotebook` touch cost: 10.7 ms (M4, 1 notebook of 500 pages), 5.7–6.8 ms (M1 Pro, 300 notebooks), 32.6 ms (M1 Pro, 2,000 notebooks).**
   - Different fixtures. The cost is `notebook.json` size plus `index.json` size. Both grow.
7. **Ink's I1 summary mapped F2 to "I5"** even though tile cost is I4 and I5 is the spatial index. This is a labelling slip in the source. This report uses I4 for tile cost.

**Open questions (need Instruments on a real iPad):**

| Question | Why it matters | Instruments template |
|---|---|---|
| How much main-thread time a pen-up really costs on an A14/A15 iPad with 2–3 pages visible | Sets the P3 and P5 priority. The Mac numbers fit within a frame. | Time Profiler + Hangs + os_signpost `ui.canvas.update` |
| Tile fill-in latency users see after pen-up on dense pages | Decides whether P15 (Metal / layers) is needed | Core Animation (commits) + signpost `ink.tile.draw` |
| Resident memory with 5 tabs of dense pages, and jetsam limits | Sizes the P10 budgets | Allocations + VM Tracker; `os_proc_available_memory` logging |
| How often `PageView` bodies run per stroke | Validates P14 vs the cheaper P5 | SwiftUI instrument (body counts) |
| Real `undo.json` write time on iPad flash | P6 priority | File Activity + signpost `save.writer` |
| Battery cost of OCR while writing for 30 min | P9 priority | Energy Log / Power Profiler |
| Sync apply time on device with real CloudKit slices | P12 timing | Time Profiler on a signed build (needs signing first) |
| Whether `notebook.sync != nil` holds for all user notebooks, which gates `undo.json` writes (`NotebookDocument.swift:998`) | Sizes P6 | Code plus a one-off log; no Instruments needed |

---

## 8. Roadmap

### Per-PR budgets

Any PR that touches these paths states its numbers. Mac release numbers are taken on the M4 (or M1 Pro) with the named benchmark. iPad numbers are spot checks with signposts.

| Path | Budget (M4 release) | Gate |
|---|---|---|
| Pen-up main-thread work, 5k×100 page, 1 canvas | ≤ 2 ms (today ~5 ms) | `benchEqualityAndDiff` + signpost `ui.canvas.update` |
| Keystroke main-thread work in a text box, 5k page | ≤ 1 ms | signpost `ui.page.body` |
| Text tile with 200 boxes | ≤ 2 ms (today 28.9 ms) | `benchTextAndImages` |
| Any tile at 5k×40 | ≤ 10 ms (today 9.74 ms; do not regress) | `benchTileRendering` |
| Main-thread time for tab switch or close, any page size | ≤ 8 ms | signpost `save.main` (new) |
| Main-thread time when an autosave lands, 2,000 notebooks | ≤ 2 ms (today ~50 ms) | `BenchLibraryModel` + signpost `library.onChange` |
| `openNotebook` / `setFavorite` at 2,000 notebooks | ≤ 5 ms (today 32–34 ms) | `BenchLibraryModel` |
| Bytes written per one-stroke save, 5k page | no increase; after P13 ≤ 256 KB | `benchBytesPerEdit` |
| `undo.json` bytes written per save | ≤ 64 KB after P6 | `benchUndoCap` |
| Pixel-eraser drag, 5k page, 59 samples | ≤ 15 ms total, ≤ 0.5 ms per sample | `benchLongStrokesAndPixelErase` |
| Memory after a memory warning, 5 dense tabs (iPad) | ≤ 150 MB resident | Allocations |
| Sync slice apply, main-thread part | ≤ 8 ms | `benchSync` + signpost `sync.apply` |

### Quick wins (S, about a day each)

| ID | Change | Verify |
|---|---|---|
| P2 | Cull text boxes by outset fitted frame; cache framesetters per box | `benchTextAndImages` (200 boxes ≤ 2 ms); UI screenshot test for text that overflows its frame |
| P3 | Publish the changed IDs and dirty rect with `revision`; canvas uses them; `Equatable` `PlatformCanvas` | `benchEqualityAndDiff`; signpost `ui.canvas.update`; split-view UI test |
| P4 | Stored sorted `notebooks` plus folder and tag counts in `LibraryStore` | `BenchLibraryModel` sidebar ≤ 5 ms at 2,000; library UI tests |
| P5 | Per-page task keys; `words()` only with VoiceOver; cache before `listed()` | Signpost count of `PageView.task` per stroke = 1; VoiceOver UI test |
| P8 | Coalesced background `index.json`; `lastOpenedAt` only in the index | `benchOpenNotebook`, `BenchLibraryModel`; relaunch test that the index rebuilds after a crash |
| P19 | Remove `ThumbnailCache.removeAll()` from `EditorView.onDisappear` | Library re-entry signpost; memory check |
| P20 | Debounce the options write (0.5 s) | SY `benchActorHopAndSerialization` row 5 |
| P11 | Pass `hiddenTextID` to the renderer instead of filtering `shown` | Keystroke signpost; typing UI tests |
| P31 | Signposts (`ink.tile.draw`, `ui.canvas.update`, `ui.page.body`, `save.main`, `save.writer`, `library.onChange`, `search.ocr`, `sync.apply`) | Present in a Points of Interest trace |

### Medium structural changes (M, 2–5 days each)

| ID | Change | Verify |
|---|---|---|
| P1 | Every save path awaits `saveInBackground`; `save()` awaits `pendingSave`; the document is retained until the save finishes | `benchFullNotebookSave` on main ≤ 1 ms; tab-switch UI test; kill-during-switch crash test (section 9) |
| P6 | `notebook.json` only on structure change; undo append log with compaction | `benchUndoCap`, `benchBytesPerEdit`; crash-order tests in `StorageTests` |
| P7 | Grid index plus incremental pixel-eraser preview | `benchLongStrokesAndPixelErase`; property test that preview pieces equal commit pieces |
| P18 | Lasso through the grid and bounds cull | `benchLassoAndTransform` 5k 300-gon ≤ 3 ms |
| P9 | OCR scheduler with energy policy and dirty-region OCR | `BenchSearchIndexPage`; Energy Log on iPad |
| P10 | Byte-budget caches, warning purge across tabs, background tab release | `BenchMemory`, `benchDocumentCacheMemory`; Allocations on iPad |
| P16 | Separate OCR from the query actor | `benchSearchIndexContention` with OCR in flight |
| P17 | Tracker stamps without whole-array copies | `benchSync` tracker ≤ 0.3 ms |
| P21, P22 | Refresh only on real ID or `modifiedAt` change; resume indexing | Launch signpost; one index pass per launch |

### Large changes (L, a week or more each)

| ID | Change | Verify |
|---|---|---|
| P12 | Sync build and apply on a background actor; result applied on main; background save | `benchSync`, `benchSyncMergeDiverged`; convergence tests (both orders); signpost `sync.apply` ≤ 8 ms |
| P13 | Chunked or binary page file with a migration reader | `benchPageEncodeDecode`, `benchBytesPerEdit`; format round-trip and old-file fixtures; ADR required |
| P14 | Observation split (`ToolState`, `EditSession`, `PagesModel`, `LibraryIndex`) | SwiftUI instrument body counts; full UI suite |
| P15 | CoreGraphics state batching, then Metal or per-stroke layers if the iPad trace demands it | `benchTileRendering`; Core Animation trace on iPad |

---

## 9. Data-safety guardrails

These are the rules from `AGENTS.md`, `docs/format.md`, `docs/history.md` and `docs/sync.md`, with the P-items that touch each one.

1. **Stable stroke IDs.** An element ID never changes through a save, an undo, a merge or a format change. The pieces from a pixel erase get new IDs once, at commit, and the preview must not mint IDs the commit does not reuse.
   - Touched by: P7 and P18 (eraser and lasso use the grid), P13 (format migration must keep IDs) and P12 (merge off main).
   - Test: round-trip IDs through save and load and through both formats. Also check that the eraser preview and the commit produce the same pieces.
2. **Page value removal goes through `NotebookWriter.write`.** Removed page values must be recorded by the writer (history and before-records) and never dropped by a side path.
   - Touched by: P1 (new await path must still go through `writer.write`), P6 (`notebook.json` write rules), P13 (chunk deletes) and P23 (GC).
   - Test: the history tests, plus a test that a page removed during an in-flight background save still lands in history.
3. **Crash-safe writes.** The write order today:
   1. pending
   2. pack
   3. before-records
   4. pages
   5. `notebook.json`
   6. `undo.json`
   7. deletes
   8. after-records
   9. GC

   A crash leaves at worst an orphan file, never a listed page without its file (`NotebookDocument.swift:1018-1019`, comment above `save()`). Writes use `.atomic`, which calls `fsync` before the rename; for power loss see ADR-033 (storage).
   - Touched by: P1 (a document must not be released or deleted while its save is in flight), P6 (when `notebook.json` is skipped, a crash must not leave a listed page missing; adding pages must still write it), P8 (`index.json` must stay rebuildable from packages) and P13 (manifest written after chunks).
   - Test: kill-at-each-step tests in `StorageTests`, and a launch after an `index.json` delete.
4. **Sync convergence.** Two devices applying the same records in any order end in the same state. Tracker persistence (`.sync/pending.json`) happens before the save, like an outbox.
   - Touched by: P12 (off-main apply must keep the snapshot and merge atomic per notebook), P17 (tracker changes), P24 (tombstone GC) and P1 (background save must keep the "persist tracker first" order, as `saveInBackground` already does at `NotebookDocument.swift:1036`).
   - Test: `replicasConvergeUnderRandomEditsAndDelivery` (MarginCore sync tests), run in both orders.
5. **Undo.** `undo.json` is never allowed to corrupt `notebook.json` (ADR-017), and losing it loses only undo.
   - Touched by: P6.
   - Test: a truncated log loads as "no undo" without blocking the open.

---

## 10. Appendix: benchmark index

Paths are under `margin-research-reports/`, a research workspace outside this repo; these benchmark files were never committed. M4 = Mac16,13. M1P = MacBookPro18,1.

| Test | File | Measures | Result | Machine |
|---|---|---|---|---|
| `benchOutlineGeneration` | `mba/bench-ink-tests/MarginCoreTests/BenchInkTests.swift:69` | Stroke outline build | 0.003 ms (40 pt) to 0.058 ms (2,000 pt) | M4 |
| `benchTileRendering` | same file `:99` | One 512 px tile, full page | 0.35–45.9 ms per tile; page 11.9 ms (pen), 39.3 ms (pencil), 56.5 ms (5k×40) | M4 |
| `benchTextAndImages` | same file `:135` | Text tile cost vs boxes, fonts | 1.48 / 7.27 / 28.9 ms at 10 / 50 / 200 boxes | M4 |
| `benchEraser` | same file `:174` | Stroke eraser per sample and per call | 0.013–0.225 ms per sample; 0.59–9.67 ms per 60-point call | M4 |
| `benchLassoAndTransform` | same file `:220` | Lasso, move, scale, apply | 0.88–20.3 ms; apply of 300 moves 5.96 ms | M4 |
| `benchCodecAndBounds` | same file `:240` | Codec, bounds | see ink report | M4 |
| `benchEqualityAndDiff` | same file `:259` | `PageContent ==`, canvas diff | ~0 ms same buffer; diff 0.78 ms (1k×100), 3.99 ms (5k×100) | M4 |
| `benchEditsAtScale` | same file `:303` | Edit apply at scale | see ink report | M4 |
| `benchTileAtZoomAndThumbnail` | `mba/bench-ink-tests/MarginCoreTests/BenchInkTests2.swift:47` | Tile at zoom, thumbnails | 2.24 / 0.35 / 0.10 ms at 2 / 8 / 32 px/pt; thumbnail 7.3–10.2 ms | M4 |
| `benchLongStrokesAndPixelErase` | same file `:68` | Pixel-eraser drag | 70 ms per 59 samples at 5k; 14.4 ms at 1k | M4 |
| `benchTextUnknownFontAndShapes` | same file `:111` | Fonts, shapes, `fittingHeight` | 0.13–0.34 ms `fittingHeight` | M4 |
| `benchPageEncodeDecode` | `mba/bench-storage/MarginCore/Tests/MarginCoreTests/BenchStorageTests.swift:82` | Page JSON | 1.1 / 11.2 / 56.2 ms encode; 1.5 / 14.2 / 70.2 ms decode (100 / 1k / 5k) | M4 |
| `benchFullNotebookSave` | same file `:95` | Whole notebook save | 2.4 ms (1×100); 87.2 ms (50 pages, 18.5 MB) | M4 |
| `benchBytesPerEdit` | same file `:113` | 10-stroke add save, bytes | 2.5 / 16.6 / 78.3 ms; 354 KB / 3.57 MB / 17.9 MB | M4 |
| `benchUndoCap` | same file `:139` | `undo.json` growth and cost | 1.42 MB after 200 moves, ~20 ms of 25 ms save; up to 3.99 MB | M4 |
| `benchIndex300` | same file `:164` | `index.json` at 300 notebooks | 145.7 KB; 4.37 ms per create | M4 |
| `benchSync` | same file `:177` | Tracker, outgoing, apply | 1.05 ms per edit; 179.5 ms outgoing; 106.3 ms no-op apply; 39.2 ms materialise | M4 |
| `benchHistoryGrowth` / `benchHistoryExists` / `benchHistoryPrepare5k` | same file `:204`, `:260`, `:308` | History size and capture | 913 B pack; 776 B `versions.json`; 74–78 ms saves | M4 |
| `benchOpenNotebook` | same file `:230` | Open with and without touch | 10.73 / 5.29 ms (500 pages) | M4 |
| `benchSyncMergeDiverged` | same file `:276` | 20-stroke slice merge and save | 57.2 ms | M4 |
| `benchUndoInspect` | same file `:325` | Undo file contents | see storage report | M4 |
| `BenchLibraryModel` | `bench-library/Tests/MarginCoreTests/BenchLibrarySearchTests.swift:116` | Load, sort, sidebar, `dueCounts`, favourite, open | see section 4.13 table | M1P |
| `BenchSearchQueries` | same file `:300` | FTS query p50 | 1.24 / 12.25 ms (1k / 10k pages) | M1P |
| `BenchSearchIndexPage` | same file `:355` | Index build incl. OCR | 0.43 ms per page; OCR 284–661 ms | M1P |
| `BenchHandwritingHash` | same file `:390` | Unchanged-page hash | 0.30 / 0.64 / 1.83 ms | M1P |
| `BenchThumbnailsAndImages` | same file `:423` | Thumbnail render, image decode | 7.58 / 46.33 / 4.38 ms; 31.7 ms per 12 MP decode | M1P |
| `BenchMemory` | same file `:488` | Heap per page, store, `known` | 191 KB / 1,249 KB per page; store 5.7 MB at 2,000; `known` 2 MB | M1P |
| `benchObservableFanOut` | `bench-system/Tests/BenchTests/BenchTests.swift:133` | Observation fan-out | 0.55 µs to 75 µs (1 to 200 observers) | M1P |
| `benchActorHopAndSerialization` | same file `:222` | Hops, options encode | 0.06 µs actor; 5.9–7.0 µs main actor; options 136–143 µs | M1P |
| `benchCodableAndHash` | same file `:289` | JSON vs manual encoder, codec, SHA | 16 ms JSON vs 2.1 ms manual (1k×100) | M1P |
| `benchModuleBoundary` | same file `:352` | Equality, canvas diff (no guard), cross-module reads | 0.03 / 0.27 ms equal-distinct; 0.24–2.05 ms diff; 6.3 vs 1.24 ns | M1P |
| `benchCanvasUpdateAndPageViewTax` | same file `:402` | Off-page and visible-ID scans, `fittingHeight` | 0.068 / 0.147 ms; 171–210 µs | M1P |
| `benchLibraryComputedAndSaves` | same file `:450` | `notebooks`, open, one-stroke save | 0.80 ms; 5.66–6.76 ms; 7.41 ms | M1P |
| `benchDocumentCacheMemory` | same file `:535` | Document cache per page | 126.7 KB per page; 12.4 MB per 100 pages | M1P |
| `benchSearchIndexContention` | same file `:563` | Actor blocking, query during re-index | 52.5 ms blocked ping; 0.51 ms query | M1P |
| `benchHandwritingHashSweep` | same file `:629` | Hash, base64 vs raw | 3.44 vs 1.29 ms (1k×100) | M1P |

Chart source: a throwaway Python script (no matplotlib) kept outside the repo. To regenerate the charts, rerun the script with `docs/reports/img` as the output folder.
