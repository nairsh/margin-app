# Commands

Every user action is a command, so it has one title, one symbol, one keyboard shortcut and one implementation, wherever it appears. "Wherever" means the title menu, the "…" menu, context menus, action bars, the Mac menu bar and the ⌘K palette. This rule comes from design plan §11–12 and handoff recommendation 4.

## Where things live

| Part | File | What it holds |
|---|---|---|
| Ids, titles, symbols, shortcuts | `MarginCore/Sources/MarginCore/Commands/CommandCatalog.swift` | `CommandID` constants, `CommandCatalog.standard`, the menu layouts (`CommandMenus`) |
| Types | `MarginCore/…/Commands/Command.swift` | `CommandSpec`, `KeyShortcut` (with Mac notation) |
| ⌘K ranking | `MarginCore/…/Commands/CommandPalette.swift` | Order of action rows: exact title, title prefix, word starts, keywords, initials |
| What a command does | `App/Commands/CommandRouting.swift` | `CommandHandlers` (id → action, enabled, toggle state), `CommandMenuContent`, focused values |
| Library and document actions | `App/Library/LibraryCommands.swift` | `commandHandlers` (creation, navigation, tabs, open document), `documentCommands(for:)`, `folderCommands(for:)` |
| Page thumbnail actions | `App/Editor/PageManager.swift` | `EditorState.pageCommands(for:…)`, with "Copy to Notebook…" and "Move to Notebook…" (`SendPagesSheet`); the page navigator adds rotate, share, history, tags and link |
| Editor-only actions | `EditorView.editorCommands` | Find, page template, zoom, undo/redo, tools |
| Mac menu bar | `App/MarginCommands.swift` | Built from the catalog plus the two focused tables |

Tests: `MarginCore/Tests/MarginCoreTests/CommandTests.swift`. They check:
- ids are unique;
- menu layouts use only known commands;
- no two live commands share a shortcut;
- the design's shortcut table;
- the title menu's Figma order;
- the notebook's press-and-hold menu stays short and has every action once;
- the palette ranking.

## Adding a command

1. Add a `CommandID` constant and a `CommandSpec` to `CommandCatalog.standard`. Use the frozen V3.5 wording, for example "Move to Recently Deleted", "Add to Favorites" or "Share or Export…".
   - Give it a `shortTitle` if compact action bars need one.
   - Give it an `activeTitle` if it toggles.
   - Give it `keywords` for ⌘K.
   - Keep any UI-test `identifier`.
2. Put it in a layout in `CommandMenus` if a menu should show it.
3. Register what it does in the context that can run it: `h.add(.myCommand, enabled: …) { … }` (`title:` for one that names its target, "Move After Page 3"; `addSubmenu` for one that offers choices). A context that can't run it simply doesn't register it, and menus leave it out. The Mac menu bar shows it greyed out instead.
4. Run `swift test --filter CommandTests`. The shortcut-clash test catches a key used twice.

Every command button gets an accessibility identifier: the catalog's `identifier` if it has one (kept for older UI tests, e.g. `newNotebookMenuItem`), otherwise `command.<id>` (e.g. `command.document.duplicate`). iOS menus drop identifiers on buttons inside a `Section`, so `CommandMenuContent` splits groups with dividers.

The handler tables are published to the menu bar with `focusedSceneValue` on the Mac only. The iPad menu bar (phase 7) will publish them there too. Context menus and action bars take the table directly.

Commands on the canvas and commands in the library may share a key, because a pane shows one or the other. Editor tools come from `EditorTool` and keep their single letters. Those letters only work while the canvas has focus and no text is being typed.

## Shortcuts (Mac menu bar today; iPad keyboards in phase 7)

| Shortcut | Command | Shortcut | Command |
|---|---|---|---|
| ⌘N | New Window | ⌥⌘N | New Notebook |
| ⇧⌘N | New Folder | ⇧⌘H | Home |
| ⌥⌘F | Search | ⌘K | Quick Open (opens search until the palette ships) |
| ⌘F | Find in Document; Find in the library | ⌃⌘S | Show or Hide Sidebar |
| ⌘R | Rename | ⌘D | Duplicate |
| ⇧⌘E | Share or Export… | ⌘⌫ | Move to Recently Deleted |
| ⇧⌘W | Close Window (Mac) | ⌥⌘W | Close All (Mac) |
| ⌘W | Close Tab; the window when no notebook is open (Mac) | ⌃⇥ / ⌃⇧⇥ | Next / previous tab |
| ⌘= ⌘- ⌘0 | Zoom in, out, fit width | E H V L P 2 S N T | Tools (canvas focus only) |

Reserved for later phases, already in the catalog:
- ⇧⌘F focus mode;
- ⌥⌘I inspector;
- ⇧⌘T reopen closed tab;
- ⌘P print.

⌘⌫ never trashes a document while a text field has focus. There it deletes to the start of the line, as usual.

## Open questions

- **⌘I:** the design gives it to Document Info, but it is Italic in the Format menu. For now Document Info has no shortcut.
- **⌘N:** it is New Window on the Mac (⌥⌘N makes a notebook) but New Notebook on iPad.
