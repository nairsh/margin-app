import MarginCore
import SwiftUI

extension LinkState {
    var unavailableReason: String? {
        switch self {
        case .ok: nil
        case .notebookTrashed: "The linked notebook is in Recently Deleted"
        case .pageTrashed: "The linked page is in Deleted Pages"
        case .purged: "The linked page was deleted"
        case .notSynced: "The linked page isn't on this device yet"
        case .notFound: "The linked page isn't in your library"
        case .unreadable: "The linked notebook can't be read right now"
        }
    }
}

struct LinkPickerView: View {
    let session: AppSession
    let editor: EditorState
    let pageID: UUID
    let rect: CGRect
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var targetNotebook: Notebook?
    @State private var error: String?
    var body: some View {
        NavigationStack {
            List {
                if let notebook = targetNotebook {
                    Section(notebook.title) {
                        Button("The whole notebook") { create(LinkTarget(notebookID: notebook.id)) }
                        ForEach(Array(notebook.pages.enumerated()), id: \.element.id) { index, page in
                            Button { create(LinkTarget(notebookID: notebook.id, pageID: page.id)) } label: { Label("Page \(index + 1)", systemImage: "doc.text") }
                                .accessibilityIdentifier("linkTargetPage\(index + 1)")
                        }
                    }
                    Button("Choose Another Notebook") { targetNotebook = nil }
                } else {
                    ForEach(session.library.notebooks.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }) { notebook in
                        Button {
                            do { targetNotebook = try session.library.openNotebook(notebook.id).notebook }
                            catch { self.error = error.localizedDescription }
                        } label: { Label { Text(notebook.title) } icon: { MDocIcon(pdf: notebook.hasPDF) } }.accessibilityIdentifier("linkTargetNotebook_\(notebook.title)")
                    }
                }
                if let error { Text(error).foregroundStyle(DS.token.accentRed) }
            }.safeAreaInset(edge: .top, spacing: 0) {
                if targetNotebook == nil {
                    MSearchField(text: $query, prompt: "Find a notebook", identifier: "linkSearchField")
                        .padding(.horizontal, 20).padding(.bottom, 8).background(DS.token.surfaceWindow)
                }
            }
                .mSheetPage("Link to…", cancel: { dismiss() })
                .safeAreaInset(edge: .bottom) {
                    Text("The link stays with its ink when you move or resize it.").mText(.caption).foregroundStyle(DS.token.textSecondary).padding().frame(maxWidth: .infinity).background(.bar)
                }
        }.macSheetFrame(minWidth: 300, idealWidth: 520, minHeight: 440, idealHeight: 640)
    }
    private func create(_ target: LinkTarget) {
        guard editor.commitText(), let page = editor.page(pageID) else { return }
        if editor.change({ try editor.document.setLinks(page.links + [PageLink(rect: rect, target: target)], forPage: pageID) }) {
            editor.notice = EditorNotice(text: "Link added. Tap it with the lasso to open it.", kind: .undoable)
            dismiss()
        }
    }
}

struct PageLinkOverlay: View {
    let page: PageInfo
    let editor: EditorState
    let session: AppSession
    let scale: CGFloat
    var body: some View {
        ForEach(page.links) { link in PageLinkChip(link: link, page: page, editor: editor, session: session, scale: scale) }
    }
}

/// One link. Its state loads off the main actor (a closed target's notebook.json) and again when the target
/// notebook's summary changes. ponytail: a fetch finishing (not synced → not found) shows when the page reappears.
private struct PageLinkChip: View {
    let link: PageLink
    let page: PageInfo
    let editor: EditorState
    let session: AppSession
    let scale: CGFloat
    @State private var state: LinkState?
    /// The target notebook's summary, and its live pages when it is the one being edited (a page trashed here).
    private struct Key: Hashable { var target: LinkTarget; var summary: NotebookSummary?; var pages: [UUID]? }
    var body: some View {
        let reason = state?.unavailableReason
        Button {
            if let reason { editor.errorMessage = reason }
            else { session.open(notebook: link.target.notebookID, page: link.target.pageID) }
        } label: {
            VStack(spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: reason == nil ? "link" : "exclamationmark.triangle")
                    Text(reason ?? "Open linked page").lineLimit(2)
                }.mText(.caption).padding(.horizontal, 6).padding(.vertical, 4)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                Rectangle().frame(height: 1)
            }.foregroundStyle(reason == nil ? Color.blue : Color.secondary)
                .frame(width: max(44, link.rect.width * scale), height: max(30, link.rect.height * scale), alignment: .bottomLeading)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(reason.map { "Broken link: \($0)" } ?? destination(link.target))
            .accessibilityInputLabels([reason == nil ? "Open linked page" : "Broken link"])   // Voice Control: the words on screen
            .accessibilityIdentifier(reason == nil ? "pageLink" : "brokenPageLink")
            .contextMenu {
                if let reason { Text(reason) }
                Button("Remove Link", role: .destructive) {
                    editor.change { try editor.document.setLinks(page.links.filter { $0.id != link.id }, forPage: page.id) }
                }
            }
            .allowsHitTesting((editor.tool == .lasso || editor.tool == .text) && editor.selection.isEmpty && editor.textDraft == nil)
            .offset(x: link.rect.minX * scale, y: link.rect.minY * scale)
            .task(id: Key(target: link.target, summary: session.library.summary(link.target.notebookID),
                          pages: link.target.notebookID == editor.document.notebook.id ? editor.document.notebook.pages.map(\.id) : nil)) {
                state = await session.library.state(of: link.target)
            }
    }
    /// "Link to Biology, page 3". The page number is read from an open target notebook only (no file read per link).
    private func destination(_ target: LinkTarget) -> String {
        let title = session.library.summary(target.notebookID)?.title ?? "notebook"
        let pages = target.notebookID == editor.document.notebook.id ? editor.document.notebook.pages : []
        let number = target.pageID.flatMap { id in pages.firstIndex { $0.id == id } }.map { ", page \($0 + 1)" } ?? ""
        return "Link to \(title)\(number)"
    }
}

struct BacklinksView: View {
    let session: AppSession
    let pageID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var pending: Backlink?
    var body: some View {
        NavigationStack {
            let links = session.library.backlinks(to: session.editor?.document.notebook.id ?? UUID(), page: pageID)
            List {
                if links.isEmpty { WSEmpty(symbol: "link", title: "No backlinks yet", message: "Pages that link here appear in this list.").frame(maxHeight: .infinity) }
                ForEach(links, id: \.link.id) { link in
                    Button { pending = link; dismiss() } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(session.library.summary(link.notebookID)?.title ?? "Notebook").mText(.headline)
                            Text("Page \(link.pageIndex + 1)").mText(.callout).foregroundStyle(DS.token.textSecondary)
                        }.padding(.vertical, 5)
                    }.accessibilityIdentifier("backlinkRow")
                }
            }.mSheetPage("Backlinks", confirm: { dismiss() })
        }
        .onDisappear { if let pending { session.open(notebook: pending.notebookID, page: pending.pageID) } }
        .macSheetFrame(minWidth: 300, idealWidth: 500, minHeight: 400, idealHeight: 580)
    }
}
