# Margin V3.5: UI map

The Figma file isn't linked in this repo (link: `~/.margin-tools/machines.md`): start at its index page and build only ✓ (CANONICAL) frames. Design rules: [`margin-design-plan.md`](margin-design-plan.md). Each Figma component in code carries a `// Figma: <node>` comment. New UI uses only `DS.token`, `.mText` and `M*` components (`scripts/check.sh`).

The old build log (phases, test runs, differences from Figma) is in git history: `git show 9cec217:docs/UI/implementation-plan.md`. Code comments that cite a "phase", "§3" or "4d" of this file mean that version.

## Map

Files are under `App/`. A UI test name is short for `MarginUITests/<name>UITests.swift`.

| Screen or part (Figma node) | Swift types | File | UI tests |
|---|---|---|---|
| Colours, type, metrics, width classes (tokens from `figma-tokens.json`) | `DS.token`, `MTextStyle`, `MPlatformMetrics`, `WidthClass` (MarginCore) | `DesignSystem/Foundations.swift`, `Tokens.generated.swift` | AccessibilitySizes |
| Base controls (page `2:2`; `116:10950`, `119:1199`, `119:1221`, `119:1267`) | `MToolButton`, `MButtonStyle`, `MSegmented`, `MSearchField`, `MPopover`, `MSheet`, `MToast` | `DesignSystem/Controls.swift` | AccessibilityLabels, VoiceOverAudit |
| Menus (`32:3932`, `119:1199`; THE-146) | `MMenu`, `MSubmenu`, `MMenuChoice`, `MMenuItem`, `MMenuPanel` | `DesignSystem/Menu.swift` | DocumentMenu |
| Title menu, sidebar row, tabs, page pill, banner (`117:730`, `118:1180`, `118:1075`, `117:1018`, `119:1266`) | `DocumentTitleMenu`, `MSidebarRow`, `MTab`, `MPagePill`, `MBanner` | `DesignSystem/Chrome.swift` | DocumentTabs, DocumentMenu, SyncStates |
| Editor toolbar, iPad and Mac (`117:1017`, `119:1271`) | `iPadEditorTopBar`, `MacEditorTopBar` | `Editor/EditorTopBar.swift` | EditorBasics, DocumentMenu, CompactWindow |
| Tab row (R1, B9) | `V35TabRow`, `TabRowLayout` (MarginCore) | `Editor/DocumentTabs.swift` | DocumentTabs |
| Sidebar (R2 `136:19535`, footer `146:166617`) | part of `LibraryView` | `Library/LibrarySidebar.swift` | Folders |
| Home, first launch (R2 `136:19572`, `146:166612`, `30:3821`, N15b `136:44826`) | `MDocCard`, `NewButton` | `Library/HomePage.swift`, `Library/NewMenu.swift` | SettingsEmptyState, AccessibilitySizes |
| Folder (R3 `136:26890`) | part of `LibraryView` | `Library/LibraryWorkspace.swift` | Folders |
| Select, move, Recently Deleted (T3a, T3b `139:71537`, N14 `136:42966`; bar `81:4542`) | `FolderSheet`, `MActionBar` | `Library/SelectMove.swift`, `Library/FolderSheet.swift`, `DesignSystem/ActionBar.swift` | SelectMove |
| New document (N6 `136:33869`) | `NewDocumentSheet` | `Library/NewDocumentSheet.swift` | NewDocument |
| Tag editor (T1 `137:65577`) | `TagEditorSheet` | `Library/TagEditor.swift` | TagEditor |
| Search, Quick Open (R4 `136:29573`, M9 `140:16515`) | `QuickOpenPalette` | `Library/LibrarySearchPage.swift`, `Library/QuickOpenPalette.swift` | SearchPalette |
| Mac library header, folder list (M3 `140:8995`, M8 `140:15832`) | `LibraryView.macLibraryTitleBar`, `MacFolderListView` | `Library/MacLibraryHeader.swift`, `Library/LibraryListView.swift` | none on Mac; sort rules: LibrarySort |
| Settings, empty states (R5 `136:30032`, `39:3861`, `50:37788`) | `SettingsSheet`, `MSettingsRow`, `MEmptyState` | `SettingsSheet.swift`, `DesignSystem/SettingsComponents.swift` | SettingsEmptyState |
| Offline, iCloud full, restore backup (`137:48236`, `139:91079`, `139:92074`) | `RestoreBackupSheet` | `Library/SyncStateViews.swift` | SyncStates, SyncNotice |
| Tool pop-ups (N2 `135:11578`, T2a `137:69210`, T2b `137:70375`, `25:3079`) | `PenPopup`, `EraserPopup`, `HighlighterPopup`, `MPenPresetChip` | `Editor/ToolPopups.swift`, `DesignSystem/PenPresetChip.swift` | ToolPopover, PenPresets |
| Lasso selection (N3 `135:12699`, `83:102829`) | `LassoSelectionOverlay`, `MEditMenu` | `Editor/LassoSelection.swift`, `DesignSystem/EditMenu.swift` | Lasso, ConvertToText, Reflow |
| Page strip, all pages, manage pages (`135:13925`, `135:17014`, `139:75639`, `139:99347`) | `PageStrip`, `AllPagesView` | `Editor/PageManager.swift` | PageNavigator, PageTemplates |
| Go to page, iPad (B10 `139:98103`) | `GoToPagePopover` | `Editor/EditorPopovers.swift` | OutlineBookmarks |
| Find in document (T4 `139:74421`; the Mac uses a sidebar) | `FindBar`, `DocumentSearchSidebar` | `Editor/FindBar.swift`, `Editor/DocumentSearchSidebar.swift` | FindInDocument, PageRendering |
| "…" menu, Customize toolbar (N10 `135:19174`, N9 `136:37742`) | `DocumentMoreMenu`, `CustomizeToolbarSheet` | `Editor/DocumentMoreMenu.swift`, `Editor/CustomizeToolbarSheet.swift` | DocumentMenu |
| Export (N13 `136:41921`, M10 `140:20164`, B8 `139:95746`) | `ExportSheet`, `ExportRunner` | `Export/ExportSheet.swift`, `Export/ExportRunner.swift` | ExportSheet, Transfers |
| Split view (N12 `136:40723`, M5 `129:2970`, `117:1059`) | `SplitEditorView`, `SplitToolbar`, `MSplitTab`, `MPaneHeader` | `Editor/SplitEditor.swift`, `DesignSystem/PaneHeader.swift` | SplitView |
| Focus mode (`118:1459`) | `MFloatingToolbar`, `FocusModeOverlay` | `DesignSystem/FloatingToolbar.swift` | FocusMode |
| Increase Contrast frames (R1a Light `140:55077`, R2 Dark `140:55926`, N12 Light `140:59346`) | `StrokeMetrics` (`\.mStroke`) | `DesignSystem/Foundations.swift` | AccessibilitySizes |

Commands, menus and shortcuts: [`../commands.md`](../commands.md). Which tests a change needs: `scripts/ui-affected.sh`.

## Owner decisions (code comments cite these)

- **1.** Typed Note and Board wait for their document types. Notebooks are the only type today.
- **2.** Minimum iOS 18 / macOS 15; newer APIs behind `#available`.
- **3.** Colour: Figma wins (accent `#2563eb`). **4.** Type: Instrument Sans for app UI.
- **5.** iPhone and compact windows keep their old screens.
- **7.** Recently Deleted is purged after 30 days.
- **8.** Eraser "switch back to pen" is off and the highlighter is Straight by default. Highlights always go behind ink (ADR-038), so that row has no switch; "Snap to text lines" is on by default. "Scribble to erase" (pen and pencil pop-ups) is off until it is tuned on real Pencil strokes. The Mac opens tool pop-ups from the tool tray; moving them to the toolbar was left to the owner.
- **9.** "Restore from Backup…" stays visible (in Settings, see 23 Dec). No UI choice purges a notebook; it goes to Recently Deleted.
- **10.** One Go to page popover; compact editor title under 1100 pt or while selecting; 7 tools in the default toolbar.
- **27 Dec, unnumbered (THE-146).** Every dropdown is `MMenu`, in the look of the "…" menu with a smaller corner (`DS.radius.menu`, 10 pt), compact windows and iPhone too. Press-and-hold menus and the Mac menu bar stay the system's.
- **23 Dec, unnumbered (THE-110).** Say nothing about a feature that doesn't work yet. The sidebar footer (`146:166617`, S1, S2a) shows a sync row only when there is something to act on (offline, an error, storage full, a recovered notebook), never "On this device" or "Synced"; Settings is a labelled row there. While sync is off, Settings › Sync & backup (S1) is called Backup and leaves out the iCloud parts. It always has Restore from Backup… (B7); the sync menu has it too. B7 leaves out "What to restore", where only Everything worked. R5 leaves out Default document type and Keep deleted items (nothing to choose), Account (its name was used nowhere) and Tags & folders (only counts).
- **23 Dec, unnumbered (THE-110).** Texts use US spelling ("Color", "Favorites", "Customize"), like iPadOS in US English. Some Figma frames say "Colour"; the app doesn't follow that.
- **23 Dec, unnumbered (THE-113, THE-120).** Dark mode draws the page pill and other glass on the opaque `glass/solid`: pages stay white, which turns system glass light under white text. An inactive split pane's name (`117:1042`) has the canvas colour behind it, so it stays readable when a page scrolls under it.
- **23 Dec, unnumbered (THE-36).** "Move" from Home takes a document out of all its folders and puts it in the chosen one. It can be undone, which brings every folder back. (From inside a folder it leaves only that folder.)
- **27 Dec, unnumbered (THE-153).** Home shows every top-level folder, above Recent; a folder inside another one isn't there. R2b calls this section "Pinned folders" and has it off; the app calls it "Folders" and has it on. A Home someone arranged in Customize Home stays as they saved it. At accessibility sizes the folders come before B4b's document list.
- **27 Dec, unnumbered (THE-151).** A document card is its first page, without the canvas-colored well of `30:3821` around it, and the name and date are centered below. Cards are at least 180 pt wide, as many as fit, on Home and in folders.
- **27 Dec, unnumbered (THE-152).** One "+" instead of R2's quick-create cards and the "New Notebook ▾" split button. A press shows the options at once; a double-click makes a quick note (last-used paper, named by date and time) and asks nothing, whatever "Skip the options" says. The same "+" is on folder pages and in the sidebar. The first-launch page has one New Notebook button and its import cards.
- **17 Dec, unnumbered.** The toast's action button is white at 16 %.

## Open

- Planned work and UI follow-ups: [`../backlog.md`](../backlog.md).
- Split view is not restored after a relaunch.
- Owner question: should the Mac use the find bar too?
- Not verified on a device: the accessibility criteria (44 × 44 pt targets, VoiceOver, keyboard, AX5, Increase Contrast, Reduce Transparency and Motion). Contrast must be at least 4.5:1 for text and 3:1 for controls.
