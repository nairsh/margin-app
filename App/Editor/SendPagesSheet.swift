import MarginCore
import SwiftUI

/// "Copy to…" and "Move to…" (THE-139): pick the notebook the pages go to; they land at its end. Closing the sheet stops it,
/// and then nothing has changed.
struct SendPagesSheet: View {
    let editor: EditorState
    let session: AppSession
    let pageIDs: [UUID]
    let moving: Bool
    var sent: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var target: UUID?
    @State private var done = 0
    @State private var sending: Task<Void, Never>?
    @State private var problem: String?

    private var notebooks: [NotebookSummary] {
        session.library.notebooks.filter { $0.id != editor.document.notebook.id && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)) }
            .sorted { $0.modifiedAt > $1.modifiedAt }
    }

    var body: some View {
        MSheet {
            MSheetHeader(title: "\(moving ? "Move" : "Copy") \(pageCountText(pageIDs.count)) to", cancel: { dismiss() },
                         confirmTitle: moving ? "Move" : "Copy", confirmDisabled: target == nil || sending != nil, confirm: send,
                         cancelIdentifier: "sendPagesCancel", confirmIdentifier: "sendPagesConfirm")
        } content: {
            if let problem {
                Text(problem).mText(.callout).foregroundStyle(DS.token.accentRed).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("sendPagesProblem")
            }
            if sending != nil {
                Text("Page \(min(done + 1, pageIDs.count)) of \(pageIDs.count)…").mText(.body).monospacedDigit().foregroundStyle(DS.token.textSecondary)
                ProgressView(value: Double(done), total: Double(max(1, pageIDs.count))).tint(DS.token.accentFill)
            } else {
                MSearchField(text: $query, prompt: "Search notebooks", filled: true)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) { ForEach(notebooks) { row($0) } }
                    if notebooks.isEmpty {
                        Text(query.isEmpty ? "There is no other notebook yet." : "No notebook found.").mText(.callout).foregroundStyle(DS.token.textSecondary).padding(.top, 24)
                    }
                }
                .frame(minHeight: 160, idealHeight: 350, maxHeight: 380)
                Text(moving ? "Added at the end of that notebook. Recordings and version history stay here." : "Added at the end of that notebook. Recordings are not copied.")
                    .mText(.caption).foregroundStyle(DS.token.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(idealWidth: 460, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain).accessibilityIdentifier("sendPagesSheet")
        .presentationBackground(DS.token.surfaceRaised)
        .presentationSizing(.form.fitted(horizontal: true, vertical: true))
        .onDisappear { sending?.cancel() }
    }

    private func row(_ notebook: NotebookSummary) -> some View {
        let chosen = notebook.id == target
        return Button { target = notebook.id } label: {
            HStack(spacing: 12) {
                MDocIcon(pdf: notebook.hasPDF, size: 18).foregroundStyle(DS.token.textSecondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(notebook.title).mText(.body).foregroundStyle(DS.token.textPrimary).lineLimit(1)
                    Text(session.library.primaryFolder(in: notebook.folderIDs)?.name ?? "Home").mText(.caption).foregroundStyle(DS.token.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if chosen { Image(systemName: "checkmark").foregroundStyle(DS.token.accentBlue) }
            }
            .padding(.horizontal, 10).frame(minHeight: 52)
            .background(chosen ? DS.token.controlHover : .clear, in: RoundedRectangle(cornerRadius: DS.radius.row))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine).accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("sendPagesTo_\(notebook.title)")
    }

    private func send() {
        guard let target, sending == nil, editor.commitText() else { return }
        problem = nil; done = 0
        sending = Task {
            defer { sending = nil }
            do {
                try await editor.sendPages(pageIDs, to: try session.shared.editor(for: target), moving: moving) { done = $0 }
                sent()
                dismiss()
            } catch is CancellationError {} catch { problem = "The pages couldn't be \(moving ? "moved" : "copied"). \(error.localizedDescription)" }
        }
    }
}

extension EditorState {
    /// The toast's Undo takes the pages out of the other notebook again, and after a move brings them back here.
    func sendPages(_ ids: [UUID], to other: EditorState, moving: Bool, progress: @MainActor (Int) -> Void) async throws {
        guard other.commitText() else { throw CocoaError(.fileWriteUnknown) }
        let sent = try await document.sendPages(ids, to: other.document, moving: moving) { done, _ in progress(done) }
        // The edits are made: this tells both editors, and saves.
        other.change {}
        change {}
        reconcilePages()
        let text = "\(pageCountText(sent.count)) \(moving ? "moved" : "copied") to “\(other.document.notebook.title)”."
        notice = EditorNotice(text: text, kind: moving ? .undoable : .info, undo: { [weak self] in
            if moving {
                self?.undo()
                guard let self, ids.allSatisfy({ self.page($0) != nil }) else { return }
            }
            let there = sent.map(\.id).filter { other.page($0) != nil }
            if !there.isEmpty, !other.change({ try other.document.removePages(there) }) { self?.errorMessage = other.errorMessage }
        })
    }
}
