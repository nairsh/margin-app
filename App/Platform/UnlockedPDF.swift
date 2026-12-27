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
            let result = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pdf")
            do {
                try Task.checkCancellation()
                guard source.write(to: result) else { throw CocoaError(.fileWriteUnknown) }
                if isLocked(result) {
                    // PDFKit kept the protection: put the pages, with their links and outline, into a new document.
                    let copy = PDFDocument()
                    for index in 0..<source.pageCount {
                        if let page = source.page(at: index) { copy.insert(page, at: copy.pageCount) }
                    }
                    copy.outlineRoot = source.outlineRoot
                    guard copy.pageCount == source.pageCount, copy.write(to: result), !isLocked(result) else { throw CocoaError(.fileWriteUnknown) }
                }
                return result
            } catch {
                try? FileManager.default.removeItem(at: result)
                throw error
            }
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    private static func isLocked(_ url: URL) -> Bool { PDFDocument(url: url)?.isLocked ?? true }
}

extension View {
    /// Asks for the password of a PDF, and says what Margin does with it.
    func pdfPasswordAlert<File>(_ file: Binding<File?>, name: @escaping (File) -> String,
                                unlock: @escaping (File, String) -> Void) -> some View where File: Sendable {
        modifier(PDFPasswordAlert(file: file, name: name, unlock: unlock))
    }
}

private struct PDFPasswordAlert<File: Sendable>: ViewModifier {
    @Binding var file: File?
    let name: (File) -> String
    let unlock: (File, String) -> Void
    @State private var password = ""

    func body(content: Content) -> some View {
        content
            .alert("Enter the password", isPresented: $file.isPresent(), presenting: file) { file in
                SecureField("Password", text: $password).accessibilityIdentifier("pdfPasswordField")
                Button("Cancel", role: .cancel) {}
                Button("Import") { unlock(file, password) }.accessibilityIdentifier("pdfPasswordImport")
            } message: { file in
                Text("“\(name(file))” is protected. Margin saves a copy without the password. Your own file stays protected.")
            }
            .onChange(of: file == nil) { password = "" }   // never kept
    }
}
