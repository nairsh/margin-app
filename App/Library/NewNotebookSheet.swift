#if os(iOS)
import MarginCore
import SwiftUI

/// The New Notebook form of the iPhone and compact windows, and of ⌘N in the editor.
struct NewNotebookSheet: View {
    let session: AppSession
    let folderID: UUID?
    @Environment(\.dismiss) private var dismiss
    @State private var title = "Untitled Notebook"
    @State private var cover = ColorRGBA.covers[0]
    @State private var paper = PaperStyle.blank
    @State private var size = PageSize.a4

    var body: some View {
        NavigationStack {
            Form {
                Section("Notebook") {
                    TextField("Title", text: $title).accessibilityIdentifier("notebookTitleField")
                    // Large text on iPhone: the swatches move under the label instead of squeezing it.
                    ViewThatFits(in: .horizontal) {
                        HStack { Text("Cover"); Spacer(); HStack(spacing: 0) { swatches } }
                        VStack(alignment: .leading) { Text("Cover"); HStack(spacing: 0) { swatches } }
                    }
                }
                Section("Paper") {
                    TemplateGrid(paper: $paper, size: $size).padding(.vertical, 8)
                }
            }
            .navigationTitle("New Notebook")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        session.perform {
                            let summary = try session.library.createNotebook(title: title.trimmingCharacters(in: .whitespacesAndNewlines), paper: paper, pageSize: size, coverColor: cover, folderID: folderID)
                            session.createdNotebookID = summary.id
                            dismiss()
                        }
                    }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).accessibilityIdentifier("createNotebookButton")
                }
            }
        }
    }

    /// 30 × 38 covers in 44 pt tap areas. A dark checkmark, as on folder colours: white is faint on pastels.
    private var swatches: some View {
        ForEach(ColorRGBA.covers, id: \.self) { color in
            Button { cover = color } label: {
                RoundedRectangle(cornerRadius: 6).fill(color.swiftUIColor).frame(width: 30, height: 38)
                    .overlay { if cover == color { Image(systemName: "checkmark").foregroundStyle(.black.opacity(0.65)) } }
                    .tapTarget()
            }.buttonStyle(.plain).accessibilityLabel("\(color.name) cover").accessibilityAddTraits(cover == color ? .isSelected : [])
        }
    }
}
#endif
