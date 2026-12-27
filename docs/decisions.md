# Decisions

Short ADR-style records. Each one says what we chose, why, what it costs, and how we would move away from it.

---

## ADR-001: A notebook is a package directory of JSON files

**Status:** accepted (milestone M1 storage)

**Decision.** Each notebook is a folder:

```
<root>/Notebooks/<notebookUUID>.margin/
  notebook.json          Notebook: title, settings, ordered PageInfo list. No ink.
  pages/<pageUUID>.json  PageContent: the elements on one page, in draw order.
  assets/<sha256>        Imported PDF/image bytes, named by their SHA-256. Written once, never changed.
```

**Why.**
- **Fast open.** Opening reads only `notebook.json`. Page files load when a page is shown. A 500-page notebook opens in ~6 ms.
- **Small writes.** Saving after a stroke rewrites only the pages that changed.
- **Fits sync.** One page file maps 1:1 to a future CloudKit record.
- **Open data.** Plain JSON that anyone can read. Ink points are packed (see the format notes below) so large pages stay compact.

**Costs.**
- Many small files. Copying or zipping a notebook means walking a folder. On iOS, the share sheet needs a zip or a flattened export.
- A page with very heavy ink is one big JSON file (5,000 strokes × 100 points ≈ 16 MB), and it is rewritten in full on save. Measured cost: ~90 ms in release, ~350 ms in debug.
- Nothing ties `notebook.json` and the page files together in one transaction. See ADR-004 for why that is safe.

**Migration path.** All file access sits behind `LibraryStore` and `NotebookDocument` (`MarginCore/Sources/MarginCore/Storage/`). A move to one SQLite file per notebook would replace the internals of `content(for:)`, `NotebookWriter.write(_:)` and `save()`. A one-time converter would read the old packages, gated on `formatVersion`. The public API would not change.

### Format notes (the documented open format)

The full spec of the package, and of the stable export bundle third parties should read instead, is `format.md` (ADR-011).

- **Dates** use JSONEncoder's default encoding: seconds since 2001-01-01T00:00:00Z (Apple's reference date), as a JSON number. ISO 8601 was rejected because it drops sub-second precision and breaks exact round trips.
- **UUIDs** are uppercase strings. File names use the same form.
- **Canvas elements** are objects with a `"type"` key (`"stroke"`, `"text"` or `"image"`) alongside that element's own fields.
- **Stroke points** (`"points"`) are base64 of the packed `StrokePointCodec` format: 1 version byte, then 6 little-endian Float32 values per point (x, y, pressure, altitude, azimuth, timeOffset).
- **Missing page file** means an empty page. New pages have no file until they get ink.
- **Asset ids** are the lowercase hex SHA-256 of the bytes. Importing the same file twice into one notebook stores it once.
- **PDF pages** have `pdfBacking = { assetID, pageIndex }` (zero-based). Their `size` is the PDF page's crop box, with width and height swapped for `/Rotate` 90 or 270. The PDF asset is the untouched original. See `docs/pdf-rendering.md`.

---

## ADR-002: `library.json` is the source of truth for folders and tags

**Decision.** `<root>/library.json` = `{ version, folders: [Folder], tags: [Tag] }`. Deleted folders stay in the file as tombstones (`deletedAt` set), so a future sync can propagate deletes. Notebook membership (`folderIDs`, `tagIDs`) is stored on each notebook. A notebook can be in several folders.

**Safety rule.** Suppose `library.json` exists but cannot be read (it is corrupt or newer). Then `load()` still loads every notebook (they show at the top level, so they can be opened and exported), throws the library error at the end, and every later folder or tag write is refused with `StorageError.libraryNotLoaded`, so we can never replace the user's folders with an empty list. A missing file is fine and means an empty library. A damaged file can be repaired when the user asks for it (ADR-032).

**Costs.** It is one small file, rewritten in full on every folder or tag change. That is fine for hundreds of folders. Two devices editing folders at the same time need merge logic later. With the file, last write wins today.

**Migration path.** Move it into the metadata DB (SwiftData or GRDB) once that is chosen. Folders and tags then become rows, and the JSON file becomes an import source.

---

## ADR-003: The library index is a rebuildable cache, never the source of truth

*Since ADR-034 the index is one binary file, `index.bin`.*

**Decision.** `<root>/index.json` = `{ version, notebooks: [NotebookSummary], unreadable: [UUID] }`. The library grid reads only this file, so launch does not have to open every notebook. The store rebuilds it by scanning every package when any of these is true:
- the file is missing or can't be decoded;
- its `version` is not the current one;
- its ids (`notebooks` ∪ `unreadable`) don't match the `*.margin` folders on disk. This catches packages added or removed outside the app, and crashes partway through a create or purge.

Packages that fail to read during a rebuild are recorded under `unreadable` and shown as `LibraryStore.unreadableNotebookIDs`. They are never changed or deleted, and they don't trigger a rebuild on every launch. Each load tries to read them again, so an app update or a repair through sync brings them back. A damaged one can also be repaired by the user (ADR-032).

**Measured** with 300 notebooks: load via the index takes ~4 ms, and a full rebuild ~17 ms.

**Costs.** If the app crashes between writing a notebook's `notebook.json` and writing the index, that summary stays stale until the notebook's next save. The folder-listing check can't catch it. A failed index write is ignored, which costs one rebuild next launch.

**`lastOpenedAt`** is the one thing the index knows better (THE-71). Opening a notebook writes the date only here, off the main actor, so opening writes nothing in the notebook and works on a full disk. The notebook's next save puts it in `notebook.json` too. A rebuild takes the dates from the old index file, whatever its version, and a summary made from `notebook.json` never moves the date back. Only if `index.json` is gone or damaged does a notebook that was just read since its last save fall back to the date of an earlier opening, and it shows lower in Recents until it is opened again. The date is not synced.

**Migration path.** This cache is the placeholder for the metadata DB decision (SwiftData vs GRDB). Either one can replace `index.json` with no change to the source of truth: it can always be rebuilt from the packages.

---

## ADR-004: Atomic writes, one page-write function, write order

**Decision.**
- Every write uses `Data.write(to:options: .atomic)`, which writes a temp file and then renames it. A crash leaves the old file or the new one, never half a file.
- All page content reaches disk through `NotebookWriter.write(_:)`, which runs off the main actor and refuses a snapshot older than the last one written. Per-page version history (ADR-009) hooks in there. (This used to name `NotebookDocument.writePageContent(_:)`, which no longer exists.)
- `save()` writes dirty pages first, then `notebook.json`, then deletes removed pages' files. A crash in between leaves new page files under an older page list, or an orphan page file no page points to. Both are harmless: pages are found by id, and the `modifiedAt` values are only slightly behind. A page listed in `notebook.json` never loses its file.
- Removed pages' files are deleted on the next successful save. If an undo brought the page back, they are kept. A page whose file can't be read is never deleted: removing it leaves its file on disk, so undo or manual recovery still works.
- The store holds a document strongly while it has unsaved changes, queued versions or undo steps not yet in `undo.json`, so the app dropping its reference loses nothing. `DocumentSaver.save()` and `DocumentSavers.saveAll()` write those too, with one try per call and no error alert. The app calls `LibraryStore.saveAll()` when it goes to the background.
- Assets are written at once (not on save) so they can be shown straight away. They are never changed, so this is safe. A crash can leave a temp file in `assets/`; opening the notebook deletes temp files older than a day, off the main actor.
- `save()` returns immediately when nothing is dirty. Debouncing autosave is the app's job.

- **What saves on the main actor (THE-39).** The app saves documents with `saveInBackground()`: pages, `undo.json` steps and `index.json` are encoded and written off the main actor. `save()` stays synchronous for the last save before the app ends (nothing could wait for another one), for records sync sends or merges, and for a change made in the library to a notebook that has nothing else to write.
- **A library change (rename, star, tag, move, trash) to an open notebook with unsaved work** is saved in the background too. `summaries` shows it at once, because the next change builds on it; `index.json` and the search index keep the saved value until `notebook.json` has the new one, so a crash can't leave them ahead. While saving that notebook is failing, the change saves synchronously and its caller gets the error.

**Costs.** Saving a 16 MB page takes ~90 ms in release. On the main actor that is a visible freeze, so new code uses the background save.

**Migration path.** The single write function is the seam. History, journaling, or a SQLite backend changes only that function.

---

## ADR-005: Refuse newer formats instead of overwriting them

**Decision.** `notebook.json` is read in two steps. First a small probe reads only `formatVersion`. If that is newer than `Notebook.currentFormatVersion`, opening fails with `StorageError.unsupportedFormatVersion(found:supported:)` before the rest is decoded. The same check guards `library.json`. Library operations on such a notebook (such as rename) fail too, because they read through the same check. A page file that can't be decoded throws `StorageError.corruptPage`. The page is never replaced with an empty one: `apply` throws, and `save` doesn't touch that file. *(History: nothing is upgraded now, so an older version is refused too, not only a newer one. See `sync.md` "Older formats".)*

**Why.** An older app running on a synced device must never silently destroy fields it doesn't understand.

**Migration path.** When the format changes, bump `currentFormatVersion` and add a step-by-step upgrader (v1→v2→…) in the read path. Write upgraded files only on the next save. *(History: not done. No format has an upgrader; any other version is refused. See `sync.md` "Older formats".)*

---

## ADR-006: Undo as inverse diffs with stable element ids

**Decision.** Every element edit (`add`, `remove`, `replace`, `update`) is resolved into a diff: elements removed at their old indices, then elements inserted at their new indices. The inverse is the same diff with the two lists swapped, so undo restores exact draw order. Page operations (add, remove, move, duplicate) and title changes are undo entries in the same per-document stack, which holds up to 200 entries. Element ids never change on edit. Duplicated pages give their elements new ids. (Since ADR-017 the stack holds id-based entries that are checked before they run; `ElementDiff` still applies each edit.)

**Why.** Ids that never change are what stroke-level sync and per-page history need. Diffs cost far less memory than whole-page snapshots: a 5,000-stroke page is ~360 KB per snapshot, which could reach ~70 MB across 200 snapshots.

**Costs.** Undo is per document. Since ADR-017 it is kept in `undo.json` and survives relaunch and remote merges. Changes made at library level while a notebook is open (favourite, folders, trash) are not undoable.

**Migration path.** The same diffs can be the operation log for CKSyncEngine merges and for page history.

---

## ADR-007: Search index is a system SQLite + FTS5 file, and a rebuildable cache

**Status:** accepted (milestone M3 search core)

**Decision.** All search text lives in `<root>/search.sqlite`, opened with the system SQLite through its C API (`import SQLite3`). There is no GRDB or SwiftData. The wrapper is one small class, `SearchIndex` (`MarginCore/Sources/MarginCore/Search/`).

```
docs(id INTEGER PRIMARY KEY, notebook, page, source, hash, rects BLOB)   one row per (notebook, page, source)
entries USING fts5(text, tokenize='unicode61 remove_diacritics 2', prefix='2 3')   rowid = docs.id
PRAGMA user_version = schema version; journal_mode = WAL
```

- `source` is `title`, `typed`, `handwriting` or `pdf`. Title rows use `page = ''`.
- `text` is the page's words for that source, joined by single spaces.
- `rects` holds one box per word in the same order: 4 little-endian Int16 values in half points (x, y, width, height), so 8 bytes per word.
- `hash` is the SHA-256 of what that source reads from the page. Unchanged sources are skipped on reindex.

**It is a cache, like `index.json` (ADR-003).** Deleting it loses nothing, because it can be rebuilt from the notebook packages. If SQLite reports the file as damaged (`SQLITE_CORRUPT`, `SQLITE_NOTADB`), or its `user_version` is not the current one, it is deleted (with its `-wal` and `-shm` files) and created again empty. `SearchIndexer.reindexAll` then fills it. Any other error while opening (busy, disk full, I/O, permissions) keeps the file: that indexing pass fails and the next one opens it again, because a rebuild means reading all handwriting again. Damage deeper in the file only shows while a pass reads it: `SearchWorker.reconcile` then replaces the file and reads everything again, once until a pass succeeds (`SearchIndex.rebuild`). Schema changes need no migration code: bump `schemaVersion`.

**Why SQLite + FTS5.**
- FTS5 gives us prefix matching, phrases, bm25 ranking, `snippet()` and `highlight()` without extra code. The `unicode61 remove_diacritics 2` tokenizer makes search ignore case and accents ("cafe" finds "café").
- No dependencies. The system library is on every iOS and macOS device.
- If we later choose SQLite for the metadata DB (ADR-002, ADR-003), the same file can hold it.

**Why one box blob per row, not one row per word.**
- `highlight()` marks the matched tokens in the row's text. Word *i* is the text after the *i*-th space, so a marked token maps straight to box *i*. That is how every occurrence on a page gets a rect, using FTS5's own prefix and phrase logic, so no matching rules are written twice.
- One row per word would be about 1.5 M rows at 10,000 pages. Each row would carry its own rowid and key overhead, and indexing would need 150 inserts per page instead of one.
- Int16 half points instead of Float32 halved the box size, so a page's boxes fit inside its row with no overflow pages. The docs table went from 41 MB to about 13 MB at 10,000 pages.

**Why PDF text comes from Vision OCR, not `CGPDFScanner`.** Getting word boxes from a PDF content stream means doing font work ourselves: simple and CID font encodings, `ToUnicode` CMaps, width arrays, text and CTM matrices, Type 3 fonts, and ligatures. That is a text engine, not "reasonable code", and PDFKit (which does it) is not allowed in core. So the indexer renders the PDF page with `PDFPageRenderer.preview` at 2 px per point and runs the same Vision recognizer used for handwriting.
- **Bonus:** scanned PDFs, which have no text layer, are searchable too.
- **Cost:** about 0.1–0.3 s of OCR per PDF page, once per backing page (the hash is asset id + page index), so a 500-page PDF takes minutes in the background. OCR can also misread small or unusual fonts.
- **Follow-up:** native text extraction, either PDFKit in the app layer or a dedicated module later. It feeds the same `upsert(source: .pdf)` with exact words and boxes.

**Costs.**
- We maintain the hand-written SQL wrapper, query building and `highlight()` parsing ourselves: `SearchIndex.swift` is about 290 lines, including the public types and comments.
- Indexing typed text costs about 4 KB per page at 150 words. That is more than the typed page's own JSON (about 1.5 KB), so text-only notebooks miss the "<5 % of notebook size" target. Handwritten pages are hundreds of KB each, so they meet it easily.
- unicode61 does not split Chinese or Japanese text into words, so CJK text only matches from the start of a run.

**Migration path.** Everything goes through `SearchIndex`'s public methods (`upsert`, `remove`, `hash`, `search`). A different engine would replace that one class.

## ADR-008: Sync merges state, field by field, with stamped registers and tombstones

**Status:** accepted (milestone M4 sync core). The CloudKit adapter is ADR-014. The full design is in `sync.md`.

**Decision.** Each device keeps the full synced state, and merging two copies is a pure "join".

- **Registers.** Every synced field is a register: a value and a hybrid-logical-clock stamp. The join keeps the higher stamp.
  - Elements have separate registers for draw order, geometry, style and text.
  - Pages have registers for order, size, paper, trash and content.
  - The notebook has registers for title, cover, defaults, favourite, trash and membership.
- **Deletes are tombstones.** A delete flags the item; it does not drop it.
  - Strokes and images: delete wins.
  - Text: a newer edit wins over a delete.
  - Pages and notebooks: newer content brings them back.
- **Order uses fractional keys,** so inserts and moves never re-key other items.
- **CloudKit records.**
  - Records are whole states: one notebook, one per page, ink in chunks of about 256 KiB, and assets by sha256.
  - Values are lzfse-compressed JSON with a schema number.
  - Pending record keys are written to disk before any document write, like an outbox.

**Why state-based, not an operation log.**
- A join is commutative, associative and idempotent. Records can then arrive late, out of order, twice, or half a batch at a time, and every device still converges. This matches what CKSyncEngine delivers. An op log would need exactly-once, causally ordered delivery and log compaction, which CloudKit does not give.
- Merging per field and per element (priority 3, "sync that never loses work") means two devices drawing on the same page both keep their ink. A move and a recolour of the same stroke both survive. Whole-file last-write-wins would drop one side.
- The saved format stays our own JSON (ADR-001). The sync blocks (`Notebook.sync`, `PageContent.sync`) sit beside the existing fields, so open-format export is unchanged.

**Why these choices.**
- **Ink chunks, not one record per stroke or per page.** One record per stroke means tens of thousands of records for a busy notebook. One record per page goes over CloudKit's 1 MB limit at about 5k strokes, and resends the whole page for each new stroke. A 256 KiB chunk compresses to about 41 KiB. A new stroke resends only the open chunk.
- **Delete wins for ink.** An erased stroke must not come back because another device moved it at the same moment.
- **Text revives on a newer edit,** because a typed paragraph is worth keeping if anyone is still editing it.
- **The replica id changes every launch.** Nothing to persist, and a device restored from a backup can't collide with the original.
- **Migration is deterministic.** Its stamps come from v1 `modifiedAt` dates with replica 0, so devices with the same v1 package agree before they talk. *(History: the v1 migration is gone. A page file without sync metadata still gets these stamps, in `NotebookDocument.addSyncMeta`. See `sync.md` "Older formats".)*

**Costs.**
- **Tombstones are never collected.** Removed strokes keep their payload in `PageContent.sync.removed`, and trashed pages keep their files. A page that is erased often grows. Purge and garbage collection are follow-ups.
- **Clock skew decides concurrent conflicts.** Two devices that edit the same field without seeing each other: the one with the faster clock wins. An edit made *after* seeing another's always wins, whatever the clocks say.
- **Undo after remote changes** works since ADR-017: undo entries name ids and check values, so they no longer have to be cleared.
- **A text box** merges as one value, not character by character.
- **File size.** Each element's metadata adds about 110 bytes to its page file: uuid key, chunk id, one 32-character stamp, and an order key. Group stamps are written only when they differ.

**Verified by.**
- Join-law tests for every state type.
- A multi-device test: 3–4 real stores, 500 random ops each, a fake CloudKit with change-tag conflicts, partial, shuffled and duplicated fetches, relaunches and clock jumps.
- Checks: no id is lost, never-removed strokes stay live, and every replica and the server end up byte-identical.

---

## ADR-009: Page history is refs into the page file plus immutable content-addressed packs

**Status:** accepted (milestone M5 history core). Local only. The format is in `history.md`.

**Decision.**
- **A version is a list of refs** (first 16 bytes of SHA-256 of one element's blob) in draw order, cut into content-defined chunks, plus the paper. Records live in `history/<page>/versions.json`.
- **Refs point into the page file.** Most values a version needs are still in the current page file, so a version of an unchanged page costs only its new ref chunks.
- **Invariant R:** every ref in every stored version resolves from the page file on disk (`elements` ∪ `sync.removed`) or from that page's packs.
- **The writer-diff rule keeps R.** `NotebookWriter.write` (the ADR-004 seam) diffs the on-disk page against the new one. Any value that leaves the file while a stored version or a pending capture references it is packed first, in one immutable pack per save, before any page file is written. "Leaves" uses the hash, never `==` (NaN, -0.0).
- **Capture points:** `baseline` (first change this session), `pause` (first change after ≥ 60 s idle), `beforeSync` (a merge is about to change a page with local edits), `beforeRestore`, `interval` (routine save, ≥ 5 min), `close` (`checkpoint()`).
- **Restores are pinned.** A restore first captures the page as a `beforeRestore` version, kept 30 days even over budget, then applies an `ElementDiff` as one undoable, synced edit. Restoring a trashed page's version brings the page back in the same step.
- **Retention:** all for an hour, hourly for a day, daily for 30 days, weekly after, under a budget of max(4 MiB, half the page file). The newest version, young pins and a trashed page's last pre-trash version are always kept. GC is mark and sweep, at most daily, on routine saves.
- **Local only for now.** History is not synced.

**Why.**
- **Cheap where it matters.** Ink is mostly append-only. A copy-per-version design costs the whole page per version (16 MB for a 5k-stroke page); refs cost 16 bytes per element, shared across versions by chunking. Measured: 14–16% overhead after 30 simulated days on a 1,000-stroke page (target < 20%).
- **Immutable packs make crashes boring.** Packs are written before records and records before page files, so a crash at any step leaves every stored version readable (tested at every step).
- **Content addressing gives dedupe and integrity for free**, and refs are what a sync or SQLite backend would key on anyway.

**Paths later.**
- **Sync:** packs are immutable and content-addressed, so they map to CloudKit assets keyed by name, and `versions.json` to a per-page record. Merging is a union of records plus a union of packs.
- **SQLite (ADR-001's migration):** packs become rows keyed by ref; `versions.json` becomes a table. Invariant R and the writer-diff rule don't change.
- **Moves as transforms:** store a lasso move as (ids, transform) instead of packing every moved value.
- **Tombstone GC (ADR-008):** must go through `NotebookWriter.write`, so the values it drops get packed when a version needs them.

**Deviations from the spec, with reasons.**
- `VersionCapture` carries `paper`, because `VersionRecord` stores paper and paper lives in `PageInfo`, not in `PageContent`.
- `NotebookSaveSnapshot` carries `now`, so GC follows the document's clock (and the tests' fake clock).
- History readers (`records`, `versionContent`, `compact`) take the writer's lock instead of reading lock-free. Simpler, and a read only waits for a save already in flight.
- `NotebookWriter.forget` (the document dropping a page from its cache) is applied at the start of the next write, under the lock, so a write in flight never loses its memo.
- The writer's `onDisk` baseline is updated after each page file, not once per save, so a failure part-way leaves a correct baseline.
- `loadContent(for:includingTrashed:)` keeps a default for the new parameter so existing App call sites compile unchanged.

**Risks and costs.**
- **Move-heavy users.** A whole-page lasso move every day stores about 9 MB a day. The budget caps it by thinning old versions early; pins are kept even over budget. The real fix is storing moves as transforms.
- **The storage numbers are estimates.** They rest on synthetic ink. Re-measure with recorded Apple Pencil data.
- **History is not a backup.** A corrupt or lost page file makes its versions partial (`missing > 0`) until a sync refetch restores the file.
- **Older builds that edit a notebook** overwrite values without packing them. The affected versions report `missing > 0`.
- **Holding a capture or the `onDisk` reference** forces one copy-on-write copy (about 1 ms) on the next in-place sync mutation of that page. Re-check the tracker's 5 ms budget on device.
- **`.close` captures depend on the App.** It must call `checkpoint()` when an editor closes. Until then, the next session's `baseline` catches the gap.
- **History is local only.** A lost device takes its history with it.
- **Warm capture is above its 5 ms target** in debug (8–24 ms on a 5k-stroke page, under a parallel test run). Measure in release on device before optimising further.

**Verified by.** `HistoryTests` (blob round-trip and same-value rule, chunk boundaries, capture and read benchmarks, restore with undo and sync, trashed pages, a crash at every write step, corrupt and missing history, retention buckets, 40-day and 30-day runs, racing saves) and the multi-device sync test, which now restores random versions and trashed pages and checks that every stored version on every replica resolves with `missing == 0`.

## ADR-010: Page tags and links are stamped page registers; smart folders are saved rule lists

**Status:** accepted (M6 organisation core). Details in `organisation.md`.

**Decision.**
- **Page tags** are `PageInfo.tagIDs`, with one register per tag id in `PageMeta.tags`. **Links** are
  `PageInfo.links: [PageLink]` (sorted by id), with one on/off register per link id in `PageMeta.links`. Links are
  page metadata, not canvas elements.
- **Sync rule M5:** `info.tagIDs` and `info.links` are exactly the `on` registers. `PageState.joined` keeps it; a
  link register that is `on` but has no value (corrupt input) joins as off, so the join stays deterministic.
- **Tag and link writes never raise page `content`**, so they can't revive a trashed page. They mark the Page
  record pending and stamp only the ids that changed (S3), on the open and the closed path, live and trashed pages.
- **Library-wide view from the index.** `NotebookSummary` gains `annotatedPages` (live pages with tags or links)
  and `hasPDF`. Tag view, smart folders and backlinks never open a notebook.
- **Smart folders** are `LibraryQuery` rule lists (AND) in `library.json`. Rules are JSON objects keyed by
  `type`. An unknown type, or a known type with a bad field, decodes as `.unknown(JSONValue)`: it is saved back
  unchanged and makes the whole query return nothing with `needsNewerApp` set. **A rule type's meaning never
  changes;** a new meaning gets a new type string.
- **Tag delete is a tombstone** (`Tag.deletedAt`), then a strip through stamped writes on every notebook and page
  that has it, with `library.json` saved first and one `index.json` write (`withOneIndexWrite`).
- **Versions.** `Notebook.currentFormatVersion` 3, `library.json` 2, `index.json` 2, `SyncRecord.currentSchema` 2.

**Format notes.** *(History: the version numbers below date from when tags were added. Older notebooks and libraries no longer open, and every record is written at one schema, `SyncRecord.currentSchema`. See `sync.md` "Older formats".)*
- `tagIDs` and `links` are written only when non-empty, and tag ids are written sorted. An untagged, unlinked page
  (`PageInfo` and `PageMeta`) therefore encodes byte-for-byte as in format 2 under sorted-key JSON.
- Every notebook saved by this build is format 3, tagged or not. An older build refuses it (ADR-005) rather than
  dropping tags on its next save. Format 1 and 2 notebooks open and are saved as 3.
- `library.json` 2: a v1 build would revive deleted tags and drop smart folders, so it must refuse the file.
- A Page record is sent at schema 2 only when it carries tag or link registers; everything else stays at 1, so
  older builds keep reading what they can.

**Why.**
- **Per-id registers merge like folder membership already does** (ADR-008): two devices tagging and untagging
  different tags both keep their change, and a delete after seeing an add wins under clock skew.
- **Links as metadata** left the ink engine, chunking and history untouched. (Since ADR-019 they follow a lasso move
  and are restored with page history, still as metadata.)
- **Index-only queries** meet the < 50 ms target at 5,000 notebooks without a database (3.5–4.1 ms p95 in debug).
- **Unknown rules kept, not dropped**, so a smart folder made on a newer build survives a round trip through an
  older one.

**Deviations from the spec, with reasons.**
- Byte-identity tests compare sorted-key JSON (`canonicalJSON`), because a plain `JSONEncoder`'s key order is not
  stable between runs.
- `NotebookDocument.updateMetadata` and the closed path of `updateNotebook` return early when nothing changed, so
  a no-op (e.g. `setPageTags` on a page that is gone) stamps and writes nothing.
- `deleteSmartFolder` also bumps `modifiedAt`, so a later library sync can order the delete.
- `DateRange.lastDays`, when set, replaces `from` (whole days of 86,400 s, not calendar days).
- `SyncMigration.notebookMeta` and `SyncTracker.didCreate` create tag and link registers for pages that already
  carry them, so sync rule M5 holds right after migration and creation. *(History: `SyncMigration` is gone; `SyncTracker.didCreate` remains. See `sync.md` "Older formats".)*
- `LibraryStore.indexGeneration` is internal (not private) so a test can check that `deleteTag` writes
  `index.json` once.

**Risks and costs.**
- The format 3 bump applies to every notebook this build saves, so older builds can't open any of them.
- `index.json` grows with tagged pages (2.6 MB at 5,000 notebooks in the benchmark).
- `libraryVersion` 2 must be merged with any other change that bumps it (folder colour, sort preference).
- Library-level sync of tags and smart folders is not built.

**Verified by.** `OrganisationTests` (format 2 byte identity, v1/v2 notebooks open and save as 3, old
`library.json` and `index.json` load, schema 1 records decode, 200-page tag view, backlinks and broken-link states,
every rule kind, unknown rules round-trip, tag delete through stamped writes, the 5,000-notebook benchmark),
`JoinLawTests.pageStateJoinLaws` (tags and links, plus sync rule M5 on joined results), `TrackerTests.tagAndLinkWritesStampOnlyWhatChanged`,
`SyncTests.aSlowClockRemovesATagItHasSeen`, `SyncTests.taggingATrashedPageNeverRevivesIt`, and the convergence test's
tag, link and tag-delete ops with check (f).

## ADR-011: Open-data export is a stable JSON bundle with its own schema, plus a vector PDF

**Status:** accepted (milestone M8 export core). The spec is `format.md`.

**Decision.**
- **Two exports**, both in `MarginCore/Sources/MarginCore/Export/`:
  - **Open-data bundle:** a plain folder `<title>.marginexport/` with `manifest.json`, `pages/<n>.json` (1-based) and `assets/<sha256>`. Images are always copied; original PDFs optionally.
  - **Flattened PDF** of a notebook or a page range: paper, then the original PDF page as vectors, then ink, text and images as vectors. Pages keep their sizes.
- **The bundle has its own schema** (`ExportFormat` DTOs), never the internal `Codable` types. The internal format is shaped by sync and history and keeps changing (format 3 after M6); the bundle must not.
  - Points are arrays `[x, y, pressure, altitude, azimuth, t]`, not packed base64.
  - Colours are `"#RRGGBBAA"`, rects `[x, y, w, h]`, dates ISO 8601 with milliseconds.
  - Tags, folders and link targets are resolved to names. Live tags and folders only (ADR-010).
  - Keys are sorted, so the same notebook always exports to the same bytes.
  - `formatVersion` 1, separate from `Notebook.currentFormatVersion`. Readers ignore unknown keys and skip unknown element types; a higher `formatVersion` is refused.
- **Exact numbers.** Floats are written in their shortest form, which reads back bit-exact (as float32 directly, or as a double narrowed to float32). Non-finite samples are written as `"NaN"`, `"Infinity"`, `"-Infinity"`, so even faulty input round-trips.
- **Snapshot, then work off the main actor.** `LibraryStore.savedExportSource(_:)` saves the notebook's open document (if any) in the background and returns a `Sendable` snapshot. `NotebookExporter.exportPDF` and `exportBundle` are nonisolated `async`: they run off the main actor, read one page file at a time, report `progress(done, total)`, and check Task cancellation before each page.
- **Nothing partial at the destination.** Both write into a hidden temp sibling (`.<name>.<uuid>.tmp`) and move it into place only when complete. Any error, cancellation included, deletes the temp item.
- **PDF drawing reuses `PageRenderer.draw`** inside a `CGContext` PDF context, with the y-flip done once per page. The source page is drawn with `drawPDFPage`, which embeds it as a form XObject, so its text stays text. Each page is drawn inside an `autoreleasepool`; images are cached per page only, and PDFs through a 2-entry `PDFPageRenderer`.
- **Import goes through an open document.** `LibraryStore.importBundle(at:folderID:)` validates the bundle, creates an empty notebook (`didCreate`), then appends all pages with their content as one tracked step (`appendImportedPages`), stamped like duplicated pages. Every page, ink chunk and asset ends up pending for sync. It has no undo entry and no history baseline.
  - Everything gets new ids, so a bundle can be imported twice.
  - Tags are matched by name and created when missing, and only after the whole bundle has validated.
  - Links into the same notebook follow the new page ids.
  - Asset files are re-hashed, never trusted by name.
  - A failure purges the half-made notebook. (Since ADR-023 it is built in staging and simply removed; no purge record.)

**Why.**
- **"Never locked in" needs a format a stranger can read.** Packed base64 floats, sync stamps and `[[x, y], [w, h]]` rects are fine for the app but hostile to a 20-line script. The spec's Python reader works with `json` alone.
- **DTOs decouple the promise from the app.** Sync or history can reshape `PageContent` without touching the export, and the golden fixture fails loudly if the export ever changes by accident.
- **A folder, not a zip.** No compression code or dependency, and every file can be read on its own. The App can still share it as a zip: `NSFileCoordinator`'s `.forUploading` option zips a folder for free.
- **Import through the document** reuses the tracker's existing duplicate-page path, so an imported notebook syncs like any other. Writing files directly would have skipped the ink and asset records.
- **Streaming** keeps memory flat: 500 pages cost about the same as 5.

**Measured** (debug, `ExportTests.benchmarkExport500PageAnnotatedPDF`: 500 PDF pages with 30 text lines each, plus 20 strokes × 30 samples per page):

| Export | Alone | Inside the full parallel test run | Target |
|---|---|---|---|
| Flattened PDF (12.9 MB file) | 1.9 s, peak footprint +1–2 MB | 10–23 s, peak +0–5 MB | 30 s |
| Open-data bundle (page JSON 12.7 MB) | 0.49 s | 0.54 s | 5 s |

**Costs.**
- **Bigger points.** JSON samples take about 42 bytes each, against 24 packed (32 as base64) on disk. The page JSON is about the size of the PDF.
- **Import runs synchronously on the main actor** (it reads every page file), like `importPDF`. (Since ADR-023 it reads off the main actor, with progress and cancel.)
- **One unreadable page fails the whole export.** There is no "export what you can" mode yet. (Since ADR-023 the caller can ask to export it blank and be told.)
- **What is left out.** History, trashed pages and sync state are not exported. Links to other notebooks keep ids that only mean something in the source library. A PDF background whose file isn't on the device is listed as `included: false` and imports as a plain page.
- **Text boxes** are set in the system font, so another reader's line breaks can differ.
- **The cooperative pool.** The export blocks one cooperative thread for its whole run (CPU work with no awaits).

**Deviations from the request, with reasons.**
- Bundle pages are compact JSON and the manifest is pretty-printed. Pretty-printed points would put one number per line (6 lines per sample).
- The golden test compares parsed JSON (`JSONValue`) against the fixture rather than raw bytes, so a Foundation pretty-printer change can't break it. Byte stability is checked separately: two exports of the same notebook are compared byte for byte.
- The PDF text check compares the raw `Tj`/`TJ` string bytes of the source page with the exported page, following form XObjects. CoreText writes glyph ids, so there is no plain text to search for.
- `assets[].byteCount` is optional. It is missing when the file isn't on the device, rather than a misleading 0.

**Paths later.**
- **Layered PDF:** built as ADR-021, then removed.
- **Export what you can:** skip unreadable pages and list them in the manifest.
- **Background import** with progress, like export.
- **Zip in the App** via `NSFileCoordinator`.
- **Audio** goes into `assets/` with a new element type, which is not a version bump.

**Verified by.** `ExportTests`:
- the golden fixture (structure, determinism, and a plain-`JSONSerialization` read that rebuilds float32 samples exactly);
- the committed fixture imports;
- an export → import round trip with every tool and pen style, NaN, infinity and -0, text, an image, a PDF page, tags, and internal and external links, read back through a fresh store, with sync invariants and pending records checked;
- refusal of a newer bundle, a path-escaping asset id, and symbolic links that point out of the bundle, with nothing left behind;
- a cancelled export keeps an existing file at the destination, and a complete one replaces it;
- PDF page count, sizes, a page range, invalid ranges, original text operators, ink orientation, and progress off the main thread;
- cancellation after page 3 for both exports leaves the destination folder empty;
- the 500-page benchmark.

## ADR-012: Page bookmarks and new templates bump the notebook format to 4 and the record schema to 3

**Context.** Stage 2 adds page bookmarks and three paper templates (cornell, checklist, music). An older build
can't decode the new `Pattern` values, and would drop a bookmark on its next save.

**Decision.**
- `PageInfo.bookmark: String?` (nil = not bookmarked, `""` = untitled). It syncs like page tags: one LWW register,
  `PageMeta.bookmarkS`, that never raises `content`, so bookmarking a trashed page never revives it. Undoable, not
  versioned by page history. In the export bundle as `pages[].bookmark`.
- **Versions.** `Notebook.currentFormatVersion` 4, `SyncRecord.currentSchema` 3. `library.json` and `index.json`
  are unchanged.
- Like ADR-010: `bookmark` and `bookmarkS` are written only when set, so a page without them encodes byte-for-byte
  as before. Every notebook this build saves is format 4, so an older build refuses it (ADR-005) instead of failing
  to decode a new pattern or dropping a bookmark. Only records that need it go out at schema 3: a Page record with a
  bookmark stamp or a new paper, and a Notebook record whose default paper is new. *(History: every record is now written at one schema. See `sync.md` "Older formats".)*
- The export bundle stays at `formatVersion` 1: `bookmark` is an optional key, and readers already treat an unknown
  `pattern` as `"blank"`.

**Risks and costs.**
- As with format 3, older builds can't open any notebook this build saves.
- `index.json` caches each notebook's `defaultPaper`. An older build that reads a summary with a new pattern fails
  to decode the file and rebuilds it (`LibraryStore.load` reads it with `try?`), refusing format 4 notebooks as
  usual. Not covered by a test.

**Verified by.** `Stage2Tests` (bookmark list, undo, persistence, stamping and schema, two-device merge, the closed-notebook
path `LibraryStore.setBookmark`; templates;
format 4 on reopen), `SyncTests.bookmarkingATrashedPageNeverRevivesIt`, `JoinLawTests.pageStateJoinLaws` (bookmark
and new paper writes), the export round trip in `ExportTests`, and `OrganisationTests` (old formats open and save
as the current one, a newer one is refused).

## ADR-013: Study and AI data are per-notebook sidecar files of stamped items; AI runs only behind one gate

**Status:** accepted (M7 core). Details: `study-ai.md`, `format.md`.

**Decision.**
- **Audio sync by wall-clock dates.**
  - `Stroke.startedAt: Date?` is optional, written only when set, and decoded with `decodeIfPresent`. It belongs to the **geometry** sync group: it is fixed when the stroke is drawn, the same as its points, so the existing element join stays commutative.
  - Erasing a stroke into pieces and duplicating it keep `startedAt`.
  - History blobs: a stroke with `startedAt` is written as blob version 2 (`history.md`). Every other value keeps version 1, so no stored ref changes.
  - `AudioRecording` (asset id, start date, duration) is notebook metadata. The audio file is a normal content-addressed asset.
  - Replay (`AudioSync`) is pure functions over dates. The 200 ms drift bound is a contract on how the App stamps the dates (`study-ai.md`), plus a 200 ms tolerance at a recording's edges.
- **Sidecar files.**
  - `audio.json` and `study.json` live in the notebook package. Each is `{"format": 1, "items": [...]}`, items sorted by id, keys sorted.
  - Each item is a state with one hybrid-clock stamp per field and a `deletedAt` tombstone (ADR-008 rules):
    - `RecordingState`: registers `created` (the fixed value) and `deleted`.
    - `CardState`: registers `front`, `back`, `source`, `review` (the whole SM-2 schedule, one register) and `deleted`; `createdAt` merges by min.
  - Files merge as a set: union by id, then join per id (`Sidecar.merged`).
  - Every write goes through `LibraryStore.updateSidecar`. It reads the file, `observe`s every stamp in it, applies the change, puts one new stamp on every field that changed and writes atomically. It never creates the package, and it refuses a newer `format` without overwriting the file (ADR-005).
- **No new sync record kinds yet.** As with folder and tag states before their adapter wiring, the joins exist and are tested for the join laws, but `RecordKey` has no kinds for them. Wiring them into the CloudKit adapter is an open item. *Update (ADR-014): done. `recording` and `card` keys are marked pending by `updateSidecar` and merged by `SyncMerge.apply`; the "not sync-pending yet" cost below no longer holds.*
- **Both sidecars are in the export bundle** (ADR-011, additive files, `formatVersion` stays 1): `audio.json` (recordings plus a stroke timeline, with the audio in `assets/`) and `cards.json` (live cards with schedules; the source is a page number). Import restores both with new ids.
- **Settings are per device.** `AISettings { aiEnabled, cloudAllowed }` (both off by default) and the spellcheck user dictionary live in `<library root>/settings.json`, outside `library.json`. Missing keys read as off.
- **One AI gate.**
  - `AskAI.run` is the only path from note text to a provider. It checks `aiEnabled` (and `cloudAllowed` for a provider with `isCloud`) before reading anything.
  - Retrieval is `internal`, so App code can't build a context without passing the gate.
  - Answers are validated against the context: unknown citations are dropped, and an answer left with none is refused (`AIError.noValidCitations`).
  - Summary and outline are the same pipeline with a different prompt.
- **Platform services stay in the App** behind small protocols: `AnswerProvider` (async, cancellable) and `SpellChecker`. The recorder is plain App code; core takes a finished file plus `startedAt` and `duration`.

**Why.**
- **Dates instead of a stroke → audio offset map.** A stroke knows when it was written regardless of which recordings exist, so deleting, adding or exporting a recording never rewrites pages. Overlap, tolerance and seek are simple arithmetic.
- **Sidecars instead of `notebook.json` fields.** M7 needs no notebook format bump of its own (no migration). A deck of 2,000 cards with schedules doesn't bloat the file read on every open. Reviews change often; rewriting `study.json` costs only that file.
- **Per-field registers on cards** keep the two edits when one device fixes the front and another the back. One register for the schedule keeps it consistent: SM-2 fields only make sense together, and concurrent reviews of the same card are rare. The later review wins.
- **Per-device settings** because "may my notes go to a cloud model" is a consent for each device. It also avoids bumping `libraryVersion` for older builds.
- **Retrieval over the search index** reuses the index that already holds typed text, handwriting OCR and PDF text with word boxes, so citations carry exact rects for free.

**Costs.**
- **Sidecar edits aren't sync-pending yet**, so recordings, cards and reviews stay on the device where they were made. Duplicating a notebook copies the live ones with new ids.
- **Two devices adding cards offline** both keep their cards (a set union). Two cards with the same text are not deduplicated.
- **An unreadable `settings.json`** reads as defaults (AI off, the safe side) and is replaced on the next `updateSettings`, losing the dictionary. A build older than M7 rewrites `library.json` but never touches `settings.json`.
- **Retrieval quality is lexical** (FTS5 prefix terms, bm25), with no embeddings. Paraphrased questions can miss. Without a match, the notebook falls back to page order under the budget.
- **Recording assets are never removed** (like images).

**Paths later.**
- `RecordKey` kinds for recordings and cards, so the adapter can send `Sidecar` items.
- Embedding-based retrieval behind the same internal `context` function.
- Asset GC that includes audio.

**Verified by:**
- `AudioTests`:
  - `startedAt` format, blob v1/v2 refs, erase and duplicate, sync geometry group, export DTO;
  - position, tolerance and overlap; follow mode, key moments, seek;
  - `RecordingState` join laws over 200 seeds;
  - store: a 3 MiB asset hashed in pieces, dedupe, tombstone, unknown notebook, newer file refused and kept;
  - export with an audio asset and timeline (PDFs excluded), and import back.
- `StudyTests`:
  - SM-2 numbers with fixed dates, the ease floor, the due order;
  - `CardState` join laws, concurrent front and back edits, sidecar set merge;
  - highlight candidates (typed plus OCR words, merging, pen strokes ignored);
  - the store deck API;
  - `cards.json` export and import (live cards only, the source page remapped, the schedule kept).
- `AskAITests`:
  - the gate (off, cloud without consent, gate before retrieval, zero provider calls), cancellation before the provider;
  - page, selection and notebook retrieval, the budget;
  - the validator and markers, refusal of an uncited answer;
  - prompts for summary and outline;
  - `SearchIndex.words` and `anyTerm`;
  - settings defaults and persistence.
- `SpellcheckTests`: the skip rules and the user dictionary, with a fake checker.

## ADR-014: The CloudKit adapter is a separate `MarginCloud` target: CKSyncEngine, one zone, a coordinator over a small engine protocol

**Status:** accepted (milestone M4 adapter). `SharedLibrary` wires it up, but it only starts when `Info.plist` has `MarginCloudContainerIdentifier`, which needs signing and an iCloud container. Details: `sync.md` "CloudKit adapter".

**Decision.**
- **A second library target, `MarginCloud`**, in the same package, depending on MarginCore. MarginCore stays CloudKit-free; the App links both. The core exposes what the adapter needs in `SyncPort.swift` (`outgoingRecords`, `applyIncoming`, `allSyncKeys`) and `SyncTracker` (`beginSend`, `acknowledge`, `requeue`, `persist`).
- **CKSyncEngine** on the private database, with `automaticallySync`. It owns change tokens, scheduling, push and retries of transient errors.
- **One custom zone per library** (`Margin`). `RecordKey` zones (`NB-<uuid>`, `Library`) become part of the record name, `<zone>/<kind>/<name>`; the record type is the kind.
- **Fields:** `schema`, `payload` (inline up to 700,000 bytes), `payloadAsset` (larger payloads, from a spill file), `file` (asset bytes). Exactly one payload field is set.
- **A system-fields cache** (`encodeSystemFields`), one plist per notebook, stored next to the engine state in `.sync/cloud/` and written before it. A tag is taken only after the record's value is merged.
- **`SyncCoordinator`** owns the adapter rules and talks to `CloudEngine`, a six-method protocol. `CloudKitEngine` is the real one; the tests use a fake engine and server.
- **Never drop a fetched record.** Records that can't be merged yet (notebook missing, newer schema, a library record, a kind from a newer build) are parked in `.sync/cloud/inbox/` and retried at start.
- **Account changes:** sign out stops and forgets the server state, keeping local data; a different account stops with `error(accountChanged)` until the user agrees (`adoptCurrentAccount()`). **A deleted, purged or reset zone** is made again and everything is re-sent.
- **`recording` and `card` record kinds** for the ADR-013 sidecar items.

**Why.**
- **CKSyncEngine** instead of hand-written operations: Apple's engine handles tokens, batching, push, account and retry edge cases that a small team would get wrong. Our merge core already makes every apply idempotent, which is what the engine assumes.
- **One zone** instead of one per notebook: zone creation, deletion and per-zone fetch state multiply with the library; one zone keeps one change token and one "zone deleted" path. The key zone still groups records per notebook locally.
- **A separate target** keeps `swift test` on MarginCore free of CloudKit, and lets the adapter be tested with a fake engine and no iCloud account.
- **Re-upload on purge** instead of deleting local data: users never lose notes because the server copy went away. A user who wants local data gone deletes it in the app.
- **Asking on a different account:** silently merging two people's libraries (or uploading one person's notes to another's iCloud) is worse than a pause.

**Costs.**
- **Main-actor work.** Merging fetched records and building outgoing ones run on the main actor, as `LibraryStore` does. A large first sync should be batched (the engine already delivers in batches).
- **Full re-sends are expensive.** `allSyncKeys` opens every notebook and reads every page; it runs on first start, sign in, a new account and a lost zone.
- **Fetched deletions are ignored**, because nothing deletes records today. Purge with deletes is future work (backlog M4).
- **The quota backoff** waits for the next `schedule()` after the retry time; no timer.
- **Library records** (folders, tags) are parked, not merged, until library sync exists.
- **Not run against real CloudKit.** The engine wrapper's event mapping and real error shapes are untested until signing exists.

**Verified by:**
- `MarginCloudTests/CloudRecordsTests`: mapping round trips, the asset threshold, asset files, unreadable names, the system-fields round trip, the status rule.
- `MarginCloudTests/SyncCoordinatorTests`, against `FakeCloud.swift`: two devices converging, a conflict, lost replies, an edit during a send, a deleted zone, a missing zone, quota, network errors, account changes, engine state on restart, parked records.
- `MarginCoreTests/SyncTests`: sidecar items pending and converging, a newer sidecar file held and kept, duplicated sidecar items pending, an ack never clearing an edit made during a send, sidecar items in the randomized convergence test.

## ADR-015: Complete the sync core: notebooks from records, library zone sync, final purge with recovery, sliced merges

**Status:** accepted (milestone M4 core). Details: `sync.md` ("Records", "Building a notebook from records", "Library zone", "Purge", "Adapter rules"), `format.md` ("Notebook package").

**Decision.**
- **A notebook is built from records alone.** `applyIncoming` groups records by notebook. For a notebook this device has never had, it waits for the Notebook record, then stages the package in `Notebooks/.incoming-<id>` (notebook.json, merge, save), and moves it into place with one rename. Until the Notebook record is there the other records come back `held`; the adapter parks them and retries the inbox after every fetch. `load()` removes any staging folder a crash left.
- **The Library zone syncs.** Folders, tags and smart folders are per-field LWW registers (`LibraryItemState`, ADR-035) with tombstones (`deleted`). Their stamps live in `library.json`'s new `sync` block, which bumps `library.json` to **version 3**. An item with no stamps (a v2 file) gets deterministic migration stamps (`LibraryMigration`), so two devices with the same old file agree before they talk. Every mutator diffs the items, stamps only the fields that changed, marks those keys pending and persists the outbox before `library.json` is written.
- **A deleted folder never deletes notebooks.** Notebooks keep the folder id in their membership register; a device just shows them at the top level. A parent that is dead, missing or part of a cycle (two devices moving folders into each other) also reads as the top level; the stored parent stays as merged, so a later move still merges.
- **Purge is final and travels.** `purgeNotebook` writes a `PurgeState` to `.sync/purged.json` first, then queues a delete for every known record of the notebook, sends one `purge` record (the tombstone) and removes the package. A purged id is never built again: later records of it are consumed (acknowledged) and deleted. Concurrent purges keep the one with the smaller stamp, so every device checks against the same snapshot. A crash between `purged.json` and removing the package is finished at the next `load()`.
- **Work the purger never saw is kept in a copy.** The tombstone holds what the purger had seen: the newest notebook-field stamp (including a live notebook's last restore from the trash), each page's content stamp and each ink chunk's element count. A receiving device keeps a `"<title> (Recovered)"` copy under a new id when it holds anything outside that snapshot: unsent keys in that notebook, a chunk with more elements or one the purger didn't list, a page the purger didn't know, a newer page content stamp, newer notebook fields or sidecar items, or a restore from the trash the purger never saw (so the 30-day auto-empty can't undo a restore made on another device). The copy includes trashed pages, tags, links and bookmarks, and syncs as a new notebook.
- **Record deletes.** `SyncTracker.pendingDeletes` (`.sync/deletes.json`) is a second outbox. The adapter sends them through CKSyncEngine; `unknownItem` and a missing zone count as done.
- **Sliced merges.** `applyIncoming(_:sliceSize:)` is async. It sorts records by kind rank (purge, notebook, library items, page, ink, sidecar items, asset), merges 50 at a time with one index write per slice, and calls `Task.yield()` between slices so the main actor keeps drawing.
- **The open ink chunk persists** (`.sync/chunks.json`), so a relaunch keeps filling the same chunk.
- **A bounded inbox.** The coordinator caps parked records at 20,000 records or 512 MiB. When it is full it stops saving the engine state for the session (status `error(other)`) instead of dropping a record, so the next start fetches the rest again.

**Why.**
- **Building from records** is what makes a second device useful; staging plus one rename means a crash leaves either nothing or a whole notebook.
- **Per-field LWW** for library items is the same model as notebook fields (ADR-008), so the clock, the join laws and the tests carry over.
- **Never deleting notebooks through a folder** follows "sync never loses work": a folder is a label, not a container.
- **A final purge** instead of a revivable one: a user who chose "Delete forever" expects it gone everywhere, and a revivable purge loses to any late edit. The snapshot-based keep test turns the remaining risk (a device that edited offline) into a visible copy instead of silent loss.

**Costs.**
- **Spurious copies.** A device with an outstanding full resend, or several devices holding the same unseen work, each make a copy. Nothing is lost; the user may delete duplicates.
- **Tag names can repeat** after two devices create the same tag concurrently. Merging tags by name is not done.
- **Parked newer-schema records** are decoded again on every fetch of a notebook that can be built.
- **Tombstone GC** is still open: folder, tag, page, element and purge tombstones are kept forever. When it is built it must drop page values through `NotebookWriter.write` (ADR-009), and purged ids must stay longer than any device can be offline.
- **Fetched record deletions** are still ignored: the `purge` record is what removes a notebook.
- **Id-based undo** is done (ADR-017): a remote merge no longer clears undo.

**Verified by.**
- `Sync/PortTests`: a notebook built from records in four delivery orders, a failure at each staging step leaving nothing, a crash's staging folder swept, a newer-schema Notebook record held, a trashed notebook arriving in the trash, sliced merges giving the same result and yielding, library field merges, a deleted folder keeping its notebooks, a folder cycle, migration stamps equal on two devices, purge as a tombstone with deletes and late records consumed, a purge finished after a crash, the keep test catching sent ink, an unknown page, an unsent edit, a sent recolour, a sent flashcard and an unseen restore (each fails with its part switched off), and the recovered copy's content.
- `SyncTests.replicasConvergeUnderRandomEditsAndDelivery`: replicas from the third on start with no notebook; new ops for folders, smart folders, tag edits and scratch notebooks that are drawn on and purged; oracles (g) the same library everywhere, nothing made missing and nothing never deleted dead, (h) the same notebooks with the same content everywhere, (i) every stroke a purger never saw survives in a live notebook on every device and the purged id is gone.
- `MarginCloudTests/SyncCoordinatorTests`: a fresh device building a notebook in one sync, a full inbox holding the fetch, a purge deleting server records and keeping unseen work in a copy.

## ADR-016: The purge keep test compares per-record, per-replica stamps; purges wait for their batch; an unreadable purge list stops new notebooks

**Status:** accepted (milestone M4 core, review fixes to ADR-015). Details: `sync.md` ("Purge", "CloudKit adapter"), `format.md` (`.sync/purged.json`).

**Problem.** ADR-015's tombstone reduced notebook fields and sidecar items to one maximum stamp, and pages to one content stamp plus an element count per chunk. A purger with any newer stamp (its own card, a rename, ink on the same page, or just a fast clock) hid unseen work on another device: a recording or cards, a recolour, a moved stroke, an edited text box. That work was deleted everywhere. Also: a purge record was applied before the same batch's records for that notebook; an unreadable `purged.json` read as empty; an open editor kept taking ink after a purge.

**Decision.**
- **The tombstone stores `seen`:** for every record of the notebook (`"<kind>/<name>"`: notebook, page, `inkChunk/<page>.<chunk>`, recording, card), the newest stamp the purger held from each replica, over all registers in that record. A record travels whole, so a device holding replica R's stamp s in a record has (or has overwritten) every write R made to that record up to s. A receiving device's stamp s is unseen when `s > seen[record][s.replica]`. This does not depend on clocks.
- **What counts as work:** notebook title, cover, page size, paper, and the trash register while the notebook is live (a restore); a page's order, size and paper (`content` is a max register the purger's own later write replaces, so it would give false copies); an element's z-order, geometry, style and text (an erase is not work); every stamp of a live recording or card. A page missing from `seen` is `unknownPage`. A page file that can't be read counts as `chunk`. `KeepReason` names are unchanged: element writes are `chunk`, page order, size and paper are `pageContent`.
- **Migration.** `seen` decodes as optional. A tombstone without it (written by ADR-015 builds) reads as "saw nothing", so a receiving device keeps a copy rather than lose anything. The old `seenFields`/`seenPages`/`seenChunks` keys are ignored. The record schema stays 3: ADR-015's purge record never shipped. *(History: `seen` is required now, and every record is written at schema 6. See `sync.md` "Older formats".)*
- **A purge waits for its batch.** In `applyIncoming`, the purge of a notebook this device has runs after every slice, against the pending keys from before the merge. If any record of that zone came back held, the purge is held too and retried with it. A purge of a notebook not on this device still runs first, so its records are consumed.
- **An unreadable `purged.json`** (present but not decodable) sets `purgeListUnreadable`. Records of notebooks not on this device are held instead of built, purges are held, `writePurged` throws (the file is never overwritten), purge keys stay pending, and the coordinator shows "The list of notebooks deleted forever can't be read".
- **A purged document refuses edits.** `NotebookDocument.tracked` throws `notebookDeleted` once `isDeleted` is set, which covers apply, page edits, undo, redo and restores. The app closes the editor and opens the recovered copy if there is one (`SharedLibrary.recoveredCopies`).
- **The inbox is read inside the apply queue**, so a retry can't unpark a newer copy a fetch parked meanwhile. A zone with a parked Notebook record (schema the device can read) counts as resolvable, so a notebook whose build failed is retried on the next fetch, not the next launch.

**Costs.**
- **Size.** About 35 bytes per record per replica (launch) that wrote it. A large notebook's tombstone goes as an asset past the inline limit, like any large record.
- **Extra copies.** An unseen write the purger also overwrote (a concurrent write with a later stamp, not delivered here yet) still makes a copy, as do several devices holding the same unseen write. Nothing is lost; the user can delete duplicates.
- **A zone with a parked newer-schema record** keeps its purge held until the device updates. That is the safe side.
- **Upgrading to library v3 duplicates folders and tags** that two devices made separately before v3 (they have different ids). Nothing is lost; `Tag.isNameTaken` then blocks renaming one duplicate back to the shared name. (Since sync batch 6 they merge by name after every fetch: `sync.md`, Known limits.) *(History: no library is upgraded any more; only version 3 opens. See `sync.md` "Older formats".)*
- **A full inbox** (ADR-015) still holds the engine state for the rest of the session. Clearing it once the inbox drains is not safe: the record that didn't fit was never parked and its asset file is temporary, so only a fetch from the saved state brings it back. It converges over launches. Restarting the engine from saved state when the inbox drains is open.

**Verified by.**
- `Sync/PortTests`: an unseen card past the purger's own card, an unseen rename past the purger's newer card, an unseen recolour and an unseen text edit past the purger's newer ink (each fails with its part switched off); a purge in the same batch as unseen ink (slices of 1 and 50); an open editor refusing edits after a purge; an unreadable purge list holding unknown notebooks and never being overwritten; no copy on a device whose only differences are the purger's own later edits; a sent paper change.
- `MarginCloudTests/SyncCoordinatorTests`: a notebook whose build failed is retried on the next fetch; an inbox retry never removes a newer parked copy.
- `SyncTests.replicasConvergeUnderRandomEditsAndDelivery`: scratch notebooks also get recolours of existing strokes and cards; oracle (i) checks every stroke's final colour and every card front the purger never saw survive in a live notebook on every device. The sim's inbox retry uses `isResolvable` and parked Notebook records, like the coordinator.

## ADR-017: Undo survives relaunch and remote merges

**Status:** accepted (milestone M5). Details: `history.md` ("Undo"), `format.md` (`undo.json`), `sync.md`.

**Problem.** Undo entries were index-based inverse diffs held in memory (ADR-006). They were lost when the notebook closed, and every remote merge cleared them, because an index-based diff run after a merge could undo or break another device's work.

**Decision.**
- **Entries name ids, never indices** (`Storage/Undo.swift`). `UndoOp` cases: `elements(page, IDDiff)`, `insertPage`, `removePage(expect:)`, `movePage(after:index:expectAfter:)`, `title`, `page(expect:set:)` (paper, bookmark or shape), `pageTags(add:remove:)`, `pageLinks(remove:insert:)`, `batch`. Each holds the values it expects to find. `IDDiff.Insert.after` is the element below (nil = the bottom), with the old index as the fallback.
- **Running an entry is an ordinary edit.** Each part is checked against the page as it is now. The parts that still fit become an exact `ElementDiff` and run through `tracked`/`perform`, so stamping, history captures, the writer and sync are unchanged. A part that no longer fits is **skipped, never forced**:
  - edit in place: each sync group (geometry, style, text; ADR-008) is reverted only if it still holds what the edit wrote; a group changed since is kept. Skipped only if no group could be reverted.
  - take off (undo of an add): only if the value is unchanged. Already gone is nothing to do.
  - put back (undo of an erase): the stored value, with every group another device wrote while it was in `sync.removed` (told by the stamp's replica id, `SyncTracker.isOurs`), so a remote move of the erased stroke is kept. It goes after `after` if that is on the page, else at the old index. A local edit that stamps over another device's value first hands it to the entries that put that element back.
  - element parts on a page in the trash, or on a page purged from it, are skipped.
  - `insertPage` takes the info from sync's trash (tags and ink merged since stay); `removePage` needs the page's ink digest to match (remote ink blocks it); `movePage` needs the same page before it; title, paper and bookmark need the value they set; tags work per tag; links per link id, by whole value.
- **An entry is used up once tried**, even if every part was skipped; only the applied parts go on the redo stack. A real error (a corrupt page) throws, rolls back and leaves the entry in place.
- **Skipped ink is kept.** The page as the undo asked for it is queued as a `VersionReason.undoSkipped` version (a pre-image, pinned 30 days like `beforeRestore`). The App says: "Part of this change was edited on another device, so it was kept." It adds "The rest is in Page History." only when `UndoResult.kept` is positive. This notice has no Undo button: that would undo an older step. `versions.json` is written as format 2 only while it holds such a record (`HistoryFormat.versionsFormat(for:)`), so a build that reads only format 1 keeps that page's history read-only instead of dropping the record.
- **`undo.json`** in the package holds both stacks (oldest first). Local only: never synced, exported or copied. `NotebookWriter.write` writes it after `notebook.json` when the stacks changed; a failure is noted (`undoError`) and never fails the save; the steps then count as unwritten, and the next save tries again. The whole file is written atomically; between those writes a save appends one line with what changed (THE-71, below). Caps: 200 entries per stack, and about 8 MiB per file (newest undo first, then redo; an entry that doesn't fit stays in memory only). A notebook without a sync block keeps its stacks in memory only.
- **Loading never slows opening.** `openNotebook` starts the read off the main actor. When it lands, stored undo entries go under this session's; stored redo is kept only if nothing was edited meanwhile. A missing, unreadable, newer or wrong-notebook file gives empty stacks and is replaced on the next write.
- **API.** `undo()` and `redo()` return `UndoResult?` (`pageID` to show, `skipped` count, `kept` versions queued by this step); nil = nothing to do. `SyncMerge.apply` no longer clears undo; `clearUndo()` is gone.

- **Appended changes (THE-71).** With 200 steps `undo.json` is up to 8 MB, and every autosave wrote all of it: 8.57 MB for 16 KB of new ink. Now a save appends `{"undo": {drop, keep, add}, "redo": {…}}`: 22 KB, 0.33 MB for the whole save. The file is written whole again when the lines have doubled it, on the first write of a launch, after a failed or unexpected append, and after `checkpoint()` (close, background).
  - *Not chosen: writing `undo.json` only on close or every N seconds.* After a kill the steps would be older than the page. Checking by value doesn't cover that: a step made before a local edit wrote over another device's value doesn't have that value (`noteOverwritten`), so undo brings back the wrong colour and syncs it. It would also skip or reorder up to 200 steps, and `isOnDisk` would need a second kind of "not written yet". Appending keeps the steps in the same save as the ink, so a kill costs what it did before: at most the steps of the save it interrupts.
  - *Same file, no new one.* A version of the app from before this can't decode a file with appended lines and starts with empty stacks. With the lines in a second file it would run steps older than the page. After a close or in the background the file is plain format 1, which every version reads.

**Why.** Value checks rather than stamp bookkeeping: an expected stamp breaks as soon as undoing a later edit re-stamps the register. The per-group checks use the same registers sync merges by, so "changed elsewhere" means the same thing in both places. Only erased elements ask who wrote a value: sync's copy may be another of our own, and the replica id in the stamp answers that with nothing stored in the entries. One apply path keeps undo stamped, captured and synced like any edit. A separate file means damage to it can never reach `notebook.json`.

**Costs.**
- On an element that is on the page, a remote write of exactly our value reads as ours: undoing our edit overwrites it.
- `.sync/launches.json` keeps one stamp per launch for the last 512: its replica id and the newest stamp it can have written here (a copied library must not take the original's later edits for its own). For stamps from before the list, sync's copy of an erased element is taken whole.
- A page inserted remotely just before a moved page blocks undoing the move.
- Without page history for the page (`!writer.canPin`), skipped ink can't be kept; the safe parts still apply. `UndoResult` doesn't say so yet, so the App's notice can promise Page History when it is off.
- Undoing a page add or restore hashes the page (about 30 ms cold on 5,000 strokes).
- An older build can overwrite `undo.json` (only undo is lost). Saves made before the file has loaded don't write it; the next save after it lands does.

**Verified by.**
- `Sync/UndoTests`: every kind of entry survives `undo.json` and a relaunch with stable bytes, and undoes and redoes back to the exact states; the first undo after relaunch leaves a baseline version of the page as it was; 201 edits keep 200, an entry over the budget is undoable but not written; garbage, truncated, format 99 and another notebook's file start empty and are replaced; an edit before the file loads goes on top and drops stored redo; `versions.json` format 1/2 rule. Two devices (one an hour ahead): a remote recolour kept while a move is undone, with the undo's stamp newer than the ahead device's; a remote erase of a moved stroke skipped and kept as an `undoSkipped` version (format 2); an undone erase coming back where the other device moved it; a stroke moved elsewhere not removed (`skipped == 1`); a remotely trashed page never brought back; a page drawn on elsewhere not removed; a remote title kept; a page inserted before a moved page blocking the move. A pixel erase undone and redone whole, and skipped whole when a piece was erased or moved elsewhere; a restore still undone part by part; a page deleted again, or restored, on another device left alone by undo; trash stamps stored in `undo.json`, old entries without them still read, and this device's own deletes and restores keeping older entries working. Undoing a restore that brought back a page trashed here or elsewhere trashes it again with its ink, tags, links and paper, here and on the other device (the sync tracker keeps a page's info as it was when the same step trashed it, and stamps the link, tag and paper changes made in that step).
- `SyncTests.replicasConvergeUnderRandomEditsAndDelivery` (merges no longer clear undo) gains (j) an undo or redo changes only ids this replica edited and never trashes a page holding others' ids; (k) when no merge touched an entry's pages and they are as the edit left them, undo and redo give back the exact pages, across relaunches that saved; (l) every skip is kept as an `undoSkipped` version that reads back whole and holds exactly what the undo left out. A `contest` op edits another replica's newest undo entry (its ink, or its page's trash state) so skips happen in every run, and the test fails if no exact undo, skip or kept version was checked. Each check was shown to fail with a matching bug put in on purpose.
- `Sync/UndoTwoDevicesTests` and `Sync/UndoAfterRestoreTests`: undo past a version restore, alone and beside another device, by hand and at random against a plain model.
- `TrackerTests.failedBatchStampsNothing`: a redo that hits a corrupt page mid-batch changes nothing and stays on the stack.

## ADR-018: Deleted notebooks: no archive of remote purges; Recently Deleted empties after 30 days

**Status:** decided. Amended (Dec 2026): the owner chose a 30-day purge for Recently Deleted (UI V3.5 owner decision 7, `docs/UI/implementation-plan.md`); the archive question stays as below.

**Problem.** Two asks around deleted notebooks: restore a deleted notebook "from history", keep an archive of notebooks other devices deleted forever, and empty Recently Deleted on its own after 30 days.

**Decision.**
- **"From history" needs nothing new.** A notebook in Recently Deleted keeps its whole package, `history/` included, and Recently Deleted syncs. After Restore, page history browses and restores any version as before.
- **No archive of other devices' purges.** "Delete forever" means gone everywhere (ADR-015); a hidden local archive would break that promise and keep data the user asked to remove. ADR-016's recovered copy already keeps work the purger never saw.
- **Recently Deleted empties after 30 days** (amended). The library purges notebooks deleted more than 30 days ago at launch (`Trash.swift`, called from `SharedLibrary`); each card shows the days left. Earlier text said it never auto-empties; that was before the owner decided.

**Costs.** Recently Deleted can grow without limit until the user empties it.

**Verified by.** `HistoryTests.aNotebookRestoredFromRecentlyDeletedKeepsItsPageHistory`: trash, relaunch, restore, relaunch; the page's versions are listed and restorable. (A MarginCore test, not the App test the design named: the App adds nothing to this path and UI tests were out of scope for this batch.)

## ADR-019: Links move with the lasso, are in page history, and are copied by duplicate

**Status:** accepted (M6). Details: `organisation.md`, `history.md`.

**Problem.** Links are page metadata (ADR-010). They stayed put when the ink they pointed from was moved, page history didn't restore them, and duplicated pages lost them.

**Decision.** No format change.
- **Lasso move and resize carry links.** `PageEditing.links(_:inside:applying:)` moves a link whose anchor's centre is inside the selection bounds padded 5 pt (a link made from a selection is exactly its bounds padded 5 pt), with the same transform (translate for a move; scale about the bounds origin for a resize, `PageEditing.scaling`). The link keeps its id, so sync sends it as a changed link value. `NotebookDocument.apply(_:to:links:)` makes the elements and links one undo step (`.batch([.elements, .pageLinks])`, links only if changed). Erase, cut, paste and reflow leave links alone.
- **Page history records links.** `VersionCapture` and `VersionRecord` gain `links: [PageLink]?`; every new capture records the page's links (the `beforeRestore` pin and `undoSkipped` versions too). `VersionContent.links` returns them. `restore` sets them when the version has them and they differ, in the same undo step. nil (a record from an older build) leaves the page's links alone. `versions.json` stays format 1: the key is additive and older builds ignore it.
- **Copies.** `duplicatePage` copies tags and links with new link ids (targets unchanged). `restoreAsCopy` copies the version's links (the original's for an older version) with new ids, and the original's tags.

**Costs.**
- A link whose anchor's centre is just outside the padded bounds stays behind. Links follow no other edit.
- About 150 bytes per link per version record.

**Verified by.**
- `OrganisationTests`: links inside a selection move and scale, links outside and an empty selection don't; a lasso move carries the link in one undo step and the moved link syncs to a second device; unchanged links make an element-only step.
- `HistoryTests`: restore brings back a version's links in one undo step, the `beforeRestore` pin holds the links it replaced, restore-as-copy copies the version's links with new ids; a record without links (as an older build wrote it) leaves the page's links alone and stays format 1.
- `SyncTests.duplicatedPageCopiesTagsAndLinksAndTheySync`; the convergence run restores versions with their links.

## ADR-020: Handwriting reflow moves whole words, using the OCR word boxes, on device

**Status:** accepted (M7). Details: `study-ai.md` ("Handwriting reflow").

**Problem.** Handwriting written across a wide page doesn't fit a narrow column (a side note, a split view, a printout), and rewriting it by hand is slow. Reflow re-wraps handwritten words like text.

**Decision.** A pure function, `HandwritingReflow.reflow(_:words:width:) -> [CanvasElement]?`, in `MarginCore/Sources/MarginCore/Ink/`.
- It only **moves** elements (never scales or reshapes ink), keeps ids and order, and returns them ready for `.update`, so Apply is one undo step and syncs as ordinary moves.
- Words come from the handwriting OCR the search index already keeps (`SearchIndex.words`), so nothing new is recognised or stored.
- Strokes join words by overlap; small marks outside a word (i-dots, crossbars, accents, commas) join the nearest word; anything else (doodles, arrows, text boxes, images) flows as a block. Lines, paragraphs (big gaps or indents), word gap and line pitch are read from the input. A greedy fill lays the units out from the selection's top-left. Line boxes from Vision are split into words at gaps in the ink. All thresholds are named constants at the top of the file (like `ShapeRecognizer`).
- **App.** "Reflow…" in the lasso menu when the selection has ink: save, bring OCR current for the page (`SearchController.currentIndex`, which skips unchanged pages), read the page's handwriting words, then preview the result in blue with a column-width slider (widest word … the page's right edge less 24 pt). Apply commits it; no words gives "No handwriting recognised here."

**Why.** Moving whole words keeps the user's own writing exactly as written, needs no ink synthesis, and is cheap enough to run on every slider change. Reusing the index's OCR keeps reflow on device and costs nothing extra once the page is indexed.

**Costs.**
- Narrowing can run over ink below the selection; the preview shows it and undo takes it back.
- A stroke spanning two words stays with one of them; links don't move.
- Quality depends on Vision's word boxes on real Pencil writing: a manual device check (the tests use synthetic words).
- The first Reflow on a just-written page waits for OCR (and for any other pages the index still has to catch up on).

**Verified by.** `ReflowTests` (synthetic words of two strokes each): three lines at half width become six in reading order, with ids kept, each word moved rigidly, no overlaps and every word inside the column; the original width keeps the layout exactly, and a very wide column joins lines; an i-dot outside its word's box moves with it and a doodle flows as one block in its reading position; a paragraph gap of three pitches is kept and an indented line starts a paragraph; no, empty, non-finite or far-away boxes, a bad width, an empty selection and a text-only selection give nil; line boxes from Vision are split into words.

## ADR-021: Layered PDF: CoreGraphics writes the pages without ink, then an incremental update adds the ink as an optional layer

**Status:** Removed (21 Dec 2026, `cf7bc83`): the layered export is gone and PDF export is flat only. The rest of this record is history, as are the "layered" mentions in later records.

**Problem.** Users want a PDF where their handwriting can be hidden (to print a clean worksheet, or to check the original). PDF has "optional content groups" (layers) for this, but CoreGraphics can't write them: it has no API for marked content or `/OCProperties`.

**Decision.** `exportPDF(_:pages:layered:to:progress:onUnreadablePage:)`, off by default.
- **Pass 1** is the normal export with `PageRenderer.draw(…, drawInk: false)`: paper, PDF background, text and images.
- **Pass 2** (`Export/PDFLayers.swift`) appends a standard incremental update (PDF 1.7 §7.5.6) to the same temp file. The bytes CoreGraphics wrote are never changed. It adds:
  - one optional content group `<< /Type /OCG /Name (Ink) >>`, and two tiny shared streams `q` and `Q`;
  - for each page with ink, one compressed stream `/OC /MgInk BDC q 1 0 0 -1 x y cm … Q EMC`, with each stroke as `/MgAk gs r g b rg <path> f` (the outline from `StrokeGeometry.path`; quadratic pieces raised to cubic);
  - a new resources object per inked page: the old one plus `/Properties << /MgInk ocg >>` and `/ExtGState` entries for alpha, each with its blend mode (`/BM /Multiply` or `/BM /Normal`, because a `gs` only changes the keys it names) (all names start with `Mg`);
  - the page object again under its own number, with `/Contents [q, original…, Q, ink]`;
  - the catalog again with `/OCProperties` (the group is on by default) and `/Version /1.5`;
  - a new xref section and a trailer with `/Prev`.
- Colour, alpha and multiply come from `InkStyle(_:)`, which `PageRenderer.draw` uses too.
- Pass 2 re-reads one page file at a time and appends through a `FileHandle`, so memory stays flat. It all happens inside the temp file, so a failure or cancel leaves nothing at the destination.
- **It checks what it relies on**, and anything else throws `ExportError.layeredPDFUnsupported` (the App then offers the flattened PDF): a classic `xref` table (not a cross-reference stream); the catalog, page tree and pages as plain objects found at their xref offsets as `n 0 obj` (not in object streams); one page object per exported page; no `/Resources` inherited from the page tree.
- **App.** "Ink as a separate layer" toggle under the PDF format. If the layered export is unsupported: "Ink couldn't be put in a separate layer for this notebook. You can export a flattened PDF instead." with an "Export Flattened PDF" button.

**Why not other ways.** PDFKit can't write layers either. Writing the whole PDF ourselves would mean re-implementing fonts, images and the embedded original pages. An incremental update is a small, standard addition (about 370 lines with the parser) on top of what CoreGraphics already does well.

**Measured** (debug, `ExportTests.benchmarkExport500PageAnnotatedPDF`, 500 PDF pages × 20 strokes, M-series Mac): layered export 4.3 s in total (flattened 1.9 s), target 30 s. The file is 10.3 MB, smaller than the flattened 12.9 MB, because the ink streams are compressed.

**Costs.**
- In a layered PDF, ink is drawn above text boxes and images on its page (the flattened PDF keeps the editor's order).
- Ink is DeviceRGB rather than sRGB: a very small colour shift.
- Progress covers pass 1 only; pass 2 is short (about 2.4 s for 500 pages in debug).
- It depends on how CoreGraphics writes PDFs today. A future change there gives the typed fallback, not a broken file.
- Whether real viewers show the layer switch is a manual check (Acrobat, PDF Expert). Preview is not promised.

**Verified by.** `ExportTests.layeredPDFPutsInkInAnOptionalLayer`: the bytes up to the first `%%EOF` are a complete PDF with no ink; CoreGraphics opens the layered file with the same pages and boxes; the catalog has one group named Ink and `/D /ON` holds it; on inked pages `Contents` is an array whose last stream starts `/OC /MgInk BDC` and ends `EMC`; a content scan finds exactly one fill per drawable stroke inside that marked content and the same fills outside it as pass 1 wrote; `Properties /MgInk` is named Ink; every new xref entry points at `<n> 0 obj` and `/Prev` is the old `startxref`; a 200 px render matches the flattened export; an unreadable page is reported once and gets no ink. `layeredPDFRefusesStructuresItDoesNotKnow`: after the update, a PDF CoreGraphics wrote (and a hand-made one) still starts with its exact original bytes; a cross-reference stream, inherited resources, an object not at its xref offset, a wrong page count and a file with no trailer all throw `layeredPDFUnsupported`.

## ADR-022: The pixel eraser cuts the drawn (smoothed) curve

**Status:** accepted (milestone M1 fix). Details: `ink-engine.md` ("Erasing").

**Problem.** Ink is drawn along a smoothed curve through segment midpoints, but the pixel eraser tested the raw points. On sparse input (mouse, fast flicks) the drawn curve cuts corners far from the raw points, so erasing visible ink at a rounded corner did nothing, and erasing an empty spot at the raw corner cut the stroke.

**Decision.**
- `StrokeGeometry.smoothedPoints(_:)` gives the same curve as `smoothedSamples` (same dropped points, same midpoint curves and steps, same 0.01 pt dedupe), as full `StrokePoint`s: pressure, tilt and time are carried along the curve. `smoothedSamples` is unchanged, so drawing is byte-for-byte the same.
- The pixel eraser (`EraserSession`) tests and cuts strokes with 3 or more points along `smoothedPoints`; the surviving pieces store points on that curve. 2-point strokes (a straight line) are unchanged. Long segments are still split before the test and filler points are kept only at cuts; a stroke the eraser misses comes back unchanged (same id).
- Coverage uses the stroke's pen style for the ink radius (it used the fountain pen for every style).

**Costs.**
- A piece of a sparse stroke stores more points than the raw input (at most 16 per raw point; about one per raw point on dense input). Drawing a piece smooths it again, which rounds it by well under a point.

**Verified by.** `InkTests`: a sparse V erased at the bottom of its drawn U splits in two and erasing at the raw vertex does nothing (was a known issue); every piece point lies within 0.01 pt of the drawn curve; the pen style's radius is used; a dense stroke's pieces hold at most 2 × raw + 2 points; the earlier cut-position and 2-point-piece checks still hold.

## ADR-023: Export what you can; bundle import off the main actor with progress

**Status:** accepted (milestone M8). Details: `format.md` (`unreadable`, `unreadablePages`, PDF export).

**Problem.** One damaged page file failed a whole PDF or bundle export, so a user couldn't get the other 499 pages out. Bundle import read every page on the main actor (a big bundle froze the app), had no progress or cancel, and on failure called `purgeNotebook`, which sent a purge record for a notebook no other device had ever seen.

**Decision.**
- **Export what you can, when asked.** `exportPDF` and `exportBundle` take `onUnreadablePage: (@Sendable (Int) -> Void)?` (last, so a trailing closure still means `progress`). nil keeps today's strict behaviour. When set, a page that fails to decode (`StorageError.corruptPage`) is reported by its page number in the whole notebook (also for a PDF range) and skipped; disk-full, permission, cancellation and sidecar errors still fail.
  - PDF: the page is still written, with its paper and PDF background.
  - Bundle: the page JSON has `"elements": []` and `"unreadable": true`; the manifest lists `"unreadablePages": [4, 9]`. Both keys are optional and left out when unused, so `formatVersion` stays 1 and the golden fixture is unchanged. Import makes such a page blank and reports it.
- **Import in two steps** (`importBundle(at:folderID:progress:) async throws -> ImportResult`):
  1. **Off the main actor** (`ExportFormat.prepareImport`, a nonisolated `async` function): check the manifest; stream and re-hash assets into `Notebooks/.import-<id>/assets` (`Layout.storeAsset(fileAt:)`, 1 MiB pieces); decode pages one at a time with progress and a cancel check per page; build new page and link ids (same-notebook links are remapped once every old id is known); parse recordings and cards. Tags stay names.
  2. **On the main actor**, like `duplicateNotebook`: match or create tags; `sync.didCreate`; persist; write `notebook.json` into staging; open a document there and append pages in steps of 50 with a `Task.yield()` between them; `await saveInBackground()`; mark recordings and cards pending, then write their sidecars into staging; move staging into place with one rename; `didSave`. Its keys are pending from `sync.didCreate` on, but the notebook isn't in place until the rename, and this step's yields and background save let a send run in between. So while the id is in `LibraryStore.importing` (memory only), `outgoingRecords` leaves its keys pending instead of reading the notebook as gone and clearing them.
  3. **Any failure:** remove staging, clear the zone's pending keys, persist. No purge record, because no device ever saw the notebook. `load()` sweeps leftover `.import-` folders (like `.incoming-` and `.duplicate-`).
- **App.** Library import shows "Importing n of N pages…" with Cancel and takes several bundles in a row; an import with blank pages ends with "Title: Pages 4 and 9 couldn't be read and are blank." Export passes `onUnreadablePage` and shows the same sentence next to the finished file.

**Why.**
- A damaged page is rare, but losing a whole export to it is the worst outcome: everything else is still good. Making it opt-in keeps every existing caller and test strict.
- Staging plus one rename is the pattern sync materialization and duplicate already use; it makes "nothing left behind" a single `removeItem`.
- Stamping must stay on the main actor (it writes the document and the tracker), so it is cut into steps rather than moved.

**Measured** (debug, `ExportTests.benchmarkExport500PageAnnotatedPDF`, 500 pages × 20 strokes × 30 samples, M-series Mac):
- Whole import: 0.87 s.
- Main-actor stamping: 100 ms for all 500 pages in one step (right at the 100 ms limit, and denser pages cost more), so it is cut into steps of 50 pages: worst step 13 ms.

**Costs.**
- Decoded pages are held in memory until they are appended (as before).
- Batch 5b: Cancel is checked after reading, between stamping batches, and immediately before the final rename. Cancellation before that commit point removes staging and pending notebook records, including after the background save.
- Tags created in step 2 stay if a later part of step 2 fails (as before).
- A `load()` during an import would sweep its staging folder and the import would fail cleanly. The App loads once at launch.

**Verified by.** `ExportTests`: a damaged page 4 fails both exports without the callback (nothing left at the destination); with it, the PDF has all 5 pages, a range reports page 4 by its notebook number, the bundle marks page 4 and lists it in the manifest, import reports `[4]` and leaves it blank, and a missing destination folder still fails. Import progress comes off the main actor; cancelling after page 3 stops there; a failure just before the rename (a test seam) leaves no package, no staging, no pending keys and no purge record, also after a relaunch. `load()` removes a leftover `.import-` folder. The golden, round-trip, audio and card import tests run unchanged on the async API.

## ADR-024: Tombstone GC after 90 days, through the writer; a stale device refetches and prunes before it sends

**Status:** accepted (milestone M4). Details: `sync.md` "Tombstone GC". Code: `MarginCore/Sources/MarginCore/Sync/TombstoneGC.swift`, `SyncTracker.noteCompleteFetch`/`isStale`, `SyncCoordinator.fetchDone`.

**Problem.** Every delete left a tombstone forever: removed strokes in page files and ink-chunk records, trashed pages, deleted folders, tags and smart folders, and purge records. Page trash never emptied. Dropping a tombstone is only safe once every device has seen it, and a device that slept through the drop must not send the deleted thing back.

**Decision.**
- **Horizon: 90 days** (`SyncGC.horizon`), by this device's wall clock against the stamp's millis. A tombstone is collectable when its delete and every other stamp on it are older than the horizon, and its record is not pending or in flight here.
  - Library items (deleted folders, tags, smart folders) go from `library.json` and `librarySync`.
  - Purge tombstones go from `purged.json`, with their `purge` record.
  - A trashed page that is not live, with every element old, goes whole: the notebook drops it and the writer deletes its file and history folder. This is the page purge: page trash empties itself after 90 days.
  - An ink chunk whose elements are all removed and old goes whole. A chunk with any live element keeps all its tombstones.
  - Every dropped record gets a server delete (`SyncTracker.markDeletes`).
- **Through the writer.** Element and page values leave the page file only through `NotebookDocument.save` → `NotebookWriter.write`, which packs what any history version still needs (ADR-009). The version that held an erased stroke still restores it.
- **When.** After a complete fetch (`CloudEvent.didFetch` with nothing held), at most once a day (`cloud/gc-at`). Not while stale and not while `purged.json` can't be read.
- **Stale devices.** `SyncTracker` records each complete fetch (`.sync/fetched.json`): its wall time and a synced point, the HLC stamp at a fetch with nothing outstanding (an older synced point is kept otherwise). A device whose last complete fetch is older than the horizon is stale; one that never fetched is not.
  - A stale device forgets its engine state and fetches everything again, sending nothing meanwhile (`nextBatch` and `nextDeletes` return nothing). A running engine that turns stale at a fetch restarts this way.
  - Then `pruneAfterFullRefetch(serverKeys:)` drops what the server no longer has: a record with nothing left to send here (the server had our last word on it, so it was collected), or one whose liveness was written before the synced point. Work written after it is kept, so the device never loses unsent work; newer ink on a collected page revives it, as LWW would.
  - A notebook the server lost entirely (its purge collected too) goes through the purge keep test against the synced point and keeps unseen work in a recovered copy.
- **Fetched deletions stay ignored.** A device that fetched in time holds the tombstone and collects it itself.

**Why.**
- 90 days covers ordinary time offline (a holiday, a device in a drawer for a term), so almost no device ever needs the full refetch, while tombstones still go within a season.
- Per-record "nothing to send here" is exact where the synced point lags (a busy device rarely fetches with an empty outbox); the synced point covers records that do have unsent changes.
- A whole-chunk rule keeps a stale device's world simple: it only ever meets whole missing chunks.

**Costs.**
- GC reads every page file of every notebook, daily (`ponytail:` in the code).
- Partly dead chunks keep their tombstones (at most ~256 KiB a chunk).
- A device that revives a collected page with newer ink brings that page back (LWW). A device asleep past the horizon pays a full refetch.
- A collected trashed page loses its page history.
- Assumes CKSyncEngine sends `.didFetchChanges` only after a fetch got to the end; to check on a device.

**Also: the engine restarts once a full inbox drains.** Events carry the engine that sent them (`handle(_:from:)`), and the late events of a replaced engine are ignored. When a fetch was held only because the inbox was full, the first `didFetch` with the inbox at most half full restarts the engine from the saved state, which fetches the record that didn't fit again, in the same session.

**Amended after review (sync-batch6).** The first version let collected things come back (11 of 12 convergence seeds failed) and trusted fetches it shouldn't have. Now:
- **A tombstone ages from when this device found it dead** (`.sync/dead-since.json`), as well as from its stamps. A late upload, or a clock running behind, can't make a tombstone look old on arrival.
- **Rule (a): nothing deleted past the horizon comes back under its own id.** Undo, redo, page trash and version restore skip such deletes, with a 14-day margin for clock skew (`SyncGC.skewMarginMillis`). Check 1: a page trashed past the horizon that is live here only through unsent content, and whose last fetched server copy was dead (`.sync/server-dead.json`), moves its work to a copy and is collected. Only the server's last word counts: a local guess also fired on pages another device had revived and sent.
- **Rule (b): the stale prune keeps unsent work under new ids** unless it was created after the synced point. `GCReport.copied` lists them.
- **Staleness starts at the first fetch that delivers anything**, so a device whose fetches never complete still goes stale.
- **A collected ink chunk is closed** (`closeChunks`): new ink goes to a new chunk.
- **Prune only after a full refetch with no error.** `CloudEvent.zoneFetchFailed` marks the fetch incomplete: no prune, not fresh, no GC. A server with no notebook when one was sent, or empty when a library item was sent, lost its data: nothing is dropped, everything is sent again.
- **Only the current engine gets work.** `nextBatch`/`nextDeletes` take the asking engine and give a replaced one nothing.
- **Twin aliases persist** (`.sync/twins.json`, merged id → survivor), so a late reference to a twin GC collected is still re-pointed.
- **A device's own same-named items are not twins.** Two same-named folders (same parent) one device made, or a deleted tag and a later live one of the same name, carry the same migration stamps as twins from two devices. Once per library, before any library record is sent or merged, `separateLocalNameTwins` stamps all but one live item per name afresh (flag `localTwinsSeparated` in library.json; library records are held until it succeeds); the one kept still merges with another device's twin. Found in review: otherwise two "Notes" folders on one iPad merged, moving one's notebooks and losing its colour. Gating on the fetch mark was not enough: the first device on an empty server completes an empty fetch before it sends. *(History: `separateLocalNameTwins` and its flag are gone with the migration. See `sync.md` "Older formats".)*
- Known limits are listed in `sync.md` (Known limits).

**Verified by.** `Sync/GCTests` (old dead chunks, pages and tags collected through the writer, history keeps the erased stroke, a partly dead chunk kept, a collected chunk never reused, outstanding records kept, purges collected with their record, aging from dead-since, rule (a) for undo and restore, check 1 both ways, a stale device keeping unsent work under new ids, an empty server dropping nothing). `LibraryTwinTests` (a late reference to a collected twin). The convergence test's `horizon` op, broken-off stale refetches and final GC, with check (j): nothing collected or renamed is live again under its id (0 revived on the 12 default op sequences, 4 runs; not yet on every sequence, see the check 1 limit in `sync.md`). `MarginCloudTests`: a stale device refetches and prunes before sending, and GC deletes reach the server; a refetch broken off by a zone error prunes nothing; a deleted or emptied zone keeps everything; a replaced engine gets no batches or deletes; a drained inbox restarts the engine from its saved state and ignores the old one.

## ADR-025: Exported PDFs keep page links and an outline, written by CoreGraphics

**Status:** accepted (milestone M8). Details: `format.md` ("PDF export", "Links and outline").

**Problem.** An exported PDF lost the notebook's navigation: links between pages did nothing and bookmarks were gone, so a long exported notebook was hard to move around in.

**Decision.** `PDFNavigation` works everything out from page metadata (no page file is read) before pass 1; `exportPDF` adds it with CoreGraphics' own PDF calls, for the flattened and the layered PDF alike.
- **Links:** a link to a page in the exported range becomes a link annotation on its anchor (`setDestination(_:for:)`) that jumps to a named destination (`addDestination(_:at:)`, named `mg-<source page>-<k>`) at the target rect's top-left corner, or the top of the page. Both are added after the page's drawing state is restored, in the page's default y-up space, so the CTM can't move them. Links out of the range, to a whole notebook or to another notebook are left out.
- **Outline:** bookmarks in page order ("" = "Page N", the notebook's number) merged by page with the outline of every imported PDF behind the exported pages (`PDFOutline`, read once per PDF after the pages are written). PDF entries whose page isn't exported are dropped and their children promoted. Set with `CGPDFContextSetOutline` (destination = 1-based output page number) just before `closePDF`.
- **Layered:** nothing extra. The incremental update (ADR-021) rewrites the catalog and inked pages with every key it doesn't change, so `/Outlines`, the destinations and `/Annots` carry over; the page objects keep their numbers, so destinations still point at them.

**Why.** CoreGraphics already writes correct annotations, name trees and outline objects; hand-writing them would mean a second PDF writer. Including the imported PDF's own outline keeps a textbook's chapters navigable after annotating it, which is what the editor's Outline tab shows too.

**Costs.**
- Links to other notebooks and to pages outside a range are lost in the PDF (the bundle keeps them). There are no web links: the model has none.
- The outline is one flat list of bookmarks next to the PDF's tree; there is no "Bookmarks" group. Destinations are whole pages, not spots.
- Opening each imported PDF once more to read its outline (memory-mapped; an unreadable or missing file gives no entries).

**Verified by.** `ExportTests.pdfLinksJumpToExportedPagesAndBookmarksMakeTheOutline` (flattened and layered): of three links on page 1, only the one to exported page 3 is a `/Link` annotation, at the flipped rect, and its destination resolves (through `/Dests` or the `/Names` tree) to page 3 (and its `/XYZ` top, when written, to the target spot); the catalog's `/Outlines /First /Title` is "Chapter 2" and `PDFOutline` reads "Chapter 2", "Page 3" with the right pages, without the unexported page 4's bookmark; the layered file still has its ink layer. `pdfExportKeepsTheImportedPDFsOutlineForExportedPages`: exporting pages 2–4 of an imported PDF gives "Mine" (bookmark), "Part" > "Section" (the PDF's outline; "Intro" is dropped) and "Page 4". `pdfNavigationSkipsUnclickableAnchorsAndKeepsTargetsOnThePage` covers the flip, empty and non-finite anchors and clamped targets.

## ADR-028: Rotate page turns the content on a 1/1024 pt grid, and a PDF page through `PDFPageRef.rotation` (notebook format 5); zoom goes to 800 %

**Status:** accepted (milestone M2, branch `zoom-rotate`). Not compiled or run yet: CI was blocked by billing when this was written.

**Problem.** Milestone M2 lists "rotate pages" and "zoom to 800 % without blur". A scanned PDF page often arrives sideways, and a page of notes is sometimes written in landscape. The editor's zoom stopped at 400 %, and its tile layers' detail levels were set in a way the QuartzCore header doesn't describe (1 level with a bias of 5).

**Decision: rotate.**
- `NotebookDocument.rotatePages(_:clockwise:)` turns one or more live pages a quarter turn as **one undo step** (the More menu's Rotate Page for the current page; the page sidebar's Select mode, next to Template, and each thumbnail's menu). Undo restores every page exactly (the undo entry holds the old values). `rotatePages(_:quarterTurns:)` takes any number of quarter turns (a half turn is one step and one stamp).
- **Plain pages need no new field.** Width and height swap; each stroke point `(x, y)` goes to `(h − y, x)` (clockwise); link anchors turn as rects; links from other pages of the notebook that point at a spot on a turned page follow that spot. Text boxes and images have no rotation in the format, so they keep their size and stay upright, and their centre turns with the page. The paper template is drawn upright on the new shape (lines stay horizontal). `azimuth` is kept as recorded (nothing draws with it).
- **Exact round trips.** In Float32, `h − y` rounds a little differently each time, so a page turned four times would not come back to the same bytes. Every coordinate a turn writes is snapped to 1/1024 pt (box sizes to 1/512 pt, so a box's centre is on the grid too), and the page size is snapped the same way inside the arithmetic (the stored size is not changed). On that grid every turn is exact: four turns, or a turn and its opposite, give back identical content. Only a page's first turn moves a coordinate, by at most 1/1024 pt; at 800 % on a 3x screen that is under 1/40 of a pixel. `PageRotation` in `Ink/` holds the math.
- **PDF pages need a field.** The PDF is never modified, so the turn must be stored: `PDFPageRef.rotation`, 0...3 clockwise quarter turns on top of the PDF page's own `/Rotate`. `PDFSupport.draw(_:rotation:in:)` concatenates `PageRotation.transform` and draws as before, so tiles, previews, thumbnails, OCR of the PDF and the PDF export all show the turn. The ink on the page turns as on a plain page.
- **Format.** An older build would ignore `rotation` and draw the PDF upright on a page whose width and height swapped, so this follows ADR-005 and ADR-012:
  - `Notebook.currentFormatVersion` 5. `rotation` is written only when not 0, so every other page encodes byte-for-byte as before; as with format 4, every notebook this build saves is format 5, and an older build refuses it instead of misdrawing it.
  - `SyncRecord.currentSchema` 4, used only by the records of a page whose PDF is turned: its Page record **and every ink chunk of it** (`RecordMapper` passes a minimum schema). An older peer holds them all as a newer schema; with only the Page record held, it applied the chunks and drew turned ink over the PDF it still showed upright, and its edits synced back. When the turn goes from or back to 0, the tracker sends every chunk of the page again (tombstone-only chunks and ink the turn left in place too), so turned back upright the page and all its ink go out at the old schemas again and the older peer reads them. *(History: every record is now written at schema 6, so turned pages have no schema of their own. See `sync.md` "Older formats".)*
  - Export bundle `formatVersion` 2 (`pdf.rotation`), written only into a bundle and page files that have a turned PDF page; every other bundle is still 1 and readable by older builds and scripts. `docs/format.md` has the drawing rule.
  - `undo.json` gains an entry for a page's shape (size and PDF turn). An older build can't decode such a file and starts with empty stacks (it can't open format 5 anyway).
  - Page History records gain an optional `shape` (size and PDF turn, `docs/history.md`); additive, so `versions.json` keeps its format.
- **Sync.** The turn is part of the page's **size register** (`sizeS`): the register's value is the size and the turn together, so they never come from different writes, and a half turn (same size) still syncs. The zero-stamp "fixed" register for the PDF's asset and page index leaves the turn out. Element geometry syncs as usual. One rotation is one action, so all its registers carry one stamp: when two devices turn the same page at once, one turn wins whole (size, PDF turn and the ink it turned).
- **Search.** The PDF hash and the launch checkpoint include the turn when it is set (unturned pages keep their old hash and are not read again). Handwriting and typed hashes change because the points, frames and size changed. So the indexer reads the page again, and OCR boxes and highlights follow the turned page.

**Decision: 800 %.**
- One `EditorZoom` for every control: the status bar, the More menu (new Zoom levels 100/200/400/800 %, and Zoom in/out in narrow windows), pinch, the iPad keyboard and the Mac View menu. Range 50–800 %. Steps grow with the zoom (25 % to 200 %, 50 % to 400 %, then 100 %): fit width to 800 % is 12 steps, and 100 % ↔ 125 % is still one.
- Both tile layers (PDF and ink) get `levelsOfDetail` 8 with `levelsOfDetailBias` 7: tiles at 1x up to 128x the layer's own scale. The layer's transform holds fit width × zoom, which at 800 % is about 18× on a 13-inch iPad and 34× on a full-width 5K Mac window, so tiles are drawn at the next level up, not upscaled. Under the header's reading the old pair (1, 5) had only one level; the new pair is valid whichever way the two numbers are read.
- Memory stays bounded by the screen, not the zoom: tiles are 512 px and only visible ones are drawn (CATiledLayer), the PDF tile cache keeps its 24 MiB per page and is emptied on a memory warning, and `PDFPageRenderer` still refuses tiles over 8192 px. Overlays drawn in one piece stay small too: the reflow preview's canvas covers only the selection and its preview plus 8 pt, cut to the page, not the whole page (about 16k x 22k px at 800 %).

**Decision: ink a turn would hide.** Element registers carry nothing about turns, so three paths could leave ink in the old orientation, beyond the edge of a page whose width and height swapped (invisible, not lassoable, clipped in export):
- *A Page History restore of a version from before a turn.* Fixed: each version records the page's size and PDF turn (`shape`; a merge's `beforeSync` capture records the shape from before the merge, since Page records apply before ink). On restore (and restore as copy), a PDF page keeps its turn and the version's ink and link anchors are turned to it (exact on the grid); a plain page takes the version's size back with it, because a plain page has no orientation apart from its ink and the direction of its turns isn't recorded (a quarter turn either way gives the same size). A version without `shape` (recorded before it was) is "unknown" and is used as it is.
- *Ink another device writes or moves at the same moment as a turn*, and *an undo that puts ink back over a remote turn* (an erase undone after another device turned the page). Rule: **keep it, show it, never move or drop it on its own.** Every device holds the same ink (nothing about the merge changes), so `PageRotation.offPageElements` (elements whose bounds miss the page box entirely) lists the same elements on every device. The editor shows "Some ink is outside this page" with **Bring It Back**, which offers the turns that put all of it on the page (`fittingTurns`, clockwise first) and turns it as if it was written before the page turned that way (`NotebookDocument.bringInkOntoPage`): one undo step and an ordinary edit, so it syncs and converges like any other. Ink that only sticks out over an edge is still visible and lassoable, so it isn't flagged.
- *Why not turn incoming ink by stamp order:* a hybrid clock can't tell ink written without seeing the turn from ink written after it (a device whose clock is ahead writes with a higher stamp either way), so the rule would turn some of one device's strokes and not others. Recording on each element the turn it was written in would fix that, but older peers would drop the field and send elements without it, so every device would need a schema bump for all ink of every turned page; not worth it for a moment-of-conflict case that the banner resolves in one tap.
- *Undo of edits in place and of adds* already skips over a remote turn: the turn changed the value the entry expects (ADR-017), and the skipped part is kept as a version.

**Why not a page-level rotation field for every page.** Turning only at draw time would keep the content untouched (exact by construction), but every input, hit test, overlay (selection, text editor, links, search highlights, spelling), audio seek, export and OCR would need the transform, and new ink written on a turned page would be stored sideways, which hurts OCR. Turning the content keeps all of that unchanged, and needs a field only where the content can't be turned: the PDF.

**Costs and limits.**
- Older builds can't open any notebook this build saves (format 5), as with formats 3 and 4.
- The first turn of a page snaps its coordinates (at most 1/1024 pt).
- Text boxes and images stay upright, so a wide text box near an edge can stick out of the turned page. A per-element rotation would be another format change.
- Ink another device adds or moves at the same moment as a turn, or an undo meeting a remote turn, lands in the old orientation; when it is wholly off the page the editor offers to bring it back (above), when it is partly on the page it stays where it is. Links in *other notebooks* that point at a spot on a turned page keep the old spot (the page still opens).
- Restoring a version from before a turn onto a plain page brings the old page size back with it, and links from other pages that point at a spot on it keep the current spot. Versions recorded before `shape` existed are put back as they are (the off-page banner catches what that hides).
- Flashcards keep the rect of their source on the page (`CardSource.rect`); it does not turn with the page (cards live in the study sidecar, outside the page's undo step), so a card's "show on page" points at the old spot.
- An older peer holding the schema-4 records of a turned PDF page keeps its last version of them and may still edit that ink in the old orientation; those edits sync back (and are caught by the off-page banner when they land beyond the edge).
- A turn of a page with heavy ink stores the old and new values in the undo entry (about twice the page in `undo.json`, which is capped at 8 MB; older entries drop first).

**Verified by** (not run yet). `RotateZoomTests`: `fourQuarterTurnsGiveBackIdenticalContent` (strokes, text, image, both kinds of link; a turn and its opposite), `offGridInkSnapsOnceThenTurnsExactly`, `undoRestoresARotationOfSeveralPagesExactlyInOneStep` (also after a relaunch), `aRotationSyncsAndConcurrentTurnsConverge` (two devices; opposite concurrent turns converge with one turn winning whole), `aTurnedPDFPageSyncsAtSchema4AndAHalfTurnSyncsToo`, `pageShapeJoinIsLawful`, `aTurnedPDFPageSendsAllItsInkAtSchema4AndUprightAgainAtSchema1` (every chunk of the page at 4 and unreadable to a schema-3 reader, sent again on a half turn that moves nothing; at 1 again, readable, when turned back), `inkWrittenAtTheSameMomentAsATurnIsShownAndBroughtBackOnEveryDevice` and `anUndoThatMeetsARemoteTurnIsShownAndBroughtBack` (two devices: the ink is kept, listed off the page identically on both, brought back on one, identical on both), `aHistoryRestoreTurnsAVersionFromBeforeATurnToThePagesTurn` (PDF page turned, plain page resized, copies too, a version without a shape), `aTurnedPDFPageRendersTurned` (a marker pixel after 0–3 turns, previews, thumbnails), `aTurnedPDFPageKeepsItsTurnOnDiskInSearchAndInBothExports` (format 5 on disk, search hashes, flattened PDF page size and marker, bundle version 2 and import), `tilesAt800PercentAreRenderedAtScaleNotUpscaled`, and the `ZoomBenchmarks.benchmarkZoom800TileRerender` benchmark (MARGIN_BENCH). UI: `ZoomRotateUITests` (800 % from the menu with the page still drawn, the 12 steps and the cap; rotate from the page menu and from the sidebar selection, each undone in one step). The randomized convergence test (`SyncTests.replicasConvergeUnderRandomEditsAndDelivery`) has a `rotate` op (quarter turns either way and half turns, plain and PDF pages), and its check (j) treats size and PDF turn as one page field.

---

---

## ADR-027: Convert to Text reads only the selected ink, then replaces it with one text box as one undo step

**Status:** accepted (milestone M3). Details: `study-ai.md` ("Convert to Text").

**Problem.** Margin had no way to turn handwriting into typed text, so a note written by hand couldn't become editable, copyable text.

**Decision.** `HandwritingConversion` in `MarginCore/Sources/MarginCore/Ink/`, on device:
- **Read** (`recognize(_:)`): the selected non-highlighter strokes only, drawn black on white without paper, PDF or other ink, cropped to their bounds plus 24 pt, at 2 px/pt (longer side ≤ 4,096), off the main actor. Vision returns whole line strings with their punctuation (`HandwritingRecognizer.recognizeLines`, not the word split the index uses). Cancelling the task stops Vision (`CancellationError`); nothing is written.
- **Group** (`outcome(_:lines:)`, pure): pieces into lines by their boxes (middles within 0.6 × median height), top to bottom, left to right; spaces within a line, newlines between lines. Font size = the median line box height (≈ one em), capped by line pitch / 1.2 when there are several lines, rounded, 8–96 pt. Colour = the colour with the most stroke length. No ink or nothing read → `.noHandwriting`.
- **Layout** (`textElement(_:for:keepHandwriting:pageSize:)`, pure): the user's edited text, trimmed; blank → nil. Replace: at the ink's top-left. Keep handwriting: below the ink, else to its right, else above, always inside the page. At least as wide as the ink and as its longest line (CoreText, the text-box font), with slack so it never wraps or drops a line.
- **Apply** (`NotebookDocument.convertHandwriting`): one edit. Replace = `.replace(remove: strokes, add: [box])` (the box takes the first stroke's draw position; undo puts back exactly those strokes, the same pixel-erase "whole" rule as ADR-017); keep = `.add([box])`. Like any edit it is stamped for sync and captured by page history, so the handwriting is also in Page History.
- **App:** lasso menu "Convert to Text" (when the selection has ink) opens a sheet: "Reading handwriting…" with Cancel, then an editable field with the recognised text, a "Keep handwriting" toggle (off), Cancel and Convert. Convert shows an Undo notice.

**Why.** Reading only the selection is faster than a page OCR pass and can't pick up neighbouring writing; the editable field puts the user in charge of OCR slips instead of guessing; one replace step makes undo exact and keeps sync and history unchanged.

**Costs.**
- Every selected ink stroke goes, even a doodle Vision didn't read (undo brings it back; "Keep handwriting" avoids it).
- One text box for the whole selection; no per-line boxes, no handwriting-style fonts, no maths conversion.
- Size heuristics are tuned on synthetic ink; check on real Pencil writing.

**Verified by.** `ConvertToTextTests`: traced "garden party" (Vision) converts to "garden party" at the ink's top-left, in the dominant blue (a red first letter is outvoted), about the writing's size, one line tall, with the handwriting in a Page History version; cancelling recognition throws and writes nothing; grouping and font size from line boxes; one undo restores the strokes exactly and redo converts again; keep-handwriting keeps the strokes and places the box below (or beside, at the page foot); no ink, far-away pieces or blank text change nothing. `ConvertToTextUITests` (seeded via `-MarginConvertFixture`, which stands in for Vision): lasso, edit, convert, undo, light and dark; cancel while reading.

---

## ADR-026: Handwriting and PDF search forgive OCR slips: hidden alternates plus similar words, ranked after exact hits

**Status:** accepted (milestone M3). Details: `search.md` step 6. Code: `Search/SimilarWords.swift`, `SearchIndex.search`, `HandwritingRecognizer.recognizeNow`.

**Problem.** The recall test found 99.9% of print-style words but 93.7% of joined script, and almost every miss was a one- or two-letter OCR slip ("meeting" read as "meating").

**Decision.**
- **Alternates.** OCR keeps Vision's 2nd and 3rd readings of a line, where they differ, as hidden alternates of the words they line up with. They live in a second FTS column `alt`, slot-aligned with `text`, so they share the word boxes and never reach snippets, `words()`, AI, spellcheck or reflow.
- **Similar words, OCR text only.** Unquoted query words of 4+ letters also match OCR terms within a weighted edit distance: 2 half edits for 4 letters, 3 for 5–6, 4 for 7+; an ordinary edit costs 2, a common OCR confusion (`a/o`, `g/q`, `rn/m`, `cl/d` …) costs 1. Typed text and titles are never matched loosely. Quoted phrases, smart folders and Ask AI stay exact.
- **Terms table, not `fts5vocab`.** `terms(term, refs)` counts the OCR rows holding each token, kept exact inside every write's transaction, and is cached in memory as a trie that runs the edit-distance table along shared prefixes (same results as comparing every term). A table over 2,000 terms loads in the background; until then searches match alternates only. `fts5vocab` covers typed text too and computes counts by walking the whole index on every scan, which is too slow for a per-keystroke search.
- **Two queries.** The exact query runs first on the shown text only; the loose query fills what is left of `limit`, only for OCR rows, and its hits carry `SearchHit.isSimilar` ("Similar match" in the app). Exact and prefix hits always come first. At most 5 similar hits when there are exact hits, 20 when there are none.
- **Schema 3,** upgraded in place (FTS copied into a table with `alt`, `terms` filled from the OCR rows); `SearchIndexer.version` 2 re-reads every page in the background. *(History: there is no in-place upgrade now; an index with another schema version is deleted and rebuilt. See `sync.md` "Older formats".)*

**Why.**
- The miss list is slips, not unreadable words: an edit distance tuned to OCR confusions finds them without a language model.
- 5–6 letters get one edit plus one confusion because "review"→"reviou" (e/o plus w→u) was a real miss; a plain one-edit limit would not find it.
- Keeping alternates in the same slots means no second box blob and no new mapping code: `highlight()` already gives slot numbers.
- Ranking similar hits strictly after exact ones means a user who typed a word that is on the page never sees a guess first.

**Costs.**
- Every OCR'd page is read again once after the upgrade (minutes of background Vision for a big library).
- Writes to OCR rows now also update `terms` (one prepared statement per changed term).
- A 4-letter word can match neighbours ("meet"/"meat"); they are labelled and listed last.
- The similar query is a second FTS query when the exact one leaves room; benchmark in `search.md` (CI numbers). The first version compared every term and took 1.6–2 s per slipped word at 10,000 pages (debug); the trie replaced it.
- Right after launch, a big library finds alternates but not similar words until the background load is done.
- A misread that OCR repeats on many pages shows at most 20 of them as similar hits (5 if the word also has exact hits).

**Verified by.** `SearchTests`: distances, an OCR slip found at its word with the right rect, typed text never matched loosely, short words, exact before similar, quoted phrases exact, alternates searchable but not shown, `terms` upkeep and reload, line-up of other readings, upgrades from versions 1 and 2, the trie against brute force on random words (fixed seed), the background load with writes during it, the similar-hit caps. `HandwritingRecallTests` prints recall exact / +alternates / +similar and asserts joined script stays at 93% or more. `benchmarkTenThousandHandwritingPages` (CI step "Search benchmark").

**Costs (review).** bm25 counts alternates in a row's length, so pages with alternates rank slightly lower; the version bump re-OCRs every handwritten and PDF page once in the background (about 15–20 min of Vision per 10,000 pages, no battery throttling yet); only the first 8 words of a query get similar terms. Measured on CI (run 43855972366): one slipped word p95 23 ms and two p95 46 ms at 10,000 pages; recall 100% print and joined, about 1 similar hit per search on pages without the word.

---

## ADR-029: Editor tools: pencil, explicit shapes, laser pointer, sticky notes (notebook format 6)

**Status:** accepted (Mac editor tools package).

**Decision.**
- **Pencil** is `InkTool.pencil` (already in the format). It now draws a deterministic sparse grain over the outline, clipped to it and capped at 2048 samples per stroke (Dec 2026: a fixed noise tile of the page instead, because dots along the samples looked like a rope when zoomed in). The same code draws the screen, thumbnails, the flat PDF and the layered PDF's ink layer. No new stored field.
- **Explicit shapes** (line, arrow, rectangle, ellipse, triangle, diamond, rounded rectangle) are sampled into ordinary ball-pen `Stroke`s (`DrawnShape`). Erase, lasso, undo, history, sync and export need nothing new. A drag shorter than 4 pt adds nothing.
- **Laser pointer** is canvas-only: red glowing segments that fade over one second. It never produces a document edit, an undo step, a sync operation or an export element.
- **Sticky note** is a `TextElement` with an optional `fillColor` (180 pt square). Old files decode with `fillColor == nil`; plain text encodes exactly as before.

**Compatibility.**
- `Notebook.currentFormatVersion` 6: an older build would ignore `fillColor` and then drop it when it saved the page. As with formats 4 and 5, every notebook this build saves is format 6 and an older build refuses it.
- Sync: `fillColor` is part of the text **style** register (with font size and colour), so a recolour of the paper merges with a concurrent edit of the words or a move. An ink chunk that holds a filled text element (live or removed payload) is written at `SyncRecord` schema 5; an older peer holds it instead of dropping the fill. Everything else keeps its lowest schema. *(History: every record is now written at schema 6, so there is no lower schema to keep. See `sync.md` "Older formats".)*
- History: filled text is element blob version 3 (kind 1 only); plain text keeps version 1 bytes and refs. The writer packs a value before the page file drops it, as for every other element.
- Export bundle: optional `fillColor` on a `"text"` element, no `formatVersion` bump (docs/format.md, "ignore keys you don't know"). An old reader shows the words without the paper colour.

**Verified by.** `EditorToolsTests` (legacy decode, blob versions, schema gate, style merge, undo/reopen/export round trip, history packing), `JoinLawTests` and `replicasConverge` (filled text in the random mix).

## ADR-030: Rich text in text boxes (notebook format 7)

**Status:** accepted.

**Context.** A text box had one size and one colour for the whole box, and its editor was a 230 × 100 box filled with paper colour (to hide the saved copy underneath) plus a large Done button. Users expect word-processor styling on parts of the text.

**Decision.**
- `TextElement.runs: [TextRun]` styles character ranges: bold, italic, underline, strikethrough, font family, size, colour, highlight and paragraph alignment. Offsets are UTF-16 code units (the native text views' and JavaScript's unit). Unset fields fall back to the box's `fontSize`/`color`. Runs are normalised on every decode path (clamped, sorted, non-overlapping, plain runs dropped) so bad data from another device or a file can't crash a text view.
- Alignment lives on runs, per paragraph (a paragraph takes its first character's value), which matches the Format menu and CoreText.
- Bullets are literal text (`"• "`); Return continues a list and Return on an empty bullet ends it. No numbered lists yet.
- Editing uses the native rich text view (`NSTextView`/`UITextView`; SwiftUI's rich `TextEditor` needs OS 26). The view holds the text in page points and is scaled by the zoom, so an unedited box reads back identically and commits nothing. Text container padding is zero on both platforms to match CoreText's wrapping.
- The editor is see-through; the box being edited is left out of the page's drawing instead of being covered. It grows with its words, has a width handle and a small Done check. The height is refitted only when the words, runs or width change.
- `PageRenderer` draws runs with CoreText and draws underline, strikethrough and highlight itself from line metrics. It lays out in a path at least as tall as the words, so a merged size change can't clip lines.
- Mac: the tray has font, size, B/I/U/S, colour, highlight, alignment and bullets; `TextFormattingCommands` adds the Format menu (⌘B/⌘I/⌘U, font panel). iOS: the text view's own edit menu (`allowsEditingTextAttributes`).

**Compatibility.**
- `Notebook.currentFormatVersion` 7. Plain text encodes exactly as before (no `runs` key).
- History: element blob version 4 for text with runs; plain (1) and filled (3) text keep their bytes and refs. `sameBits` compares runs.
- Sync: runs are in the **text** register (offsets index the words); ink chunks with runs are `SyncRecord` schema 6, so an older peer holds them instead of dropping the styling.
- Export bundle: optional `runs` on `"text"`, no bundle version bump; an old reader shows plain words.

**Not done.** Undo of formatting on iOS (typing undo works). Search highlight boxes still estimate glyph widths from the box's size. Numbered lists. Per-paragraph indentation.

**Verified by.** `RichTextTests` (plain bytes unchanged, blob v4 round trip, bad-run clamping, schema 6 gate, style/move merge, size scaling, fitting height, unedited commit is no edit, reopen and bundle round trip), `JoinLawTests` and `replicasConverge` with runs in the random mix. (The Mac UI test target was removed on 21 Dec 2026; it was never run.)

## ADR-031: Binary page files, append-only page deltas and a binary index mirror

**Status:** accepted (perf overhaul, PR split from #55). MarginCore only.

**Decision.**
- **Page files are binary.** `pages/<PAGE-UUID>.json` is now written by `PageCodec` as `MRGP` + version byte, with stroke points copied as one block and sync chunk ids deduplicated. The name keeps `.json` so paths, history and sync code are unchanged. Readers still accept the old JSON, so existing notebooks load without a migration; the first full save rewrites a page in the new form.
- **Append-only deltas.** When a save only appends elements to a page that already has ≥ 128 on disk (normal drawing), `NotebookWriter` writes the new elements and their sync metadata to `pages/<PAGE-UUID>.delta` instead of rewriting the page. The delta stores the base file's size and modification time (`StatSig`). Any other change, or a delta over its size limit, writes the full page and then deletes the delta.
- **Every reader goes through `NotebookDocument.readContent(at:pageID:)`**, which applies the delta. A delta whose `StatSig` no longer matches the base file is ignored: the base was rewritten by a full save, which already holds those elements. A crash between the full write and the delta removal is therefore safe. A delta with a matching signature that fails to decode makes the page unreadable (`corruptPage`), never silently shorter.
- **`index.bin`** (replaced by ADR-034) mirrors `index.json` for launch. It carries the `StatSig` of the exact `index.json` snapshot it was built from and is ignored when that does not match. Writes are ordered by index generation, so an older write never replaces a newer one. Every count is checked against the bytes left before anything is allocated.

**Trade-offs.**
- Page files are no longer human-readable JSON. The open format is the `.marginexport` bundle (ADR-011); `format.md` now points people there.
- Older builds of the app cannot read binary pages and will report them as damaged. Fine before release; after release this needs a format version bump.
- `StatSig` uses size and modification time. A device backup or a copy can bring the same files back with other times. So a delta whose base has the right size but another time still counts, unless the page already holds one of its elements, live or erased (then the page was written after it).

**Why.** Saving a 5,000-stroke page re-encoded about 12 MB of JSON and base64 on every stroke. The PR measured the binary codec once, against the old one: 25–35× faster to encode and decode and about 35 % smaller. `benchmarkLargePageSaveAndLoad` now times saving that page and saving one more stroke on it (`swift test -c release --filter benchmarkLargePageSaveAndLoad`); it no longer compares with JSON. A delta makes the save for a normal stroke cost the stroke, not the page.

**Verified by.** `StoragePerfTests` (codec round trip of every element type and sync meta, truncated page → `corruptPage`, delta round trip, compaction and stale-delta rejection, `index.bin` against the JSON decoder, crafted `index.bin` rejected without allocating).

---

## ADR-032: A damaged `library.json` or `notebook.json` is repaired on request, from what is left

**Status:** accepted (THE-48). Until now a damaged file blocked its folders or its notebook for good.

**Decision.**
- **Only damaged files.** Damaged means: read completely, but not decodable (`StorageError.corruptFile`), or `notebook.json` is gone while page files exist. A file that can't be read right now (I/O error, no permission, locked device) or that another version of Margin wrote gets a message, never a repair. The version is also looked for in a file that is cut off, so a truncated newer file stays "newer".
- **Only when the user confirms.** `LibraryStore.libraryProblem` and `damagedNotebookIDs` drive the message in the library (`RepairBanner`). `repairLibrary()` and `repairNotebook(_:)` check the file again first; if it is readable after all, they change nothing.
- **The damaged file is kept** beside the new one as `<name>.corrupt-<ms>.json`: a second name (hard link) for the same file, then one atomic write under the original name. A crash at any step leaves the damaged file in place, still repairable, or the repaired one. A second try uses the kept copy again.
- **Salvage** (`JSONSalvage`): the longest readable start of the file, with its brackets closed, then item by item. One bad folder or page entry costs only itself.
- **Library:** a folder or tag that notebooks use but the file no longer names comes back as "Recovered Folder" or "Recovered Tag" under its own id, so every notebook stays where it was.
- **Notebook:** first the page list of the file, then every page file it doesn't name, by the date of its first ink. When the list is gone but some pages still have a position, the others go before the first page inked later than they were. Title, cover, folders and tags come from the file or else from the index; a page's size, paper and links from its history. A PDF's pages that never had a file are added from the PDF, only on a device that never synced. No page file is touched. Pages that can't be read stay listed and are counted in the message.

**Sync.** Something missing never means "deleted", because deletes are tombstones. So a rebuilt file deletes nothing elsewhere. Two more rules make it safe:
- Everything a repair guesses is stamped `Stamp.zero`, so the server's value and any real edit win. Stamps that could be read are kept.
- A repair writes `.sync/refetch`. While it exists `outgoingRecords` builds nothing. The coordinator then forgets the engine state and the change tags before it clears the file, so everything is fetched again and a record the server has can't be replaced without a merge.

**Costs.**
- Deleted pages can come back when the list that said so is lost and no other device or server knows it. We prefer that to losing one. The message says so.
- If `notebook.json` is destroyed and the index was rebuilt since, the title is gone ("Recovered Notebook") until sync brings it back.
- The library reads only the index at launch, so damage in a notebook is found when it is opened or when the index is rebuilt.
- `*.corrupt-*.json` files are never removed. They are small.
- Not repaired: a damaged page file, and damage no decoder notices.

**Verified by.** `DamageRepairTests` (damaged, truncated at many places, empty, other version, no permission, interrupted, missing and damaged page files, PDF pages, and a merge after repair with the guesses arriving first) and `aRepairedNotebookIsFetchedAgainBeforeItIsSent` in `MarginCloudTests` (Mac only).

---

## ADR-033: Saves rely on `fsync` before each rename, without a full drive flush

**Status:** accepted (THE-91).

**Question.** After a sudden power loss, can a file be empty, or can a later file of a save be on the disk without an earlier one (a page that gave up strokes, but not the page that got them)?

**What happens today.**
- Every file we write with `Data.write(options: .atomic)` is written under a temporary name, sent to the drive with `fsync`, and only then renamed. The review assumed there was no `fsync`; Foundation does it. Seen by intercepting the calls on macOS 27.2 (`fsync`, then `renameat`), and in the open source of Foundation (`Data+Writing.swift`).
- So a file gets its new name only after its content was handed to the drive.
- The steps of a save run one after another: `pending.json` (the sync tracker), history packs, "before" records, pages that gain strokes, pages that lose strokes, `notebook.json`, `undo.json`, removed pages, "after" records. When a page that gains strokes is new, `notebook.json` comes before the pages that lose strokes, because a new page counts only once it is listed.
- Each step is a rename, and APFS puts such changes on the disk in the order they were made. (That is how such a file system is meant to work; we haven't tested it by cutting the power.)

**Decision.**
- Keep `.atomic` for everything whose loss would matter, in the order `NotebookWriter.write` has. Never replace it with a plain write or a copy and a rename without `synchronize()`.
- Three places did that and now synchronize the file: `Layout.storeAsset(fileAt:)` (a recording is copied into the notebook, then the original is deleted), `LibraryStore.duplicateNotebook` (a "(Recovered)" copy is made, then a purge deletes the original) and `RecordInbox.park` (a downloaded file is set aside and never fetched again).
- No `F_BARRIERFSYNC` or `F_FULLFSYNC`. `fsync` hands the data to the drive but doesn't make the drive empty its own cache. A full flush would only save the last moments before the power goes, and those can be lost anyway: autosave runs seconds after the pen lifts. iPads and MacBooks have a battery, so a crash or a forced restart leaves the drive powered.
- **Risk we accept:** on a Mac without a battery, or with the library on an external drive, a power cut can lose what is still in the drive's cache, and a drive may write that cache in another order.
- Without `synchronize()` on purpose: the lines appended to `undo.json` (losing one loses undo steps, and readers stop at half a line) and exports (they can be made again).

**Cost, one file, median (95th percentile), MacBook Pro M1 Pro, while other jobs ran:**

| Size | `.atomic` today | `F_BARRIERFSYNC` | `F_FULLFSYNC` |
|---|---|---|---|
| 4 KB (`notebook.json`, a delta) | 0.20 (0.37) ms | 0.54 (1.07) ms | 5.5 (8.2) ms |
| 200 KB (a normal page) | 0.28 (0.37) ms | 1.7 (5.4) ms | 6.9 (16) ms |
| 12 MB (a very full page) | 5.5 (7.6) ms | 16 (29) ms | 21 (26) ms |

A save writes two to five files, so a full flush would cost 10 to 35 ms or more each time, for no known loss.

**Open again if** a user reports an empty or older file after a power cut, or many people keep their library on an external drive.

## ADR-034: One index file and one binary coding

**Status:** accepted. Changes ADR-003 and the index part of ADR-031.

**Decision.**
- **The library index is one file, `index.bin`.** Before, every save wrote `index.json` with a hand-written JSON writer and then a binary mirror for launch, paired by file size and time. Nothing but the app read the JSON. The rules of ADR-003 stay: a missing or damaged index, one of another version, or one whose ids don't match the folders on disk is rebuilt from the notebooks.
- **The dates of the last opening come first in the file, and that part never changes.** They are the one thing in the index the notebooks don't have. They are read whatever the version, and also when the rest of the file is damaged.
- **An element has one binary form** (`PageCodec`), used by page files, page deltas and history. History blobs are version 6: a version byte, then those bytes. Version 5 was a second form of the same fields.
- `BinaryWriter` and `BinaryReader` are the only code that turns values into bytes. A list is refused when its count needs more bytes than the file has left.

**Costs.** Nothing has shipped, so nothing is converted. A library from an earlier development build is indexed again once (a notebook that was only read since its last save moves back in Recents), and its page versions come up as incomplete. Pages, JSON ones too, are read as before.

**Verified by.** `StoragePerfTests` (every field of the index; an index cut off anywhere or with a crafted count), `SaveWritesTests` (Recents keep their order when the index is rebuilt), `StorageTests` and `HistoryTests`.

---

## ADR-035: Folders, tags and smart folders are one kind of synced item

**Status:** accepted. Changes how ADR-015's library records are written, not what they mean.

**Decision.** A folder, a tag and a smart folder each name their synced fields once (`LibraryItem.fields`). Stamping, merging, sending, repair and tombstone GC all read that list. Before, each of them listed the fields again for each of the three. Their records are now `LibraryItemState`: `{"item": …, "stamps": …}`, record schema 7. A tag's record no longer carries its deletion date twice.

**Costs.** None: sync is off and nothing has shipped, so no record of schema 6 exists on a server. `library.json` is unchanged.

**Verified by.** `JoinLawTests` (all three), `RecordMergeTests`, `PortTests`, `GCTests`, `replicasConverge`.

## ADR-036: The user's own paper templates are one-page PDFs, and a page made from one is a PDF page

**Status:** accepted (THE-105).

**Decision.**
- A template is one page of a PDF, or an image drawn on one, kept as `Templates/<sha256>.pdf` in the library folder. `Templates/templates.json` holds a list of `{id, name, size}`; `id` is the hash.
- A page made from a template is an ordinary PDF page: the notebook stores its own copy of the PDF as an asset (once per notebook) and the page's `pdfBacking` points at it. The notebook format doesn't change, older builds read it, and sync, export, zoom, search and history need nothing new.
- A page is recognised as "made from a template" when its asset id is a template's id. So "Add page" next to it repeats the template, as it repeats lined paper.
- Deleting or renaming a template changes no page.

**Costs.**
- Templates stay on the device: they don't sync and aren't in a backup. The pages made from them do and are.
- Such a notebook counts as "PDF" in the library's type filter.
- "Change template" on an existing page offers the built-in papers only: the page keeps its size, and one with a PDF behind it keeps that.
- If `templates.json` is damaged the names are lost; the PDFs are found again by themselves.

**Verified by.** `PaperTemplatesTests`.

---

## ADR-037: Automatic backups are full copies in the open format, in a folder the user picks

**Status:** accepted (THE-107).

**Decision.**
- Once a day `BackupStore.make` exports every notebook as a `.marginexport` bundle into `<folder>/Backup <date>/`, with a `manifest.json` that names the bundles and the device. Restore from Backup reads it like any other backup; without Margin, it is the documented open format.
- **It can only add.** The backup is built in a hidden folder and renamed once it is complete and checked. Only then are old ones removed, and only this device's own automatic ones beyond the number to keep. The newest backup that lacks nothing always stays, and so does one the user renamed or copied. An error, a cancel, a full disk or a pulled one leaves the older backups as they were. The library is only read (an open notebook is saved first).
- **One bad document doesn't stop the rest.** What is missing (a damaged document, an unreadable page, a file that isn't on this device) is written into the backup's manifest, shown in Settings, said once in the library, and marked "incomplete" in Restore from Backup. A place that can't be written, or less than 500 MB free, stops the backup with the reason.
- **When** (`BackupSchedule`): the first time Margin is open on a day, or at night on the charger through a `BGProcessingTask` when iPadOS allows it. A failed try is repeated after an hour. An unchanged library isn't copied again. After a week without a success the library says so.
- The folder is remembered with a bookmark, in this device's settings, like the status.
- `organisation.json` beside the manifest holds the folders, the tags with their colours, and which folders each document is in. A restore makes the folders again inside "Restored <date>". Older backups don't have the file; their documents restore into that one folder. It is a separate file so that damage to it can't hide the backup.

**Costs.**
- Every backup is a full copy. On the same APFS volume the big files are clones and take no extra space; in iCloud Drive and on a USB disk they do, times the number kept.
- Not in a backup: Recently Deleted, page history, smart folders, paper templates, settings. Links from one document to another don't work after a restore, because the copies get new ids.
- iPadOS decides about the night run and gives none to an app the user has swiped away; the next launch catches up.

**Verified by.** `AutomaticBackupTests`, `SyncStateTests`, `BackupUITests`.

---

## ADR-038: Highlights are drawn behind ink, by a rule and not by moving them

**Status:** accepted (THE-101; owner, 19 Dec 2026).

**Decision.** `PageRenderer.draw` draws every highlighter stroke under all pen, pencil and text on the page. Where it was drawn over a photo or a sticky note it is drawn on that one, just above it, so a highlight on a pasted slide still shows. Highlights keep their order among themselves.

**Why a rule.** The array order (sync's fractional order) stays what the user did. So nothing changes in the file, in sync or in history, and the screen, the page pictures under it, thumbnails, PDF export and presentation, which all draw through `PageRenderer`, agree on every device. Existing highlights move behind the ink too. Writing the stroke at a lower position instead would need a rule for two devices doing so at once, and would leave old notes as they are.

**Blending.** Highlights multiply with what is under them, so black text stays black. On screen a PDF is a layer of its own, so the highlights of a PDF page get a layer between the PDF and the ink that multiplies too (`CanvasLayers.highlights`). Multiplying with dark paper gives almost black, so there highlights use screen, which lightens the paper. A PDF page counts as dark when more than half of a small picture of it is (`PDFBrightness`): measured once per page, off the main thread for the screen.

**Costs.**
- While it is being drawn, a highlight is still above the ink (the page's ink is one layer of tiles). It goes behind on pen-up. Over black ink nobody sees a difference, since highlights multiply.
- An app that draws a `.marginexport` bundle must follow the rule (`docs/format.md`, "Draw order").
- A page is dark or light as a whole. On a PDF page that is half dark, a highlight shows well on the larger part only.

**Verified by.** `HighlighterOrderTests`.

## ADR-039: Line pill, page direction, pages to another notebook, and a copy in Files

**Status:** accepted (THE-133, THE-134, THE-137, THE-139; owner, after testing on an iPad).

**Line pill (THE-133).** A tap on a straight line or a shape opens a small bar: color, thickness, line style (solid, dashed, dotted), duplicate, delete. A finger's tap opens it with any tool while the Pencil draws; the Pencil and the mouse only with the lasso, so a dot stays a dot. Handwriting never opens it (`LineTap`). The tapped line is the normal selection, so Undo and sync need nothing new.

**Selected line (THE-150).** One straight line, tapped (or lassoed, except in the iPhone layout), has a dashed outline that hugs it (`SelectionOutline`), with a 44 pt touch area and, with the lasso, a handle at each end instead of the corners. Everything else keeps its box. While the pill is open a finger on the line drags it with any tool, where it only scrolled before; the Pencil still writes there, and moves it only with the lasso. A tapped shape still moves only with the lasso: its box can be most of the page, and a finger scrolls there.

**Line style in the file.** `Stroke.lineStyle` shares one byte with the pen style. The values old files hold mean what they did, so old notebooks open unchanged and there is no new format version. **Cost:** an older build can't read a page that holds a dashed or dotted line. Update every device before using them.

**Page direction (THE-134).** One setting for the whole app: top to bottom, or left to right, where each page fills the view and a flick turns one page. It is in Settings > Appearance and in a document's "…" menu. `PageStackGeometry` holds both layouts, so zoom, jumps and search work in both.

**Pages to another notebook (THE-139).** `NotebookDocument.sendPages` puts copies at the end of the target and saves it before a move removes anything here, so a crash can leave a page twice but never lose it. Recordings and version history stay behind. The notice's Undo takes the pages back in both notebooks.

**Save a Copy (THE-137).** It writes a PDF or a Margin file where the user picks. The document stays in the app: one kept outside would lose search, backup and history. Later changes don't go into the copy.

**Verified by.** `LineStyleTests`, `SendPagesTests`, `PageStackGeometryTests`, and `LineToolbarUITests`, `PageDirectionUITests`, `SendPagesUITests`, `SaveCopyUITests` on the iPad simulator.
