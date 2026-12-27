import MarginCore
import SwiftUI

struct FolderSheetRequest: Identifiable {
    let ids: Set<UUID>
    /// "Move…": out of the folder the window shows, into another. Else "Also Show In…": the folders one document is in.
    let moves: Bool
    let id = UUID()

    static func move(_ ids: Set<UUID>) -> Self { Self(ids: ids, moves: true) }
    static func alsoShow(_ id: UUID) -> Self { Self(ids: [id], moves: false) }
}

extension View {
    func folderSheet(_ request: Binding<FolderSheetRequest?>, session: AppSession) -> some View {
        sheet(item: request) {
            FolderSheet(session: session, request: $0).windowSheet()
        }
    }
}

/// Figma T3b `139:71537`: "Move N documents / from <folder>", Cancel and Move, a folder search field, the folder tree
/// (the current folder marked "current"), and "New folder in …" at the bottom. "Also Show In…" is the same sheet with
/// a checkmark on every folder the document is in; a tap puts it in or takes it out.
struct FolderSheet: View {
    let session: AppSession
    let request: FolderSheetRequest
    var moved: () -> Void = {}
    @Environment(\.dismiss) private var dismiss

    /// Move: nil is nothing chosen yet; `.some(nil)` the top level (Documents).
    @State private var target: UUID??
    /// Also Show In: the folders to be in, and those it was in when the sheet opened.
    @State private var shown: Set<UUID> = []
    @State private var before: Set<UUID> = []
    @State private var query = ""
    @State private var expanded: Set<UUID> = []
    @State private var naming = false
    @State private var newName = ""
    @FocusState private var nameFocused: Bool

    private var folders: [Folder] { session.library.folders }
    private var documents: [NotebookSummary] { request.ids.compactMap { session.library.summary($0) } }

    /// The folder the window shows, when the documents are in it: they are moved out of that one only.
    private var currentFolder: UUID? {
        guard request.moves, let id = session.location?.folderID, documents.contains(where: { $0.folderIDs.contains(id) }) else { return nil }
        return id
    }

    /// What "Move" takes them out of (`LibraryStore.moveNotebooks`): to Home, out of every folder.
    private var sourceName: String {
        let source: Set<UUID> = (target == .some(nil) ? nil : currentFolder).map { [$0] } ?? documents.reduce(into: []) { $0.formUnion($1.folderIDs) }
        let names = folders.filter { source.contains($0.id) }.map(\.name)
        return names.isEmpty ? "Home" : names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.formatted(.list(type: .and))
    }

    var body: some View {
        MSheet {
            let count = request.ids.count
            if request.moves {
                MSheetHeader(title: count == 1 ? "Move 1 document" : "Move \(count) documents", subtitle: "from \(sourceName)",
                             cancel: { dismiss() }, confirmTitle: "Move", confirmDisabled: target == nil, confirm: save,
                             confirmIdentifier: "moveConfirmButton")
                    .accessibilityElement(children: .contain)   // or the id would replace its buttons' own
                    .accessibilityIdentifier("moveSheetHeader")
            } else {
                MSheetHeader(title: "Also show in", subtitle: documents.first?.title,
                             cancel: { dismiss() }, confirm: save, confirmIdentifier: "foldersDoneButton")
            }
        } content: {
            MSearchField(text: $query, prompt: "Search folders", filled: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if query.isEmpty && request.moves { row(nil, depth: 0) }
                    ForEach(visibleRows, id: \.folder.id) { item in row(item.folder, depth: item.depth) }
                }
            }
            .frame(minHeight: 120, idealHeight: 350, maxHeight: 380)
            newFolderRow
            if !request.moves {
                Text("It stays one document: a change in one folder shows in all of them.")
                    .mText(.caption).foregroundStyle(DS.token.textSecondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(idealWidth: 460, maxHeight: .infinity, alignment: .top)   // a narrow window's sheet is taller than this
        .presentationBackground(DS.token.surfaceRaised)
        .presentationSizing(.form.fitted(horizontal: true, vertical: true))
        .onAppear {
            if !request.moves { before = documents.first?.folderIDs ?? []; shown = before }
            // Open the tree down to the current folder, as the frame shows (or to every folder the document is in).
            for id in currentFolder.map({ [$0] }) ?? shown {
                let path = session.library.folderPath(to: id).map(\.id)
                expanded.formUnion(request.moves ? path[...] : path.dropLast())
            }
        }
    }

    private func save() {
        session.perform {
            if request.moves {
                guard let target else { return }
                try session.moveDocuments(request.ids, toFolder: target, from: currentFolder)
                moved()
            } else if let now = documents.first {
                // Only what was tapped: a folder that came from another device meanwhile stays.
                try session.library.moveNotebook(now.id, toFolders: now.folderIDs.union(shown.subtracting(before)).subtracting(before.subtracting(shown)))
            }
            dismiss()
        }
    }

    private func isChosen(_ id: UUID?) -> Bool { request.moves ? target == .some(id) : id.map(shown.contains) ?? false }

    private func choose(_ id: UUID?) {
        if request.moves { target = .some(id) } else if let id, shown.remove(id) == nil { shown.insert(id) }
    }

    private var visibleRows: [(folder: Folder, depth: Int)] {
        if query.isEmpty { return session.library.folderTree { expanded.contains($0.id) } }
        return folders.filter { $0.name.localizedCaseInsensitiveContains(query) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { ($0, 0) }
    }

    @ViewBuilder private func row(_ folder: Folder?, depth: Int) -> some View {
        let id = folder?.id
        let chosen = isChosen(id)
        let hasChildren = folder.map { !session.library.childFolders(of: $0.id).isEmpty } ?? false
        let name = folder?.name ?? "Home"
        HStack(spacing: 8) {
            Group {
                if hasChildren, let folder, query.isEmpty {
                    Button {
                        if expanded.contains(folder.id) { expanded.remove(folder.id) } else { expanded.insert(folder.id) }
                    } label: {
                        Image(systemName: expanded.contains(folder.id) ? "chevron.down" : "chevron.right")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(DS.token.textSecondary)
                            .frame(width: 20, height: 36).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .mHitOutset()   // 20 × 36 pt chevron: 44 pt hit region on iPad
                    .accessibilityLabel(expanded.contains(folder.id) ? "Collapse \(name)" : "Expand \(name)")
                } else {
                    Color.clear.frame(width: 20, height: 1)
                }
            }
            Button { choose(id) } label: {
                HStack(spacing: 8) {
                    if let folder { MFolderGlyph(folder: folder, size: 15).frame(width: 20) } else {
                        Image(systemName: "tray.full").font(.system(size: 14)).foregroundStyle(DS.token.textSecondary).frame(width: 20)
                            .accessibilityHidden(true)
                    }
                    Text(name).mText(chosen ? .bodyMedium : .body).foregroundStyle(DS.token.textPrimary).lineLimit(1)
                    Spacer(minLength: 8)
                    if let id, id == currentFolder { Text("current").mText(.caption).foregroundStyle(DS.token.textSecondary) }
                    if !request.moves, chosen {
                        Image(systemName: "checkmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(DS.token.accentBlue)
                            .accessibilityHidden(true)
                    }
                }
                .frame(minHeight: 36).contentShape(Rectangle())
                .mHitOutset()   // 36 pt row: 44 pt hit region on iPad
            }
            .buttonStyle(.plain)
            .accessibilityLabel(id != nil && id == currentFolder ? "\(name), current folder" : name)
            .accessibilityAddTraits(chosen ? .isSelected : [])
            .accessibilityIdentifier("moveFolder_\(name)")
        }
        .padding(.leading, CGFloat(depth) * 14 + 4).padding(.trailing, 10)
        .background { if chosen && request.moves { RoundedRectangle(cornerRadius: 8).fill(DS.token.controlActive) } }
        .frame(minHeight: 44)
    }

    /// "+ New folder in “Mathematik”": inside the chosen folder, else the current one; the new folder is then chosen.
    private var newFolderParent: UUID? { target.flatMap { $0 } ?? (target == nil ? currentFolder : nil) }

    @ViewBuilder private var newFolderRow: some View {
        let parentID = newFolderParent
        let parentName = folders.first { $0.id == parentID }?.name
        if naming {
            HStack(spacing: 8) {
                TextField("Folder name", text: $newName).textFieldStyle(.roundedBorder).focused($nameFocused)
                    .onSubmit(createFolder).accessibilityLabel("Folder name").accessibilityIdentifier("moveNewFolderName")
                Button("Add") { createFolder() }.buttonStyle(.mPrimary)
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("moveNewFolderAdd")
            }
            .onAppear { nameFocused = true }
        } else {
            Button { naming = true } label: {
                Label(parentName.map { "New folder in “\($0)”" } ?? "New folder", systemImage: "plus")
                    .mText(.calloutMedium).foregroundStyle(DS.token.accentBlue).frame(minHeight: 44)
            }
            .buttonStyle(MPressStyle())
            .accessibilityIdentifier("moveNewFolderButton")
        }
    }

    private func createFolder() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let parentID = newFolderParent
        do {
            let folder = try session.library.createFolder(name: name, parent: parentID)
            if let parentID { expanded.insert(parentID) }
            choose(folder.id)
        } catch { session.errorMessage = error.localizedDescription }
        newName = ""
        naming = false
    }
}
