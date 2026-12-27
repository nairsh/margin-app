# Study tools, audio and AI (M7 core)

MarginCore's half of M7: audio synced to strokes, flashcards with spaced repetition, Ask AI (with summary and outline), and handwriting spellcheck. Everything here is pure logic or file storage that `swift test` covers. The App supplies the parts core can't import: the audio recorder and player (AVFoundation), the language model (Foundation Models or a cloud model) and the spelling dictionary (`UITextChecker` / `NSSpellChecker`). Decision record: ADR-013 in `decisions.md`. File layouts: `format.md`.

Code: `MarginCore/Sources/MarginCore/Study/` (audio, flashcards, spellcheck, sidecar files), `AI/AskAI.swift`, `Models/Settings.swift`.

## Audio synced to strokes

**Model.**
- `Stroke.startedAt: Date?`: when the stroke began. Optional and additive: older ink and older builds simply don't have it.
- `AudioRecording { id, assetID, startedAt, duration }`: the audio file is an ordinary asset (`assets/<sha256>`); the metadata lives in the package's `audio.json`. A recording belongs to the notebook, never changes once saved, and can only be deleted (a tombstone).

**API.**

```swift
// LibraryStore (main actor)
func recordings(in notebookID: UUID) throws -> [AudioRecording]                // live, oldest first
func addRecording(notebookID: UUID, fileAt: URL, startedAt: Date, duration: TimeInterval, id: UUID = UUID()) throws -> AudioRecording   // the same id twice saves once
func recoverRecordings(_ files: [RecordingRecovery.Found], live: Set<String>) -> RecordingSweep   // leftover files
func deleteRecording(_ id: UUID, in notebookID: UUID, at: Date = .now) throws

// AudioSync (pure)
static let tolerance: TimeInterval = 0.2
static func position(of: Stroke, in: [AudioRecording]) -> AudioPosition?               // which recording, how many seconds in
static func isVisible(_: Stroke, at: TimeInterval, in: AudioRecording) -> Bool        // follow mode
static func visibleStrokeIDs(in: PageContent, at: TimeInterval, in: AudioRecording) -> Set<UUID>
static func keyMoments(in: [PageContent], recording: AudioRecording, minGap: TimeInterval = 3) -> [StrokeMoment]
static func seek(tapAt: CGPoint, radius: CGFloat = 8, in: PageContent, recordings: [AudioRecording]) -> StrokeMoment?
static func pageVisits(in: [PageContent], recording: AudioRecording) -> [PageVisit]      // follow the page
static func writingPage(at: TimeInterval, in: [PageVisit]) -> UUID?
```

- `addRecording` hashes the file in 1 MiB pieces (an hour of audio is never loaded whole), copies it beside its final name and moves it into place. The source file is left where it was. Recording the same bytes twice stores them once.
- **Follow mode** draws ink without a `startedAt`, and ink written before the playback position; later ink appears as playback reaches it.
- **Key moments** are the first stroke written during the recording, then every stroke that starts after a pause in writing of at least `minGap` seconds (measured from the end of the previous stroke, using its last sample's `t`).
- **Tap to seek** picks the topmost stroke under the tap that was written during a recording.
- **Follow the page:** `pageVisits` lists where the writing went during a recording, in time order (a new visit each time a stroke starts on another page). `writingPage(at:)` is the page of the latest stroke that started at or before that time: it stays on that page through pauses and after the last stroke, and is nil before the first stroke. Overlapping strokes on two pages: the later-started one counts; equal start times break on stroke id, never on input order. Ink without a time or outside the recording is skipped.
- When recordings overlap (they shouldn't), the later-started one wins.

**Drift contract (acceptance: under 200 ms).** Ink and audio are matched by wall-clock dates, so core's arithmetic is exact. Drift can only come from how the App stamps the two dates:
1. Both dates come from the **same clock** (`Date()` on the same device).
2. `AudioRecording.startedAt` is the time of the **first captured sample**, not the time the user tapped record: take the recorder's actual start (e.g. `AVAudioRecorder.deviceCurrentTime` at `record()`, or the first buffer's host time converted to a date), not the button press.
3. `Stroke.startedAt` is the time of the stroke's first touch sample (the touch event's timestamp converted to a date), not the time the stroke is committed at pen-up.
4. `duration` comes from the saved file, not from a timer.

With those four rules the remaining error is the audio hardware's input latency (typically 5–20 ms) and the touch timestamp's resolution (under 10 ms). `AudioSync.tolerance` (200 ms) is the acceptance bound: a stroke up to 200 ms before the first sample or after the last still belongs to the recording, pinned to its start or end. The App's test for the bound: record while drawing at a known time and check `position(of:)` lands within 200 ms.

**Export.** Audio assets go into the bundle's `assets/` (kind `"audio"`, always included, even when PDFs are left out), with a bundle `audio.json` timeline (`format.md`). Strokes carry `startedAt`. Import restores the recordings (with new ids) when their audio file is in the bundle.

## Flashcards

**Model.**
- `Card { id, front, back, source: CardSource?, createdAt }`, where `CardSource { pageID, rect? }` points at the highlighted area.
- `Review { due, interval (days), ease, repetitions, lapses, lastReviewedAt }`: SM-2 state. A new card is due at its `createdAt`.
- One deck per notebook: the package's `study.json`.

**API.**

```swift
// Scheduler (pure; the clock is a parameter)
static func review(_: Review, grade: Grade, now: Date) -> Review    // Grade: again, hard, good, easy
static func due(_: [CardState], now: Date) -> [CardState]           // live, most overdue first

// HighlightCards (pure)
static func candidates(pageID: UUID, elements: [CanvasElement], words: [IndexedWord]) -> [CardCandidate]

// LibraryStore
func cards(in:) throws -> [CardState]                    // live, oldest first
func dueCards(in:now:) throws -> [CardState]
func addCards(_: [Card], to:) throws                      // known ids are left alone
func updateCard(_: Card, in:) throws                      // stamps only the fields that changed
func review(_ cardID: UUID, grade: Grade, in:now:) throws -> Review?
func deleteCard(_: UUID, in:at:) throws                   // tombstone
```

**Export.** Live cards go into the bundle's `cards.json` with their schedules; the source is a page number (`format.md`). Import gives them new ids, points the source at the new page and keeps the schedule.

**SM-2 as implemented.**
- **Again:** repetitions 0, interval 0, lapses + 1, ease − 0.2, due in 10 minutes.
- **Hard, good, easy:**
  - first interval 1 day for hard, 2 for good, 4 for easy (plain SM-2 gives 1 for all three, so the buttons looked the same, THE-121); second 3, 6 and 8 (hard: × 1.2 when that is more); then round(previous interval × ease), where hard uses × 1.2 instead of the ease and easy multiplies by another 1.3;
  - ease += 0.1 − (5 − q)(0.08 + (5 − q) × 0.02), with q = 3/4/5.
- The ease never drops below 1.3.
- Days are 86,400 s, not calendar days.

**Cards from highlights.** For each highlighter stroke, the candidate takes the words whose box centre is under the stroke (within half its width of its path). It reads them from typed text boxes on the page plus the words passed in (handwriting OCR and PDF text from `SearchIndex.words`). Two highlights that share a word merge into one candidate. The source rect is the union of the word boxes. The App shows candidates for the user to confirm, then calls `addCards`.

## Ask AI, summary and outline

**The gate.** `AISettings { aiEnabled, cloudAllowed }`, both **off by default**, stored per device in `<library root>/settings.json` (`LibraryStore.settings`, `updateSettings`). `AskAI.run` is the only path from notes to a model, and its first line is the gate:
- AI off: `AIError.disabled`. No note is read, no prompt is built, the provider is never called.
- A provider with `isCloud == true` also needs `cloudAllowed`, otherwise `AIError.cloudNotAllowed`.
- Retrieval (`AIRetrieval.context`) is internal, so the App can't build a prompt around the gate.
- The App uses `AskAI.gate(settings, isCloud:)` to decide whether to show any AI UI.

**API.**

```swift
protocol AnswerProvider: Sendable {
    var isCloud: Bool { get }
    func answer(prompt: String, context: AIContext) async throws -> AIAnswer   // must honour cancellation
}
enum AIScope { case selection(notebookID:pageID:rect:), page(notebookID:pageID:), notebook(notebookID:pageIDs:) }
enum AIRequest { case question(String), summary, outline }

static func AskAI.run(_: AIRequest, scope: AIScope, settings: AISettings, index: SearchIndex,
                      provider: some AnswerProvider, budget: Int = 12_000) async throws -> AIAnswer
static func AskAI.validate(_: AIAnswer, context: AIContext) throws -> AIAnswer
static func AIAnswer.fromMarkers(_ text: String, context: AIContext) -> AIAnswer   // "[2]" → citation of passage 2
```

**Pipeline:** gate → retrieval → cancellation check → `AIPrompt.build` → provider → cancellation check → `validate`. Summary and outline use the same pipeline; only the prompt's first line differs.

**Retrieval** reads the search index, so it covers typed text, handwriting OCR and PDF text, and the index must be up to date.
- **Passages** are windows of 60 words, typed text first, then handwriting, then PDF. Each passage cites its page and the union of its word boxes.
- **Selection scope** keeps only the words whose box meets the lasso.
- **Notebook scope with a question** ranks pages with an any-term FTS5 search (bm25) over the question's 3+ letter words and keeps only pages still in the notebook. If nothing matches, it uses page order. Inside the chosen pages, windows that hold a question word come first.
- **Budget:** passages stop at the character budget (12,000, about 3,000 tokens, small enough for an on-device model) and at 200 passages. `truncated` says text was left out. A single oversized first window is cut to the budget, never dropped.

**Citations.** `validate` keeps citations that point into the context: same notebook and page, and a rect that overlaps a passage's rect when both have one. It drops duplicates and throws `AIError.noValidCitations` when none are left, so every answer shown cites at least one page. A citation's `rect` is where the App scrolls and highlights.

**Privacy.** Nothing in core sends anything anywhere: the provider is the App's. With AI off, `run` returns before reading the index. The cloud switch is separate and per device. Settings aren't synced, so turning AI on on the iPad doesn't turn it on on the Mac.

## Handwriting spellcheck

```swift
protocol SpellChecker { func check(_ word: String) -> [String]? }   // nil = spelled right
static func HandwritingSpellcheck.misspellings(in: [IndexedWord], checker: some SpellChecker,
                                               userDictionary: Set<String> = []) -> [Misspelling]
```

- **Input:** handwriting OCR words with boxes (`SearchIndex.words(notebookID:pageID:)[.handwriting]`).
- **Output:** `Misspelling { word, rect, suggestions }`.
- **Cleaning:** leading and trailing punctuation and symbols are trimmed first.
- **Skipped** (never sent to the checker):
  - words under 3 characters;
  - anything with a digit;
  - URLs (`://`, `www.`);
  - e-mail addresses (`@`);
  - file names and domains (a dot inside the word);
  - user-dictionary words. The dictionary is in `LibrarySettings.userDictionary` and is compared ignoring case and accents.

## Handwriting reflow (ADR-020)

```swift
static func HandwritingReflow.reflow(_ selection: [CanvasElement], words: [CGRect], width: CGFloat) -> [CanvasElement]?
```

- **Input:** the lassoed elements and the page's handwriting OCR word boxes (`SearchIndex.words(…)[.handwriting]`).
- **Output:** the same elements, same ids and order, only moved, so the handwriting flows into a column `width` wide from the selection's top-left. nil when no word box touches a selected stroke (or the width isn't a positive number).
- **How** (all sizes are shares of the median word height `h` or the line pitch; named constants at the top of the file):
  1. Words: unusable boxes are dropped. Boxes that overlap 80% are one line box (Vision sometimes gives each word its line's box); its strokes are split into words at gaps wider than 0.25 h.
  2. A stroke joins the word that holds 30% of it (or its centre); else the nearest word within 0.5 h (i-dots, crossbars, accents, commas).
  3. Other strokes, text boxes and images form blocks (boxes grown by 0.5 h that touch) and flow as one unit.
  4. Lines: units whose middles are within 0.6 h. A new paragraph starts after a gap over 1.8 line pitches, or at a line indented over 2 h.
  5. Word gap and line pitch are the medians of the input (fallback 0.35 h and 1.5 h).
  6. Greedy fill: a unit that doesn't fit starts a new line; a unit wider than the column gets a line of its own; paragraph gaps are kept, clamped to 1–3 pitches; each unit keeps its height relative to its old line.
- **App:** "Reflow…" in the lasso menu when the selection has ink. It saves, brings OCR up to date for the page (the indexer skips pages whose ink didn't change), then shows the reflowed ink as a blue preview with a column-width slider (widest word to the page's right edge). Apply is one undo step. With no words: "No handwriting recognised here."
- **Limits:** narrowing can run over ink below the selection (the preview shows it; undo); a stroke that spans two words stays with one; links don't move; quality depends on Vision's word boxes on real writing (check on a device).

## Convert to Text (ADR-027)

```swift
static func HandwritingConversion.recognize(_ selection: [CanvasElement]) async throws -> Outcome   // Vision, cancellable
static func HandwritingConversion.outcome(_ selection: [CanvasElement], lines: [IndexedWord]) -> Outcome
static func HandwritingConversion.textElement(_ text: String, for: Recognition, keepHandwriting: Bool, pageSize: PageSize) -> TextElement?
func NotebookDocument.convertHandwriting(_: Recognition, text: String, keepHandwriting: Bool, on pageID: UUID) throws -> TextElement?
```

- **Input:** the lassoed elements. Only non-highlighter strokes are read and replaced; typed text, images and highlights stay.
- **Reading:** the selection's ink alone, black on white, cropped to it, through Vision's line strings (punctuation kept), off the main actor. Unlike reflow, it doesn't wait for the page's OCR in the search index.
- **Result:** lines grouped by their boxes; font size from the line box height (about one em), capped by the line pitch / 1.2; the colour with the most ink. Nothing read gives "No handwriting found in the selection." and changes nothing.
- **App:** lasso menu → Convert to Text → sheet with progress and Cancel, then an editable text field, "Keep handwriting" (off: replace; on: the box goes below the ink, or beside it near the page foot), Cancel and Convert. Convert is one undo step and shows an Undo notice.
- **Limits:** every selected ink stroke is replaced, even one Vision didn't read (undo); one box for the whole selection; sizing is tuned on synthetic ink and needs a check on real Pencil writing.

## Open items (App and later)

- **App wiring:**
  - done (batch 1): `Stroke.startedAt` is stamped from the first touch sample (`App/Platform/PlatformCanvas.swift`), and paste uses `CanvasElement.withNewID()`, which keeps it;
  - done (batch 2, `App/Study/`, `AudioRecordingUITests`, `FlashcardsUITests`):
    - **Recorder** (`AudioCapture`): AVAudioRecorder, AAC, on a serial queue (never the main thread). It records into an `.aac` file (ADTS: a plain row of small frames, readable up to where it was cut off) and stopping repacks the same frames as the `.m4a` the notebook keeps, without encoding again (`RecordingRecovery.finish`, `ADTSAudio`). An `.m4a` gets its index only when recording stops, so one cut off by a crash can't be played. Drift contract: the recorder's `deviceCurrentTime` and `Date()` are read back to back, then capture starts with `record(atTime: device + 0.05)`, so `startedAt` is the first sample's time. Duration is read from the saved file. Recording stops and saves when its notebook leaves the window (`TabsModel.onScreen`: closed, another tab, the other half of an ended split), when the last window showing it closes (iPad: the scene is disconnected), and on Mac quit (synchronous path). Resizing the window, splitting, swapping, unsplitting, hiding or minimizing a Mac window, and locking the iPad or switching apps (audio background mode; the session is active only while recording) keep recording; a narrow window that hides the recording pane shows its bar with the notebook's name. Files are recorded into Application Support (`Margin Recordings`), not the temporary folder. If saving into the notebook fails, the user sees the error once and the tab stays open that time; the file is kept and saving is retried quietly on later stops and plays, and at the next launch (below). A stop within half a second of the tap saves nothing. On iOS an audio interruption (a call, Siri, another app, a closed cover) stops and saves the recording; when iOS says it is over within 10 minutes, a second recording starts by itself, so the rest of a lecture isn't lost behind a locked screen. A recorder that ends by itself (a full disk) is saved too, and the user is told. A restart of the system's audio service and an unplugged microphone also end and save it, without starting a new one; a player open during the restart stays open at its place, and the next Play makes a new one; unplugging headphones without a microphone doesn't end a recording, and pauses playback. One microphone: a second notebook can't record, and can't play while another records.
    - **Recovery** (`RecordingRecovery.swift`, `RecordingRecoveryModel`): the file's name carries the notebook id, the recording id and the start time. A sweep at launch, and whenever Recordings opens, first turns each `.aac` a crash left into its `.m4a`, then saves each leftover into its notebook under that same recording id, so repeating a save never makes a second recording, and removes the file only then. The `.aac` is removed only after the `.m4a` is complete, on the disk and opened with its full length; until then every step can run again. If the copy can't be made (a full disk) the `.aac` stays, is listed, and is tried again at the next sweep. It skips a file being recorded. Files that can't be attached (notebook gone, unreadable or in Recently Deleted, older file names, damaged audio, a failed save) are never touched; they are listed at the end of every notebook's Recordings with Add to This Notebook, Share and Delete.
    - **Player** (`AudioController`, `PlayerBar`): play/pause, scrubber with tappable key moments (`AudioSync.keyMoments`, over pages changed since the recording began), elapsed/total, speed (`PlaybackSpeed`: 1x, 1.5x, 2x), show all ink, close. Follow mode draws `AudioSync.visibleStrokeIDs`; the page redraws only when that set changes. While the player is open, a tap on ink seeks (`AudioSync.seek`) and writing waits until the player closes.
    - **Follow the page** (`AudioController.followPageID`, `EditorView.followWriting`): when the playback position reaches writing on another page than the one shown, the editor scrolls to that page's top. It works while playing and while scrubbing (both move the position); a paused player never moves the view. It acts only when the page being written *changes*, so the user can scroll around the shown page, or to another page, and isn't pulled back until the writing moves to another page. There is no "stop following after a manual scroll" rule: page changes in a recording are usually far apart, and a hidden opt-out the user can't see or reset seemed worse than one jump at the next page change. Reduce Motion: the jump isn't animated (otherwise a 0.3 s scroll). `followPageID` changes only on a page change, so the editor doesn't redraw on every playback tick. `AudioRecordingUITests.testPlaybackFollowsWritingToOtherPage` (`-MarginFollowPageTest`).
    - **Recordings list:** newest first, date, length, play, delete with confirm. The toolbar shows a count only when there are recordings.
    - **Flashcards:** Make Flashcards from the page menu or the lasso menu (typed text plus `SearchIndex.words` handwriting and PDF words), with an editable confirm sheet; a deck per notebook (editor menu, notebook tile menu) with due count, edit, delete, Study Now; review with the next interval on each grade button (`StudyFormat.interval` over `Scheduler.review`); Show on Page highlights the card's source rect; a due badge on the tile only when cards are due.
    - **Tests:** `-MarginFakeRecorder` replaces the mic (writes a tone file as long as the time recorded), `-MarginAudioCardsFixture` seeds a recording, timed strokes, a highlight and cards.
  - done (batch 3, `App/AI/`, `App/SettingsSheet.swift`, `AskAIUITests`, `SpellcheckUITests`):
    - **Settings:** a gear in the library toolbar opens a sheet on iPad and iPhone; on the Mac it is the standard Settings window. "Use AI features" (off by default) is the one switch for all AI: while it is off no AI button, menu item or panel shows anywhere and nothing calls a provider (`LibraryStore.showsAI` is `AskAI.gate` for the on-device provider). There is no cloud switch until a cloud service exists. When the on-device model can't run, a line says why in plain words. Spellcheck switch (`LibrarySettings.spellcheck`, off by default), your dictionary with delete, and "Draw with finger" (iOS; also still in the editor).
    - **On-device provider** (`OnDeviceAnswerProvider`, Foundation Models): `isCloud = false`, a fresh `LanguageModelSession` per request, cancellation checked after the reply, `AIAnswer.fromMarkers`. An unavailable model (device not eligible, Apple Intelligence off, model downloading, system too old) gives a plain message, never a crash. `-MarginFakeAI` (DEBUG, UI-test library only) swaps in a fake provider.
    - **Ask AI panel:** entry points are the lasso menu (selection), the editor toolbar sparkles button and More menu (page, notebook) and the notebook tile menu (notebook). Question field, Summarize, Make outline; "Reading your notes…" / "Writing the answer…" with Cancel (cancels the task; nothing is kept); errors in plain words; a note when the context was cut (`AIAnswer.truncated`, new in core); citation chips "p. N" jump to the page and highlight through the search-highlight path. Before a run the page is saved and the search index brought current (`SearchController.currentIndex`). Side panel in regular width, sheet in compact width.
    - **Spellcheck:** `SystemSpellChecker` (`UITextChecker` / `NSSpellChecker`) over the page's handwriting OCR words, recomputed when OCR updates; words load off the main thread and are checked on the main actor in batches of 40, with a per-word cache (`EditorState.spellingCache`). Red dotted line under each misspelled word; a tap on the line opens suggestions, Ignore (this session) and Add to Dictionary. Ink can't be rewritten, so a tapped suggestion is shown large to copy by hand. VoiceOver reaches each word as a button.
- **Batch 3 not built, by design:** no cloud provider, no network code, no API keys. `cloudAllowed` exists in the settings file but nothing sets or uses it.
- **Batch 3 not verified on a device:** answer quality of the on-device model and first token under 2 s need a device with Apple Intelligence (the simulator and UI tests use the fake provider). Real OCR quality decides spellcheck quality; the UI tests seed OCR words.
- **Batch 3 gaps:** no streaming (the answer shows when complete); spell checks run on the main actor, cached per word on the editor and re-run only when OCR or the settings change, never per stroke (move to a worker for pages with thousands of new words); `currentIndex` brings the whole library's index current (at most 3 rounds), not just the scope, so right after importing a large handwritten notebook Ask AI on one page can wait on "Reading your notes…" until that OCR is done. Skipping the wait would need a per-page "is this indexed version current" check against the saved content hashes; not built.
- **Batch 3 review fixes:** with "Draw with finger" off (real iPad default) a finger tap still opens spelling suggestions (a finger-only tap recognizer on the canvas, `EditorState.openSpelling`). Its delegate only lets in a touch that starts on an underline's tap zone (`EditorState.hasMisspelling`), and it never delays or cancels touches, so a finger drag scrolls at once, a pinch zooms and a tap on blank paper does what it did before (nothing); a quick still one-finger touch on the word opens the popover after the double-tap-to-fit window. With "Draw with finger" on, the finger's tap goes through the drawing path like a Pencil tap. On the Mac a click on the word opens the popover (a click is a drawing tap, after the double-click window). `SpellcheckUITests.testFingerTapOpensSuggestionsWhenFingerDrawingIsOff` covers the finger tap, a blank tap, choosing a suggestion and a finger drag that scrolls without ink. When the on-device model's context window overflows, Ask AI retries once with half the text budget (6,000 characters) and the answer is marked cut if text was left out; the advice names a smaller scope. An unavailable model is reported at once, before saving and indexing. In compact width a citation jump keeps the answer: on iPhone the sheet drops to half height; iPad sheets ignore heights, so a narrow iPad window closes the sheet and reopening Ask AI with the same scope shows the last answer (`EditorState.askAILast`, memory only, cleared when AI turns off). Turning AI off closes Ask AI in every open notebook. The Settings model line refreshes every 5 seconds.
- **Not verified on a device:** drift under 200 ms with a real microphone (the UI test checks the clock end to end with the fake recorder only), recording CPU while writing, ink latency with recording on. Mac: the hardened runtime needs `com.apple.security.device.audio-input`; `App/Margin-macOS.entitlements` carries it (no team needed), but no signed build has tried the microphone yet.
- **Known gaps:** "again" cards return in 10 minutes, not in the same session. How many seconds a kill costs depends on how often AVAudioRecorder writes to its file: check with a real microphone. Stopping needs free space for a second copy of the recording (about 30 MB an hour) for a moment. An `.m4a` left cut off by an older version stays unplayable: it is kept and listed as damaged.
- **Sync:** recordings, cards and reviews sync. `audio.json` and `study.json` are stamped set-merge states (ADR-013); `updateSidecar` marks changed items pending, and they travel as `recording` and `card` records with the recording's audio as an asset record (`docs/sync.md`). On incoming changes the App reloads every open notebook's recordings and recounts due cards. Open: a recording whose audio file hasn't downloaded yet says it "can't be played" instead of waiting for it.
- **Deleted recordings' audio is removed** (sync batch 6, `sweepRecordingAudio`): when a recording is deleted here, or at the daily tombstone GC for deletes from other devices, under the notebook writer's lock, unless a live recording, a page element (live or removed) or a PDF page uses the same bytes; its server record is deleted. Images and PDFs are still never removed.
- **A synced recording whose audio hasn't arrived** shows "Waiting for download" (`isDownloaded`) and plays when it arrives.
- **A recording running when sync purges its notebook** stops and is saved into the notebook's recovered copy, or a new "<title> (Recovered)" notebook (`saveRecording`).
- **Reflow** of handwriting is built (ADR-020, above). Its quality on real Pencil writing still needs a device check.
- **Convert to Text** is built (ADR-027, above). Not yet compiled or run in CI (Actions stopped on billing when it was pushed); its sizing on real Pencil writing still needs a device check.
