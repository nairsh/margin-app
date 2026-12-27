# Margin backlog

Open work and current status only. Finished work is in `docs/decisions.md` (ADRs), the topic docs (`format.md`, `sync.md`, `history.md`, `search.md`, `organisation.md`, `study-ai.md`) and git history.

Order = user need x feasibility.

Rules for every milestone: no feature ships without its benchmark or test; no data-loss bugs; MarginCore stays UI-free.

## Status at a glance

CI (`.github/workflows/ci.yml`) needs a public repository or paid GitHub Actions minutes. Where it can't run, the owner agreed to merge PRs on a local pass: core tests, both app builds and the iPad UI classes the PR touches. Each PR comment lists what ran.

| Milestone | Built | Still open | Blocked on the owner |
|---|---|---|---|
| M1 Foundation | Storage, ink engine, library, editor, tools, rich text (ADR-030), app icon, benchmark harness | Ink latency benchmark | Real Pencil latency and launch time on an iPad |
| M2 PDF | Import, tiled lazy rendering, thumbnails, outline, bookmarks, rotate, 800 % zoom (ADR-028), 500-page benchmark | See M2 below | First paint and memory for a large scanned PDF on an iPad |
| M3 Search and OCR | One index, jump to hit, cancellable OCR, fuzzy handwriting search (ADR-026), Convert to Text (ADR-027) | See M3 below | OCR timing on an iPad; recall on 50 real handwritten pages |
| M4 Sync | Merge core, CloudKit adapter, status, purge and trash; tombstone GC built but off (ADR-024) | See M4 below | Apple team, signing, iCloud container, entitlements; a real two-device test |
| M5 History and undo | History browser, 3-tap restore, deleted pages, undo across relaunch and sync (ADR-017) | See M5 below | — |
| M6 Organisation | Tags, smart folders, multi-folder notebooks, links, backlinks | 60 fps at 5,000 notebooks on a device | A real iPad |
| M7 Study, audio, AI | Audio synced to ink, flashcards (SM-2), on-device Ask AI with citations, spellcheck, reflow | See M7 below | Mic drift, recording CPU, AI first token on an iPad |
| M8 Open data, polish | Bundle and flat PDF export, import, share page as image, presentation, shapes, templates, tabs, accessibility first pass | See M8 below | Mac UI automation permission; external display; web viewer hosting |
| V3.5 UI | Waves 1–3 merged (map: `docs/UI/implementation-plan.md`) | Compare the 660 pt window with Figma (B1 editor, B2 Home). B9, N12 and N16a are done; B3 is a frame of the typed Note, which isn't built | — |

## Flaky or failing tests

- `AudioRecordingUITests.testPlaybackFollowsWritingToOtherPage`: page 2 is on screen for about 1.4 s and XCTest polls about once a second. Make the test wait on the playback position, without lowering what it checks.
- `TransfersUITests.testReflowAndTransfersAtAccessibilityTextSize`: tapped Reflow while the menu was still opening (4 of 10 runs); it waits now (10 of 10 passed). If it fails again with "No handwriting recognised here" after delete and undo, as one diagnostic run did, that is another cause.
- Seen once each, cause unproven (23 Dec): `LassoUITests.testMoveSelectionToANewPage` missed the tap on Undo (1 in 17), `SplitViewUITests` missed "Open in Split" (1 in about 50).
- `SearchPaletteUITests.testCommandKOpensPaletteFiltersAndReturnOpens`: ⌘K pressed right after a screen change is sometimes lost, 1 in 40 on `dev` before PR #71 and 1 in 40 with it (23 Dec, same test code). Find out whether a real keyboard loses it too; the hidden shortcut button is in `LibraryWorkspace`.
- `VersionHistoryUITests.testNarrowIPadWindowKeepsHistoryThreeTapsAway`: on iOS 27.2 a 375 pt window draws the page flush left instead of centred. Check on iOS 26.5 once CI runs; if it fails there too, fix the centring.
- `PDFSearchUITests` 500-page benchmark and `AskAIUITests.testNotebookQuestionJumpsToTheCitedPage`: failed once each (New menu left open; Ask AI before the index was ready). The Ask AI test may need to wait for indexing.
- Also seen once: NewDocument sheet self-dismiss on return to Home, PageNavigator 500-page memory delta, ToolPopover highlighter straight line, a lasso test.

## UI follow-ups

- **The page blinks white when the find bar closes**, for 40-90 ms, and sometimes for 20-40 ms at the first stroke after that. Seen in 4 of 4 films of the simulator (22 Dec), with and without the old redraw workaround. Core Animation drops tiles it hasn't needed for a while, and the next layout change shows white until they are drawn again. Likely fix: a small picture of the page under the tiles. First film a real iPad, also with a dense page and a scanned PDF.
- VoiceOver and the hidden page-number capsule: XCUITest still lists "1 of 3". Check with VoiceOver or Accessibility Inspector before changing anything.
- Text size (P7a): after a live change back to Large, layout metrics (`\.mTypeMetrics`) can lag until the scene redraws. Needs a reader that is correct both live and under the launch argument.

## Milestone M1: Foundation

**Perf targets** (proposed, not yet measured on a device; reference: a mid-range iPad and an M-series iPad Pro):
- Cold launch to library visible under 400 ms.
- Open a 100-page notebook to first page drawn under 200 ms.
- Ink latency at or below the PencilKit baseline (under 20 ms added by our code); no dropped frames at 120 Hz.
- Memory per visible page under 25 MB; 500 handwritten pages under 300 MB.
- Autosave never blocks input (no frame over 16 ms).

Open: an ink latency benchmark, and every number above on a real iPad (list in `docs/benchmarks.md`).

## Milestone M2: PDF

**Perf targets:** 500-page PDF first page under 300 ms from tap; scroll at 60+ fps (120 on ProMotion); first screen of thumbnails under 500 ms; under 400 MB while flinging through the file; zoom re-render settles under 100 ms.

Open:
- Measure a large scanned PDF on a real iPad: first paint, memory, 800 % re-render (`ZoomBenchmarks.benchmarkZoom800TileRerender`).
- Check pinching past 400 % with real Pencil ink; a UI test for the off-page ink banner; flashcard source rects don't turn with the page (ADR-028 limits).
- Automation for the real file picker, security-scoped providers, external drops and insert/undo.
- PDF outline entries that use named destinations: check what CoreGraphics returns on real files.
- The macOS UI test runner hangs on "enabling automation mode" until UI automation is approved on this Mac.

## Milestone M3: Search and OCR

**Perf targets:** first result under 100 ms across 10,000 pages (met on CI: typed p95 9.1 ms, handwriting with one slip p95 20.2 ms); a new page indexed within 2 s of a pause in writing, without dropped frames; index under 5 % of notebook size.

Open: the 2 s indexing target for handwriting and PDF pages (Vision OCR is 80–120 ms per page on a quiet machine, 5–7 s under heavy load); first-use OCR startup; index size against real notebooks; recall on 50 real handwritten pages (target 90 %; synthetic writers: print 99.9 %, joined 93.7 % exact, 100 % with similar matching).

## Milestone M4: Sync

**Perf targets:** a stroke appears on the other device within 5 s on a good network; a 1 GB initial sync runs in the background under 5 % battery per hour; sync never blocks the UI thread.

Blocked on the owner: an Apple developer team and signing; the iCloud container id and entitlements (they break unsigned builds today; add `MarginCloudContainerIdentifier` to Info.plist with them); a real two-device test (first upload, concurrent edits, sign out and in, a different account, deleting iCloud data, a full iCloud).

Open before sync ships:
- Tombstone GC (ADR-024) is off (`SyncTracker.gcEnabled`) until checked on a real container. Before turning it on: check that CKSyncEngine sends `.didFetchChanges` only after a whole fetch, and add a per-record quarantine so an unreadable fetched record can't hold the engine state forever (`holdFetch`).
- With GC off, the daily pass still opens every notebook on the main actor. Before shipping, run only the audio sweep, or move the pass off the main actor.
- A purge waits while any record of its notebook is held (for example a newer schema).
- Undo across remote merges: check against real CloudKit.

## Milestone M5: History and undo

Open: warm capture is 8–24 ms in debug against a 5 ms target (measure in release on a device); storage numbers use synthetic ink (re-measure with real Pencil data); lasso moves pack full values (store moves as transforms later). History is local only.

## Milestone M7: Study, audio, AI

Open:
- **Cloud AI provider:** not built, by design. Settings doesn't mention it (THE-110); `cloudAllowed` stays in the settings file for when it exists.
- **Ask AI on a device:** answer quality and first token under 2 s need Apple Intelligence hardware; streaming answers aren't built.
- **Measure on a device:** audio drift with a real microphone (under 200 ms), recording CPU while writing (under 3 %), ink latency with recording on.
- **Mac signing:** check the microphone (`com.apple.security.device.audio-input`) on a signed build.
- **Background recording on a device:** lock screen for an hour, a phone call, a closed cover, a full disk (THE-65).
- Check reflow (ADR-020) on real Pencil handwriting.

## Milestone M8: Open data and polish

**Perf targets:** export of a 500-page annotated PDF under 30 s, in the background, cancellable; strokes JSON under 5 s.

Open:
- Share as link and a read-only web viewer: not started.
- Manual checks: PDF links and outline in Acrobat and Preview.
- Accessibility on real devices: VoiceOver (three-finger swipe direction, cursor after a page turn), Voice Control, Mac VoiceOver (a page turn doesn't move the cursor).
- External display presentation is untested; presentation keys with hidden controls need a hardware keyboard and clicker check.
- Scribble to erase: loosened after the iPad test (THE-132), on made-up strokes: 65 % of hand-like scribbles take the whole word, 31 % before. Still to do: tune `ScribbleErase` on real Pencil strokes (scribbles, shading, forms, diagrams), then decide whether it is on by default.
- On the real iPad (THE-140, THE-141): time `notebook.open` when going back and forth between two notebooks, and record a pinch past the zoom limits.
- On the real iPad (THE-133, THE-134, THE-150): a finger's tap on a line, dragging it with a finger while the Pencil writes over it, and page turns from left to right with a real flick, zoomed in, and in Split View.
- Shapes: tune thresholds on real Pencil strokes (tuned on synthetic ±1.5 pt jitter).
- Tabs: several windows share one remembered tab list (last writer wins).
- Measure exports on a reference iPad, in release.
- A crash and performance dashboard needs a service and signing.

## Cross-cutting

- **Decisions left to the owner:** an archive of pages purged by other devices (ADR-018).
- **Platforms:** iPad first, iPhone and Mac from the same target; Android, Windows and Web are out of scope.
- **Privacy:** notes stay on device or in the user's iCloud; cloud AI is opt-in.
- **Risks:** OCR quality on messy handwriting (milestone M3); CloudKit edge cases (milestone M4).
