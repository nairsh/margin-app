import MarginCore
import SwiftUI
#if os(iOS)
import VisionKit
#endif

/// Pages from the camera (or one image file), turned into a PDF off the main actor, one page at a time (`ImagePDF`).
struct ScannedPages: Sendable {
    let count: Int
    private let jpeg: @Sendable (Int) -> Data

    init(count: Int, jpeg: @escaping @Sendable (Int) -> Data) { self.count = count; self.jpeg = jpeg }
    init(image: Data) { self.init(count: 1) { _ in image } }

    /// "Scan 23 Dec 2026"
    var title: String { "Scan \(Date.now.formatted(date: .abbreviated, time: .omitted))" }

    /// A temporary file; the caller deletes it. Not main-actor isolated, so it runs on a worker thread.
    func writePDF() async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "MarginScan-\(UUID()).pdf")
        do { try await ImagePDF.write((0..<count).lazy.map(jpeg), to: url); return url } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}

enum DocumentScanner {
    /// false on the Mac and on devices without a camera: the commands aren't shown.
    @MainActor static var isAvailable: Bool {
        #if os(iOS)
        TestHooks.current.scan || VNDocumentCameraViewController.isSupported
        #else
        false
        #endif
    }
}

extension View {
    /// The system's document camera, full screen. `failed` gets a message to show.
    func documentScanner(isPresented: Binding<Bool>, failed: @escaping (String) -> Void, scanned: @escaping (ScannedPages) -> Void) -> some View {
        #if os(iOS)
        fullScreenCover(isPresented: isPresented) {
            Group {
                #if DEBUG
                if TestHooks.current.scan {
                    DS.token.surfaceCanvas.task {
                        isPresented.wrappedValue = false
                        if let page = try? ImageImport.fixture() { scanned(ScannedPages(count: 2) { _ in page }) }
                    }
                } else { DocumentCamera(close: { isPresented.wrappedValue = false }, failed: failed, scanned: scanned) }
                #else
                DocumentCamera(close: { isPresented.wrappedValue = false }, failed: failed, scanned: scanned)
                #endif
            }
            .ignoresSafeArea()
            .windowSheet()
        }
        #else
        self
        #endif
    }
}

#if os(iOS)
private struct DocumentCamera: UIViewControllerRepresentable {
    let close: () -> Void
    let failed: (String) -> Void
    let scanned: (ScannedPages) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(camera: self) }
    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    @MainActor final class Coordinator: NSObject, @preconcurrency VNDocumentCameraViewControllerDelegate {
        let camera: DocumentCamera
        init(camera: DocumentCamera) { self.camera = camera }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            camera.close()
            guard scan.pageCount > 0 else { return }
            nonisolated(unsafe) let scan = scan   // finished and only read from now on, one page at a time
            camera.scanned(ScannedPages(count: scan.pageCount) { scan.imageOfPage(at: $0).jpegData(compressionQuality: 0.9) ?? Data() })
        }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { camera.close() }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            camera.close()
            camera.failed("The camera couldn’t scan. If Margin may not use it, allow it in Settings > Privacy & Security > Camera. \(error.localizedDescription)")
        }
    }
}
#endif
