import MarginCore
import SwiftUI

/// "Document Info": what the document is, where it lives and when it changed. Read only.
struct DocumentInfoSheet: View {
    let session: AppSession
    let notebookID: UUID
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        MSheet {
            MSheetHeader(title: "Document Info", confirm: { dismiss() }, confirmIdentifier: "documentInfoDone")
        } content: {
            if let summary = session.library.summary(notebookID) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows(summary).enumerated()), id: \.offset) { index, item in
                        // Not LabeledContent: outside a form the Mac makes it only as wide as its words.
                        HStack(spacing: 16) {
                            Text(item.name).mText(.body).foregroundStyle(DS.token.textSecondary)
                            Spacer(minLength: 0)
                            Text(item.value).mText(.body).foregroundStyle(DS.token.textPrimary).multilineTextAlignment(.trailing)
                        }
                        .padding(.vertical, 12)
                        .overlay(alignment: .top) { if index > 0 { DS.token.borderSeparator.frame(height: 1) } }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("documentInfoSheet")
        .frame(idealWidth: 440)
        .presentationBackground(DS.token.surfaceRaised)
        .presentationSizing(.form.fitted(horizontal: true, vertical: true))
    }

    private func rows(_ summary: NotebookSummary) -> [(name: String, value: String)] {
        let library = session.library
        let folders = library.folders.filter { summary.folderIDs.contains($0.id) }.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let tags = library.tags.filter { summary.tagIDs.contains($0.id) }.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        func text(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }
        return [
            ("Name", summary.title),
            ("Type", summary.kindName),
            ("Pages", summary.pageCount.formatted()),
            ("Location", folders.isEmpty ? "Home" : folders.joined(separator: ", ")),
            ("Tags", tags.isEmpty ? "None" : tags.joined(separator: ", ")),
            ("Created", text(summary.createdAt)),
            ("Last edited", text(summary.modifiedAt)),
        ]
    }
}
