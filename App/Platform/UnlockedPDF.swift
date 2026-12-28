import MarginCore
import PDFKit
import SwiftUI

/// A password-protected PDF, saved again without its password (THE-126). Everything that reads a page later (tiles,
/// search, export, sync) then opens it like any other PDF. The person's own file is only read.
enum UnlockedPDF {
    /// The new file is a temporary one: the caller deletes it. Throws `PDFError.passwordProtected` for a wrong password.
    static func write(_ url: URL, password: String) async throws -> URL {
        // The bytes, not the file: it may change or be evicted while PDFKit still reads from it.
        let data = try await PickedFile.read(url)
        let work = Task.detached(priority: .userInitiated) {
            guard let source = PDFDocument(data: data) else { throw PDFError.unreadable }
            guard source.unlock(withPassword: password) else { throw PDFError.passwordProtected }
            let result = FileManager.default.temporaryDirectory.appending(path: "MarginUnlocked-\(UUID()).pdf")
            do {
                // PDFKit writes an unlocked document with its protection, so the pages move to a new one.
                // Links lose their page in that move, so they are noted first and set again (tried on macOS: without
                // this, a saved link opens page 1 or nothing).
                let copy = PDFDocument(), count = source.pageCount, targets = try LinkTargets(of: source)
                for index in 0..<count {
                    try Task.checkCancellation()
                    if let page = source.page(at: index) { copy.insert(page, at: copy.pageCount) }
                }
                copy.outlineRoot = targets.outlineRoot
                guard copy.pageCount == count else { throw CocoaError(.fileWriteUnknown) }
                targets.restore(in: copy)
                copy.documentAttributes = source.documentAttributes   // its title and author
                guard copy.write(to: result), PDFDocument(url: result)?.isLocked == false else { throw CocoaError(.fileWriteUnknown) }
                return result
            } catch {
                try? FileManager.default.removeItem(at: result)
                throw error
            }
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }
}

/// Where the links and the outline of a PDF lead, as page numbers: read before its pages move to another document.
private struct LinkTargets {
    private struct Target {
        let page: Int, point: CGPoint, zoom: CGFloat

        init?(_ destination: PDFDestination?, in document: PDFDocument) {
            guard let destination, let page = destination.page else { return nil }
            let index = document.index(for: page)
            guard index != NSNotFound else { return nil }
            (self.page, point, zoom) = (index, destination.point, destination.zoom)
        }

        func destination(in document: PDFDocument) -> PDFDestination? {
            guard let target = document.page(at: page) else { return nil }
            let destination = PDFDestination(page: target, at: point)
            destination.zoom = zoom
            return destination
        }
    }

    let outlineRoot: PDFKit.PDFOutline?   // MarginCore has a PDFOutline too
    private var links: [(page: Int, annotation: Int, target: Target)] = []
    private var entries: [(entry: PDFKit.PDFOutline, target: Target)] = []

    /// Stops at as many outline entries as Margin reads: in a damaged file the outline can lead back to itself.
    init(of document: PDFDocument) throws {
        outlineRoot = document.outlineRoot
        for page in 0..<document.pageCount {
            try Task.checkCancellation()
            for (index, link) in (document.page(at: page)?.annotations ?? []).enumerated() {
                let goal = (link.action as? PDFActionGoTo)?.destination ?? link.destination
                if let target = Target(goal, in: document) { links.append((page, index, target)) }
            }
        }
        var open = [outlineRoot].compactMap { $0 }
        var seen = 0
        while let parent = open.popLast() {
            try Task.checkCancellation()
            for index in 0..<parent.numberOfChildren {
                seen += 1
                guard seen <= MarginCore.PDFOutline.defaultMaxItems else { return }
                guard let entry = parent.child(at: index) else { continue }
                let goal = (entry.action as? PDFActionGoTo)?.destination ?? entry.destination
                if let target = Target(goal, in: document) { entries.append((entry, target)) }
                open.append(entry)
            }
        }
    }

    func restore(in document: PDFDocument) {
        for link in links {
            guard let annotations = document.page(at: link.page)?.annotations, annotations.indices.contains(link.annotation),
                  let destination = link.target.destination(in: document) else { continue }
            annotations[link.annotation].action = PDFActionGoTo(destination: destination)
        }
        for (entry, target) in entries {
            if let destination = target.destination(in: document) { entry.destination = destination }
        }
    }
}

/// A PDF that opens only with a password, waiting for it. It has its own id: a report can change while the prompt is open.
struct LockedPDF: Identifiable, Sendable {
    let id = UUID()
    let url: URL
    var folder: UUID?
    /// In a notebook: the page its pages go after.
    var after: UUID?
    var name: String { url.lastPathComponent }
}

extension View {
    /// Asks for the password of a PDF, and says what Margin does with it.
    func pdfPasswordAlert(_ file: Binding<LockedPDF?>, unlock: @escaping (LockedPDF, String) -> Void) -> some View {
        modifier(PDFPasswordAlert(file: file, unlock: unlock))
    }
}

private struct PDFPasswordAlert: ViewModifier {
    @Binding var file: LockedPDF?
    let unlock: (LockedPDF, String) -> Void
    @State private var password = ""

    func body(content: Content) -> some View {
        content
            .alert("Enter the password", isPresented: $file.isPresent(), presenting: file) { file in
                SecureField("Password", text: $password).accessibilityIdentifier("pdfPasswordField")
                Button("Cancel", role: .cancel) {}
                Button("Import") { unlock(file, password) }.accessibilityIdentifier("pdfPasswordImport")
            } message: { file in
                Text("“\(file.name)” is protected. Margin saves a copy without the password. Your own file stays protected.")
            }
            .onChange(of: file == nil) { password = "" }   // never kept
    }
}
