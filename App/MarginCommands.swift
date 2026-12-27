import MarginCore
import SwiftUI

#if os(macOS)
import AppKit

extension FocusedValues {
    @Entry var marginSession: AppSession?
    @Entry var marginPage: UUID?
}

/// The Mac menu bar, built from the command map (MarginCore/Commands): titles, symbols and keys come from the
/// catalog, actions from the focused library and editor (`marginCommands`, `marginEditorCommands`).
struct MarginCommands: Commands {
    @FocusedValue(\.marginSession) private var session
    @FocusedValue(\.marginPage) private var pageID
    @FocusedValue(\.marginCommands) private var library
    @FocusedValue(\.marginEditorCommands) private var editorCommands
    @Environment(\.openWindow) private var openWindow

    private var handlers: CommandHandlers {
        var h = (library ?? CommandHandlers()).merging(editorCommands)
        h.add(.newWindow) { openWindow(id: "margin") }
        // ⌘⌫ deletes to the start of the line in a text field; it must never trash the document while someone types.
        if let trash = h[.moveToRecentlyDeleted] {
            h.add(.moveToRecentlyDeleted, enabled: trash.isEnabled) {
                if NSApp.keyWindow?.firstResponder is NSTextView {
                    NSApp.sendAction(Selector(("deleteToBeginningOfLine:")), to: nil, from: nil)
                } else {
                    trash.run()
                }
            }
        }
        // While a sheet is open these would open a second one behind it, or take its place and what was typed in it.
        for id in [CommandID.newNotebook, .quickNote, .newDocument, .newFolder, .newSmartFolder, .export, .share, .saveCopy, .pageTemplate, .move, .alsoShowIn, .flashcards] {
            guard var create = h[id] else { continue }
            let run = create.run
            create.run = { if !Self.sheetIsOpen { run() } }
            h[id] = create
        }
        return h
    }

    /// A menu-bar item: shown even when this context can't run it (disabled), as Mac menus do.
    private func item(_ id: CommandID, _ h: CommandHandlers, bindsShortcut: Bool = true) -> some View {
        var table = h
        if table[id] == nil { table.add(id, enabled: false) {} }
        return CommandButton(id: id, handlers: table, bindsShortcut: bindsShortcut)
    }

    var body: some Commands {
        let h = handlers
        // File (ref 092): create, import, the document commands of the title menu, tabs.
        CommandGroup(replacing: .newItem) {
            item(.newWindow, h)
            item(.newNotebook, h)
            item(.quickNote, h)
            item(.newDocument, h)
            item(.newFolder, h)
            item(.newSmartFolder, h)
            Divider()
            Menu("Import") {
                Button("PDF…") { h.run(.importPDF) }.disabled(!h.isEnabled(.importPDF))
                Button("Margin File…") { h.run(.importMargin) }.disabled(!h.isEnabled(.importMargin))
            }
            Divider()
            item(.rename, h)
            item(.move, h)
            item(.alsoShowIn, h)
            item(.duplicate, h)
            item(.favorite, h)
            item(.tags, h)
            Divider()
            item(.pageTemplate, h)
            item(.export, h)
            item(.saveCopy, h)
            item(.print, h)
            Divider()
            item(.showInFolder, h)
            item(.documentInfo, h)
            item(.moveToRecentlyDeleted, h)
            Divider()
            // Listed before the system Close, so ⌘W closes the tab while a notebook is open and the window otherwise.
            item(.closeTab, h)
            item(.nextTab, h)
            item(.previousTab, h)
        }
        CommandGroup(after: .sidebar) {
            item(.toggleSidebar, h)
            item(.focusMode, h)
        }
        // Edit: Find. In the library ⌘F searches; in a notebook the editor's own search button owns ⌘F, so the menu
        // item shows without binding it a second time.
        CommandGroup(after: .pasteboard) {
            Divider()
            if h[.find] != nil { item(.find, h) } else { item(.findInDocument, h, bindsShortcut: false) }
        }
        CommandMenu("Go") {
            item(.home, h)
            item(.favorites, h)
            item(.recentlyDeleted, h)
            Divider()
            item(.search, h)
            item(.quickOpen, h)
        }
        // Tools (ref 096), in the spec's order; a tool added to `EditorTool` is appended with its own key.
        // No modifier, so each is off while a text draft is open.
        CommandMenu("Tools") {
            ForEach(Self.menuTools, id: \.self) { tool in item(tool.commandID, h) }
        }
        CommandGroup(after: .toolbar) {
            item(.zoomIn, h)
            item(.zoomOut, h)
            item(.fitWidth, h)
        }
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") {
                if !NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil), keys.reachSelection { session?.editor?.cutSelection() }
            }.keyboardShortcut("x", modifiers: .command)
            Button("Copy") {
                if !NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil), keys.reachSelection, let editor = session?.editor { editor.clipboard = editor.selection }
            }.keyboardShortcut("c", modifiers: .command)
            Button("Paste") {
                if !NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil), keys.reachPage, let pageID, let session {
                    session.editor?.pasteFromClipboard(into: pageID, in: session)
                }
            }.keyboardShortcut("v", modifiers: .command)
            Button("Delete Selection") {
                if nativeText { NSApp.sendAction(Selector(("deleteBackward:")), to: nil, from: nil) }
                else if keys.reachSelection { session?.editor?.deleteSelection() }
            }.keyboardShortcut(.delete, modifiers: [])
            Button("Select All") {
                if !NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil), let pageID { session?.editor?.selectAll(on: pageID) }
            }.keyboardShortcut("a", modifiers: .command)
        }
    }
    private var nativeText: Bool { NSApp.keyWindow?.firstResponder is NSTextView }
    /// A sheet is a window of its own and takes the keys.
    private static var sheetIsOpen: Bool { NSApp.keyWindow?.isSheet == true }
    /// Read when a key is pressed: which keys reach the ink.
    private var keys: EditorKeys {
        EditorKeys(hasSelection: session?.editor?.selection.isEmpty == false, isTyping: nativeText, sheetIsOpen: Self.sheetIsOpen)
    }

    /// The spec's order (ref 096); keys come from `EditorTool.shortcut`, the single source (lasso is V, the laser needs L).
    private static let order: [EditorTool] = [.eraser, .highlighter, .lasso, .laser, .pen, .pencil, .shapes, .sticky, .text]
    private static let menuTools: [EditorTool] = order + EditorTool.allCases.filter { !order.contains($0) }
}
#endif
