# Page version history (milestone M5 core)

Decision record: ADR-009 in `decisions.md`. Code: `MarginCore/Sources/MarginCore/Storage/{ElementBlob,PageHistory,NotebookWriter}.swift`, the API on `NotebookDocument`. Tests: `HistoryTests.swift`.

## The model in one paragraph

A version is a list of element references in draw order, plus the page's paper. A reference ("ref") is the first 16 bytes of SHA-256 of one element value's blob. Most refs point at values that are still in the page file, so a version costs about 16 bytes per element. When a save would drop a value that some version still needs (an erase, a move, a recolour), the writer first copies that value into an immutable, compressed **pack** in the page's history folder. Nothing in history is ever edited in place: packs are written once and deleted only by garbage collection (GC).

**Invariant R.** Every ref in every stored version resolves from the page file on disk (its `elements` or its `sync.removed` tombstones) or from that page's packs. The writer keeps R by packing any value that leaves the page file while a stored version or a pending capture references it.

History is **local to the device**. It is not synced and it is not a backup (see ADR-009, risks).

## Layout

```
<Notebook>.margin/
  history/
    <PAGE-UUID>/
      versions.json        the version records (rewritten atomically)
      <ULID>.pack          immutable packs, named by creation time
```

- A ULID is 48 bits of milliseconds and 80 random bits, in Crockford base32, so names sort by time.
- `history/` and `history/<id>/` are created one level at a time (never `withIntermediateDirectories`), so a write racing a notebook purge can't bring a deleted package back.
- Removing a page for good (the existing removal step of `save`) also removes its `history/<id>/` folder. A page in sync's trash keeps both its file and its history.

## Element blob (version 6)

One version byte (6), then the bytes the page file has for the element (ADR-034). Little-endian; a string is a `u32` byte count and UTF-8.

| Part | Bytes |
|---|---|
| Start | `u8 kind` (0 stroke, 1 text, 2 image), `id[16]` (UUID bytes) |
| Stroke | `u8 tool` (0 pen, 1 pencil, 2 highlighter), `u8` pen style and line style in one (0 to 2: fountain, ball, brush, solid; 3 to 5: the same, dashed; 6 to 8: dotted; see `PageCodec.inkStyles`), `rgba[4]`, `u32` width bits, `u8 hasStartedAt`, `f64` seconds since 2001 when it is 1, `u32` point count, then 6 × `f32` per point (x, y, pressure, altitude, azimuth, timeOffset) |
| Text | frame as 4 × `f64` (x, y, width, height), `f64` font size, `rgba[4]`, `u8 hasFill`, `rgba[4]` fill when it is 1, the text, `u32` run count, then per run: `i32` start, `i32` length, `u8` flags (bits 0 to 3: bold, italic, underline, strikethrough; bits 4 to 7: font, size, colour, highlight follow), `u8` alignment (0 none, 1 left, 2 center, 3 right, 4 justified), and the values the flags announce |
| Image | frame as 4 × `f64`, asset id |

The tool and pen-style tables are fixed here. They never follow Swift `rawValue` or declaration order.

A reader accepts only version 6 (`ElementBlob.version`) and refuses any other. The normal document/writer path packs a value before any version-referenced value leaves the page; pointer trails never enter history.

**Same-value rule.** Two values are the same iff their refs are equal, never `==`. A stroke with a NaN point is not `==` to itself, and -0.0 is `==` to +0.0 although the bytes differ. The writer short-cuts with storage identity (the same points buffer and bit-identical scalars) and falls back to the hash.

**Hash memo.** The writer keeps one memo per page: element id → (value, ref). It reuses the ref when the new value shares the memo value's points buffer (same base address and count) and its scalars are bit-identical. The memo holds the value, so that buffer can't be freed and its address reused.

## Ref chunks

A version's ref list is cut into content-defined chunks: a chunk ends after a ref `r` where `r.lo & 63 == 63`, or after 256 refs. A chunk is `n × 16` ref bytes. Its own ref is SHA-256 of those bytes. Chunks are stored in packs like values (kind 1). So appending a stroke changes only the tail chunk, and an erase or a move changes only its own chunk. Consecutive versions of a 5k-stroke page share almost every chunk.

## Pack (format 1)

```
"MGHP"  u8 format=1  u32 count
count × { ref[16]  u8 kind (0 element blob, 1 ref chunk)  u32 offset  u32 length }
u32 payloadLen  u32 compressedLen
raw DEFLATE(payload)        // NSData .zlib; offsets index into the decompressed payload
```

The table of contents is not compressed, so opening a history reads only pack headers to learn which refs are packed. A pack whose header fails to parse is treated as absent and is never deleted. A newer pack format is read as absent too.

## `versions.json`

```json
{ "format": 1, "gcAt": "<date>", "versions": [
  { "id": "<UUID>", "at": "<date>", "reason": "pause", "elementCount": 5000,
    "paper": { ... }, "chunks": "<base64 of n × 16-byte chunk refs>" } ] }
```

- `id` is the capture's id. The writer drops a record whose id is already stored, so two racing saves can't write one capture twice.
- `gcAt` is the last GC time.
- `links` (optional) is the page's links when the version was taken (ADR-019). `restore` sets them; a record without the key leaves the page's links alone. `restoreAsCopy` copies them with new ids.
- `shape` (optional) `{ "size": {width, height}, "pdfRotation": 0...3 }` is the page's size and PDF turn that go with the version's ink (ADR-028; a merge's `beforeSync` capture records the shape from before that merge). On a page whose PDF has turned since, `restore` and `restoreAsCopy` turn the version's ink and link anchors to the page's turn; a plain page takes the version's size back instead (its turn's direction isn't recorded). A record without the key is "unknown" and is used as it is. Additive: the `format` stays as it is, and older builds ignore the key.
- A newer `format` makes that page's history read-only for this build: listed if readable, never written, never collected.
- `format` is 2 only while the file holds an `undoSkipped` record, else 1 (`HistoryFormat.versionsFormat(for:)`, on every write including GC). A build that reads only format 1 then keeps that page's history read-only rather than drop the record. This build reads 1 and 2.
- An unreadable file is renamed to `versions.corrupt-<millis>.json` and history starts fresh. While that file exists, GC deletes no pack in the folder.

## Capture points

The document queues captures; the next save writes them. Pre-images are the state just before a change; post-images are the state being saved.

| Reason | Kind | When |
|---|---|---|
| `baseline` | pre | the first content change of a page this session (also the crash and migration net) |
| `pause` | pre | the first change after the page sat idle for ≥ 60 s with unsaved-to-history edits |
| `beforeSync` | pre | a merge is about to change the page, and it has local edits ≥ 60 s since the last capture (about one a minute while two devices draw live) |
| `beforeRestore` | pre | always, before a restore. **Pinned** for 30 days. |
| `undoSkipped` | pre | an undo or redo skipped ink another device changed since: the page as the undo asked for it. **Pinned** for 30 days. |
| `interval` | post | a routine (background) save, when the page changed and ≥ 300 s passed since its last capture |
| `close` | post | `checkpoint()`: `LibraryStore.saveAll()` calls it; the app should call it when an editor closes |

A post-image whose values are not all in the file being written (a newer edit landed between capture and write) is stored as a "before" record instead, and its missing values are packed.

## Writer order and crash safety

`NotebookWriter.write` (off the main thread, under the generation check of ADR-004):

1. Per page with captures or content changes: diff the on-disk baseline against the new content, then write **one pack** with (a) values leaving the file that a stored version or a capture references, (b) values a "before" capture holds that the old file doesn't, and (c) new ref chunks.
2. Append the "before" records to `versions.json`.
3. Write the page files.
4. Write `notebook.json` if dirty.
5. Delete removed pages (and their history folders).
6. Append the "after" records.
7. On routine saves, GC pages last collected over 24 h ago (or with `gcAt` in the future: the clock went back), or holding more than 16 packs and 16 more than the last GC this session left (packs inside the keep-all hour can't be collected, so a fixed 16 would GC on every save).

| Crash after | State | Result |
|---|---|---|
| 1 (pack) | an orphan pack | harmless; GC sweeps it |
| 2 (before records) | records refer to the old page file or packs | all readable |
| 3, 4, 5 | new page files; leaving values already packed | all readable; the "after" records are lost, the next session's `baseline` covers the gap |
| 6 | done | — |

`WriteResult` is `.stale` (an older snapshot lost the race; nothing written) or `.written(pages:captured:)`. The document drops a queued capture only when its id is in `captured`, whatever the generation.

A history failure is reported in `lastHistoryError` and `onHistoryError`: once per page and cause, and again only after that page has recovered. An older error on another page never hides it.

- **I/O errors** (disk full, permissions) are retried by the next save. Captures that weren't stored stay queued. The page is still written if it only gains values. If the save would take a value out of the page file, the whole save throws before writing any page, so nothing leaves a page file unpacked.
- **A pack that can't be read** while the writer lists what versions need is tried once more in the same save, then counts as an I/O error. GC does the same and changes nothing if it fails; it is tried again an hour later, not at every save. A pack that is gone or damaged is different: the page is still written, and every ref that can still be listed stays protected. What it held counts as not stored, even if its header is intact, so a later version that needs the same ref list or value stores it again. That also repairs older versions that share it; the others stay partial. Bytes are checked against their ref when read, and another pack's good copy is used if there is one.
- **Decode errors** (data that can't be read) turn history off for that page for the session. The page is still written.

## Retention and GC

Defaults (`RetentionPolicy`):

- Keep every version for 1 hour, then the newest per clock hour for a day, per day for 30 days, per week after that (calendar buckets, the user's calendar).
- Always keep the newest version (ignoring versions dated in the future, which a clock that ran ahead leaves behind), `beforeRestore` pins younger than 30 days, and for a trashed page the newest version from before it was trashed (the trash anchor).
- A version that can't be read in full never takes the place of one that can: it gets a slot only if the slot has no readable version, and the newest readable version and trash anchor are kept too.
- **Budget:** if the live packed bytes go over max(4 MiB, 0.5 × page file size), thin the oldest unprotected versions until under. Protected versions beat the budget.

Tombstone GC (ADR-024) drops removed elements older than 90 days through `NotebookWriter.write`, so every version still restores them. A trashed page it collects goes with its history folder.

GC: keep the policy's records and rewrite `versions.json`, then mark every ref the kept records and the current page file need, then sweep. A pack with no live ref is deleted. A pack under 50% live has its live blobs copied into a new pack first. Refs another pack also holds are re-pointed instead of copied. Unreadable packs are never deleted. While a kept version's ref list can't be read in full (a damaged or lost pack), the records are still thinned but no pack is deleted, since nobody can say which values that version needs. Sweeping starts again once the version is readable (a later version that shares the damaged part of the list stores it again) or retention has dropped it. A damaged version that is alone in its week can stay for good, and then no pack of that page is deleted.

## API (`NotebookDocument`, main actor)

The App exposes history from page context menus, the editor menu and a direct toolbar button. Open history,
pick the dated version, then Restore: three taps. The preview uses `PageRenderer` without a drawing canvas.
Deleted Pages is in the editor menu. Closing an editor, switching notebooks or going to the background
commits text and checkpoints the document before saving. `EditorState.didApplySyncMerge(trashNotices:)`
is the clearly marked hook for the future adapter; it offers recovery in a non-blocking banner.

```swift
func versions(of page: UUID) async -> [PageVersion]                 // newest first; saves first
func version(of page: UUID, asOf: Date) async -> PageVersion?        // newest at or before the date
func content(of v: PageVersion) async throws -> VersionContent       // elements, paper, missing
func restore(_ v: PageVersion) async throws                          // in place, one undo step
func restoreAsCopy(_ v: PageVersion) async throws -> PageInfo         // a new page after the original
var trashedPages: [TrashedPage] { get }                              // newest trash first
func restoreTrashedPage(_ id: UUID, at: Int? = nil) throws -> PageInfo
func checkpoint()                                                     // .close captures
var lastHistoryError: String? { get }
var onHistoryError: ((String) -> Void)? { get set }
```

- **Restore is a diff, not a replace.** `ElementDiff(from: current, to: version)` leaves alone every element whose ref matches and whose order holds (the longest increasing run), and changes the rest as one undoable step that the sync tracker stamps and sends like any edit. So ink another device draws at the same time, not yet merged here, survives the merge. The state it replaces is kept first as a pinned `beforeRestore` version, so a restore never loses newer work.
- Restoring a version of a **trashed** page brings the page back in the same undo step.
- `restore` refuses a version with `missing > 0` (`HistoryError.incompleteVersion`); `restoreAsCopy` allows it.
- `restore` also refuses while the page's history is failing or is read-only (`HistoryError.historyUnavailable`): the `beforeRestore` pin could not be written. A failing page recovers at the next save that succeeds; a page with a decode error stays off for the session.
- `SyncMerge.apply` returns `trashNotices`: pages a merge moved to the trash, pages it changed that are trashed, and pages it first learns of already trashed while holding ink (so the answer doesn't depend on whether the ink came in an earlier batch). The app should offer "restore" for them.

## Undo (ADR-017)

Undo and redo are id-based and persisted. They survive relaunch and remote merges.

- **Entries** (`UndoOp`, `Storage/Undo.swift`) name ids and hold the values they expect: element diffs by id (`IDDiff`, with the element below each put-back one), page add/remove/move, title, paper, tags, links and bookmark, and batches of these.
- **Running one** checks each part against the page now and applies only the parts that still fit, as one ordinary edit: stamped, captured, saved and synced like any other. A part another device changed since is skipped, never forced. Element edits are checked per sync group (geometry, style, text), so undoing a move keeps a remote recolour. An erased stroke comes back as the entry stored it, with every group another device wrote while it was in `sync.removed`, so a remote move of it is kept.
- **Whose value is in the trash** is told by its stamp, never by comparing values: `Stamp.replica` is random per launch, and `.sync/launches.json` lists this device's launches, each with the newest stamp it can have written here. (The next launch reads that from `clock.json`, which is written before any page.) So when a library is copied to another device while the app runs, what the original writes later in that launch still counts as another device's there. The trash often holds an older value of ours (erase, restore an old version, undo the restore), so a group we wrote there always yields to the entry's stored value.
- **Before a local edit stamps over a group another device wrote** (`stampElements`), every entry that puts that element back takes the value over (`noteOverwritten`), so undoing past the edit still gives it back. That is always right: stamps only rise, so an entry either was made before the write arrived or already holds the same value. Stored entries not read yet get it when `undo.json` lands. A merge itself never touches the stacks.
- **A pixel erase is one unit** (`IDDiff.whole`). Undo puts the stroke back, and redo puts the pieces back, only if every piece (or the stroke) is still there unchanged. If another device erased or moved a piece, the whole step is skipped (and kept as `undoSkipped`), so erased ink never comes back and a moved piece is never doubled. Shape snap and reflow change strokes in place (same ids), so they undo per sync group as above.
- **Pages check their trash stamp.** Page add/remove parts store the page's `PageMeta.trs` after the edit. If the page was trashed or restored on another device since, the part is skipped, so undo never overrides a newer delete or restore there. This device's own trash and restore carry older entries for that page along (add, delete, undo, undo still removes the page). Entries written before this have no stamp and are not checked.
- **Skipped ink is kept** as a pinned `undoSkipped` version: the page as the undo asked for it. `undo()`/`redo()` return `UndoResult` (`pageID`, `skipped`); the App shows a notice when `skipped > 0`.
- **An entry is used up once tried**; only the parts that applied can be redone. A corrupt page throws and leaves the entry.
- **`undo.json`** (`format.md`) holds both stacks: 200 entries each, about 8 MiB in all (newest undo first, then redo). Written by `NotebookWriter.write` after `notebook.json`, in the save that writes the ink; local only. While the user works, a save appends only what changed (one line, `UndoChange`) and writes the whole file again when the lines have doubled it. The first write of a launch, one after a failed write, and the one after `checkpoint()` (close, background) are always whole. A line cut off by a kill is ignored: the stacks are then those of the save before. Read off the main actor when the notebook opens; stored undo goes under the session's entries, stored redo is kept only if nothing was edited first. A bad file gives empty stacks.
- **Limits.** On an element that is on the page, another device's write of exactly our value reads as ours: undoing our edit then overwrites theirs. In the trash it is kept. A remote edit that is still on its way can lose: undoing an erase past an undone restore stamps the values it brings back, so an older edit of the same group that arrives after that loses to them, like any older edit (B's red is gone, unless it arrives before the undo). For ink from before `launches.json` began (the first launch after the update, or a lost file) or from more than 512 launches ago, nothing tells whose a stamp is: undo then takes sync's copy of an erased element whole and hands nothing to the entries, as it did before the list. Undoing an erase past an undone restore can then bring back the restored value. Two running copies of the app on one library overwrite each other's list; the ink of the one that is missing counts as another device's. If the app dies in the middle of a save, after the page and before `undo.json`, the stored entries don't have another device's values that the last edits wrote over. A page inserted remotely just before a moved page blocks undoing the move. With history off for a page, skipped ink can't be kept (the rest still applies).

## Trade-offs

- **Small and local.** No synced history, no per-stroke log. A version of an unchanged page costs only its new chunks.
- **Moves are full values.** A lasso move of 4,000 strokes packs 4,000 old values. Storing moves as transforms would fix it (ADR-009, risks).
- **Old builds.** A build without history that edits the notebook overwrites values without packing them. Those versions read with `missing > 0`.
- Readers (`versions`, `content(of:)`) take the writer's lock, so a read waits for a save in flight. Both are fast (see below).

## Numbers (debug build, Apple silicon, parallel test run)

| Measure | Target | Measured |
|---|---|---|
| First capture after launch, 5k strokes × 100 points (cold memo) | 50 ms | 30–34 ms |
| Warm capture, same page | 5 ms | 8–24 ms (debug; re-measure in release) |
| Save after a 20-stroke move (packs 20 values) | 5 ms | 5–12 ms |
| `versions(of:)` list | 5 ms | < 0.01 ms |
| `content(of:)` one version | 50 ms | 5–6 ms |
| 30 days of edits on a 1,000 × 100-point page, default retention, after GC | < 20% | 13.8–15.5% (640–720 KiB history vs 4.6 MiB for the rest of the package; random erases vary it); the peak before daily GC was about the same |
| 40 days of 3 sessions a day | — | 35 versions kept, 187 → 62 KiB after GC |

The storage numbers use synthetic jittered ink. Re-measure with recorded Apple Pencil data.
