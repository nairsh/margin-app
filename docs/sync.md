# Sync core (milestone M4)

How Margin merges edits from several devices without losing work. Most of it is the CloudKit-independent part: the data model, the records and the merge. The CloudKit adapter (`MarginCloud`, ADR-014) is described in "CloudKit adapter" below. See ADR-008 in `decisions.md` for why it is built this way.

Code: `MarginCore/Sources/MarginCore/Sync/`. Tests: `MarginCore/Tests/MarginCoreTests/Sync/` (unit and multi-device).

## The model in one paragraph

Every piece of synced data is a set of **registers**. Each register holds a value and a **stamp** (a time-like tag). To merge two copies, keep the value with the higher stamp, field by field. This is "last writer wins" (LWW), but per field, not per file. Deleting something writes a **tombstone** (a "removed" flag with its own stamp) instead of dropping it, so a delete can travel to other devices. Merging is a pure function (a "join") that is commutative, associative and idempotent. So records can arrive in any order, more than once, and every device still ends up with the same state.

## Stamps (`Stamp.swift`)

A stamp is a hybrid logical clock value: `(millis: 48 bits, counter: 16 bits, replica: 64 bits)`.

- **Compared in that order.** It is encoded as 32 lowercase hex characters, so string order is stamp order.
- **The replica id is random on every launch.** So a restored backup can't reuse another device's id. `.sync/launches.json` remembers this device's last 512 and how far each got (its newest stamp here), only so undo can tell our own stamps from another device's (`isOurs`, `history.md`); merging never asks. A live replica id is never 0. Replica 0 marks a stamp no clock made: `Stamp.zero` ("never written"), and the stamps a page file without sync metadata gets on load, with the page's real `modifiedAt` time (`NotebookDocument.addSyncMeta`).
- **`HybridClock.tick()`** returns `max(wall clock, last + 1)`. It never goes backwards, even when the wall clock does. `.sync/clock.json` keeps the last stamp across launches.
- **`observe(s)`** moves the clock past a stamp seen from elsewhere. Rule S3: before an edit overwrites stamps, the tracker observes them and then ticks once for the whole action. So an edit made after seeing another device's edit always wins over it, even if this device's clock is hours behind.
- **Ceiling.** A stamp with millis past the end of year 9999 fails to decode, and `tick()` clamps the wall clock there, so the 48-bit millis can never wrap to 0. The ceiling is fixed, not "now + n", so every device accepts the same records.
- **Ties (S2).** Two different values with the same stamp: the one whose canonical JSON (sorted keys) is larger wins. Ticked stamps don't collide; these replica-0 load stamps can.

## What is stamped

| Thing | Registers (value, stamp) | Delete rule |
|---|---|---|
| **Element** (stroke, text, image), in `PageContent.sync.meta[id]` | `z` order key (`zs`); geometry (`gs`), style (`ss`), text (`ts`) field groups | `removed` + `rs`. Strokes and images: **delete wins** for good. Text: a text edit newer than the delete brings it back. |
| **Page**, in `Notebook.sync.pages[id]` | order key (`os`), size (`sizeS`; the value is the size together with the PDF's turn `pdfBacking.rotation`, ADR-028), paper (`paperS`), `content` (max of the newest element add or edit), page tags (`tags`, one register per tag id) and links (`links`, one on/off register per link id; the value is in `PageInfo.links`) (ADR-010), bookmark (`bookmarkS`, one register; the value is `PageInfo.bookmark`, ADR-012) | `trashedAt` + `trs`. The page is live while `trashedAt == nil` or `content > trs`, so newer ink on a trashed page brings it back. Tag, link and bookmark writes never raise `content`, so they never bring a page back. |
| **Notebook**, in `Notebook.sync` | `title`, `cover`, `pageSize`, `paper`, `favorite`, folder and tag membership (one register per id) | `trash` register. Live while not trashed, or while a title/cover/pageSize/paper write or any page's content is newer than the trash. Favourite and membership never revive it. `Notebook.deletedAt` is derived from this. |
| Folder, Tag, Smart folder | per-field registers, stamps in `library.json` (see "Library zone") | `deleted` register (`deletedAt` tombstone). |

**Field groups.** A move changes geometry, a recolour changes style. Two devices doing one each both keep their change. Two devices recolouring the same stroke: the later stamp wins.

Text's optional `fillColor` belongs to its style register with font size and foreground colour. Text `runs` (rich text, ADR-030) belong to the **text** register with the words, because their offsets index the words; a restyle merges with a concurrent move or paper recolour, and two concurrent restyles or rewrites resolve by stamp like any text edit. Laser pointer input is ephemeral and never produces a sync operation.

**Order.** Draw order (`z`) and page order use **fractional order keys** (`OrderKey.swift`, a port of rocicorp's `fractional-indexing`, base 62). Inserting between two keys never re-keys anything else. Page keys get random jitter, so two devices inserting at the same spot don't produce the same key. After a local page move, the tracker keeps the longest increasing run of existing keys and re-keys only the pages outside it. Equal keys are ordered by id (`keyedLess`).

**Payloads are kept.** A removed element's payload moves to `PageContent.sync.removed`. A trashed page's info moves to `Notebook.sync.trashedPages`, and its file stays. Undo can then bring either back with the same id, and a late edit can still be merged.

### Invariants (checked by `checkInvariants` in the tests)

- **Sync rule M1:** `PageContent.elements` is exactly the live element states, sorted by `(z, id)`.
- **Sync rule M2:** every element, live or removed, has meta.
- **Sync rule M3:** `Notebook.pages` is exactly the live pages, sorted by `(order, id)`. Every other page in `sync.pages` is in `trashedPages`.
- **Sync rule M4:** `formatVersion == Notebook.currentFormatVersion` (7 today) whenever `sync` is set.
- **Sync rule M5:** every page's (live or trashed) `info.tagIDs` and `info.links` are exactly the `on` registers in `meta.tags` and `meta.links`, links sorted by id. A record that breaks it is repaired on arrival (`derivingAnnotations`).

## Local edits: `SyncTracker`

There is one tracker per library root (`LibraryStore.sync`). Its hooks sit at the top level, not inside `perform`, so a batch that fails and rolls back stamps nothing.

- **`NotebookDocument.tracked(_:)`** wraps every undoable change. After `perform` succeeds it calls `didApply(doc, before:, elements:)`, which:
  1. observes the stamps it is about to overwrite, then ticks once;
  2. stamps element adds, removes and updates in place (no copy of a 5k-element page). Pieces from an eraser take the erased stroke's draw slot;
  3. stamps new, trashed, restored, moved, resized and re-papered pages, and raises page content stamps;
  4. stamps notebook fields, and re-derives `deletedAt`.
- **Duplicated pages** get new element ids and fresh stamps. They copy the original's tags, and its links with new link ids (ADR-019); restore-as-copy does the same.
- **Closed notebooks.** Rename, favourite, trash and restore from the library list go through `didChangeClosed`. So do page tag changes from the tag view (`setPageTags`) and `deleteTag`'s strip, on live or trashed pages. `lastOpenedAt` and `modifiedAt` are local only and never stamped.
- **Page tags and links.** Both paths stamp only the tag or link ids that changed, mark the Page record pending, and never raise `content`.
- **New notebooks.** `createNotebook` and `importPDF` call `didCreate`: real stamps, everything pending, the current `formatVersion`.
- **Pending keys.** Every change adds record keys to `pending`. `pending` is an outbox: `persist()` writes `.sync/pending.json` and `.sync/clock.json` before any page or notebook file is written. A crash then means resending, never forgetting. If `pending.json` can't be read, `needsFullResend` is set, and the adapter should `markPending(RecordMapper.allKeys(...))`.
- **Ink chunks.** New elements go into the page's open chunk until it holds about 256 KiB of estimated JSON, then a new chunk starts. Chunk ids are 12 random hex characters, and an element never changes chunk. The open chunk of each page is kept in `.sync/chunks.json` (ADR-015), so a relaunch keeps filling it.
- **Library items.** Every folder, tag and smart-folder change goes through `LibraryStore.changeLibrary`, which compares the items before and after, stamps only the fields that changed with one new stamp, marks those keys pending and persists the outbox before `library.json` is written. A change that moves no synced field (only a local date) is undone, so memory never runs ahead of other devices.
- **Deletes.** `pendingDeletes` (`.sync/deletes.json`) is a second outbox, of record keys to delete on the server. Only a purge fills it.

## Records (`SyncRecord.swift`)

A `RecordKey` has a zone (`NB-<uuid>` per notebook, plus `Library` for folders and tags), a kind and a name. The key zone only groups records by notebook; in CloudKit they all live in one custom zone (see "CloudKit adapter").

| Kind | Name | Value |
|---|---|---|
| `notebook` | notebook uuid | `NotebookState` (fields, stamps, membership, trash) |
| `page` | page uuid | `PageState` (`PageInfo` + `PageMeta`) |
| `inkChunk` | `<page uuid>.<chunk>` | every `ElementState` (element + meta, live or removed) in that chunk, sorted by id |
| `asset` | sha256 | the file `assets/<sha>`, sent as a CKAsset |
| `recording`, `card` | uuid | `RecordingState`, `CardState`: items of the `audio.json` and `study.json` sidecars (ADR-013) |
| `folder`, `tag`, `smartFolder` | uuid | `LibraryItemState`: the item and the stamp of each field (library zone) |
| `purge` | notebook uuid | `PurgeState`: the purge tombstone (see "Purge") |

Kinds have a rank, the order records are merged and sent in: purge, notebook, library items, page, ink chunk, recording and card, asset.

- **Sidecar items.** `LibraryStore.updateSidecar` marks the changed items' keys pending (a recording's audio asset too) before it writes the file. `SyncMerge.apply` joins incoming items into the sidecar files with `Sidecar.apply`, writing a file only when it changes. A newer or unreadable sidecar file fails (holds) those records and is kept.

- **Payload.** `payload` is lzfse-compressed JSON of the value, with a `schema` number. Every record is written with the current schema (`SyncRecord.currentSchema`, 7). A record with a newer schema is refused (`SyncError.newerSchema`) and never half-read. A payload over 700 KB ships as a CKAsset (`shipAsAsset`), because CloudKit records max out at 1 MB. On a 5k-stroke page, a 256 KiB chunk compresses to about 41 KiB.
- **`RecordMapper.records(for:...)`** builds the current state for a set of keys in one pass per page. `nil` means "no longer exists here, drop the key". Keys of pages whose file can't be read are left out, so they stay pending.
- **`RecordCodec.decode`** checks that the key and the value's ids agree.

## Remote changes: `SyncMerge.apply`

Fetched values are applied to an open document in this order: notebook, then pages, then ink chunks, then assets.

- Each value is joined with the local state. Only real changes are written. A duplicate or stale record changes nothing: no dirty page.
- Ink for a page whose Page record hasn't arrived yet is still merged into the page file (an orphan file). It shows up when the Page record arrives.
- A page whose local file is corrupt is never overwritten. Its chunks come back in `failed`, so the adapter must not acknowledge them.
- Asset bytes are checked against their sha before they are stored.
- Undo is kept. Undo entries name ids and check values, so an undo after a merge leaves the other device's work alone (ADR-017, `history.md` "Undo").
- `changedPages` tells the search indexer what to reindex.

### Adapter rules

These are what the tests' `FakeCloud` (`Sync/SyncTestSupport.swift`) enforces, and what `SyncCoordinator` follows. The convergence test relies on them.

1. **Save before send.** Build records only from a saved document, so whatever reached the server is also on disk.
2. **Conflicts.** On `serverRecordChanged`, merge the server's record, save, remember its change tag, and keep the key pending. The next send carries the joined state.
3. **Fetch.** Merge, then `save()`, then advance the cursor. Never advance first.
4. **Acks.** Call `clearPending` only for keys the server accepted, or for keys whose record came back `nil`.
5. **Held records.** A record `applyIncoming` returns in `held` is never dropped: park it and offer it again after every fetch (zones where `isResolvable(zone:)` is true, or with a parked Notebook record of a schema this device reads, so a failed build is retried), and all of them at start. Read the parked records inside the serialized apply, so a retry never unparks a newer copy parked meanwhile.
6. **Deletes.** Send `pendingDeletes`; clear one when the server deleted it or says it is already gone.
7. **GC (ADR-024).** At the end of a complete fetch call `noteCompleteFetch`, then `collectTombstones` at most daily. While `isStale`, send nothing: fetch everything again from no engine state, call `pruneAfterFullRefetch` with every key that fetch delivered, then `noteCompleteFetch`. A fetch that ended on a zone error is not complete: no prune, no `noteCompleteFetch`, no GC; fetch again.
8. **Repair (ADR-032).** While `sync.needsRefetch` is set (a damaged `library.json` or `notebook.json` was rebuilt), `outgoingRecords` returns nothing. Forget the engine state and every change tag, call `clearRefetch()`, then fetch everything again. No prune: this device isn't stale.

## Tombstone GC (ADR-024)

- **Horizon:** 90 days (`SyncGC.horizon`), by the device's wall clock. `LibraryStore.collectTombstones()` drops a tombstone whose record is not outstanding here once its stamps are all older than the horizon **and** a GC pass here found it dead a horizon ago (`.sync/dead-since.json`). So a tombstone uploaded late, or stamped by a clock running behind, still gets a full horizon on every device. It queues the server delete:
  - deleted folders, tags and smart folders; purge tombstones with their `purge` record;
  - trashed pages that are not live, with every element old (the page file and history folder go with them: page trash empties itself after 90 days);
  - ink chunks whose elements are all removed and old (a chunk with a live element keeps all its tombstones). A collected chunk is closed (`SyncTracker.closeChunks`): new ink never goes into it again, because another device may still hold its tombstones.
- **Through the writer:** values leave page files only through `save()`, so history keeps what its versions need (ADR-009).
- **Rule (a): nothing deleted past the horizon comes back under its own id.** Undo, redo, the page trash and per-page version restore skip a delete older than the horizon minus a 14-day margin (`SyncGC.skewMarginMillis`, for a clock here up to two weeks behind the collector's). Version restore uses new ids. **Check 1:** a page trashed past the horizon that is live here only through content this device has not sent, and whose last fetched server copy was dead (`SyncTracker.serverDead`, `.sync/server-dead.json`), is collected here too, after its work moves to a copy. Without the server-dead bit it would also fire on a page another device revived and sent; check 1 never guesses from local state.
- **Fresh or stale:** `SyncTracker.noteCompleteFetch()` writes `.sync/fetched.json`: the time, and the synced point (the clock at a complete fetch with nothing outstanding; otherwise the older point is kept). The first fetch that delivers anything starts the clock (`noteFetchStarted`, synced point `.zero`), so a device whose fetches keep breaking off still goes stale a horizon later. `isStale` is true when the mark is older than the horizon; a device that never received anything is not stale. GC refuses to run while stale.
- **Stale prune:** after a full refetch with no error, `pruneAfterFullRefetch(serverKeys:)` drops a page, chunk element or library item the server no longer has when nothing of it is still to send here, or when its liveness was written before the synced point. **Rule (b):** unsent work on a record the server lost stays, under its own id only when it was created after the synced point (no other device knows the id); otherwise under new ids (a page as a copy in its place, elements where they were). With synced point `.zero` all such work is copied. `GCReport.copied` lists the ids renamed this way. A notebook the server lost entirely goes through the purge keep test against the synced point (a recovered copy keeps unseen work).
- **Server lost its data:** if the refetch found no notebook record while this device knows one was there (a sent, unpurged notebook, or an empty server when a library item was sent), the server was reset or emptied. Nothing is dropped; every key is marked pending and sent again (`GCReport.serverLost`).
- **Adapter:** `didFetch` (CKSyncEngine `.didFetchChanges`) with nothing held: prune if refetching, `noteCompleteFetch`, GC if the last one (`cloud/gc-at`) is a day old. A zone fetch that ended with an error (`.didFetchRecordZoneChanges` with an error → `CloudEvent.zoneFetchFailed`) makes the next `didFetch` incomplete: no prune, not fresh, no GC, and the refetch continues. `start()` on a stale device forgets the engine state and sets `refetching`; `nextBatch`/`nextDeletes` return nothing while refetching or stale. A running engine that is stale at `didFetch` restarts that way. A zone reset cancels the refetch (everything is pending then). The `signIn` that CKSyncEngine sends when it starts with no state does not: the refetch goes on.
- **Engine identity:** `handle(_:from:)` ignores events from an engine that is no longer current, and `nextBatch(_:from:)`/`nextDeletes(_:from:)` give nothing to one, so a replaced engine never moves keys in flight. A fetch held only by a full inbox restarts the engine from the saved state at the first `didFetch` with the inbox at most half full.

## Building a notebook from records (ADR-015)

`applyIncoming(_:sliceSize:)` is async. It sorts records by rank, then key, and merges them in slices of 50, with one search-index write per slice and `Task.yield()` between slices. Per notebook zone, the first branch that fits wins:

1. **Library zone:** joined into `library.json` (see "Library zone").
2. **A purge record:** see "Purge". Records of a purged notebook are consumed and their keys queued for delete.
3. **A notebook this device has** (open or on disk): `SyncMerge.apply`, then save.
4. **A package that can't be read:** held, never overwritten.
5. **A new notebook with its Notebook record in the batch:** built. The package is staged in `Notebooks/.incoming-<id>`: `notebook.json` from the Notebook record with an empty sync block, then `SyncMerge.apply` of every record, then save, then one rename into place. A failure removes the staging folder and holds the records; a crash leaves a staging folder that `load()` removes. A trashed Notebook record arrives in the trash.
6. **Otherwise:** held, "waiting for the notebook record".

`IncomingResult` reports `materialized` (notebooks built), `purged`, `recovered` (purged id -> its copy) and `libraryChanged`, as well as `applied`, `held`, changed pages and trash notices.

## Library zone (ADR-015)

Folders, tags and smart folders sync as per-field LWW registers with tombstones, like notebook fields.

- **Fields.** Folder: `name`, `parent`, `color`, `symbol`, `deleted`. Tag: `name`, `color`, `deleted`. Smart folder: `name`, `query`, `deleted`.
- **Stamps** live in `library.json`'s `sync` block (version 3). A `library.json` of any other version is refused; nothing is upgraded.
- **Merge.** `applyLibrary` joins each incoming item with the local one and writes `library.json` once per slice. While `library.json` can't be read, library records are held and none are built.
- **A deleted folder never deletes notebooks.** The notebook's membership register is untouched; `folders` hides dead folders and a notebook whose folders are all dead shows at the top level.
- **Cycles.** Two devices can move folders into each other. `folders` shows a folder whose parent is dead, missing or on a cycle at the top level. The stored parent stays as merged, so a later move still merges.

## Purge (ADR-015, ADR-016)

"Delete forever" (`purgeNotebook`) is final. The automatic 30-day purge counts from when this device first saw the notebook trashed (`.sync/trash-seen.json`, never synced), not from the synced `trashedAt`, and it purges only if the notebook itself, not just the index, is still trashed.

1. **The tombstone.** A `PurgeState` records the purge stamp and `seen`: for every record of the notebook (`"<kind>/<name>"`: notebook, each page, each `inkChunk/<page>.<chunk>`, each recording and card, live or deleted), the newest stamp the purger held from each replica. A record travels whole, so holding replica R's stamp s in it means holding every write R made to it up to s; the test doesn't depend on clocks. Two purges of one notebook keep the one with the smaller stamp, so every device checks against the same snapshot.
2. **Order on the purger:** `.sync/purged.json` is written first; then the notebook's pending keys are dropped, every known record key is queued for delete, the `purge` key is marked pending, the outbox is persisted, and the package is removed. A crash after step one is finished at the next `load()`.
3. **A purged id is never built again.** `outgoingRecords` builds only the purge record for it; incoming records of it are consumed and queued for delete.
4. **On a receiving device**, before removing its copy, the keep test (`keepReasons`) looks for work the purger never saw. A local stamp s in record K is unseen when `s > seen[K][s.replica]`:
   - `outstanding`: keys of that notebook still pending or in flight here (taken from before the batch merged);
   - `chunk`: an unseen element write (z-order, geometry, style, text; an erase is not work), or a page file that can't be read;
   - `unknownPage`: a page not in `seen`;
   - `pageContent`: an unseen page order, size or paper write (not the page's `content` register: the purger's own later write replaces it);
   - `fields`: an unseen title, cover, page size or paper, a restore from the trash (the trash register of a live notebook), or any unseen write to a live recording or card. (A device that restored a notebook the purger auto-emptied from its trash keeps a copy.)
   - an `audio.json` or `study.json` that can't be read (or is newer) counts as `fields` too. The copy can't read it either, so the purge is held and nothing is deleted;

   **Order.** A purge of a notebook this device has runs after every other record of the batch, in all slices. If any record of that zone came back held, the purge is held too. A purge of a notebook not on this device runs first, so its records are consumed.

   If any fires, the device first makes a `"<title> (Recovered)"` copy under a new id (`duplicateNotebook(_:title:recovering:)`: live and trashed pages, tags, links, bookmarks, live recordings and cards; a missing asset file is skipped), which syncs as a new notebook. Then it removes the package and queues deletes, like the purger.
5. **Spurious copies** are possible (several devices holding the same unseen work, an unseen write the purger also overwrote, or a pending full resend). They never lose anything.
6. **An open notebook.** `removePackage` marks the document deleted; from then on every tracked edit throws `notebookDeleted`. The app closes the editor and opens the recovered copy if there is one, with a notice saying why.
   **In the app.** `SharedLibrary.handleIncoming` turns `recovered` into a library banner: "“<title>” was deleted on another device. Your changes were kept in “<title> (Recovered)”.", with Open (opens the copy) and Dismiss; several at once share one line ("Your changes to 3 notebooks deleted on other devices were kept in copies.") with a Show menu of the copies. VoiceOver announces it. The original title is the copy's title without " (Recovered)" (the purged notebook is gone by then); a renamed or deleted copy updates or drops its notice. Notices live in memory only: after a relaunch the copy is still in the library, unexplained. Copies made by a stale prune (`GCReport.recovered`, ADR-024) reach `onIncoming` the same way. Notebooks built from records (`materialized`) get no notice. The DEBUG launch argument `-MarginRecoveredNoticeTest YES` (`-MarginRecoveredNoticeCount 1...3`, with `-MarginUITestReset`) purges local notebooks after copying them and feeds the result through `handleIncoming`, so UI tests (`SyncNoticeUITests`) cover the banner without an iCloud container.
7. **An unreadable `purged.json`** (present but not decodable) sets `purgeListUnreadable`: records of notebooks not on this device are held instead of built, purges are held, the file is never overwritten, purge keys stay pending, and the coordinator shows a problem.

## CloudKit adapter (`MarginCloud`, ADR-014)

A separate library target, so MarginCore stays CloudKit-free. Code: `MarginCore/Sources/MarginCloud/`. Tests: `MarginCore/Tests/MarginCloudTests/` (no iCloud needed). The core side is `SyncPort.swift`: `outgoingRecords(for:)`, `applyIncoming(_:)` and `allSyncKeys()`, plus `SyncTracker.beginSend`, `acknowledge` and `requeue`.

**Mapping (`CloudRecords`).**
- One custom zone per library, `Margin`, in the private database.
- Record name `<key.zone>/<kind>/<key.name>`; record type = the kind. A name this build can't parse (a kind from a newer build) is kept, never dropped.
- Fields: `schema` (Int64), `payload` (bytes), `payloadAsset` (CKAsset), `file` (CKAsset).
  - A payload of at most 700,000 bytes goes in `payload`; a larger one is written to `.sync/cloud/spill/` and sent as `payloadAsset` (a record holds at most 1 MB). The other field is always cleared.
  - Asset records carry their bytes in `file`.
- System fields (id, type, change tag) are archived with `encodeSystemFields` and cached per notebook in `.sync/cloud/fields/<key zone>.plist`. The next save of a record is built on its cached fields, so it carries the right change tag.

**Files** (all in `<library>/.sync/`, next to `library.json`, written atomically):
- `pending.json`, `clock.json` and `launches.json` (core);
- `refetch` (core): present after a repair until the engine starts over (adapter rule 8);
- `cloud/engine-state.json`: CKSyncEngine's `State.Serialization`, written on every `stateUpdate`, after the fields cache it goes with;
- `cloud/fields/`, `cloud/inbox/` (records not merged yet), `cloud/spill/` (large payloads on their way out, cleared at start);
- `cloud/account-changed`: present after a switch of account until `adoptCurrentAccount()`; `start()` refuses to sync while it exists.
- `cloud/account`: the user record name of the account this library last synced with. Kept on sign-out, removed by `adoptCurrentAccount()`.

**`SyncCoordinator`** (`@Observable`, main actor) drives an engine through `CloudEngine`, a six-method protocol (`addSaves`, `removeSaves`, `saveZone`, `fetchChanges`, `sendChanges`, `cancel`). `CloudKitEngine` wraps CKSyncEngine and turns its delegate events into `CloudEvent` values; tests use a fake.
- **Send (rule 1).** `nextBatch` takes the engine's pending ids that are still pending in the tracker, in rank order (so a Notebook record goes before its pages), at most 100 records and about 1.5 MB per batch, counting payloads (inline or spilled) and asset files; a bigger record goes alone. On `limitExceeded` the record limit halves until the next start. A sidecar file that can't be read (or is newer, ADR-005) holds only its own recording or card keys. `outgoingRecords` saves each notebook first. Built keys move to `inFlight`, and `pending.json` is persisted before the batch is returned. A key whose record is `nil` (purged here) is cleared. A key that can't be built right now stays pending and is offered again by the next `schedule()`.
- **Acks (rule 4).** Saved records: store their system fields, `acknowledge`. An edit made during the send stays pending. Records never answered go back to pending at `didSendChanges`.
- **Conflicts (rule 2).** On `serverRecordChanged`, merge the server copy, save, take its tag only if it merged, keep the key pending, send again. An asset record (named by its hash) just takes the tag and is acknowledged. `serverRecord` never has asset bytes, so a payload sent as an asset waits for the fetch, which offers it again.
- **Fetch (rule 3).** Records are merged and saved, and their tags taken, before the handler returns, so the engine state that follows never runs ahead. A record that can't be merged yet (its Notebook record hasn't arrived, a newer schema, an unreadable package) is parked in the inbox (its asset file moved, not copied) with its system fields, which are taken when it merges. Parked records of zones that can now be merged (or that have a parked Notebook record) are retried after every fetch, and all of them at start, reading the inbox inside `applyQueue`; asset files with no parked record are removed at start. The inbox holds at most 20,000 records or 512 MiB (`RecordInbox.limit`); when full, the record is not parked and the fetch is held as below, so it is fetched again later. A record that can be neither read nor parked (an asset not downloaded, a missing field, a full disk) stops the engine state from being saved for the rest of the session and shows `error(other)`: the state on disk predates it, so the next start fetches it again. A record that never becomes readable is fetched again at every start. `onIncoming` reports changed pages, trash notices, built, purged and recovered notebooks. Fetched deletions are ignored: the `purge` record is what removes a notebook. Applies are serialized (`applyQueue`), because `applyIncoming` yields between slices.
- **Deletes.** `nextDeletes` hands the engine the tracker's `pendingDeletes`, after the saves in the same batch. A deleted record, `unknownItem` and a missing zone clear the key; quota backs off; network errors keep it; anything else sets `error(other)` and stays pending; the next `schedule()` offers it again (no instant retry). Pending deletes and library keys count as outstanding in `status`.
- **Zone deleted, purged or reset**, or a save that fails with `zoneNotFound` / `userDeletedZone`: drop the fields cache, save the zone again, mark every key pending (`allSyncKeys`), send.
- **Account.** Account events carry the user record name, kept in `cloud/account`. Sign in: everything pending (once: a start with no state has done it already), unless a stale refetch is running. Sign out: stop, forget the engine state and fields, status off; local data, pending keys and the account stay. A different account, through `switchAccounts` or a `signIn` that names another user than `cloud/account`: stop with `error(accountChanged)` until the app calls `adoptCurrentAccount()`, which starts over with the new account; the stop survives a restart (`account-changed`). A start with no engine state while `cloud/account` exists (after a sign-out) waits for the `signIn` to compare: until then it makes no zone, sends nothing, and drops every other event (no merge, no state saved). If anything was dropped, a matching `signIn` starts the engine again. Check on a device: CKSyncEngine sends that `signIn` first.
- **Errors.** `quotaExceeded`: back off for CloudKit's retry time (or 15 min), status `error(quotaExceeded)`; the first `schedule()` after the backoff resends. Network errors: status `offline`; the engine retries. `offline` ends with fetched records, saved records or deletes, or a fetch that ends without a zone error. `unknownItem`: drop the cached tag and send as new. Anything else: status `error(other)`, and the next `schedule()` retries.
- **Status.** `SyncStatus.compute(isOn:outstanding:offline:error:)` is the one rule, for the library (`status`) and per notebook (`status(notebook:)`, from unacknowledged keys in that notebook): off, then error, then offline, then syncing if anything is outstanding, else synced.

**What the app does:** create one coordinator per library with the `CloudKitEngine` factory, call `start()`, call `schedule()` after saves, `syncNow()` to check for changes, show `status`, and ask the user on `error(accountChanged)`. `SharedLibrary` does this, but only when `Info.plist` has `MarginCloudContainerIdentifier`, which is not set yet: it needs signing and the iCloud container (backlog M4).

**Tests (`MarginCloudTests`).** Mapping round trips (inline, large payload as an asset, asset file, unreadable names), a system-fields round trip, the status rule, and the coordinator against a fake engine and server: two devices converging, a conflict (the cache ends with the server's latest tag), lost replies, an edit during a send, a deleted zone and a send to a missing zone, quota backoff, network errors, account changes (a switched account staying stopped across a restart, a sign-out followed by another account asking first, the same account resuming, a sign-in during a stale refetch keeping it), engine state handed back on restart, parked records kept until they merge, a backlog of 150 keys split into batches, `unknownItem` resent as new, an unreadable fetched record keeping the engine state before it, a stale device refetching and pruning before it sends with GC deletes reaching the server, a stale refetch broken off by a zone error pruning nothing until a fetch completes, a stale device that finds its zone deleted or emptied keeping everything and sending it again, a replaced engine getting no batches or deletes, a parked record taking its tag when it merges, offline ending with an empty fetch, a failed delete waiting for the next schedule, and a drained inbox restarting the engine from its saved state while the old engine's late events are ignored. Not covered yet: a server copy with a newer schema in a conflict, `needsFullResend`, a held asset record with a file parked and retried, and the real `CKError.serverRecord` and `CKRecord(coder:)` paths (they need a compiler and CloudKit, not the fake). The fake server keeps a record's version in its zone owner name, because only CloudKit can set a change tag.

## Older formats

There is no migration. Nothing has shipped, so each format keeps only its current version: a `notebook.json` (`Notebook.currentFormatVersion`) or `library.json` (version 3) of any other version is refused.

## Tests

| Test | What it shows |
|---|---|
| `Sync/ConvergenceTests.replicasConvergeUnderRandomEditsAndDelivery` | 3–4 real `LibraryStore` replicas, 500 random ops each. See the list below. |
| `Sync/ClockSkewTests` | A device two hours slow still wins with an edit made after it saw the other's. Concurrent edits converge on the higher stamp. Backward jumps and relaunches never lower stamps. The same holds for removing a page tag, and tagging a trashed page (even from a faster clock) never revives it. |
| `Sync/PortTests` | Building notebooks from records (four delivery orders, a failure at each staging step, a crash's staging folder, a newer schema, a trashed notebook), sliced merges, library merges, deleted folders, folder cycles, purge, a purge finished after a crash, and the keep test: sent ink, an unknown page, an unsent edit, a sent paper change, a sent flashcard and an unseen restore each make a copy, and don't with the part that catches it switched off. Past a purger's newer stamps (ADR-016): an unseen card, rename, recolour and text edit each make a copy; a purge in the same batch as unseen ink keeps it; nothing unseen makes no copy; an open editor refuses edits after a purge; an unreadable purge list holds unknown notebooks and is never overwritten. |
| `Sync/GCTests` | Tombstone GC through the writer (history keeps the erased stroke), outstanding records kept, purges collected, tombstones aging from when this device saw them dead, rule (a) for undo, trash and restore, check 1 (unsent ink on a page trashed past the horizon moves to a copy; a page another device revived stays put), and a stale device that prunes without losing unsent work, keeps a library when the server comes back empty (ADR-024). |
| `Sync/JoinLawTests` | Commutative, associative and idempotent joins for every state type, over 300 seeds. |
| `Sync/TrackerTests`, `Sync/RecordMergeTests`, `Sync/OrderKeyClockTests` | The parts. |

What the convergence test covers:

- **Ops:**
  - ink: draw, stroke erase, pixel erase (replace), lasso move, recolour, type or edit text, undo, redo;
  - pages: add, remove, move, duplicate, insert PDF, rotate (a quarter turn either way or a half turn of a live plain or PDF page, one undo step; the turn then meets undo and redo, version restores, partial delivery, relaunches, trash and duplicates through the other ops; check (j) counts a page's size and PDF turn as one field);
  - notebook: rename, favourite, trash, restore;
  - organisation: page tags (editor, or the closed path on any live or trashed page), add or remove a link (to a live, trashed or missing target), delete a tag (once per replica);
  - library: create, rename, move (concurrent moves can make a cycle across devices) and delete folders, move the notebook between folders; create, edit and delete smart folders; edit tags;
  - scratch notebooks: create (at most 3), draw strokes and recolour existing ones (a unique colour per write), add cards with unique fronts, purge one late in the run (the purger first adds a card of its own, so it holds newer stamps);
  - sync and lifecycle: save, partial send, partial fetch (random prefix, shuffled, with duplicates), relaunch with or without saving, clock jumps forwards and backwards, and a stale refetch that first breaks off on a zone error after a random prefix (maybe none) of the records (the `[sync]` line counts them). Held records are parked and retried on every fetch (resolvable zones and zones with a parked Notebook record), and all of them at relaunch, as the adapter does.
- **Starting point:** replicas start with clocks up to an hour apart. The shared start is uploaded before any op, and every replica starts with all its keys pending. Replicas from the third on start with no notebook and build it from records.
- **After quiescing, it checks:**
  - (a) no created id is missing anywhere;
  - (b) every stroke no replica removed is live;
  - (c) no page is lost or listed twice, and live and trashed pages don't overlap (sync rules M1–M5);
  - (f) every page tag or link some replica added and no replica ever took off is on every replica;
  - every record a converged replica would build (`RecordMapper.allKeys`) is on the server, with the same value, and the server holds no other records;
  - canonical JSON (minus local-only dates) is identical on every replica, and on a fresh, empty device that fetched everything from the server. It is checked again after a relaunch;
  - (g) the same library everywhere; nothing made missing, nothing never deleted dead;
  - (h) the same notebooks with the same content everywhere;
  - (i) every stroke's final colour and every card the purger never saw survive in a live notebook on every device, and the purged id is gone everywhere;
  - (j) nothing tombstone GC or a stale prune dropped (or renamed, `GCReport.copied`) is live again anywhere under its own id; the `[sync]` line reports how many came back (`revived`), which must be 0 (the run's `horizon` op moves every clock past 90 days once and collects; after quiescing, every replica moves past the horizon again, collects, and quiesces). (a), (b), (c), (f), (g) and (i) skip what GC dropped.
- **Proof the checks work:** they catch a cloud that overwrites on conflict.
- **Failures** print the seed and the path of the op log.
- **Undo beside another device:** `undoBesideAnotherDeviceMatchesTheModel` checks every element an undo puts back against a plain model. `MARGIN_UNDO_RUNS=<n>` runs n seeds per row (default 12; 80 take about 20 s), `MARGIN_UNDO_START` moves the seeds.
- **Undo mix:** `MARGIN_SYNC_MIX=undo` picks edits, version restores and undos far more often. With the usual mix the undo bug after a version restore showed about once in 150–300 runs; with this one about once in 8.
- **More seeds:** set `MARGIN_SYNC_SEEDS=<n>` (default 2; keep n <= 16). 12 seeds take about 90 s and 16 about 120 s in a debug build. `MARGIN_KEEP_OFF=outstanding,chunk,pageContent` switches parts of the keep test off (comma-separated); with those three off, (i) fails on several seeds; with only `fields` or only `chunk` off, (i) fails on at least one of 16 seeds (unseen cards, unseen stroke colours). `outstanding`, `unknownPage` and `pageContent` alone are rarely needed by random runs, so each part also has a targeted test in `Sync/PortTests`. A failing seed's messages are appended to its op log as `FAILED:` lines.

**Reproducing a failure.** The seed fixes the op sequence. Replica ids, chunk ids, new UUIDs and page-key jitter are still random, so use the op log, not just the seed.

## Performance (debug build, Apple silicon)

| What | Budget | Measured |
|---|---|---|
| Build every record payload for a 5k-stroke × 100-point page (67 records) | < 1.5 s | 0.22–0.31 s |
| Decode + merge one 256 KiB ink chunk into a 5k-stroke page | < 150 ms | worst 8–10 ms |
| Merge two diverged 5k-stroke pages (65 chunks) | — | 0.42–0.51 s, then a 0.3 s save |
| Track one stroke add on a 5k-stroke page (whole `apply`, tracker included) | < 5 ms tracker | worst 3.1–3.3 ms. The test asserts < 50 ms, so a slow debug run doesn't flake. |
| Open a 500-page notebook | — | 13 ms (unchanged) |

## Known limits

- **Tombstone GC** (ADR-024, below) keeps a partly dead ink chunk's tombstones, reads every page file daily, and drops a collected trashed page's history. A device asleep past 90 days refetches everything. Also:
  - A record a stale device holds that neither it nor the server made (it came from a third device that has since collected it) can end up as a duplicate copy.
  - Something created after the synced point, sent, and collected elsewhere while every complete fetch here still had something outstanding comes back under its id (per-key "the server had it" state would close this).
  - A purge of every notebook, all collected, looks like the server losing its data: everything is sent again.
  - A first start or a backup restore without `.sync/` resends everything.
  - Check 1 does nothing if `server-dead.json` is lost (a cache). Rule (a) does not cover a page size or paper change.
  - **Check 1 can fire too early.** It judges the trash by its stamp's age. A trash stamped long ago but uploaded late (or a page another device still holds live, unaware of the trash, and then trashes or restores again with a fresh stamp) is copied and its server record deleted while that other device still edits it; its next send brings the page back under its own id. Nothing is lost and devices converge, but check (j) fails on about 1 in 12 op sequences other than the 12 defaults (convergence seeds with a shifted random stream). The server record's upload time would tell; per-key "the server had it since" state is the likely fix.
  - **Purged scratch notebook, check (i):** once, on a shifted sequence, two stroke colours the purger never saw were lost after their strokes had been collected or pruned. Not yet explained.
- **Tag names can repeat** after two devices create the same tag at once; tags are not merged by name.
- **Recovered copies can repeat** when several devices hold the same unseen work at a purge.
- **Merged tags stay merged.** Renaming a tag to another tag's name merges them (`renameOrMergeTag`). The merged id → survivor map is kept in `.sync/twins.json`, and `applyTagAliases` re-points references that arrive later, after every fetch.
- **A purge waits** while any record of its notebook is held (for example a newer schema), until that record merges.
- **A full inbox** holds the engine state until it is at most half full again; then the engine restarts from the saved state (ADR-024).
- **Parked newer-schema records** are decoded again on every fetch of a notebook that can be built.
- **Undo after a merge** skips what another device changed since (ADR-017); on a live element, a remote write of exactly our value reads as ours.
- **Merging runs on the main actor**, in slices of 50 records with a yield between them. One slice of large ink chunks can still take a few hundred ms in debug.
- **Text.** Concurrent edits to one text box: one whole text wins, not a character merge.
- **A turn vs concurrent ink (ADR-028).** Element registers know nothing about turns, so ink another device writes or moves while the page turns, or an undo that puts ink back over a remote turn, keeps the old orientation and can sit wholly beyond the turned page's edge. Stamp order can't fix it (a hybrid clock can't tell "written without seeing the turn" from "written after it"), so nothing turns or drops it on its own: every device holds the same ink, `PageRotation.offPageElements` lists the same elements everywhere, the editor says "Some ink is outside this page", and `NotebookDocument.bringInkOntoPage` turns it on as an ordinary synced edit. Tested by `RotateZoomTests.inkWrittenAtTheSameMomentAsATurnIsShownAndBroughtBackOnEveryDevice` and `anUndoThatMeetsARemoteTurnIsShownAndBroughtBack`.
- **Notebook trashed while it is open** (`LibraryStore.closeTrashedEditor`, THE-25). Trashed on this device: its editors close, and committing an open text box doesn't bring it back (it is trashed again after that edit). Trashed on another device: the text is a newer edit and wins, so the notebook stays open and live; without one it closes, but not before a running stroke or recording ends. The window says that it waits for the recording, and says where the notebook went also when the user put it away meanwhile (`TrashedInWindow`). It is never trashed again on another device's behalf, which could override a restore or ink that hasn't arrived.
- **Page trash vs a concurrent edit.** Stamp order decides. When the trash wins, the other device's new strokes are kept on the trashed page but are not visible. Since milestone M5 there is a way back: `SyncMerge.apply` returns `trashNotices` (pages a merge trashed, or changed while trashed), and `NotebookDocument.restoreTrashedPage` or restoring a version of the page brings it back as one synced, undoable edit. The editor shows the notice. The convergence test checks (d): a never-removed stroke off a live page sits on a page some replica got a notice for, unless every replica trashed that page itself (then no merge trashes it, so no notice is due).
