import ImageIO
import MarginCore
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Retained by the share controller until it finishes copying the file, even if the editor closes.
final class PageImageFile: @unchecked Sendable {
    let url: URL
    let width: Int
    let height: Int
    init(url: URL, width: Int, height: Int) { self.url = url; self.width = width; self.height = height }
    deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    nonisolated static func render(page: PageInfo, content: PageContent, assets: URL, renderer: PDFPageRenderer) throws -> PageImageFile {
        let longest = max(page.size.width, page.size.height)
        guard longest.isFinite, longest > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let pixels = Int(min(2 * longest, 4096).rounded(.up))
        // Use the editor's PDF cache and the same bounded, orientation-correct image decoder as the canvas.
        let pdf = try page.pdfBacking.map { try renderer.document($0.assetID, at: assets.appending(path: $0.assetID)) }
        guard let image = PageRenderer.thumbnail(page: page, content: content, maxPixelSize: pixels, image: { id in
            (try? Data(contentsOf: assets.appending(path: id))).flatMap { ImageImport.decode($0, maxPixels: pixels) }
        }, pdf: { _ in pdf }) else { throw CocoaError(.fileWriteUnknown) }
        let folder = FileManager.default.temporaryDirectory.appending(path: "MarginPageImage-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = PageImageFile(url: folder.appending(path: "Page.png"), width: image.width, height: image.height)
        guard let output = CGImageDestinationCreateWithURL(file.url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
        return file
    }
}

struct PageImageShareView: View {
    let editor: EditorState
    let pageID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var file: PageImageFile?
    @State private var message: String?
    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let file {
                    Label("Page image ready", systemImage: "photo").mText(.titleMedium)
                    Text("PNG image · \(file.width) × \(file.height) pixels")
                        .accessibilityIdentifier("pageImagePixelSize")
                        .accessibilityValue(String(file.width) + "x" + String(file.height))
                    #if os(iOS)
                    PageImageShareButton(file: file).frame(minWidth: 180, maxWidth: 240, minHeight: 44)
                    #else
                    MacPageImageShare(file: file).frame(width: 180, height: 44)
                    #endif
                } else if let message { Text(message).foregroundStyle(DS.token.textSecondary) }
                else { ProgressView("Preparing page image…") }
            }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                .mSheetPage().navigationTitle("Share Page as Image")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).accessibilityIdentifier("pageImageDoneButton") } }
        }
        .macSheetFrame(minWidth: 300, idealWidth: 440, minHeight: 280, idealHeight: 340)
        .task {
            do {
                guard let page = editor.page(pageID) else {
                    message = "This page was deleted."; return
                }
                let content = try await editor.document.loadContent(for: pageID)
                let assets = editor.document.assetURL(""), renderer = editor.pdfRenderer
                let result = try await Task.detached(priority: .userInitiated) {
                    try PageImageFile.render(page: page, content: content, assets: assets, renderer: renderer)
                }.value
                try Task.checkCancellation()
                file = result
            } catch is CancellationError {} catch { message = "The page image could not be prepared. \(error.localizedDescription)" }
        }
        .onDisappear { file = nil }
    }
}

#if os(iOS)
private struct PageImageShareButton: UIViewRepresentable {
    let file: PageImageFile
    func makeCoordinator() -> Coordinator { Coordinator(file: file) }
    func makeUIView(context: Context) -> UIButton {
        var style = UIButton.Configuration.filled()
        style.title = "Share Image"
        style.image = UIImage(systemName: "square.and.arrow.up")
        style.imagePadding = 8
        let button = UIButton(configuration: style, primaryAction: nil)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.accessibilityIdentifier = "sharePageImageButton"
        button.addTarget(context.coordinator, action: #selector(Coordinator.share(_:)), for: .touchUpInside)
        return button
    }
    func updateUIView(_ button: UIButton, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        let size = uiView.sizeThatFits(CGSize(width: proposal.width ?? 240, height: .greatestFiniteMagnitude))
        return CGSize(width: size.width, height: max(44, size.height))
    }
    final class Coordinator: NSObject {
        let file: PageImageFile
        init(file: PageImageFile) { self.file = file }
        @objc func share(_ sender: UIButton) {
            // Find this button's sheet, so sharing also works in another editor window.
            var responder: UIResponder? = sender
            while let current = responder {
                if let presenter = current as? UIViewController {
                    let controller = UIActivityViewController(activityItems: [file.url], applicationActivities: nil)
                    if sender.traitCollection.userInterfaceIdiom == .pad { controller.modalPresentationStyle = .popover }
                    controller.popoverPresentationController?.sourceView = sender
                    controller.popoverPresentationController?.sourceRect = sender.bounds
                    controller.completionWithItemsHandler = { [file] _, _, _, _ in withExtendedLifetime(file) {} }
                    presenter.present(controller, animated: true)
                    return
                }
                responder = current.next
            }
        }
    }
}
#else
private struct MacPageImageShare: NSViewRepresentable {
    let file: PageImageFile
    func makeCoordinator() -> Coordinator { Coordinator(file: file) }
    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "Share Image", target: context.coordinator, action: #selector(Coordinator.share(_:)))
        button.bezelStyle = .rounded
        button.setAccessibilityIdentifier("sharePageImageButton")
        return button
    }
    func updateNSView(_ view: NSButton, context: Context) {}
    final class Coordinator: NSObject, NSSharingServicePickerDelegate, NSSharingServiceDelegate {
        let file: PageImageFile
        private var picker: NSSharingServicePicker?
        // A service may outlive the SwiftUI sheet. Keep its delegate and source alive until its callback.
        private var active: Coordinator?
        init(file: PageImageFile) { self.file = file }
        @objc func share(_ sender: NSButton) {
            let picker = NSSharingServicePicker(items: [file.url])
            self.picker = picker
            picker.delegate = self
            picker.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        }
        func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, delegateFor sharingService: NSSharingService) -> (any NSSharingServiceDelegate)? { self }
        func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) { picker = nil; if service != nil { active = self } }
        func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) { active = nil }
        func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) { active = nil }
    }
}
#endif
