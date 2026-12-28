import MarginCore
import SwiftUI
import UniformTypeIdentifiers

/// A notebook dragged inside the app. A type of its own, so a folder doesn't light up for text from another app, and
/// another app's text field doesn't get an id.
struct NotebookDrag: Codable, Transferable {
    let id: UUID
    static let type = UTType(exportedAs: "com.nairsh.margin.notebook-drag")
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: type)
    }
}

extension View {
    /// Notebooks dropped on a folder move there, out of the folder the window shows, like "Move…", with Undo. "Also Show
    /// In…" is the way to have one in both. The folder under the finger gets a blue edge.
    func folderDrop(_ folder: Folder, session: AppSession) -> some View {
        modifier(NotebookDrop(moves: true, session: session) { [session] ids, source in
            session.perform { try session.moveDocuments(ids, toFolder: folder.id, from: source) }
        })
    }

    /// Notebooks dropped on a tag get it, with Undo.
    func tagDrop(_ tag: Tag, session: AppSession) -> some View {
        modifier(NotebookDrop(moves: false, session: session) { [session] ids, _ in session.addTag(tag, to: ids) })
    }
}

private struct NotebookDrop: ViewModifier, DropDelegate {
    /// The documents leave where they were.
    let moves: Bool
    let session: AppSession
    /// What was dropped, and the folder the window showed.
    let drop: @MainActor @Sendable (Set<UUID>, UUID?) -> Void
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: DS.radius.button).strokeBorder(DS.token.accentBlue, lineWidth: 2)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .onDrop(of: [NotebookDrag.type], delegate: self)
    }

    func dropEntered(info: DropInfo) { targeted = true }
    func dropExited(info: DropInfo) { targeted = false }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        #if os(iOS)
        DropProposal(operation: moves ? .move : .copy)   // no green "+" for a move: it doesn't stay where it was
        #else
        nil
        #endif
    }

    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        let items = info.itemProviders(for: [NotebookDrag.type])
        guard !items.isEmpty else { return false }
        // Several dragged together are one move, with one Undo.
        let dropped = Dropped(waiting: items.count)
        let source = session.location?.folderID
        for item in items {
            _ = item.loadTransferable(type: NotebookDrag.self) { [drop] result in
                let id = (try? result.get())?.id
                Task { @MainActor in
                    guard let ids = dropped.add(id) else { return }
                    drop(ids, source)
                }
            }
        }
        return true
    }

    @MainActor private final class Dropped {
        private var waiting: Int
        private var ids: Set<UUID> = []
        init(waiting: Int) { self.waiting = waiting }
        /// All of them, once the last one is in.
        func add(_ id: UUID?) -> Set<UUID>? {
            if let id { ids.insert(id) }
            waiting -= 1
            return waiting == 0 && !ids.isEmpty ? ids : nil
        }
    }
}

enum FolderStyle {
    static let colors: [(name: String, color: ColorRGBA)] = WSFolderPalette.all.map { ($0.name, $0.front) }
    static let symbols = ["sum", "atom", "leaf", "flask", "book.closed", "graduationcap", "briefcase", "heart", "star", "music.note"]
    static func name(for symbol: String) -> String {
        switch symbol {
        case "sum": "Maths"
        case "atom": "Physics"
        case "leaf": "Nature"
        case "flask": "Chemistry"
        case "book.closed": "Book"
        case "graduationcap": "Study"
        case "briefcase": "Work"
        case "heart": "Heart"
        case "star": "Star"
        case "music.note": "Music"
        default: "Folder"
        }
    }
}

#if os(iOS)
struct FolderTile: View {
    let folder: Folder
    let session: AppSession
    let listMode: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    private var large: Bool { typeSize.isAccessibilitySize }

    var body: some View {
        HStack(spacing: large ? 12 : 16) {
            if listMode {
                icon.frame(width: large ? 88 : 58, height: large ? 108 : 64)
                details
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    icon.frame(height: 140)
                    details
                }
                Spacer(minLength: 0)
            }
        }
        .folderDrop(folder, session: session)
    }

    private var icon: some View {
        // The tile's label says "folder"; its style is the tile's value.
        WSFolderIcon(folder: folder, width: listMode ? (large ? 72 : 52) : 120).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private var details: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(folder.name).mText(.headline).foregroundStyle(DS.token.textPrimary)
                .lineLimit(large ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
            Text(folder.modifiedAt ?? folder.createdAt, style: .date).mText(.caption).foregroundStyle(DS.token.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct NewFolderSheet: View {
    let session: AppSession
    let parentID: UUID?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var colorIndex = 0
    /// nil: a plain folder.
    @State private var symbol: String?
    @FocusState private var editingName: Bool
    var body: some View {
        NavigationStack {
            Form {
                TextField("Folder name", text: $name).focused($editingName).submitLabel(.done)
                    .onSubmit { editingName = false }.accessibilityIdentifier("folderNameField")
                Section("Color") {
                    HStack(spacing: 0) {   // the 44 pt tap areas keep 14 pt between the circles
                        ForEach(FolderStyle.colors.indices, id: \.self) { index in
                            Button { editingName = false; colorIndex = index } label: {
                                Circle().fill(FolderStyle.colors[index].color.swiftUIColor).frame(width: 30, height: 30)
                                    .overlay { if colorIndex == index { Image(systemName: "checkmark").foregroundStyle(.black.opacity(0.65)) } }
                                    .tapTarget()
                            }.buttonStyle(.plain).accessibilityLabel(FolderStyle.colors[index].name)
                                .accessibilityIdentifier("folderColour\(index)")
                                .accessibilityAddTraits(colorIndex == index ? .isSelected : [])
                        }
                    }
                }
                Section("Symbol") {
                    EvenGrid(columns: 6, spacing: 8) {
                        ForEach([nil] + FolderStyle.symbols.map(Optional.some), id: \.self) { value in
                            Button { editingName = false; symbol = value } label: {
                                Group {
                                    if let value { WSFolderGlyph(symbol: value, size: 22) } else { Image(systemName: "folder").accessibilityHidden(true) }
                                }.frame(maxWidth: 46).frame(height: 44)
                                    .background(symbol == value ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel(value.map(FolderStyle.name) ?? "No symbol").accessibilityAddTraits(symbol == value ? .isSelected : [])
                                .accessibilityIdentifier("folderSymbol_\(value ?? "none")")
                        }
                    }
                }
            }
            .mSheetPage("New Folder", cancel: { dismiss() }, confirmTitle: "Create",
                        confirmDisabled: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, confirm: create,
                        confirmIdentifier: "createFolderButton")
        }
    }

    private func create() {
        do {
            try session.library.createFolder(name: name.trimmingCharacters(in: .whitespacesAndNewlines), parent: parentID,
                                             color: FolderStyle.colors[colorIndex].color, symbol: symbol)
            dismiss()
        } catch { session.errorMessage = error.localizedDescription }
    }
}
#endif
