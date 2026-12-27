# Search

The milestone M3 core lives in `MarginCore/Sources/MarginCore/Search/`. Why SQLite + FTS5 and why PDF text comes from OCR: ADR-007 in `docs/decisions.md`.

| Piece | Job |
|---|---|
| `SearchIndex` | `<root>/search.sqlite`: FTS5 text plus per-word boxes. Thread-safe. A rebuildable cache. |
| `TextElement.searchWords` | Typed text → words with their boxes, from the layout the page is drawn with (guessed only in the Linux test build) |
| `HandwritingRecognizer` | Vision OCR → words with boxes in page points, plus Vision's other readings as hidden alternates. Used for ink and for PDF pages. |
| `SearchIndexer` | Per page: hash each source, skip unchanged ones, extract, upsert. |
| `SearchWorker` | Brings the index in line with the saved notebooks, one pass at a time: the changed notebooks, or all of them on launch. Answers the app's queries beside it. |
| `SimilarWords`, `SimilarTerms` | Similar-word matching for OCR text: the weighted edit distance and the in-memory trie of OCR terms (ADR-026). |

## API in one screen

```swift
let index = try SearchIndex(rootURL: library.rootURL)        // creates search.sqlite, or starts it empty if damaged
let indexer = SearchIndexer(index: index)

try await indexer.indexPage(notebookID:, page: PageInfo, content: PageContent, pdfURL: URL?)
try indexer.indexTitle(notebookID:, title:)
try await worker.reconcile(root:, summaries:) { done, total in … }   // SearchWorker: every changed notebook; cancellable through its Task

try index.remove(notebookID:)      // trash or purge
try index.remove(pageID:)          // page deleted

let hits = try index.search(query: "budget \"next steps\"", notebookID: nil, limit: 50)   // matching: .similar by default
// SearchHit: notebookID, pageID (nil = title hit), source, snippet (AttributedString, matches bold), matchRects,
//            isSimilar (found through a similar word or a hidden alternate; listed after every exact hit)
// SearchSource: .title, .typed, .handwriting, .pdf, .bookmark; hasWordBoxes is false for .title and .bookmark
```

## How it works

1. **Four text sources per page**, plus one title row per notebook. Each source has its own row and its own hash, so typing in a text box never re-runs handwriting OCR, ink on a PDF page never re-reads the PDF, and renaming a bookmark re-reads nothing else.
   - **typed:** every `TextElement`. Each word's box comes from the CoreText layout `PageRenderer.drawText` draws, so the mark sits on the word (THE-111). A word broken over lines gets the box of its first piece. The hash covers what moves letters (size, font, bold, italic, alignment), not colours. Only the Linux test build, which has no CoreText, guesses the boxes.
   - **handwriting:** all non-highlighter strokes, drawn opaque black on white with no paper lines and no PDF, at 2 px per point (capped at 4096 px). Vision `VNRecognizeTextRequest` (`.accurate`, language correction on) reads the image. Each word's box comes from `boundingBox(for:)` and is converted from Vision's normalised, bottom-left space to page points, top-left. Colour is not part of the hash, so recolouring doesn't re-run OCR.
   - **pdf:** the backing PDF page is rendered with `PDFPageRenderer.preview` and read by the same recognizer. It runs once per backing page (hash = asset id + page index + size).
   - **bookmark:** the page's bookmark title (`PageInfo.bookmark`, ADR-012), split at whitespace (hash = the title). An untitled bookmark (`""`), a blank title or no bookmark has no row. Like title words, its words have no place on the page: they are stored as `.zero` and its hits have empty `matchRects`. No new schema and no `SearchIndexer.version` bump: a page simply has no bookmark row until its next pass. Ask AI and spellcheck read only typed, handwriting and PDF words.
2. **Hash, then skip.** `SearchIndexer.version` is part of every hash. Bump it when extraction improves, and every page is re-read on the next pass. `typedVersion` does the same for typed text alone, without reading handwriting again.
   - **Reuse before OCR** (`SearchIndex.reuseOCR`). When a page's handwriting or PDF hash changed, the indexer first looks for words already read from that exact content: a row on another page with the same hash (a duplicated page, a copy in another notebook; looked up through the `docs_hash` index), or a row removed or replaced lately. `upsert` and `remove` keep the last 64 removed OCR rows in memory, keyed by source and hash. So undoing a page delete, or undoing an ink edit, gets the old words back without running Vision again, and search has them on the next pass instead of after OCR. The hash covers everything OCR sees (indexer version, page size, ink or PDF page), so reused words are the words OCR would read. Memory only: after a relaunch, a page restored from Recently Deleted is read again. `docs_hash` is created on open when missing (no schema version bump; older builds ignore it). It is best effort: if creating it fails (disk full, busy), the file is kept and reuse falls back to a table scan, rather than the index being deleted and every page read again.
3. **Query parsing** (`SearchIndex.ftsQuery`).
   - Each word the user types becomes `"word"*`: a quoted prefix match, so `AND`, `OR`, `NOT`, `-`, `*`, `(` and `:` are just text.
   - Text in double quotes is an exact phrase. Straight and curly quotes both work, and an unclosed quote runs to the end.
   - Words with no letters or digits are dropped. An empty query returns no hits.
   - Words are combined with AND. Case and accents are ignored.
4. **Every occurrence.** `highlight()` marks each matched token in the row's text. Word *i* is the text after the *i*-th space, and its box is entry *i* of the row's `rects`. So a hit carries a rect for every match on that page (all prefix matches and every word of every phrase occurrence), not just the first.
5. **Checkpoint** (table `checkpoints`). After a pass reads a page's saved file and indexes it, it stores a stamp for that page. The stamp is the indexer version, the page size, the PDF backing, the bookmark title (a digest, only when the page is bookmarked) and the page file's modification time (ns), size and inode. The bookmark is in the stamp because it lives in `notebook.json`, not the page file: a bookmark set on a closed notebook (`LibraryStore.setBookmark`) or synced in is read on the next pass. Pages without a bookmark keep the stamps they had before bookmarks were indexed, so the first launch with this build re-checks only bookmarked pages. On the next run, a page whose stamp still matches is skipped without opening its file. Rules:
   - The file is checked *before* it is read. A file that changes mid-read keeps its old stamp, so it is read again next time.
   - A stamp is written only after the page indexed without error, so a failed page (for example, a missing PDF asset) is retried.
   - Stamps are keyed by (notebook, page) and flushed every 50 pages, so a pass killed mid-notebook keeps most of its work.
   - Every other write to a page's rows (`upsert`, `remove`) deletes that page's stamp in the same transaction. Rows from unsaved edits therefore can't hide behind an old stamp.
   - Missing or garbage stamps just mean a full re-check. Bumping `SearchIndexer.version` changes every stamp.
   - Every pass uses them, not only the one at launch: a changed notebook's other pages are skipped by their stamps, so nothing about them is kept in memory.
   - A `search.sqlite` of another schema version (`SearchIndex.schemaVersion`, 3) is deleted and rebuilt, like a damaged one. Nothing is upgraded in place, so all pages are read again, OCR included.
6. **Similar matches for OCR slips** (schema version 3, ADR-026). Handwriting and PDF text come from OCR, which slips a letter or two ("meeting" read as "meating"). Typed text and titles never get this.
   - **Hidden alternates.** Vision gives up to 3 readings of each line. The best one is the page's text. Where the 2nd or 3rd reading differs, its words are kept as alternates of the word they line up with (same position when both readings have as many words, else the most horizontal overlap). They sit in the FTS column `alt`, in the same slots as `text` (slot *i* follows the *i*-th space, alternates joined by `/`), so a match on an alternate maps to word *i*'s box. They are never shown: `words()` (AI, spellcheck, cards, reflow) and snippets only use `text`.
   - **Similar words.** Each unquoted query word of 4+ letters also matches OCR terms close to it. Cost is in half edits: an ordinary insert, delete, substitution or swap costs 2; a common OCR confusion costs 1 (`a/o`, `a/e`, `e/o`, `c/e`, `u/v`, `u/n`, `g/q`, `i/l`, `o/0`, `l/1`, `i/1`, `s/5`, and two letters read as one: `rn/m`, `in/m`, `cl/d`, `vv/w`, `ii/u`). Allowed: 2 for 4 letters (one edit), 3 for 5–6 letters (one edit plus one confusion, so "review" finds "reviou"), 4 for 7+ letters (two edits). At most 12 terms per word, closest first. Terms that start with the word are left out (the prefix match finds them).
   - **Where the terms come from.** Table `terms` counts the OCR rows holding each token of 3+ characters (text and alternates). `upsert` and `remove` keep it exact in the same transaction.
   - **Finding close terms.** In memory the terms are a trie of letters (`SimilarTerms`). A lookup runs the banded edit-distance table down the trie, one row per letter, so terms that share a prefix share the work, and it leaves a branch as soon as two rows in a row are over the limit. It returns exactly what comparing the word with every term would (a test checks this against a plain edit-distance table on random words). Comparing every term was the slow part before: about 1.6 s per slipped word at 10,000 pages in a debug build, because each of 110,000 terms ran its own table and debug builds don't specialise generic buffer access. The trie visits about 45,000 of 334,000 nodes for such a word, and its loop uses raw pointers only.
   - **Loading without waiting.** A `terms` table of up to 2,000 terms is read on the first similar search. A bigger one loads in the background: the app starts it when it opens the index (`prepareSimilarTerms`), and otherwise the first search does. The load puts 1,000 terms at a time into the trie under the index lock and pauses for half a millisecond in between, so searches and writes go on. Changes committed meanwhile go into the trie at once. Until it's done, searches still match hidden alternates but not similar words. Later writes update the trie when their transaction commits; a rolled-back write never reaches it.
   - **Order.** `search` first runs the exact query on the shown text only (`{text} : (…)`). Only if that leaves room under `limit`, it runs the loose query on handwriting and PDF rows: each word becomes `("word"* OR "slip1" OR …)` over both columns, quoted phrases stay `{text} : "exact phrase"`. Rows already found are skipped, the rest are added after the exact hits as `isSimilar`. So exact and prefix hits always come first.
   - **At most a few similar hits.** 5 when the query also has exact hits (the word is then read fine elsewhere, so loose matches are mostly other words that look alike), 20 when it has none. This cuts the noise the recall test measures (similar hits on pages without the word).
   - **Jump and highlight.** `matchRects` are the boxes of the matched words, so the jump lands on "meating". When only an alternate matched, the snippet is built from the shown words around that slot, with the word in that slot in bold.
   - **Exact everywhere else.** Smart folders (`matchingPages`) and Ask AI retrieval stay exact. A loose guess would add pages to a smart folder, or narrow the pages Ask AI reads.
7. **Cancellable OCR.** `HandwritingRecognizer.recognize` cancels the running `VNRecognizeTextRequest` when its task is cancelled and throws `CancellationError`. A cancelled run's results are never used, even if Vision finished at the same moment.

## How the app should schedule indexing

- **After an edit:** debounce about **2 s** after the last change to a page. Then snapshot `doc.notebook.pages[i]`, `try doc.content(for:)` and `doc.assetURL(ref.assetID)` on the main actor, and call `indexPage` from `Task.detached(priority: .background)`. Pass only those values, never the document.
- **Don't read the same ink over and over.** Someone writing saves every few seconds. The App's `SearchWorker` leaves a page's ink alone for 30 s after reading it (60 s in Low Power Mode, 120 s when the device is hot: `inkSpacing`). Typed text and bookmarks are still updated on every pass, and a page only waits while strokes were just added: when one that was read is gone or moved, or the index holds no handwriting for the page, it is read at once. The page stays pending and `inkWait` tells `SearchController` when to run the follow-up pass, so the last stroke is always read. Searching, smart folders with a text rule, Ask AI, reflow and Make Flashcards don't wait: they read the waiting pages at once. The library search pauses behind an open notebook (`LibrarySearchRun`).
- **Cancel the page's previous indexing task before starting a new one.** A cancelled call never writes. So a slow OCR of old ink can't overwrite the result for newer ink.
- **On launch:** once the library has loaded, run `SearchWorker.reconcile` in a background task. Pages whose launch checkpoint matches cost one `lstat`. Other pages cost a file read and a hash, and changed pages are re-extracted. Show `done / total` as progress. Results already work while it runs.
- **Unreadable files:** `SearchWorker` (in MarginCore) logs and skips a damaged page or notebook, indexes the rest, and retries what failed on its next pass. If no notebook changes, that pass starts by itself after a minute, then twice as long each time, up to an hour (`retryWait`). Index (SQLite) errors still stop the pass; when the error means the file is damaged, `reconcile` replaces it and starts over once.
- **On title change:** call `indexTitle`. It is cheap and synchronous.
- **On a bookmark change** (editor, `LibraryStore.setBookmark`, or synced in): call `indexPage` for that page after the save. `SearchWorker` does this already, because the page's stamp changed. Only the bookmark row is rewritten.
- **After a save:** call `indexPage` again for the pages that were saved. It is a no-op when nothing changed. A pass reads the saved files, so a long run that reaches a page with unsaved edits can index the older on-disk version. Indexing again after the save puts the newer version back.
- **Trash or purge a notebook:** cancel its pages' indexing tasks, then `remove(notebookID:)`. Restore from trash: `indexTitle`, then `indexPage` for each page, or let the next pass do it.
- **Delete a page:** cancel its indexing task, then `remove(pageID:)`. A task still running would otherwise write the page back as a ghost hit. Undo brings the page back, and its next index pass re-adds it (OCR words reused, see step 2).

## How a hit jumps to the exact spot

1. Group hits by `pageID` if you want one row per page (one page can have a typed hit and a handwriting hit). Show `snippet`: its matches have `inlinePresentationIntent = .stronglyEmphasized`, which SwiftUI `Text` draws in bold.
2. On tap, open `notebookID`, scroll to the page with `pageID` (nil means a title hit, so open at the first page), and zoom or scroll so the union of `matchRects` is visible. A bookmark hit has no rects: it just goes to the page. The App labels it "Bookmark" in the library results, where its menu has Remove Bookmark (`LibraryStore.setBookmark`, not undoable). The library search reads each hit notebook's notebook.json for page numbers anyway, and drops bookmark hits whose page has no bookmark there, so a removed bookmark never shows again while the index catches up.
3. Draw a highlight over each rect in `matchRects`. They are page points, origin top-left, the same space as ink. "Next match" walks the rects in order.

## Benchmarks

Measured with `swift test` (debug) on an Apple-silicon Mac. Other agents were building at the same time (load average ~25), so the spread is wide. The best runs are shown first.

| Benchmark | Result |
|---|---|
| Index 10,000 typed pages × 150 words (hash + extract + upsert through `SearchIndexer`) | 6.3–7 s quiet (0.63–0.69 ms/page); 12–23 s under heavy load |
| DB size at 10,000 pages | 40 MB (≈ 4.0 KB/page: text 1.4, FTS index 1.0, boxes 1.4) |
| Same, without `prefix='2 3'` | 37 MB; 2-letter prefix queries about 2× slower |
| Query at 10k pages, limit 20, whole words (40 queries) | p50 1.0–1.2 ms, p95 3.7–4.9 ms |
| Query at 10k pages, 2-letter prefixes (10 queries; nearly every page matches) | p50 9–13 ms, p95 9–13 ms |
| OCR one handwritten A4 page (4 lines, 111 strokes; render + Vision `.accurate`) | 80–120 ms warm, ~300 ms first call |
| Launch re-check, 1,000 unchanged handwritten pages (150 strokes each), index up to date | 4.2 s with no checkpoint (every page read + hashed) → 27 ms with the checkpoint (0 pages read) |
| Cancel a running OCR (dense page, ~100 ms run, cancelled a quarter of the way in) | stops 6 ms after cancel, nothing written |

These two rows are from 2026-11-15, debug build on a quiet machine. More results: `docs/benchmarks.md`.

**Similar matching at 10,000 handwritten pages** (`benchmarkTenThousandHandwritingPages`, `MARGIN_BENCH=1`). 150 words a page from a 5,000-word vocabulary; 6% of words are OCR slips and 3% carry an alternate, so the index holds tens of thousands of distinct OCR terms. CI runs it in its own step ("Search benchmark"), debug build, on the GitHub macOS runner. Numbers are CI numbers, not a quiet Mac or an iPad.

| Benchmark (CI, debug) | First version (run 43850629226): terms by length, every term compared | Trie, background load |
|---|---|---|
| Index 10,000 handwritten pages through `upsert` (incl. `terms` upkeep); DB size; OCR terms | 40.4 s, 54.6 MB, 109,500 terms | 31.6 s, 54.5 MB, 109,500 terms |
| First similar search of a launch | 1,997 ms (loaded the terms first) | 0.76 ms (starts the load) |
| Terms in memory (background, once) | (see above) | 265 ms after the first search |
| Whole words (exact hits fill the limit; no similar query) | p50 3.16 ms, p95 11.86 ms | p50 3.06 ms, p95 11.33 ms |
| One slipped word (no exact hit; similar query) | p50 1,609 ms, p95 1,994 ms (failed the 1 s check) | p50 18.67 ms, p95 23.13 ms (similar hit for 40/40) |
| Two slipped words | p50 2,680 ms, p95 3,765 ms | p50 24.66 ms, p95 46.28 ms |

Trie numbers: CI run 43855972366. The target is 100 ms p95; the test fails above 1 s, so a loaded runner doesn't fail CI. Expected after the trie: tens of milliseconds for a slipped word (a Python model of the same walk visits 43,000–57,000 nodes per query, one table row each, against about 20 times as many table cells before).

The target was "first result under 100 ms at 10,000 pages". Every query type meets it by a wide margin.

## Handwriting recall test

`HandwritingRecallTests.handwritingSearchRecall` (runs with `MARGIN_RECALL=1`; CI runs it as its own step on every PR, so its OCR load doesn't slow the timing tests) checks the milestone M3
acceptance target, at least 90 percent recall on 50 pages of printed-style handwriting, through the real path:
strokes, the OCR render, Vision, the index, and a search for each word as typed. A word counts only when a hit on its
page has a match rect on the word itself (and match rects must be about one word wide), so a prefix match of another word doesn't count. Recall is per distinct word on a page.

The pages are written by synthetic writers: single-stroke Hershey letters (public domain, `Fixtures/Handwriting`)
with per-writer size, slant, spacing, line tilt, letter jitter and a wobbly pen. 50 print-style pages (about 2,500
distinct page-words) are the target set; 10 joined-script pages are reported but not yet a target.

| Run | Print-style | Joined script | 60 pages OCR + index |
|---|---|---|---|
| CI, macos-26 runner, 2026-11-16 (exact only, before ADR-026) | 99.9% | 93.7% | 66 s (4 at a time) |
| CI, with alternates and similar words (run 43850629226) | 100% | 100% | |
| CI, with similar hits capped (5 after exact hits, 20 without; run 43855972366) | 100% | 100% | 58 s |

The test now prints recall three ways (`exact`, `+alternates`, `+similar`) and how many similar hits land on pages
where the word was never written (the noise similar matching adds). Noise per search: 2.4–2.6 before similar hits were
capped (run 43850629226); with the cap, 1.0 (print) and 0.9 (joined) (run 43855972366). It asserts print-style recall stays at 90% or more,
joined script at 93% or more, and that similar matching never loses a word exact matching found.

The joined-script letters are placed one by one with their own size jitter, so joins are often loose (gaps of 1–3 pt);
real cursive is harder. Joined-script misses were single-letter OCR slips ("meeting" read as "meating", "review" as "reviou");
similar-word matching (step 6 above) is aimed at them. Synthetic writers are neater than people: the number for real handwriting
needs 50 real Pencil pages with their text (blocked on the owner: write them on an iPad and export the notebook).

## Known limits

- **CJK:** unicode61 does not split Chinese or Japanese text into words, so those words only match from the start of a run. The fix is a different tokenizer (ICU, or the `trigram` tokenizer for those rows).
- **Similar matching is bounded on purpose.** Words under 4 letters, words with digits or punctuation, and quoted phrases are never matched loosely. A slip in a word still being typed ("meati" for "meeting") isn't found until the word is longer. A 4-letter word can pick up neighbours ("meet" finds "meat" and "melt"); they are labelled "Similar match" and listed last.
- **Alternates depend on Vision.** With language correction on, Vision's 2nd and 3rd readings are often the same text, so many lines add nothing. They cost a few bytes per differing word.
- **The `terms` table only grows with OCR text.** A big handwritten library may hold 50–100k terms; the trie is about 20 bytes a node (334,000 nodes, about 7 MB, for the 109,500 benchmark terms). Removed terms leave their nodes until the next launch rebuilds it.
- **Right after launch, a big library matches alternates but not similar words** until the terms finish loading in the background (265 ms at 10,000 pages on CI).
- **Ranking:** FTS5's bm25 counts the hidden alternates as part of a row's length, so a handwritten page that carries alternates ranks a little below a typed page with the same exact hit.
- **Long queries:** only the first 8 words of a query are expanded with similar words; the rest match as typed.
- **A rebuild reads every handwritten and PDF page again** (a new index file, or a new `SearchIndexer.version`): in the background, cancellable, resumed from checkpoints every 50 pages. About 100 ms of Vision a page, so roughly 15–20 minutes for 10,000 pages, with no throttling for battery or heat yet.
- **Typed-text boxes are estimates**, as described above.
- **Typed-only notebooks** use about 4 KB of index per page, which is over the "<5 % of notebook size" target. Handwritten pages are well under it.
- **Recall on real handwriting** is not measured yet. The milestone M3 acceptance test (50 handwritten pages with known text, ≥ 90 % recall) needs real samples. The tests here use font outlines traced as strokes.
