import MarginCore
import SwiftUI
import UniformTypeIdentifiers

/// "My templates" in the New Page and New document sheets: a row of the user's own papers, and a button that makes one
/// from a PDF (its first page) or an image. Any other PDF page becomes one with "Save Page as Template" in the editor.
struct OwnTemplatesRow: View {
    let templates: PaperTemplates
    @Binding var selected: PaperTemplate?
    @State private var choosing = false
    @State private var working = false
    @State private var renaming: PaperTemplate?
    @State private var deleting: PaperTemplate?
    @State private var name = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                MSectionLabel(title: "My templates")
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Add…") { choosing = true }.buttonStyle(.mPlain).disabled(working)
                    .accessibilityLabel("Add a template from a PDF or an image").accessibilityIdentifier("addOwnTemplate")
            }
            if templates.all.isEmpty {
                Text("Add a PDF or an image to write on it like paper.").mText(.caption).foregroundStyle(DS.token.textSecondary)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("ownTemplatesHint")
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) { ForEach(templates.all) { tile($0) } }.padding(2)
                }
            }
            if let problem {
                Text(problem).mText(.caption).foregroundStyle(DS.token.accentRed).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("ownTemplateProblem")
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.pdf, .image]) { result in
            switch result {
            case .success(let url): add(url)
            case .failure(let error): problem = error.localizedDescription
            }
        }
        .alert("Template name", isPresented: $renaming.isPresent()) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if let renaming, !name.isEmpty { attempt { try templates.rename(renaming.id, to: name) } }
            }
        }
        .confirmationDialog("Delete the template “\(deleting?.name ?? "")”?", isPresented: $deleting.isPresent(), titleVisibility: .visible) {
            Button("Delete Template", role: .destructive) {
                if let deleting {
                    if selected?.id == deleting.id { selected = nil }
                    attempt { try templates.remove(deleting.id) }
                }
            }
        } message: { Text("Pages that use it stay as they are. This can't be undone.") }
    }

    private func tile(_ template: PaperTemplate) -> some View {
        let chosen = selected?.id == template.id
        let shape = RoundedRectangle(cornerRadius: 6)
        return Button { selected = template } label: {
            VStack(spacing: 6) {
                TemplateThumbnail(template: template, url: templates.url(for: template.id))
                    .frame(width: 78, height: 98)
                    .background(DS.token.surfacePaper)
                    .overlay(shape.strokeBorder(chosen ? DS.token.accentBlue : DS.token.borderSubtle, lineWidth: chosen ? 2 : 1))
                Text(template.name).mText(chosen ? .calloutMedium : .callout)
                    .foregroundStyle(chosen ? DS.token.accentBlue : DS.token.textSecondary).lineLimit(1).frame(maxWidth: 86)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(MPressStyle())
        .accessibilityLabel("\(template.name), my template")
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("ownTemplate_\(template.name)")
        .contextMenu {
            Button("Rename", systemImage: "pencil") { name = template.name; renaming = template }.contextMenuIcon()
            Button("Delete…", systemImage: "trash", role: .destructive) { deleting = template }.contextMenuIcon(destructive: true)
        }
    }

    private func attempt(_ change: () throws -> Void) {
        do { try change(); problem = nil } catch { problem = error.localizedDescription }
    }

    private func add(_ url: URL) {
        working = true
        problem = nil
        Task {
            defer { working = false }
            do {
                let name = url.deletingPathExtension().lastPathComponent
                selected = try await PickedFile.withAccess(to: url) {
                    guard UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true else {
                        return try await templates.add(pdfAt: url, name: name)
                    }
                    let pdf = try await ScannedPages(image: try await PickedFile.read(url)).writePDF()
                    defer { try? FileManager.default.removeItem(at: pdf) }
                    return try await templates.add(pdfAt: pdf, name: name)
                }
            } catch { problem = error.localizedDescription }
        }
    }
}

private struct TemplateThumbnail: View {
    let template: PaperTemplate
    let url: URL
    @State private var image: CGImage?
    var body: some View {
        Group { if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() } else { Color.clear } }
            .task(id: template.id) {
                let page = PageInfo(size: template.size, pdfBacking: PDFPageRef(assetID: template.id, pageIndex: 0))
                let drawn = await ThumbnailCache.shared.image(page: page, content: PageContent(pageID: page.id), pdfURL: url, key: "template-\(template.id)").image
                if !Task.isCancelled { image = drawn }
            }
    }
}
