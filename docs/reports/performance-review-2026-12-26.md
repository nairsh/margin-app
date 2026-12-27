# Performance ideas, checked (2026-12-26)

A code audit proposed about 40 speed-ups. It had read `dev`, 424 commits behind `next/batch`. This is each idea checked against `next/batch` (`137556be`): what was already done, what was built, what is still worth doing, and what would make the app worse.

Benchmarks: `MarginCore/Tests/MarginCoreTests/BulkActionBenchmarks.swift`; numbers in [benchmarks.md](../benchmarks.md).

## Ideas that would lower quality

Don't build these as they were proposed.

| Idea | What people would notice | Do instead |
|---|---|---|
| Read a PDF's own text and skip text recognition | Words inside pictures, scans pasted into a slide and text drawn as shapes are no longer found. A PDF with a broken text layer finds nonsense | Use the PDF's text only on pages without pictures whose text looks sound; recognise all others as today. Owner decision, below |
| Read only the changed part of a page's handwriting | A word cut at the edge is misread, and recognition loses the line around it | Keep reading the whole page, at most every 30 s (already so) |
| Wait for Low Power or heat also after erasing or moving | Erased words stay findable, moved words are marked in the old place | Keep: only added ink waits |
| Ask AI, flashcards: index only the page or notebook asked about | Fine for one page. For the whole library, answers miss notes without saying so | Limit it to actions that name their pages |
| Stretch old tiles during a pinch | Text and ink are blurry while zooming | Pinch was reworked in #193; measure on an iPad first |
| Remove the 24 MB PDF tile cache | Scanned pages (23 ms a tile) are drawn again when scrolling back and forth | Keep (decided 2026-12-23) |
| Read the open text box's words less often while typing | A crash loses more typing, and the box grows late | Make each read cheaper, not rarer |
| Close background tabs after some minutes | Coming back is slower | Already right: two stay warm, a memory warning closes the rest |
| Skip the daily clean-up scan while clean-up is off | Nothing now, but it also keeps the 90-day clocks: turning clean-up on later would start from zero | Built: it still scans, but reads each page once |
| Don't write `notebook.json` for pen strokes | A crash could let a delete from another device win over new ink | Only with the content stamp saved beside the page. Not worth it now |
| Metal ink, one page in several files | New look for every stroke; a file format change | Measure on an iPad first |

## Already done on `next/batch`

- A page preview no longer reads the whole PDF file.
- White flashes: a picture of the page lies under the tiles (THE-108).
- `mElevation` without `AnyView` (#187).
- Pencil grain is a tiled picture.
- Picked PDFs are copied, hashed and parsed off the main thread.
- `warmCache` is gone; background saves write the library index off the main thread.

## Built here

MacBook Pro M1 Pro, release build of the core, one run each. All of this ran on the main thread, so it is time the app didn't respond.

| What | Before | After |
|---|---|---|
| Duplicate a notebook of 500 pages, 10 strokes each | 7,306 ms | 374 ms |
| Favorite / move / delete 100 of 2,000 notebooks | 212 / 216 / 253 ms | 68 / 66 / 103 ms |
| Let go of 300 moved strokes on a page of 5,000 (middle of 20) | 4.7 ms | 2.0 ms |
| Delete those 300 strokes | 2.5 ms | 2.0 ms |

Not timed:

- **Open searches and spellcheck** look again when the index has new words. Before: at least twice for every save, and every 10 pages while pages were checked, also when nothing was new.
- **A smart folder with a text rule** shows what is known and grows. Before: "Finding notes…" until every page was read, minutes after importing a long PDF. An empty result says "Finding notes…" until reading ends, not "No matching notes".
- **Due cards:** a new count cancels the one before it, and counting no longer sorts every deck.
- **Free-space check** for the storage banner is off the main thread.

## Real, not built

| What | Measured | Next |
|---|---|---|
| First change on a page while many records wait to sync | 49 ms with 20,000 waiting, 0.8 ms with 100. The list only grows while iCloud sync is off | GitHub issue. Must stay written before the page itself |
| Saving and deleting a recording on the main thread | 58 ms and 111 ms (60 MB, 500 pages), plus closing the audio file | GitHub issue |
| A PDF's text comes from text recognition only | 0.1 to 0.3 s a page (ADR-007) | Owner decision |
| Sync builds and merges on the main thread | 57 to 180 ms (2026-12-20 report) | Before iCloud sync ships |
| Launch with the page sidebar open is slow | about 20 s against 5 s, debug build in the simulator only | Instruments on an iPad first |
| Typing re-reads the whole text box per key | not measured | Measure a long box on an iPad |
| The Mac app never empties its caches when memory is short | not measured | Low: the system swaps |

## Owner decision: text of digital PDFs

Using a PDF's own text would make a textbook searchable in seconds instead of minutes, and save most of that battery use. Safe version: only for pages with no pictures and sound-looking text; every other page is recognised as today. What could still be missed: text drawn as shapes on a page without pictures. It also changes ADR-007 (PDFKit would have to come from the app, not the core).
