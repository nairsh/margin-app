#if DEBUG
import MarginCore
import SwiftUI

/// The fixed fixture library for screenshot runs (`-MarginScreenshotState`, scripts/ui-shot.sh).
@MainActor enum ScreenshotFixture {
    static let notebookID = UUID(uuidString: "00000000-0000-4000-8000-000000000100")!
    /// The second fixture document for the `editor-split` state (frames N12/M5).
    static let splitPartnerID = UUID(uuidString: "00000000-0000-4000-8000-000000000103")!
    /// Write a fixed fixture before LibraryStore loads it. No production files are patched.
    /// Fixed identities and dates keep sorting, thumbnail keys and displayed metadata repeatable.
    static func seed(root: URL) throws {
        guard let state = TestHooks.current.screenshotState else { return }
        let date = Date(timeIntervalSince1970: 1_794_787_200)
        let encoder = JSONEncoder()
        let folders = ["School", "School", "Work", "Personal"].enumerated().map { index, name in
            Folder(id: UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", index + 1))!, name: name,
                   createdAt: date.addingTimeInterval(-Double(index) * 86400),
                   color: index == 0 ? ColorRGBA(r: 204, g: 229, b: 255) : ColorRGBA(r: 128, g: 193, b: 255))
        }
        // library.json in the current format (LibraryStore refuses any other version since formats 1–6 were dropped).
        struct FixtureLibrary: Encodable {
            let version = 3
            let folders: [Folder]
            let tags: [Tag] = []
            let smartFolders: [SmartFolder] = []
            let sync = ["folders": [String: String](), "tags": [:], "smartFolders": [:]]
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try encoder.encode(FixtureLibrary(folders: folders)).write(to: root.appending(path: "library.json"))
        let paper = PaperStyle(pattern: .grid, spacing: 24, lineColor: ColorRGBA(r: 216, g: 216, b: 207),
                               backgroundColor: ColorRGBA(r: 248, g: 247, b: 233))
        let ink = opensEditor ? EditorScreenshotInk.strokes : []   // ref 180 sample ink
        try write(Notebook(id: notebookID, title: "Margin Reference", defaultPaper: paper,
                           coverColor: ColorRGBA(r: 81, g: 215, b: 245), createdAt: date),
                  pageID: UUID(uuidString: "00000000-0000-4000-8000-000000000101")!, elements: ink, root: root)
        if state == "editor-split" {
            try write(Notebook(id: splitPartnerID, title: "Chemistry Notes", defaultPaper: paper,
                               coverColor: ColorRGBA(r: 181, g: 207, b: 158), createdAt: date.addingTimeInterval(60)),
                      pageID: UUID(uuidString: "00000000-0000-4000-8000-000000000104")!, elements: ink, root: root)
        }
        if state == "library-home" {
            let library = LibraryStore(rootURL: root)
            try library.load()
            let lecture = try library.createTag(name: "Lecture", color: .inkBlue)
            let exam = try library.createTag(name: "Exam", color: .inkRed)
            for name in ["Biology", "Chemistry", "Design", "Projects", "Reading", "Research", "Semester 1", "Semester 2"] {
                _ = try library.createFolder(name: name)
            }
            let titles = ["Analysis", "Cell Biology", "Project Notes", "Revision", "Calculus", "Linear Algebra", "Field Notes"]
            for (index, title) in titles.enumerated() {
                let entry = try library.createNotebook(title: title, paper: index.isMultiple(of: 2) ? .lined : paper, coverColor: .inkBlue)
                if index < 4 { try library.setFavorite(entry.id, true) }
                if index.isMultiple(of: 2) { try library.setTags(entry.id, [lecture.id, exam.id]) }
            }
        }
        Prefs.listMode.save(state == "library-list")
        Prefs.librarySort.save(state == "library-home" ? "modified" : "created")
        Prefs.showPages.save(state == "editor-navigator")
    }

    static var opensEditor: Bool { TestHooks.current.screenshotState?.hasPrefix("editor") == true }

    /// A notebook with one page, written as files: the store's own calls would give it new ids and dates.
    private static func write(_ notebook: Notebook, pageID: UUID, elements: [CanvasElement], root: URL) throws {
        var notebook = notebook
        notebook.insertPage(PageInfo(id: pageID, paper: notebook.defaultPaper, createdAt: notebook.createdAt))
        notebook.modifiedAt = notebook.createdAt
        var content = PageContent(pageID: pageID)
        content.elements = elements
        let package = LibraryStore.packageURL(rootURL: root, notebookID: notebook.id)
        for folder in ["pages", "assets"] {
            try FileManager.default.createDirectory(at: package.appending(path: folder), withIntermediateDirectories: true)
        }
        try JSONEncoder().encode(notebook).write(to: package.appending(path: "notebook.json"))
        try JSONEncoder().encode(content).write(to: package.appending(path: "pages/\(pageID).json"))
    }
}

extension AppSession {
    /// Opens the documents the launch flags ask for, once the library has loaded.
    func applyLaunchState() {
        let hooks = TestHooks.current
        if ScreenshotFixture.opensEditor {
            open(ScreenshotFixture.notebookID)
            if hooks.screenshotState == "editor-split" {
                openInSplit(ScreenshotFixture.splitPartnerID)
                if hooks.reopenLeftPane { open(ScreenshotFixture.notebookID) }
            }
        }
        if hooks.tabs, !hooks.resume {
            for notebook in library.notebooks where notebook.id != shared.demoID { open(notebook.id) }
            if let id = shared.demoID { open(id) }
        }
    }
}

/// Ink for the editor screenshot states, so composites show strokes like the reference notebook's sample page
/// (ref 180: three zig-zags in three widths over a typed line).
private enum EditorScreenshotInk {
    /// Three zig-zags, thinnest last, on A4 page coordinates (the reference's 0.9 / 0.5 / 0.2 pt look).
    static var strokes: [CanvasElement] {
        let widths: [Float] = [2.4, 1.6, 0.9]
        return widths.enumerated().map { index, width in
            let y = Float(150 + index * 57)
            let corners: [(Float, Float)] = [(112, y + 22), (140, y), (168, y + 22), (196, y), (224, y + 22)]
            // Straight segments, sampled every 2 pt so the renderer has real points to smooth.
            var points: [StrokePoint] = []
            for (a, b) in zip(corners, corners.dropFirst()) {
                for step in 0..<14 {
                    let t = Float(step) / 14
                    points.append(StrokePoint(x: a.0 + (b.0 - a.0) * t, y: a.1 + (b.1 - a.1) * t, timeOffset: Float(points.count) * 0.01))
                }
            }
            points.append(StrokePoint(x: corners[4].0, y: corners[4].1, timeOffset: Float(points.count) * 0.01))
            let id = UUID(uuidString: "00000000-0000-4000-8000-0000000003\(String(format: "%02d", index))")!
            return .stroke(Stroke(id: id, tool: .pen, color: .black, width: width, points: points))
        }
    }
}

#if os(macOS)
import AppKit

/// Uses the actual window frame (including native title bar), not SwiftUI's content size.
struct ScreenshotWindow: NSViewRepresentable {
    let ready: Bool
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {
        view.ready = ready
        view.configure()
    }
    final class Probe: NSView {
        private let captureSize = DS.metric.window
        var ready = false
        private var scheduled = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window, TestHooks.current.screenshotState != nil {
                for name in [NSWindow.didResizeNotification, NSWindow.didBecomeMainNotification] {
                    NotificationCenter.default.addObserver(self, selector: #selector(windowDidChange(_:)), name: name, object: window)
                }
            }
            configure()
        }
        @objc private func windowDidChange(_ notification: Notification) {
            guard ready, let window, window.frame.size != captureSize else { return }
            // Native toolbar installation can change the frame after the window becomes active.
            DispatchQueue.main.async { [weak self] in self?.sizeWindow() }
        }
        private func sizeWindow() {
            guard let window else { return }
            window.minSize = captureSize
            window.maxSize = captureSize
            if window.frame.size != captureSize {
                window.setFrame(NSRect(origin: window.frame.origin, size: captureSize), display: true)
            }
        }
        func configure() {
            guard TestHooks.current.screenshotState != nil, window != nil else { return }
            guard ready, !scheduled else { return }
            scheduled = true
            // Two run-loop turns allow the ready SwiftUI tree to commit layout before signalling the script.
            DispatchQueue.main.async { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard let self, let window = self.window else { return }
                    // SwiftUI applies restored/default geometry during scene creation. Size only after
                    // that pass, or it overwrites an early viewDidMoveToWindow frame assignment.
                    self.sizeWindow()
                    FileHandle.standardError.write(Data("Screenshot window frame: \(window.frame), screen: \(String(describing: window.screen?.frame)), visible: \(String(describing: window.screen?.visibleFrame))\n".utf8))
                    window.appearance = NSAppearance(named: TestHooks.current.colorScheme == .dark ? .darkAqua : .aqua)
                    window.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                    window.displayIfNeeded()
                    guard let path = ProcessInfo.processInfo.environment["MARGIN_SCREENSHOT_READY"] else { return }
                    let value = "\(ProcessInfo.processInfo.processIdentifier) \(window.windowNumber)\n"
                    try? value.write(toFile: path, atomically: true, encoding: .utf8)
                }
            }
        }
    }
}
#endif
#endif
