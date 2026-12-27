# Margin: design plan for the base app

Scope: the base app. AI, study tools, recordings and collaboration come later and are not designed here.
In this file, codes such as M1, M5, S1 or T2a are **Figma frame names**, not backlog milestones or sync rules.
The Figma working file isn't linked in this repo (link: `~/.margin-tools/machines.md`).
Status: **V3.5 is the canonical implementation design (frozen 17 Dec 2026, Figma version "Margin V3.5 — Canonical Design Freeze").** Start at the Figma page "Margin — Index (start here)". Implementation brief: Claude doc "Margin V3.5 — engineering handoff". V1, refined V2 and V3 are recoverable history only. Nothing is prototyped in code yet. Sections 0–14 below record how the design got here; where they conflict with section 15–16, sections 15–16 win.

---

## 0. Decisions so far

| Topic | Decision |
|---|---|
| Document types in the MVP | All three: handwritten notebook, typed document, imported PDF/file |
| Page movement | **Updated 16 Dec:** one global setting "Page scrolling: Continuous / One page at a time", the same for notebooks and PDFs, default **Continuous**. Each document can override it in the "…" menu. Infinite canvas = Board |
| Split view tabs | Both documents share one tab with two halves; each half has its own × (closes that side, the other stays as a normal tab). The split button offers Unsplit into two tabs, Swap sides, Close left/right |
| Board frames | Frames exist but live in the Shapes menu (no extra toolbar tool): named area, contents move with it, listed in minimap/outline, zoom to / export / print a frame |
| Apple Pencil in Notes | Handwriting in a typed Note is converted to text (Scribble) everywhere, except inside a sketch block, where it stays ink |
| Sync | iCloud only (no own storage quota) |
| Dark mode | Done 16 Dec (Light/Dark modes, paper rules in §9). Increased-contrast modes added 17 Dec |
| Mac focus | Typing, organising, reading and multitasking first. Drawing still fully possible |
| Toolbar placement | Fixed toolbar at the top in normal mode. In focus mode it turns into a floating toolbar (similar to Apple Notes). See 3.1 |
| Document names | Notebook · Note · PDF · Board |
| Board (infinite canvas) | Part of the MVP, chosen when creating a notebook |
| iPhone | Later, not in the MVP |
| Sidebar on iPad | Can be folded away with the button at the top left (already in the design) |
| Top-left buttons | [sidebar toggle] [Home]. No back/path button. With one document open, its name sits next to Home (see 2.3a) |
| Tabs | Tabs row only with 2+ documents open. With one document it disappears (frame R1a) |
| Document menu | Lives in the "…" button: rename, move, duplicate, export, page template, view options, info (location) |
| Toolbar | All main tools stay visible. Users can customise which tools appear and in what order ("Customize toolbar") |
| Icons | Custom icon set to be designed. Current icons are Lucide placeholders. Running list in section 8 |
| Home | Customisable sections (e.g. Favorites row, Recent row). If only Recent is enabled, it fills the screen |
| Folder customisation | Users pick a colour and a symbol from a large built-in icon library; neutral default folder |
| Delete | Goes to Recently Deleted (30 days) first |
| Colour vs. type | Colour belongs to the user. Document type is shown by a neutral grey icon (no coloured tiles except in the create buttons). Users colour-code documents with tags (like Finder tags), listed under TAGS in the sidebar. **Card layout: Option B chosen** (tags top-right on the thumbnail, type icon before the title). Option A stays as a DocCard variant in case we revisit. Tags are solid colour squares (TagBadge) with an optional white symbol (! exam, book lecture, arrow to review, star…). The type word (Notebook/Note/PDF/Board) is not repeated in the meta line — the icon says it |
| Entering focus mode | Button at the top right of the editor. Mac shortcut ⇧⌘F (⌃⌘F is macOS full screen). Esc leaves focus mode last (see §12) |

---

## 1. Principles for the base app

1. **The canvas comes first.** In a document, everything that isn't the page should be easy to hide. On iPad the default should be close to full screen.
2. **Chrome follows context.** The toolbar shows what fits the current tool, selection and document type. Nothing else.
3. **One navigation model.** The sidebar owns the folder hierarchy. The main area shows content. The two never duplicate each other.
4. **Three types, three looks.** Users can tell a notebook, a typed note and a PDF apart at a glance, by icon, thumbnail and label.
5. **Speed is a feature.** One tap to a new notebook, instant opening, no forced covers or setup dialogs.
6. **Native, not ported.** iPad behaves like an iPad app (sheets, pencil gestures, Stage Manager). Mac behaves like a Mac app (unified title bar, menus, keyboard shortcuts, multiple windows).

---

## 2. Structure and navigation

### 2.1 Document types and naming

"Word" and "PDF" in the current design should be replaced with:

| Type | UI name (suggestion) | Icon idea | Thumbnail |
|---|---|---|---|
| Handwritten notebook | **Notebook** | Notebook with a spine | First page as an image, at the paper's aspect ratio |
| Typed document | **Note** (or "Page") | Lines of text | First lines of real text |
| Imported file | **PDF** (later other formats, e.g. images) | Document with a folded corner | First page of the file |
| Infinite canvas | **Board** (or "Canvas") | Dotted square | Crop of the canvas content |

**Recommendation for infinite canvas:** don't make it a toggle on a paged notebook. Pages and an unbounded canvas are different data. Converting between them is messy (where do the page breaks go?). Instead:
- Paged ↔ continuous scroll: a **toggle** that can be changed at any time. Same pages, different layout.
- Infinite canvas: chosen **when creating** the notebook (a fourth option in the creation sheet). Internally it's still an ink document, so it shares every tool.

### 2.2 Sidebar (iPad and Mac)

Replace the three large folder tiles with a scalable tree.

```
[Search ⌘K]                      [+]
Home
Recents
Favorites
Shared (later)
─────────────
FOLDERS
▸ ● University
   ▾ ● Semester 1
      ● Algorithms
      ● Mathematik
▸ ● Chemie
─────────────
Recently Deleted
─────────────
[M] My notes                   ⚙
```

- The coloured dot or small folder icon keeps the "colourful folders" identity without the large tiles.
- Folders can be expanded, reordered by drag, and documents can be dropped onto them.
- Favorites can hold both folders and documents.
- Keep the current translucent sidebar look on Mac.

### 2.3 Main area

| Screen | Role |
|---|---|
| Home | Continue where you left off (open tabs, recent), favorites, quick create. Replaces the current "Library" screen, which repeats the sidebar |
| Folder | The contents of one folder: subfolders, then documents |
| Document | The editor |
| Search | Results across the library |
| Settings | Sheet over the app (iPad), separate settings window (Mac) |

### 2.3a Getting Home (missing in the current design)

When the sidebar is folded away, the user still needs a one-tap way back. Proposal:

- **Top-left cluster, always visible:** [sidebar toggle] [Home]. The Home button (house icon) sits right next to the sidebar toggle in every screen, also in the editor.
- **In the editor** the cluster stays [sidebar toggle] [Home]. There is no back button or folder path: it gets long with nested folders and long names, and "back" is ambiguous. Instead:
  - Tabs visible (2+ documents): no title; the tabs show it.
  - One document: its name (with type icon) sits next to Home, one line, truncated.
  - Location: opening the sidebar highlights the current document and expands its folder. The "…" menu has an info row ("In University › Semester 1 › Algorithms").
- **In focus mode**, the cluster is hidden with the rest of the chrome. Leaving focus mode brings it back.
- **Sidebar:** "Home" is also the first row of the sidebar (see 2.2), so it's reachable both ways.
- **Mac:** Home in the sidebar, plus a toolbar button and a shortcut (⌘⇧H). Opening Home from a document doesn't close the document's tab.

### 2.4 Tabs

- On iPad: tabs only appear when more than one document is open. With one document, the row is freed for the canvas.
- On Mac: tabs sit in the window title bar (like Safari). Dragging a tab out opens a new window.
- Opening a document from the sidebar replaces the current tab. Cmd-click / long-press → "Open in new tab".

---

## 3. Screen-by-screen suggestions

### 3.1 Editor, iPad (highest priority)

**Chrome layout**
- When a document opens, the sidebar collapses automatically. Swipe from the left edge or tap the sidebar button to bring it back.
- One row of chrome: [sidebar] [back] [document title ▾] … [tools] … [page/view] [share] [more]. The tabs row only appears when more than one tab is open.
- **Focus mode:** a tap hides everything except a small floating tool palette and the page indicator.
- The page fills the width by default ("fit width"). Pinch zoom, double-tap to go back to fit.

**Toolbar (decided)**
- **Normal mode:** fixed toolbar at the top, as in the current design.
- **Focus mode:** all chrome disappears and the tools move into a **floating toolbar**, similar to Apple Notes: a compact pill with the drawing tools and the current presets, plus a button to leave focus mode.
  - It can be dragged to any edge. It can be minimised to a single round button showing the active tool.
  - Tool pop-ups open from the floating toolbar just as they do from the top toolbar.
  - Page indicator stays visible as a small pill.
- Both toolbars use the same components (tool buttons, preset row, pop-ups), so they stay consistent.

**Tools**
Pen · highlighter · eraser · lasso · shapes · text · image · (later: laser pointer, ruler, sticky elements).

- **Presets per tool:** each tool has its own row of favourite colours and widths. The user can add, remove and reorder them. This replaces the current three fixed colours and three fixed widths.
- Tapping the active tool again opens its **pop-up**: full colour picker, width slider, pen type (fountain, ball, brush), pressure sensitivity.
- **Eraser pop-up:** whole stroke vs. partial, size, "erase highlighter only".
- **Lasso active:** the preset area changes to selection actions: copy, cut, duplicate, delete, colour, resize, convert to text, move to another page.
- **Shapes:** hold at the end of a stroke to snap it to a shape (circle, line, arrow, rectangle, axis).

**Pencil and gestures**
- Double-tap / squeeze on the Pencil: configurable (default: switch to eraser).
- Two-finger tap: undo. Three-finger tap: redo.
- Hover (Pencil 2 / Pro): preview the pen colour and width before touching.

**Pages**
- Default: continuous vertical scrolling (global setting, per-document override; see §10).
- The page indicator ("1/3") becomes a button. Tapping it shows a **thumbnail strip** at the bottom. Tapping "Show all" opens a full page grid.
- In the page grid: add, duplicate, delete, reorder pages, change template, bookmark.
- An "+" appears after the last page: swipe past the end to add a new page with the same template.
- View menu: paged / continuous scroll, fit width / fit page.

### 3.2 Editor, Mac

- **Unified title bar:** tabs and toolbar in the title area, no inner card.
- Typed note open → formatting bar (heading styles, bold/italic, lists, maths, image, sketch).
- Notebook open → the same ink tools as on iPad (mouse, trackpad, drawing tablet, or Sidecar).
- An optional **inspector** on the right (⌥⌘I): page templates, document info, outline.
- Full menu bar with keyboard shortcuts for every tool (P pen, E eraser, L lasso, etc. when not typing).
- Split view: two documents side by side in one window (see 3.9).

### 3.3 Typed notes editor

- Text that reflows to the window width, no pages.
- Markdown-style shortcuts (`#` heading, `-` list, `$…$` maths).
- **Maths** rendered with LaTeX, edited inline.
- **Sketch blocks:** draw an inline handwritten block inside a typed note (a diagram, a quick graph). This combines both worlds.
- Images, tables, checklists, code blocks.
- Export to PDF with clean typography.

### 3.4 Imported PDFs

- Annotate with the same ink tools as a notebook.
- **Real text highlighting:** select text in the PDF and highlight it (not only drawing over it with ink). The highlight follows the text and can be searched.
- **Insert a blank page** between slides (for notes on a lecture slide). Choose the template of the inserted page.
- Outline / table of contents in the page navigator when the PDF has one.
- Option to keep the original file untouched and store annotations separately ("export with/without annotations").

### 3.5 Home (replaces the current Library screen)

- **Continue:** the documents that were open last, with large real thumbnails.
- **Recent:** a grid with real page previews (no placeholders).
- **Favorites.**
- **Quick create buttons:** New Notebook · New Note · Import.
- Filters by type: All · Notebooks · Notes · PDFs.

### 3.6 Folder

- Header: folder icon, name, number of items, sort menu, view switch (grid / list).
- **Grid** by default on iPad (thumbnails are how people recognise handwritten notes). List view as an option.
- Subfolders appear first, then documents.
- Select mode: multi-select → move, duplicate, export, delete.
- Drag and drop between folders, into the sidebar and (on iPad) from other apps.
- Long-press / right-click menu: rename, change colour, move, favourite, export, delete.

### 3.7 New document flow

- **Quick path:** "+" → New Notebook creates a notebook immediately with the last used settings. No dialog. The template can be changed from inside the document.
- **Full path:** "+" long-press / "New…" opens a sheet:
  1. Type: Notebook · Board · Note · Import.
  2. Paper: blank, dotted, lined, squared, Cornell, music, custom/imported template.
  3. Size and orientation: A4, Letter, A5, widescreen/slide size.
  4. Layout: paged or continuous (notebooks only).
  5. Optional: name, folder, colour.
- No mandatory cover. Covers can be added later, if at all.

### 3.8 Import

- From Files, drag and drop, the share sheet ("Open in Margin"), and the document scanner.
- After import: choose a folder, or open it straight away.

### 3.9 Split view and focus mode

- **Split view:** open a second document next to the current one (e.g. lecture slides on the left, notebook on the right). Draggable divider. On iPad this works inside the app, independent of iPadOS Split View.
- Optional for later: drag a lasso selection from one document into the other.
- **Focus mode:** see 3.1. On Mac: full screen, toolbar appears on hover.

### 3.10 Search

The current design is good. Additions:
- Handwriting matches show a **cropped image of the ink** with the match highlighted.
- Scopes: All · This folder · This document. Type filters as chips.
- **Quick open (⌘K):** jump to a document by name from anywhere, mainly on Mac.
- Search inside a document: matches highlighted on the page, with next/previous.
- Recent searches when the field is empty.

### 3.11 Settings

Open as a sheet (iPad) / window (Mac). Sections:
- **General:** default document type, default paper, start screen.
- **Writing:** Pencil double-tap/squeeze, finger drawing, palm rejection, pressure, stroke smoothing.
- **Appearance:** theme (later), app icon.
- **Sync:** iCloud status and last sync. Remove the "1.2 GB of 5 GB" row (that's iCloud's quota, not Margin's).
- **Backup and export:** automatic backup to a folder, export everything (PDF + original format).
- **About.**

### 3.12 Share and export

- Export the current page, a selection of pages, or the whole document.
- Formats: PDF (with or without annotations), image (PNG), and Margin's own format for lossless backup.
- Typed notes: also Markdown.

### 3.13 Recently Deleted

- Kept for 30 days, then deleted. Restore or delete individual items.

### 3.14 Empty states and first launch

- First launch: two or three short screens at most (or none), then a Home screen with a sample notebook.
- An empty folder or empty Home shows the quick create buttons, not just blank space.

---

## 4. (Removed)

---

## 5. Shared components (design system, to build alongside the screens)

- Toolbar button (normal, active, disabled), toolbar group, divider
- Colour preset chip, width preset chip, preset row
- Pop-up (tool settings), menu, context menu
- Sheet (iPad), window and inspector (Mac)
- Sidebar row (folder, document, section header), tree disclosure
- Document card (one per type), folder card, list row
- Document type icons (Notebook, Board, Note, PDF), folder icon in all colours
- Segmented control, filter chip, search field, toggle row, settings row
- Page thumbnail, page indicator, thumbnail strip
- Empty state block

---

## 6. Figma work plan

### How the file will be organised
- **Page "v1 — Original":** the current six frames, left untouched as a reference.
- **Page "v2 — Refined":** all new work. Existing screens are duplicated here and then changed, so v1 and v2 can be compared side by side.
- **Page "Components":** the shared parts (section 5), so a change to e.g. the toolbar button updates every screen.

### Frames: refine (R) vs. new (N)

| ID | Frame | Type | What changes / what it shows |
|---|---|---|---|
| C | Components (first pass) | New | Doc-type icons (Notebook, Note, PDF, Board), toolbar button, preset chips, sidebar row, top-left cluster |
| R1 | iPad — Editor (Notebook) | Refine | Sidebar folded, one chrome row, [sidebar][Home] top left (no back/path button), focus button top right, preset row per tool, page counter as a button |
| N1 | iPad — Focus mode | New | No chrome, floating toolbar (expanded), page counter pill |
| N1b | iPad — Focus mode, minimised | New | Floating toolbar shrunk to a single tool button |
| N2 | iPad — Pen pop-up | New | Colour picker, width, pen type, edit presets |
| N3 | iPad — Lasso selection | New | Selection on the page, toolbar shows selection actions |
| N4 | iPad — Page navigator | New | Thumbnail strip at the bottom + full page grid |
| R2 | iPad — Home | Refine (from Library) | Continue, Recent with real thumbnails, Favorites, quick create, type filters |
| R3 | iPad — Folder | Refine | Grid by default, subfolders, sort, grid/list switch, select mode |
| N5 | iPad — Sidebar tree | New (part of every frame) | Nested folders, Home/Recents/Favorites rows, Recently Deleted |
| N6 | iPad — New document sheet | New | Type, paper, size, layout |
| N7 | iPad — Note editor (typed) | New | Text, headings, maths, sketch block, formatting bar |
| N8 | iPad — PDF annotation | New | Lecture slides with ink, text highlight, inserted blank page |
| R4 | iPad — Search | Refine | Ink crops for handwriting matches, scope chips |
| R5 | iPad — Settings | Refine | As a sheet over the app, new sections |
| R6 | Mac — Editor | Refine (from Wallpaper frame) | Unified title bar with tabs, no inner card, focus button + shortcut |
| N9 | Mac — Note editor | New | Typing-focused layout, formatting bar, optional inspector |

### Progress (16 Dec 2026, Draft Margin Master)
- Pages: "v1 — Original" (untouched), "Components", "v2 — Refined".
- Variables: collection "Margin tokens" (mode Light): text, surface, control, border, accent, doc-type colours.
- Components: 37 icons (Icon/*), ToolButton (Default/Active, Icon swap), ColorChip, WidthChip, DocTypeIcon (Notebook/Note/PDF/Board), PageIndicator, ToolbarDivider, Paper/Math Notes p1.
- **Batch 1 built and reviewed (approved):** R1 editor (2+ docs, tabs), R1a editor (single document, no tabs), N1 focus mode, N1b focus mode minimised, N2 pen pop-up, N3 lasso selection. Each frame has a short note underneath.
- **Batch 2 built (awaiting review), row 2 of the v2 page:** R2 Home (sidebar tree, quick create, Recent grid with type filter), R3 Folder Mathematik (path, sort, grid/list, Select, New, subfolders, documents), N4a page strip, N4b all pages (bookmarks filter, Paged/Continuous, template), N10 "…" document menu.
- New components: FolderIcon (6 colours), FolderGlyph (18 px, 6 colours), SidebarRow, DocCard, FolderTile, sample pages (slide, typed note, worksheet, board) and Thumb/* thumbnails, 12 more icons.
- Still open: "Customize toolbar" sheet (move to batch 3).

- **Batch 3 built (awaiting review), row 3 of the v2 page:** N6 New document sheet, N7 Note editor (typed), N8 PDF annotation, N9 Customize toolbar. Card comparison frame moved to row 4.
- **Batch 4 built (awaiting review), row 4 of the v2 page:** R4 Search (scope + match type, document hits, inside-document matches with ink previews), R5 Settings (sheet with section list; General shown incl. Page scrolling), N11 Board editor (infinite canvas, sticky notes, connectors, zoom + Fit all, minimap), N12 Split view (one shared tab, focused side has a blue header, divider with grip, per-side page counters). New components: SettingsRow; new icons: sticky, connector, minus, split, swap, map, pencil, cloud, palette2, user, tag, sliders. Card comparison moved to row 5.
- Pages renamed/added: "v2 — Refined" is now **"v2 — iPad"**; new page **"v2 — Mac"**.
- **Batch 5 built (awaiting review), page "v2 — Mac":** M1 notebook editor (translucent sidebar visible, tabs in the title bar, one toolbar row, menu bar, shortcuts), M2 Note editor with inspector (outline, info, tags; ⌥⌘I), M3 library/Home window (filter, sort, select, New in the title bar; shortcuts on create buttons), M4 settings window (⌘,; icon tabs; Mac-only startup options).
- Mac sidebar starts **open** (decided).
- **Batch 6 built (awaiting review), row 5 of "v2 — iPad":** N13 Export sheet (format, pages, options, file name → system share sheet), N14 Recently Deleted (origin folder, days left, Restore / delete, Delete all), N15a Empty folder, N15b First launch (welcome, create buttons, import from GoodNotes / Notability / folder of PDFs, "Tour of Margin" sample), N16a portrait editor (toolbar collapse order: pens → current pen ▾, Pages/Share → "…", title truncates), N16b portrait Home (sidebar hidden, 3 cards per row). New component: EmptyState. Card comparison moved to row 6.
- **Mac parity batch built (awaiting review), "v2 — Mac" rows 3–4:** M5 PDF + notes in split view (sidebar hidden, split tab, right-click text menu), M6 Board (keyboard: S, C, F, ⇧1), M7 Focus mode full screen (same floating toolbar, Esc/⇧⌘F), M8 Folder list view (⌘2) with sortable columns and full right-click menu incl. Open in Split View and tags, M9 ⌘K quick search palette (documents, ink matches, actions; ↵ / ⌘↵ / ⌥↵), M10 Export sheet (⇧⌘E, save panel).
- **Dark mode estimate:** about one batch. Steps: add a Dark mode to "Margin tokens"; convert remaining hard-coded neutrals (white surfaces, black-alpha borders/separators, dims, Mac window fills) to variables, adding tokens for separator, overlay and translucent sidebar; then copy key frames and set the Dark mode on them (no duplicated components). Open question: paper stays white in dark mode by default (optional dark paper).
- **Dark mode done (16 Dec):** "Margin tokens" now has Light and Dark modes (all colours + new tokens: border/separator, overlay/dim, surface/sidebar-translucent, paper/page, surface/zebra, text/on-accent, doc/*-tint). Hard-coded neutrals on the iPad, Mac and Components pages were bound to variables. New page **"v2 — Dark"** holds dark copies (iPad: editor, Home, Note editor, "…" menu, Settings, Board; Mac: editor, library, ⌘K) — each is a clone with the Dark mode set on the frame, no duplicated components. **Paper, slides, PDFs and boards stay light** by default; Settings → Appearance gets a "Dark paper" toggle (notebook paper turns dark grey, ink colours are adjusted). PenPreset now shows each pen on a small white "paper" chip so ink colours read correctly in both modes.
- **Review 2 (16 Dec) triage.** Fixed now: dark Board contrast (board stays light), M5 active pane now matches the PDF selection, export options made notebook-aware, first-launch import copy no longer promises `.goodnotes`/folder preservation, softer pen chips in dark, dark text contrast. Recorded as rules (sections 9–11): ink/paper, navigation lifecycle, split-view routing, search/⌘K, size classes, foundations. Not adopted: scores; "50 more mockups" (agreed, not needed).
- **Next design batch (P0/P1 states, not new features):** 1) Sync & backup settings + sync states (syncing, offline, conflict copy, error), 2) Import progress + import report, 3) Appearance settings incl. Paper / adaptive ink + dark-paper example, 4) Tag editor (create, colour, symbol), 5) Eraser + highlighter pop-ups, 6) Bulk selection + Move sheet, 7) In-document search, 8) Page management (reorder, duplicate, change template), 9) Board selection (group, align, connector), 10) Note: LaTeX + sketch editing. Then: contrast/touch audit, terminology pass, deprecate old components (ColorChip/WidthChip stay only for the colour palette).
- **Batch 7 built (awaiting review), row 6 of "v2 — iPad":** S1 Settings → Sync & backup (iCloud status card, conflict handling "keep both", automatic backups to Files, export everything, restore), S2a Offline (toast + SyncStatus under the account row), S2b Sync conflict banner in the editor (Compare / Keep this version / Keep both), S3a Import in progress (per-file status, continues in background), S3b Import report (imported / flat pages / failed with reasons and fixes), S4a Settings → Appearance (app theme vs. notebook paper vs. board background, adaptive ink with light/dark preview), S4b Dark paper with adaptive ink. New: SyncStatus component, 8 icons (sync, cloud-off, cloud-check, alert, x-circle, history, archive, compare). Card comparison moved to row 7.
- **Batch 8 built (awaiting review), row 7 of "v2 — iPad":** T1 Tag editor (tag list with counts, name, 9 colours, symbol + "More…" shared with folder symbols, delete keeps documents), T2a Eraser pop-up (whole stroke / partial, 3 sizes, erase highlighter only, switch back to pen, Clear page…), T2b Highlighter pop-up (freehand / straight, preview, 6 colours, draw behind ink, snap to text lines in PDFs), T3a Folder select mode (checkmarks, blue ring, count + Select all, floating bar Move / Tag / Duplicate / Export / Favorite / Delete), T3b Move sheet (searchable folder tree, current folder marked, New folder inside the selection), T4 Search in document (find bar under the toolbar, 2 of 5, prev/next, All / Handwriting / Typed, orange current match, "also on page 3"), T5 Manage pages (select, drag to reorder with insert line, Duplicate / Template / Move to… / Bookmark / Export / Delete), T6 Board selection (box, 8 handles + rotate, menu Group / Align / Colour / Lock / Duplicate / Delete), T7 Note editing (LaTeX source under live preview + symbol bar; sketch block in edit mode with its own mini ink toolbar and height handle). Card comparison moved to row 8.
- **Remaining:** audits (contrast, 44 pt touch targets, terminology + shortcut notation), deprecating old components (ColorChip/WidthChip stay only for the colour palette), converting hand-built rows (e.g. "…" menu, the new action bars) into components. Possible later: iPhone companion, onboarding tour content, dark copies of the batch 7–8 screens.
- **Components page reorganised (16 Dec):** five sections — 1 Icons & symbols, 2 Controls, 3 Library, 4 Thumbnails, 5 Sample pages — no overlaps. Keep new components inside the matching section.
- **Component library expanded (16 Dec):** text styles (Title/Large, Title/Medium, Headline, Body/Regular, Body/Medium, Callout, Callout/Medium, Caption, Section label), effect styles (Elevation/Card, Popover, Sheet), components Segment, Switch, Button (Primary/Secondary/Plain), MenuItem (Default/Destructive), TextField, SectionLabel, TagBadge + TagSymbol/*, PenPreset, 16 editor icons (formatting, maths, sketch, table, link, select text, ruler, laser, zoom window, insert page). New screens use them; older screens still use some hand-built rows (e.g. the "…" menu) — convert when touched.

### Review feedback (external review, 16 Dec) — triage
**Adopt (quick fixes before batch 3) — done 16 Dec:** ToolButton is now a 44 pt hit area with a 36 pt surface; tertiary text darkened to #86868c; folder count fixed; lasso has a selection menu (Copy · Cut · Delete · Convert to text) and labelled toolbar actions (Colour, Duplicate, Move to page), no Resize button; new PenPreset component (full pens) replaces colour + width chips in all toolbars; pen pop-up has a stroke preview; "…" menu rows taller, Zoom (Fit width / Fit page) added; Home rebuilt with Favorites + Recent sections and a Customize button, new frames R2b (Customize Home) and N1c (toolbar docked vertically on the left).
- iPad touch targets: 44 pt hit area for every toolbar/menu control (visual can stay ~36 pt). Taller menu rows.
- Contrast: tertiary text (#a3a3a3) is too faint for meta text; darken it and use secondary for timestamps/meta.
- Folder header count must match the content shown (Mathematik says 10 documents, shows 5).
- Lasso: drop the separate Resize button (handles do it); put the most common actions (copy, cut, delete, convert) in a small menu next to the selection, the rest in the toolbar.
- Pen pop-up: add a stroke preview. Toolbar presets become full pens (type + colour + width), not just colours.
- Home: remove the duplicate search button in the header (sidebar search is global). Make Home sections customisable (see decisions).
- Zoom: add Fit width / Fit page to the "…" Pages section, plus a brief zoom % indicator while pinching.
- Floating toolbar: when docked to the left/right edge it turns vertical (left-handed use).
- Export vs. Share: Export = choose format/pages (PDF, image, Margin file); Share = system share sheet with a copy.

**Behaviour notes for implementation (no new frames):** page counter fades while writing; strip scrolls and centres the current page, closes when writing resumes; "Go to page" entry for long documents; keep scroll + zoom when tabs appear/disappear; PDF navigator shows the PDF's table of contents and bookmarks.

**Later (already planned or before implementation):** stress-test states (100 documents, long titles, empty folder, portrait, deep nesting), component states (hover, pressed, focus, disabled, dragging, drop target), bigger shared components (EditorToolbar, MenuItem, SegmentedControl, Popover), split view, Mac, dark mode (variables are already in place).

**Not adopting:** the numeric scores; AI/Study Studio placement (out of scope for the base app); replacing custom icons with SF Symbols wholesale (generic system actions like share may still use SF Symbols).

### Batches (with a review after each)
1. **Editor core:** C, R1, N1, N1b, N2, N3
2. **Navigation:** N4, N5, R2, R3
3. **Creating and the other document types:** N6, N7, N8
4. **The rest of the existing screens + Mac:** R4, R5, R6, N9
5. **Later:** split view, share/export, Recently Deleted, empty states, iPad portrait, dark mode

---

## 8. Custom icon list (running)

All icons in the file are currently Lucide placeholders (Components page, "Icon/…"). They should be replaced by a custom Margin icon set. Keep one style: 24 px grid, rounded caps/joins, ~1.75 px stroke, drawn to read at 18 px.

| Group | Icon | Used in | Status |
|---|---|---|---|
| Drawing tools | Pen | Toolbar, floating toolbar, minimised button | Placeholder |
| | Highlighter | Toolbar | Placeholder |
| | Eraser | Toolbar | Placeholder |
| | Lasso | Toolbar | Placeholder |
| | Shapes | Toolbar | Placeholder |
| | Text box | Toolbar | Placeholder |
| | Image | Toolbar | Placeholder |
| | Pen types: fountain, ball, brush | Pen pop-up (currently text only) | Needed |
| | Laser pointer, ruler | Later tools | Needed |
| Selection actions | Copy, Cut, Colour, Resize, Convert to text, Move to page, Delete | Lasso toolbar | Placeholder |
| | Duplicate, Paste | Lasso / context menus | Needed |
| Editing | Undo, Redo | Toolbar | Placeholder |
| Navigation | Sidebar toggle, Home | Top-left cluster | Placeholder |
| | Focus mode, Exit focus mode | Toolbar, floating toolbar | Placeholder |
| | Drag handle (grip) | Floating toolbar | Placeholder |
| | Chevrons (left, right, down) | Menus, page counter, disclosure | Placeholder |
| Document | Pages / page grid, Add page, Share, More (…) | Toolbar | Placeholder |
| | Bookmark, Template, Paged vs. continuous view | "…" menu, page navigator | Needed |
| Document types | Notebook, Note, PDF, Board | Tabs, sidebar, lists, cards | Placeholder (most important to make our own) |
| Library | Folder (tintable), Favourite (star), Recents, Recently Deleted, Search, New (+), Import, Sort, Grid/List view | Sidebar, Home, Folder | Partly placeholder, rest needed |
| Folder symbols (user library) | A large set of symbols users can put on folders: subjects (Σ maths, atom, leaf, flask, globe, book, code, music, palette, scales/law, heart/medicine, chart/economics, language/speech bubble…), plus general ones (star, flag, briefcase, house, plane, camera…) | Folder icon picker, FolderIcon, FolderGlyph | Needed (big set; currently only Σ, atom, leaf from v1) |
| General | Close, Check, Plus | Everywhere | Placeholder |
| Settings | Account, Pencil, Appearance, Sync (iCloud), Storage/Export | Settings | Needed |
| App | App icon | — | Needed |

## 9. Ink and paper appearance (decided 16 Dec)

**Principle:** the app theme (light/dark) never changes content. Sidebar, toolbars, menus, sheets, search and default typed-text colour follow the theme. Paper, PDF content, slides, images, boards and ink do not.

**Two separate settings (Appearance):**
- *App appearance:* System / Light / Dark.
- *Paper:* Light (default) / Dark / Match app. Applies to notebooks and boards (boards can override). PDFs and images are never recoloured.

**Ink on dark paper — "adaptive ink":**
- Every stroke stores its colour as a **palette slot** (e.g. `ink.blue`) when picked from the palette, or as a literal colour when custom.
- Each palette slot has two values: one for light paper, one for dark paper (same hue, lightness adjusted so it keeps ≥ 4.5:1 contrast). Black ↔ near-white, dark grey ↔ light grey, blue `#2f6feb` → `#6ea0ff`, red `#e5484d` → `#ff7a7f`, green `#2da44e` → `#4fd27a`, orange, purple etc. likewise. Yellow/pastels get *darker* on light paper and stay bright on dark.
- Custom colours: kept as chosen; if their contrast against the current paper drops below 3:1, the app lightens/darkens them automatically (hue and saturation kept). A per-stroke "don't adapt" flag exists for colours that must stay exact (e.g. diagrams that copy a specific colour).
- Highlighters: same hue, lower opacity on dark paper so text under them stays readable.
- Export and print always use the **light-paper** colours (true colours) unless "export as shown" is chosen.
- In the toolbar and pen pop-up, pens are shown on a small paper-coloured chip, so the preview matches what you'll get on the page (token `preset/chip`).

**Fixed in Figma:** dark Board canvas was accidentally themed → now uses `paper/board` (stays light); board frame label keeps dark text; pen chips use a softer grey chip in dark mode; dark secondary/tertiary text lightened for contrast.

## 10. Behaviour rules (for implementation)

**Navigation and lifecycle**
- Opening Home from a document keeps the document open in its tab.
- Opening an already-open document activates its existing tab (no duplicates).
- Returning to a document restores page, zoom and scroll position.
- Closing a tab closes the view, not the document; closing a split half keeps the other half as a normal tab; Unsplit restores two tabs; either half can be replaced by dropping another document on it.
- Renaming or moving an open document updates its tabs immediately without interrupting editing.
- Relaunch follows the startup setting (default: restore last tabs on Mac, last document on iPad).

**Split view — active pane**
- Tapping, clicking or writing in a pane makes it active (blue header). Only one pane is active.
- The toolbar always shows the tools of the active pane's document type (Notebook tools, Note formatting, PDF tools…).
- Undo/redo, keyboard shortcuts and menu commands act on the active pane only. Each pane has its own undo history, scroll and zoom.
- Context menus act on the pane they were opened in and make it active.

**Page scrolling precedence:** per-document setting (from "…") > global default (Settings → General). Global default: **Continuous** (decided 16 Dec, replaces the earlier "one page at a time").

**Search and ⌘K**
- A result opens the document at the match and briefly highlights it; going back restores the search query and scroll position.
- "This document" scope only appears when a document is open.
- Filters split into *document type* (Notebook, Note, PDF, Board) and *match type* (handwriting, typed, PDF text, title) — e.g. handwriting inside a PDF. Tag filter and recent searches added.
- States: indexing in progress, no results (EmptyState), scanned PDFs partially searchable.
- ⌘K ranking: exact title → recent documents → other titles → content matches → actions. "New notebook named …" is only an explicit action row, never the default for ↵.

**Recently Deleted:** restore to the original folder; if it no longer exists, ask where to restore; folders restore with their hierarchy; permanent delete and "Delete all" need confirmation.

**Mac:** focus mode is independent of macOS full screen (can hide chrome in a normal window). Home customisation is shared via iCloud and also reachable via View → Customize Home…. Tabs can be reordered and dragged out into new windows; sidebar width is remembered; tooltips show shortcuts.

**Responsive size classes** (by window width, not device or orientation — covers Stage Manager and Mac windows):
| Class | Sidebar | Toolbar | Inspector |
|---|---|---|---|
| Compact (< ~900 pt) | Overlay | Tools + current pen ▾ + overflow "…" | Sheet / hidden |
| Regular (~900–1200 pt) | Collapsible, hidden in documents | Full tools, presets, document actions | Overlay |
| Expanded (> ~1200 pt) | Persistent or collapsible | Full | Side panel |
Collapse order: pens → current pen ▾; Pages/Share → "…"; title truncates; tools never collapse.

**Import:** do not promise lossless `.goodnotes` conversion until verified. MVP path = import PDFs (exported from GoodNotes/Notability) and folders of PDFs; an import report shows what was imported, what became flat PDF pages and what failed.

## 11. Implementation foundations (from review 2, agreed in principle)

- **Workspace vs. editors:** the app shell owns library, windows, tabs, split view and navigation; the four editors plug in. Shared services: storage, sync, indexing, undo, export, metadata.
- **Shared document metadata:** stable ID, title, type, parent folder, tags, created/modified, favourite, thumbnail, sync state. Content model differs per type (pages of ink / content blocks / PDF + annotation layers + inserted pages / spatial objects).
- **Stable content references** (page, ink selection, paragraph, PDF passage, board object) — needed later for AI, flashcards, links.
- **One indexing layer** for titles, tags, typed text, PDF text, recognised handwriting.
- **Command system:** every action (create, export, move, rename, undo, change tool, open in split view…) is one command, triggered from buttons, menus, shortcuts or ⌘K.
- **Local-first:** writing never waits for iCloud; atomic saves, crash recovery, versioned file format, conflict copies instead of silent overwrites, automatic backups, tested restore.

## 7. Open questions

- Closed 17 Dec: Mac focus-mode shortcut is ⇧⌘F.
- Open (see V2 vs V3 review, artifact "Margin — V2 vs V3 comparative review"): landscape page scale, sidebar density, Home cards per row, Mac tab model, Writing Tools in Notes.
- Proposed answers in V3.5 (awaiting approval, artifact "Margin — V2 vs V3 vs V3.5 comparative review"): V2 page scale (1.50×); 44 pt sidebar hit bands with compact 34 pt pills at V2 width; 4 cards per row, responsive; Mac uses V2-style custom tabs inside the window (native windows only for separate windows). Still open: Writing Tools in Notes.

## 12. V2 consolidation (17 Dec) — rules and specs

**Design system (canonical V2, Components page):** text styles map to Dynamic Type (Title/Large → Large Title, Headline, Headline/Small → Subheadline, Body, Callout, Footnote, Caption, Caption 2, Section label); every UI text layer uses a style. Components: EditorToolbar (Leading · ToolGroup [iPad + Mac variants, incl. Pen narrow] · Trailing), MacEditorToolbar, ActionBar + ActionBarItem, FloatingToolbar (horizontal, vertical, minimised, sketch), Tab, SearchField, SheetHeader, EditMenu; states on ToolButton (Regular 44 / Compact 28), Button, Segment, MenuItem, SidebarRow, DocCard (selectable, selected, cloud only, downloading, conflict), FolderTile, TagBadge (letter fallback). Don't resize ToolButton instances — pick a size.
**Tokens:** contrast-corrected values; `accent/fill` for button fills behind white text, `accent/blue` for text/links; `control/selected` for selected tools (with accent icon); `overlay/inactive-pane` for split view; Light/Dark Increased-contrast modes.

**Keyboard and commands (one command map feeds menus, shortcuts, toolbar, ⌘K):**
- ⇧⌘H Home; ⌃⌘H Highlight; ⇧⌘F focus mode; ⌥⌘I inspector; ⌃⌘S sidebar; ⇧⌘T reopen closed tab; ⌃Tab / ⌃⇧Tab cycle tabs.
- Esc cancels the innermost thing first: menu/popover → text editing → selection → tool pop-up → focus mode (last).
- Single-letter tool keys (P, H, E, L, S, C, F) work only while the canvas has focus, never in text fields, sticky notes or LaTeX.
- Every command declares its target; in split view it acts on the active pane; undo names the step and the document ("Undo Stroke in Math Notes").

**Apple Pencil:** double tap/squeeze follow the user's system setting (preferredTapAction); Margin modes opt-in. Follow "Only Draw with Apple Pencil" by default. Pencil inks immediately inside sketch blocks; a finger tap selects the block. Scribble in search, rename, tag and folder fields and in blank Note space. Hover previews the mark; never starts an action.

**Accessibility spec (applies to whichever design ships):** 44 × 44 pt iPad targets (V2 limitation: sidebar rows, tabs and segments remain 32/30 pt until the V3 decision); state never by colour alone (tags carry symbol or letter; selection = ring + check; split = dim + weight); VoiceOver labels — tools "Pen, blue ballpoint 0.5 mm, selected", cards "<title>, <type>, <pages>, edited <time>, tags <names>, <status>", tabs "<title>, <type>, tab n of m"; ink pages expose recognised text per line once PencilKit recognition is in (P0-7); board objects and selection handles get move/resize/rotate/align actions; Select All on Page without a lasso; every drag has a menu path (B11). Reduce Motion → fades for page flips, docking and strip; Reduce Transparency → opaque surfaces; Increase Contrast → token modes; Dynamic Type up to AX3 (B4: lists replace grids, segments become pop-ups, rows wrap).

**Reliability copy (provisional until P0-8/P0-9):** no fixed backup time ("Backs up when idle and charging"; also on app close; warn after 7 days); "Check for Changes" instead of "Sync now" (remove if unsupported); no mobile-data toggle; conflict buttons name device and time; "Page 2 differs" removed; imports/exports don't promise background completion; Recently Deleted no longer claims iCloud sync; restore never overwrites (new "Restored <date>" folder). New V2 state frames B1–B13 (row 9 of v2 — iPad) and B12 (v2 — Mac).

## 13. V3 experimental branch (17 Dec) — awaiting approval

Pages v3 — Components / iPad / Mac / Dark; collection "Margin V3 (experimental)"; text styles "V3 iPad/…", "V3 Mac/…"; 27 V3 masters (no V2 page uses them). V3 explores: three-group hybrid toolbar on Liquid Glass with a title menu, full-bleed canvas, page pill in a bottom accessory slot, focus palette docked trailing, 44 pt sidebar rows with 16 pt labels, larger iPad type ramp, "New Notebook ▾", 40 pt tab capsules, split view with per-pane menus, Mac unified single-row toolbar and native-tab alternative, and a system-native comparison (V3-1b, recommended reject). Recommendations and classifications are in the comparative review; nothing from V3 is merged into V2 until approved.

## 14. V3.5 hybrid exploration (17 Dec) — awaiting approval

Pages v3.5 — Components / iPad / Mac / Dark; collection "Margin V3.5 (experimental)"; text styles "V3.5 iPad/…", "V3.5 Mac/…"; 16 V3.5 masters. Isolation check: no V3.5 instance, variable or style on any V1/V2/V3 page. Only shared change: content/folder/* tokens in "Margin tokens", bound in V2 FolderIcon/FolderGlyph with identical values.

- **iPad (evolves refined V2):** flat bar with V3 grouping and the document title menu; V2 page scale; page pill in the bottom-trailing gutter (Fit Page / Fit Width / custom zoom); V2 custom tabs at 44 pt row / 36 pt tabs / 32 pt close, with "All N ▾" overflow; V2-width sidebar with 44 pt rows, 34 pt pill, 15 pt labels and a sync-status footer; Home keeps 4 cards and quick create, adds "New Notebook ▾" and an "All types" pop-up; focus toolbar docks leading/trailing/top or minimises, Exit always visible, position remembered per device; split view without content dimming (2 pt active edge + filled header); compact title menu in small windows. Not adopted: floating glass capsules on the main bar, system bottom tool picker, wide floating sidebar.
- **Mac (evolves V3):** V3.5 MacToolbar (title menu, location/modified subtitle, inspector); V2-style custom tab strip restored inside the window (type icons, reorder, drag-out, paired split tabs, overflow); V3 library, typed-note editor and inspector kept; narrow-window collapse order (subtitle → presets → Redo; title menu never collapses); minimum window 560 pt.
- **Shared:** one component set with platform variants (ToolButton/ToolGroup, TitleMenuButton, Tab, SidebarRow, PaneHeader, PagePill, FloatingToolbar) and reusable containers (Popover, Sheet, Banner, Toast). Glass only on the focus toolbar, page pill and Mac system surfaces; Reduce Transparency → opaque `v35/glass/solid`; Increase Contrast → 3 pt pane edge, 2 pt tool ring.
- **§9 refinements:** separate iCloud-full / device-full / offline banners (copy states actions, not guarantees); non-interrupting download toast (6 s, one VoiceOver announcement); Backups sheet with explicit destinations (iCloud Drive, device, external drive, any Files location); partial exports go to a temp file, moved only when complete, deleted on cancel/failure.
- **Recommendation:** Option A (continue V3.5). Before migration: focus-toolbar docking prototype, P0-6 toolbar prototype (custom items + overflow), decision to drop the translucent bar (3.5-1b). No migration and no design freeze until approved.

## 15. V3.5 consolidation and freeze (17 Dec)

**Approved (Option A):** V3.5 is the intended final direction. Also approved: flat toolbar as default (translucent standard-toolbar variant dropped; native scroll-edge effects may be investigated in implementation); Margin's custom tab strip is the only document-tab system on Mac, alongside native multiple windows; no dimming of inactive split content; floating glass focus toolbar kept; Instrument Sans, large writing surface, responsive four-column Home, quick-create cards and custom pen presets preserved.

**Rules added by the corrections:**
- Tag rows always use the tag's own colour and symbol (same as cards and inspector).
- Page pill hugs its content; anchored 16 pt (iPad) / 14 pt (Mac) from the trailing edge, above the home indicator.
- Sidebar list scrolls above a fixed sync footer (separator, 12 pt bottom padding); the footer carries SyncStatus when not synced.
- Type filter: one "All types" pop-up with the page's own actions, filtering every section of the current view (Home or folder) on both platforms; Search keeps its scope chips.
- Split view: active pane = filled bordered header + semibold title + 2 pt edge (3 pt IC); inactive = plain title, full-contrast content; panes announced as "<title>, <type>, active/inactive pane".
- Document commands: title menu = Rename, Move, Duplicate, Add to Favorites, Tags, Find in Document, Page Template, Export, Print, Show in Folder, Document Info, Move to Recently Deleted; "…" keeps all V2 entries; compact action bars may use short labels ("Delete", "Favorite") for the same commands.
- Reliability copy describes the situation and the action only (e.g. "iPad storage is full. Free up space to keep editing.", "iCloud storage is full. Changes can't upload to iCloud until you free up space.", "You're offline. Syncing is paused until you reconnect.").

**Migration:** pages "v3.5 — iPad · migrated" (55), "v3.5 — Mac · migrated" (11), "v3.5 — Dark · migrated" (11 Dark + 3 Increased Contrast). 66/67 V2 frames migrated; the card-options study is superseded by DocCard Option B. V3.5 collection now has Light, Dark, Light·IC and Dark·IC modes. Checklist, verification results, limitations and engineering dependencies: artifact "Margin V3.5 — coverage report and design freeze".

**Engineering dependencies (prototype, don't redesign):** focus-toolbar docking/minimisation; native toolbar integration and overflow (P0-6); PencilKit vs custom ink; storage and sync; backup and recovery; TextKit, LaTeX and sketch editing; real-device accessibility; minimum OS versions. Open questions, acceptance criteria and fallbacks for each: handoff doc, "Outstanding prototypes".

## 16. Canonical design freeze (17 Dec 2026)

**Single source of truth:** Figma page "Margin — Index (start here)" links every canonical component, screen, state and spec. Frames tagged "CANONICAL · V3.5 FREEZE" (names start with ✓) are authoritative; frames tagged "REFERENCE ONLY" (names start with [Reference]) are exploration records or superseded: the translucent toolbar variant (3.5-1b), the exploration duplicates 3.5-1/2/3/4/6/7/8 (canonical states are the migrated frames), migrated Mac M2 and M3 (superseded by 3.5-M3 and 3.5-M4), and Dark exploration D1–D3.

**Discrepancies resolved at freeze:** page pill shows the page at Fit Width/Fit Page and adds the zoom only while pinching or when zoomed; B9 uses V3.5/TabOverflow; Mac library = 3.5-M4; Mac typed note = 3.5-M3.

**Accessibility documentation:** B4 relabelled "AX3" (the middle accessibility size); new B4b shows AX5, the largest Dynamic Type size. All accessibility behaviour is specified in Figma, none verified in an app; touch targets, VoiceOver, keyboard navigation, Dynamic Type (to AX5), Increase Contrast and Reduce Transparency are implementation acceptance criteria.

**Modularity pass (no visual change):** new shared components V3.5/QuickCreateCard (108 uses), SidebarFooter (28), PopUpButton (27), SplitButton (5); all 157 V2 ToolButtons on V3.5 screens swapped to V3.5/ToolButton; toast background tokenised (v35/toast/background); V3.5 collection has Light, Dark, Light·IC, Dark·IC. Sidebar panel and Mac library title bar stay documented layout patterns.

**Change policy:** V3.5 is the visual and interaction baseline. Preserve Margin's identity, typography, colour language, writing experience and platform adaptations. Minor corrections, accessibility improvements and evidence-based refinements → documented revisions (named Figma version + change-log entry). Substantial visual or interaction redesign → separate pages, reviewed before merging. Engineering discoveries → document the evidence, propose the smallest appropriate change.

**Known limitations:** Inter stands in for SF Pro in system chrome; Lucide placeholder icons; sub-44 pt visuals rely on hit regions; Increase Contrast reviewed on 3 frames; some Mac frames keep V2 layouts (M4, M8, M9, T5); library not published; no behaviour verified on device.

## Change log

| Date | Change |
|---|---|
| 17 Dec | **Canonical design freeze**: index page, canonical/reference tags, AX5 frame (B4b), modularity pass (4 new shared components, one ToolButton), discrepancies resolved; Figma version "Margin V3.5 — Canonical Design Freeze"; engineering handoff doc |
| 17 Dec | Option A approved; 8 corrections; all V2 screens migrated to V3.5 and verified; IC modes added to the V3.5 collection; versions "V3.5 approved + corrections — before final migration" and "V3.5 consolidation — all V2 screens migrated and verified"; presented for freeze |
| 17 Dec | V3.5 hybrid exploration built on isolated pages (iPad 3.5-1…10, Mac M1–M6, Dark D1–D4); folder colours bound to content tokens; comparative review with Option A recommendation; versions "Baseline before V3.5 hybrid exploration" and "V3.5 hybrid exploration — screens built" |
| 17 Dec | Baseline version saved; Batch A (tokens, styles, components, states, fixes), Batch B (operational states B1–B13, copy), Batch C (V3 branch) — each a named Figma version |
| 16 Dec | Dark mode, batches 6–8, review 2 triage (see progress log) |
