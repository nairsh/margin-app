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
    @State private var paper: PaperStyle
    @State private var size: PageSize
    private let startSize: PageSize
    private let memory = NewDocumentMemory(defaults: Prefs.store)

    /// Starts from the paper and size of the last notebook, which New Notebook takes without asking.
    init(session: AppSession, folderID: UUID?) {
        self.session = session
        self.folderID = folderID
        let last = memory.load()
        startSize = last.paperSize == .letter ? .letter : .a4
        _paper = State(initialValue: last.paper)
        _size = State(initialValue: startSize)
    }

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
                            // This form knows two sizes, both upright: another size or landscape is only replaced by a choice here.
                            var last = memory.load()
                            last.paper = paper
                            if size != startSize { last.paperSize = size == .letter ? .letter : .a4; last.orientation = .portrait }
                            memory.save(last)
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
