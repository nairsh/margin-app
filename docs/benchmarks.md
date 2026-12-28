# Benchmarks

The milestone M1 benchmark harness. Run `scripts/bench.sh` (or `scripts/bench.sh core`). It runs everything through `scripts/heavy.sh` and appends a dated table below.

| Part | Where | What it measures |
|---|---|---|
| Core | `MarginCore/Tests/MarginCoreTests/BenchmarkTests.swift` and the `benchmark*` tests in other files. The heavy ones run only with `MARGIN_BENCH=1`. | Opening a 500-page notebook, first page render, memory per page, search query p95, the launch search re-check, OCR, PDF import and previews |
| Core, large libraries | `MarginCore/Tests/MarginCoreTests/LargeLibraryBenchmarks.swift`, only with `MARGIN_BENCH=1`; runs on Linux too | Page lists of 100 notebooks with search hits, a stroke on a full page on screen |
| Core, heavy situations | `MarginCore/Tests/MarginCoreTests/ScenarioBenchmarks.swift`, only with `MARGIN_BENCH=1` | Drawing on a page with 12 photos, 200 text boxes in one tile, a launch and an autosave with a library of 2,000 notebooks, a scanned (picture) 500-page PDF |
| App | `MarginUITests/BenchmarkUITests.swift`. It skips itself unless the runner gets `TEST_RUNNER_MARGIN_BENCH=1`. | Cold launch (`XCTApplicationLaunchMetric`) and import + open of a 500-page PDF |

Memory per page is the growth of malloc's in-use bytes while every page's content is loaded. The task_info footprint delta is not printed: inside a test process it stays near 0, because the process reuses memory it already holds.

The app cold-launch row is XCTApplicationLaunchMetric on a debug build in the simulator. It includes XCUITest start-up and the first-frame wait, so it is not comparable with the 400 ms target. The real number needs a release build on a reference iPad.

## Timing on a real iPad (signposts)

The app marks its slow spots with timing intervals ("signposts") that Instruments can record, in release builds too. They are off unless Instruments records, and hold only the fixed names below: no titles, file names or note text.

1. Connect the iPad and choose it in Xcode. Product > Profile (⌘I) builds the release version and opens Instruments.
2. Choose the Blank template, press +, and add **os_signpost**. Add **Time Profiler** and **Hangs** to see what the main thread did meanwhile.
3. Press record. Instruments starts the app, so the launch is recorded too. Do what you want to measure, then stop.
4. In the os_signpost track open subsystem **Margin**, category **DynamicTracing**. The Summary: Intervals view lists count, average and longest time per name.

An interval whose end says "unfinished" was given up (an error, a cancelled read, a notebook closed before it drew). Leave it out of averages.

| Name | From | To |
|---|---|---|
| `launch.library` | the app's own code starts (loading the app before that isn't in it: use the App Launch template) | the library is loaded and its first screen is laid out. If the last open notebook comes back at launch, that screen is the notebook |
| `notebook.open` | the notebook is chosen (also a tab switch or split view) | its first tile is drawn: the PDF's on a PDF page, else ink and paper |
| `save` | a save on the main thread starts | the files are written |
| `save.background` | an autosave starts, after any save still running | files and library index are written. Mostly off the main thread; Time Profiler shows the main thread's part |
| `ui.canvas.update` | a page canvas gets new content: pen-up, undo, a photo, a resize | the main thread is done. The tiles are drawn after that, on other threads |
| `ink.erase` | the eraser moved (once per touch event) | the strokes under it are hidden |
| `image.decode` | a photo that isn't in memory is needed | read and decoded |
| `thumbnail.render` | a cover or page preview is needed | drawn |
| `search.ocr` | text recognition of one page starts | its words are ready |

In code: `Signposts.begin("name")` in `MarginCore`, then `end()`. An interval that is let go without `end()` closes as "unfinished".

## What still needs a real iPad

Simulator and Mac debug numbers can't settle these:
- Cold launch on the reference iPads (mid-range iPad and M-series iPad Pro). Use a release build.
- Ink latency, from Pencil to pixel, and dropped frames at 120 Hz. This needs a device and Instruments, or a high-speed camera.
- Memory while flinging through a 500-page, 200 MB scanned PDF, and the jetsam limit on a low-memory iPad.
- First paint of a large scanned PDF. The fixture here is a small vector PDF.
- OCR indexing time on device: Neural Engine and thermal limits.
- The 90 percent recall test on 50 real handwritten pages.

## Results

## 2026-12-28: memory and speed review (Linux, 4 cores, debug build of the core)

`LargeLibraryBenchmarks`, three runs each, before and after. A debug build on a server: only the ratios count.

| | Before | After |
|---|---|---|
| Search results: read the page list of 100 notebooks with a hit (50 pages each) | 203 to 208 ms | 29 ms |
| One more stroke on a page of 5,000 that is on screen | 0.61 to 0.65 ms | 0.26 to 0.31 ms |

**Scrolling through a 500-page PDF (iPad simulator, `testFiveHundredPagePDFThumbnailsStayLazyWhenScrolling`).** The growth it reports, once 132 MB with a limit of 100, isn't a leak: in ten past CI runs the end was nearly always 326 to 341 MB, and only the first sample moved (205 to 282 MB). The level itself was too high, because every PDF page also held a full set of see-through tiles for ink it didn't have (about 31 MB a page), and its own 24 MB cache of PDF tiles. Now the ink's tiles exist only where there is ink, and all pages share one cache.

The app's memory in the 500-page PDF, one CI run each:

| | Before | Shared cache of 48 MB | Shared cache of 24 MB (kept) |
|---|---|---|---|
| Just opened | 101 MB | 101 MB | 101 MB |
| After scrolling (6 pages with tiles) | 264 MB | 220 MB | 183 MB |
| On the last page (4 pages with tiles) | 206 MB | 228 MB | 183 MB |

With 48 MB the last page went up: the shared cache stays full, where a page's own cache used to go with the page. A cached tile is seldom used again (8 % in the run of 2026-12-23), so the smaller one is enough.

## 2026-12-26: actions on many items at once (MacBook Pro M1 Pro, release build of the core)

`BulkActionBenchmarks`; before and after `next/perf-bulk-actions`, one run each. What was built and what was turned down: `docs/reports/performance-review-2026-12-26.md`.

| On the main thread | Before | After |
|---|---|---|
| Duplicate 500 pages with 10 strokes each | 7,306 ms | 374 ms |
| Duplicate 500 pages with no ink | 36 ms | 36 ms |
| Favorite / move / delete 100 of 2,000 notebooks | 212 / 216 / 253 ms | 68 / 66 / 103 ms |
| Move 300 of 5,000 strokes / delete them | 4.74 / 2.54 ms | 2.00 / 1.95 ms |
| `.sync` files per save, 20,000 records waiting: page already waiting / not yet | 0.25 / 48.7 ms | not changed |
| Save / delete a 60 MB recording, 500 pages | 58 / 111 ms | not changed |

## 2026-12-23: launch, pinch, edits and PDF tiles (MacBook Pro M1 Pro; THE-72, 73, 75, 97)

**Launch work on the main thread.** Library of 2,000 notebooks, 100 of them in the trash; release build of the core, on the Mac, with files the system had just written. A first launch after a restart and an iPad are slower; neither is measured.

| Step | Time |
|---|---|
| Read the library | 3.0 ms (longest of 10: 3.3) |
| Look for expired trash | 14.3 ms (longest 17.3) |
| Delete 20 expired notebooks (only when some expire) | 102 ms with one empty page each; full notebooks take longer |
| Rebuild a missing `index.json` (rare) | 159 ms |

Decision: no change. A normal launch spends about 17 ms here, one frame at 60 Hz or two at 120 Hz. Deleting after the first screen would only move that rare pause to when the user starts tapping. If it is ever felt, the deleting itself has to leave the main thread. Not covered: the search pass that starts after it.

**Counts in the running app.** Debug build with temporary counters, iPad simulator, one run on a busy Mac. Counts only: its frame times say nothing about a real iPad.

| Question | Seen |
|---|---|
| Does a pinch re-evaluate the whole editor? (THE-73) | Yes, zooming in (zooming out logged no steps). 30 zoom steps gave 31 evaluations of `EditorView.body`; on a PDF, 26 gave 30 |
| How often does one pen stroke re-evaluate it? (THE-97) | 4 to 10 times, from pen down to 1 s after |
| Does an edit copy the page list for sync? (THE-97) | Adding or erasing strokes: no (`SyncTracker.didApplyElements`). Undo, redo and moving a selection: yes, they still go through `didApply` and compare all pages; not timed. Adding a stroke to a page with 5,000 strokes takes 0.44 ms (`apply_1stroke_on_5k100`, release build) |
| How often does the 24 MB PDF tile cache help? (THE-75) | 112 of 1,395 tiles (8 %). Fast scrolling down 3 %, back up 16 %; slow scrolling 28 % and 38 %; zoomed in 5 % |

Decisions:
- **Pinch and edits:** worth fixing, by giving scroll and zoom their own view. That waits for the editor rewrite (`next/reduce-editor`), and needs hitch numbers from a real iPad before and after.
- **Tile cache:** stays. It helps little overall, but does when someone scrolls slowly up and down. The run used a simple vector PDF; a scanned tile takes about 23 ms to draw (first tile of the scanned 500-page PDF in the core benchmark, 22.7 ms), so a hit is worth more there. It costs about 24 MB for each PDF page on screen, less than one whole page at this zoom (31 MB), which may be why it hits so rarely. iOS empties it on a memory warning; the Mac doesn't. Look again if memory on a real iPad is a problem. (Since 2026-12-28 all pages share one cache of 24 MB.)

## 2026-12-21: UI test durations (MacBook Air, Margin Main iPad 13, `scripts/ui-affected.sh --full`)

Per-test time from the console log (`.build/ui-durations.txt`), one test at a time, in chunks under 10 minutes.

- **Before** (speed/base): 168 tests ran, 84.9 min of test time, 103 min wall clock. 18 failed.
- **After** (speed/ui-tests): the same 168 tests take 62.9 min (−26 %). The full 176 tests (8 had never been run by
  name, see the class-name fix in `ui-affected.sh`) take 71.7 min, 96 min wall clock. 4 failed (below).
- What changed: waits check straight away instead of after XCTest's ~1 s first poll (~550 waits); the 800 % zoom
  test no longer makes twelve trips through the More menu; a window-resizing test no longer leaves the window
  short for every later class.

Top 20 slowest before, and the same test after (seconds):

| Test | Before | After |
|---|---:|---:|
| ZoomRotateUITests/testZoomTo800PercentFromTheMenuKeepsThePageDrawn | 219.6 | 53.5 |
| SelectMoveUITests/testSelectTwoMoveThenDeleteAndRestore | 86.1 | 26.6 |
| LibrarySortUITests/testSortChangesOrderAndDuplicateNotebook | 85.5 | 57.1 |
| PDFSearchUITests/testGoToPageScrubberAndFieldReachPage500 | 78.9 | 39.3 |
| PageLinksUITests/testLinkFollowBacklinkAndDeletedTarget | 74.8 | 65.6 |
| UndoNoticesUITests/testDeleteTargetsVisiblePageConfirmsAndUndoRestores | 72.1 | 43.3 |
| FoldersUITests/testCreateColouredFolderMoveNotebookAndOpenIt | 67.5 | 72.1 |
| UndoNoticesUITests/testDeleteUndoSurvivesRelaunch | 66.9 | 15.3 |
| VoiceOverAuditUITests/testSettings | 59.4 | 45.6 |
| FoldersUITests/testFoldersAndShareInCompactWidth | 58.6 | 18.7 |
| SplitViewUITests/testEditorSplitScreenshotState (failed before) | 58.0 | 14.0 |
| TagEditorUITests/testDocumentTagEditorCreateRenameRecolourDelete | 57.2 | 28.3 |
| ToolPopoverUITests/testEraserPopoverModesSizesAndClearPage | 55.8 | 23.0 |
| PDFSearchUITests/testFiveHundredPagePDFImportOpenAndScrollBenchmark | 54.9 | 51.5 |
| TransfersUITests/testReflowAtPageEdgeAndTransfersInCompactWidth | 54.6 | 33.8 |
| PageNavigatorUITests/testStripAllPagesReorderDuplicateDeleteAndUndo | 54.1 | 30.6 |
| FindInDocumentUITests/testFindCountsNextScopesHintAndDone | 53.6 | 26.5 |
| SettingsEmptyStateUITests/testLibrarySwitchesChangeSidebarAndTabBehavior | 52.2 | 43.2 |
| FocusModeUITests/testFocusModeDocksMinimisesRemembersAndExits | 49.6 | 24.5 |
| SplitViewUITests/testReopeningLeftDocumentMovesSelectionShortcutsWithFocus (failed before) | 49.4 | 14.8 |

Slowest now: AudioFlashcardsAppearanceUITests/testDarkModeScreenshots 136 s and
CompactAudioFlashcardsUITests/testCompactPlayerAndReviewScreenshots 130 s (never run by name before).

Still open:
- **Launch cost.** A launch with the demo notebook and the page sidebar shown takes ~20 s to reach "idle" (about 5 s
  with `-MarginShowPages NO`). A `sample` of the app in that window shows the main thread busy in SwiftUI layout inside
  `CA::Transaction::commit`, not in our code. Worth a look as an app performance issue, not only a test one.
- **Simulator noise.** Right after the simulator boots its own daemons (widgets, News, spindump) push the load
  average past 100 for several minutes; test times vary by up to 2x then.
- Failing in this run: NewDocumentUITests/testSlideSizeFixesOrientationToLandscape (the context menu's "New
  document…" is tapped after the menu settles, but sometimes no sheet opens: likely presenting from a closing menu
  in the app), VoiceOverAuditUITests/testHomeSidebar and testQuickOpenPalette (unlabelled buttons in Library search;
  pass alone), AskAISpellcheckAppearanceUITests/testDarkModeScreenshots (misspelling not found within 45 s under
  load; passes alone).

## 2026-11-15: Mac16,13, debug build, app on simulator (Margin Main iPad 13)

Simulator and debug numbers. They show trends and catch regressions; they are not device numbers.

| Benchmark | Target (docs/backlog.md) | Result |
|---|---|---|
| Cold launch (app, empty library; simulator, debug, includes test-runner overhead, not comparable) | < 400 ms to library, reference iPad | 4.944 s (average of 3) |
| Import + open 500-page PDF (app) | first page < 300 ms from tap | 0.074920166 seconds |
| App memory with 500-page PDF open | < 400 MB | 56 MB |
| Open 500-page handwritten notebook (core) | 100-page notebook to first page < 200 ms | 10.1 ms |
| First page read + render at 2x (core) | (same) | 17.3 ms |
| Memory per loaded page (core) | < 25 MB per visible page; 500 pages < 300 MB | heap 186.9 KB |
| Search query at 10k pages (core) | first result < 100 ms | words p50 1.29 ms p95 3.85 ms; 2-letter prefixes p50 9.21 ms p95 9.63 ms |
| Launch search re-check, 1,000 pages, no checkpoint | launch should not redo work | 4162 ms, 1000 pages read |
| Launch search re-check, 1,000 pages, with checkpoint | launch should not redo work | 27 ms, 0 pages read |
| OCR one handwritten page (core) | page indexed < 2 s after writing pauses | first 121 ms, then 94 ms, 14 words |
| Cancel a running OCR (core) | stale OCR stops quickly | full run 100 ms, stopped 6 ms after cancel |
| Import 500-page PDF (core) | first page < 300 ms | 13.9 ms |
| 256 px previews, 500 PDF pages (core) | first screen < 500 ms | first 12 in 6.3 ms, all 500 in 208 ms (0.42 ms/page); with all 500 kept: footprint +16 MB, compressed +0 MB, raw bitmaps 96 MB |

Notes on this run:
- **The cold launch row is mostly measurement overhead, not app launch.** It is a debug build on the simulator, measured by XCUITest, so it includes automation start-up and the first-frame wait. Don't compare it with the 400 ms target. Measure a release build on a real iPad (Instruments' App Launch template); that is the first number to check on device.
- **The launch search re-check row is the stage-4 change.** The same 1,000 handwritten pages, with the index already up to date, took 4.2 s before and 27 ms with the checkpoint. The "no checkpoint" row is what every launch cost before, and it is still the cost of the first launch after an upgrade.
- **Memory per page is the cached content of a 150-stroke page, not its drawn tiles.**
