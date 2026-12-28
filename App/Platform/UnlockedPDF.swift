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
                let copy = PDFDocument(), count = source.pageCount
                for index in 0..<count {
                    try Task.checkCancellation()
                    if let page = source.page(at: index) { copy.insert(page, at: copy.pageCount) }
                }
                copy.outlineRoot = source.outlineRoot
                guard copy.pageCount == count, copy.write(to: result), PDFDocument(url: result)?.isLocked == false else { throw CocoaError(.fileWriteUnknown) }
                return result
            } catch {
                try? FileManager.default.removeItem(at: result)
                throw error
            }
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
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
