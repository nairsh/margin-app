import MarginCore
import SwiftUI

#if os(macOS)
import AppKit

extension FocusedValues {
    @Entry var marginSession: AppSession?
    @Entry var marginPage: UUID?
    @Entry var marginWindowCover: MarginWindowCover?
}

/// Drawn over the whole window but not a sheet, so the menu bar has to be told: a form (new notebook, folder, tags) or ⌘K.
enum MarginWindowCover { case form, palette }

/// The Mac menu bar, built from the command map (MarginCore/Commands): titles, symbols and keys come from the
/// catalog, actions from the focused library and editor (`marginCommands`, `marginEditorCommands`).
struct MarginCommands: Commands {
    @FocusedValue(\.marginSession) private var session
    @FocusedValue(\.marginPage) private var pageID
    @FocusedValue(\.marginCommands) private var library
    @FocusedValue(\.marginEditorCommands) private var editorCommands
    @FocusedValue(\.marginWindowCover) private var cover
    @Environment(\.openWindow) private var openWindow

    private var handlers: CommandHandlers {
        var h = (library ?? CommandHandlers()).merging(editorCommands)
        // Behind a sheet or a form nothing may happen: a second sheet, a page deleted or a tab closed unseen.
        // ⌘K still closes its own palette.
        let cover = cover
        h.guardEach { id in !Self.sheetIsOpen && (cover == nil || cover == .palette && id == .quickOpen) }
        // On Home, too: ⌘W would close the window, and the form with what was typed in it.
        if cover != nil { h.add(.closeTab) {} }
        h.add(.newWindow) { openWindow(id: "margin") }
        // A tool's key is a plain letter, which the menu bar takes before a text field gets it.
        for tool in EditorTool.allCases {
            guard var select = h[tool.commandID] else { continue }
            let run = select.run
            select.run = { if !Self.typeKeyInText(String(tool.shortcut)) { run() } }
            h[tool.commandID] = select
        }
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
        return h
    }

    /// A menu-bar item: shown even when this context can't run it (disabled), as Mac menus do.
    private func item(_ id: CommandID, _ h: CommandHandlers, bindsShortcut: Bool = true) -> some View {
        var table = h
        if table[id] == nil { table.add(id, enabled: false) {} }
        return CommandButton(id: id, handlers: table, bindsShortcut: bindsShortcut)
    }

    /// ⌘W has this one item: the tab while a notebook is open, else the window (the library, Settings).
    private func closeButton(_ h: CommandHandlers) -> some View {
        Button(h.isEnabled(.closeTab) ? "Close Tab" : "Close Window") {
            // Fonts, Colors and About float over the notebook, whose commands still answer.
            if let panel = NSApp.keyWindow as? NSPanel, panel.styleMask.contains(.closable), !Self.sheetIsOpen { panel.performClose(nil) }
            else if !h.run(.closeTab), !Self.sheetIsOpen { NSApp.keyWindow?.performClose(nil) }
        }.keyboardShortcut("w", modifiers: .command)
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
            closeButton(h)
            item(.nextTab, h)
            item(.previousTab, h)
        }
        // The system's own Close took ⌘W from Close Tab, and closed the window with a form and its text in it.
        CommandGroup(replacing: .saveItem) {
            if h.isEnabled(.closeTab) {
                Button("Close Window") { if !isCovered { NSApp.keyWindow?.performClose(nil) } }.keyboardShortcut("w", modifiers: [.command, .shift])
            }
            Button("Close All") {
                guard !isCovered else { return }
                for window in NSApp.windows where (window.isVisible || window.isMiniaturized) && window.styleMask.contains(.closable) { window.performClose(nil) }
            }.keyboardShortcut("w", modifiers: [.command, .option])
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
        // The text being typed in, else the page. Not the toolbar's buttons: their key would undo ink while someone types.
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") {
                if Self.filePanel != nil { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) }
                else if let text = Self.typing { text.breakUndoCoalescing(); if text.undoManager?.canUndo == true { text.undoManager?.undo() } } else { h.run(.undo) }
            }.keyboardShortcut("z", modifiers: .command)
            Button("Redo") {
                if Self.filePanel != nil { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) }
                else if let text = Self.typing { if text.undoManager?.canRedo == true { text.undoManager?.redo() } } else { h.run(.redo) }
            }.keyboardShortcut("z", modifiers: [.command, .shift])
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
                if Self.typeKeyInText("\u{7F}") { return }
                if nativeText { NSApp.sendAction(Selector(("deleteBackward:")), to: nil, from: nil) }
                else if keys.reachSelection { session?.editor?.deleteSelection() }
            }.keyboardShortcut(.delete, modifiers: [])
            Button("Select All") {
                if !NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil), keys.reachPage, let pageID { session?.editor?.selectAll(on: pageID) }
            }.keyboardShortcut("a", modifiers: .command)
        }
    }
    /// The text being edited. Text that can only be selected, like an answer of Ask AI, leaves the keys to the page.
    private static var typing: NSTextView? {
        guard let text = NSApp.keyWindow?.firstResponder as? NSTextView, text.isEditable else { return nil }
        return text
    }
    /// The system's open and save panels: their name field need not be a text view of this app.
    private static var filePanel: NSSavePanel? { NSApp.keyWindow as? NSSavePanel }
    private var nativeText: Bool { NSApp.keyWindow?.firstResponder is NSTextView }
    /// A menu item with a plain key was chosen by that key while someone types: gives it to the text as it came, so input
    /// methods (pinyin) see it too. False when it was chosen with the mouse, or nobody is typing.
    private static func typeKeyInText(_ key: String) -> Bool {
        guard let text: NSResponder = typing ?? filePanel?.firstResponder, let event = NSApp.currentEvent, event.type == .keyDown,
              event.charactersIgnoringModifiers?.lowercased() == key.lowercased() else { return false }
        text.keyDown(with: event)
        return true
    }
    private var isCovered: Bool { Self.sheetIsOpen || cover != nil }
    /// A sheet is a window of its own and takes the keys, and so does an open or save panel.
    private static var sheetIsOpen: Bool { NSApp.keyWindow?.isSheet == true || filePanel != nil }
    /// Read when a key is pressed: which keys reach the ink.
    private var keys: EditorKeys {
        EditorKeys(hasSelection: session?.editor?.selection.isEmpty == false, isTyping: nativeText, sheetIsOpen: isCovered)
    }

    /// The spec's order (ref 096); keys come from `EditorTool.shortcut`, the single source (lasso is V, the laser needs L).
    private static let order: [EditorTool] = [.eraser, .highlighter, .lasso, .laser, .pen, .pencil, .shapes, .sticky, .text]
    private static let menuTools: [EditorTool] = order + EditorTool.allCases.filter { !order.contains($0) }
}
#endif
