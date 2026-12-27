# Organisation core (M6)

Page tags, links between pages, a library-wide tag view, and smart folders. The App presents these through
tag pickers and sidebar results, a smart-folder rule editor, link badges, and backlinks. Decision record:
ADR-010 in `decisions.md`.

Links can be created from a page menu or a lasso selection. Use the lasso or text tool to follow them;
drawing tools leave link areas available for ink. Broken links show their reason. Selection-created links
stay at their original page position when the ink moves, matching the core metadata model below.

## The model

| Thing | Where it lives | Notes |
|---|---|---|
| Notebook tags | `Notebook.tagIDs` (unchanged) | One register per tag in `NotebookSyncMeta.tags`. |
| **Page tags** | `PageInfo.tagIDs: Set<Tag.ID>` | One register per tag in `PageMeta.tags`. A page's own tags; it does not inherit its notebook's. |
| **Links** | `PageInfo.links: [PageLink]`, sorted by id | `PageLink{id, rect, target}`. `rect` is the tappable anchor on the source page, in page points. `target` is `LinkTarget{notebookID, pageID?, rect?}`: a notebook, a page, or a spot on a page. One register per link id in `PageMeta.links` (on = present). |
| Tags | `library.json`, `Tag` | Deleting a tag leaves a tombstone (`Tag.deletedAt`). `LibraryStore.tags` lists live tags only. |
| **Smart folders** | `library.json`, `SmartFolder{id, name, query, createdAt, modifiedAt, deletedAt}` | A saved `LibraryQuery`. Deleting leaves a tombstone. |

Links are **not** canvas elements. They are page metadata, so an eraser never removes them. Since ADR-019 they still
follow the ink: a lasso move or resize carries every link whose anchor's centre is inside the selection (padded 5 pt),
in the same undo step (`PageEditing.links`, `NotebookDocument.apply(_:to:links:)`). Page history records the page's
links with each version; restoring a version brings them back (a version from before links were recorded leaves them
alone). Duplicate and restore-as-copy copy them with new link ids.

**Sync rule M5.** `info.tagIDs` and `info.links` are exactly the `on` registers in `meta`, links sorted by id
(`UUID.precedes`). Checked by `checkInvariants` in every sync test.

## The library index

The index gains two fields per notebook summary:

- `annotatedPages`: live pages that carry at least one tag or link, with their index, tags and links. Not every
  page: a full page list for 5,000 notebooks × 50 pages would add about 9.5 MB.
- `hasPDF`: any live page sits on a PDF.
- `trashedPageTagIDs` (internal): tags on trashed pages, so `deleteTag` finds every notebook to strip without
  opening any.

An older index fails the version check and is rebuilt from the packages. `library.json` stays the source of truth
for tags and smart folders; `index.bin` stays a cache.

**Unsaved documents.** Every query runs over `currentSummaries`: the saved summaries with each unsaved open
document laid on top, so a page tagged a second ago shows before the autosave.

## Queries

`LibraryQuery` is a list of rules, all of which must match (AND). `LibraryQueryEvaluator.evaluate` is a pure
function over summaries; `LibraryStore.matches(_:search:)` calls it.

| Rule | JSON `type` | Matches |
|---|---|---|
| `.tagsAny(ids)` | `tagsAny`, `tags` | a notebook or page carrying any of them |
| `.tagsAll(ids)` | `tagsAll`, `tags` | a notebook or page carrying all of them |
| `.folder(id, includeSubfolders:)` | `folder`, `folder`, `subfolders` | notebooks in that folder (and its live subfolders). A deleted folder matches nothing. |
| `.favorite(Bool)` | `favorite`, `value` | notebooks |
| `.modified(DateRange)`, `.created(DateRange)` | `modified` / `created`, `from`, `to`, `lastDays` | notebooks. `lastDays` replaces `from` with now − days × 86,400 s. |
| `.hasPDF(Bool)` | `hasPDF`, `value` | notebooks |
| `.text(String)` | `text`, `text` | notebooks whose title or any page matches in the search index (page text includes bookmark titles). No index passed: matches nothing. |
| `.unknown(JSONValue)` | anything else | never matches. Kept byte-for-byte so an older build doesn't destroy a newer rule. |

- **Results.** `LibraryMatches{notebooks, pages, needsNewerApp}`. Notebooks are newest-modified first. Pages are
  candidates only when the query has a tag rule, and are listed by notebook, then page index.
- **Unknown rules.** A query with any unknown rule returns nothing and sets `needsNewerApp`, rather than a
  partial result. A rule whose known type has a bad field also decodes as unknown.
- **Deleted tags** are ignored everywhere: rule tag ids are intersected with live tags, and `PageMatch.tagIDs`
  lists live tags only.
- **Never change what a rule type means.** A new meaning needs a new `type` string; old builds then see it as
  unknown instead of misreading it.

## API (`LibraryStore` unless noted)

| Call | What it does |
|---|---|
| `NotebookDocument.setTags(_:forPage:)`, `setLinks(_:forPage:)` | Undoable, stamped, synced. Live pages only (`pageNotFound` otherwise). No-op when unchanged. `setLinks` dedupes by id (last wins). |
| `setPageTags(notebookID:pageID:_:)` | The tag view's "untag": works on closed notebooks and on live or trashed pages. Stamped and synced, not undoable. |
| `setBookmark(notebookID:pageID:_:)` | The same closed path for a page bookmark (`""` untitled, nil clears; ADR-012). Used by Remove Bookmark on a library search result. Stamped and synced, never revives a trashed page, not undoable. |
| `matches(_:search:)` | Runs a query. Pass a `SearchIndex` for `.text` rules. |
| `createSmartFolder`, `updateSmartFolder`, `deleteSmartFolder`, `smartFolders` | Saved queries in `library.json`. Delete leaves a tombstone and bumps `modifiedAt`. |
| `deleteTag(_:)` | Tombstones the tag, saves `library.json` first, then strips the tag from every notebook and page that has it, through stamped writes, with one `index.bin` write at the end. |
| `backlinks(to:page:)` | Links from live notebooks pointing at a notebook (or one of its pages). From the index; opens nothing. |
| `state(of:)` (async) | `LinkState`: `.ok(pageIndex:)`, `.notebookTrashed`, `.pageTrashed`, `.purged` (deleted for good, from `purged.json`), `.notSynced` (not here while a fetch is under way: records arrived since the last complete fetch), `.notFound` (not here after a complete fetch), `.unreadable`. A page target reads one `notebook.json` off the main actor when the notebook isn't open. |
| `SearchIndex.matchingPages(query:)` | Every (notebook, page) that matches, no limit. A title match maps the notebook to an empty set. |

## Sync

Tag and link writes stamp only the ids that changed (S3: observe the old stamps, tick once). They mark the Page
record pending and never raise the page's `content` stamp, so tagging a page another device trashed never brings
it back. Both the open-document path (`didApply`) and the closed path (`didChangeClosed`) do this, for live and
trashed pages. Details in `sync.md`.

Folders, tags and smart folders sync through the `Library` zone (`sync.md` "Library zone").

## Performance (debug build, Apple silicon)

5,000 notebooks × 4 pages, about 10% of pages tagged with 1–2 of 50 tags, 2% with a link
(`OrganisationTests.tagFilter5000Notebooks`):

| What | Target | Measured |
|---|---|---|
| Tag view (`tagged`) p95 of 20 | < 50 ms | 3.5–4.1 ms |
| 3-rule query (tagsAll + favourite + modified last 30 days) p95 | < 50 ms | 3.4–3.6 ms |
| Library load from the index (JSON, before ADR-034) | — | 82–91 ms |
| Library rebuild from 5,000 packages | — | 0.88–0.91 s |
| Index size (JSON, before ADR-034) | — | 2.6 MB |
| One tag over 200 pages in 20 notebooks | single view | 0.2 ms |

The evaluator is a linear scan over summaries. If libraries grow past ~50k notebooks, add an inverted tag index
built at load.

## Known limits

- **Links don't follow erase, cut, paste or reflow**, only a lasso move or resize (ADR-019).
- **`.notFound` is a best guess.** It also covers a target its device made but hasn't uploaded yet (the next fetch
  fixes it) and a page deleted for good whose tombstone GC collected (ADR-024). `fetchUnderway` is in memory, so
  right after launch an absent target shows not found until the first fetch delivers. The link chip re-checks when
  the target notebook's summary changes, not when a fetch completes.
- **`.text` rules** fetch every match with no limit.
