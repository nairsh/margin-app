#if DEBUG
import Foundation
import MarginCore

/// The disposable library UI tests and screenshot runs use (`-MarginUITestReset`), and the demo notebook the
/// fixtures build on (`-MarginDemo`).
extension SharedLibrary {
    /// A fresh library in the temporary folder (or the previous one with `-MarginUITestResume`, or the screenshot
    /// fixture's folder), with its own settings domain. nil for a normal launch.
    static func testLibraryRoot() -> URL? {
        let hooks = TestHooks.current
        guard hooks.reset else { return nil }
        let resume = hooks.resume && hooks.screenshotState == nil
        if !resume {
            UserDefaults(suiteName: Prefs.testDomain)?.removePersistentDomain(forName: Prefs.testDomain)
            if let layout = hooks.toolbarLayout { Prefs.toolbarLayout.save(ToolbarLayout(layout).stored) }
            if let layout = hooks.homeSections { Prefs.homeSections.save(layout) }
        }
        if hooks.screenshotState != nil, let path = hooks.screenshotLibraryRoot { return URL(filePath: path) }
        if resume, let path = hooks.libraryPath { return URL(filePath: path) }
        let root = FileManager.default.temporaryDirectory.appending(path: "MarginUITests-\(UUID())")
        UserDefaults.standard.set(root.path, forKey: "MarginUITestLibraryPath")
        return root
    }

    /// "Welcome to Margin" with three lines of ink and a typed line, plus the fixtures the launch asks for.
    /// Returns its id; nil without `-MarginDemo`, on a resume or in a screenshot run.
    func seedDemo() throws -> UUID? {
        let hooks = TestHooks.current
        guard hooks.demo, !hooks.resume, hooks.screenshotState == nil else { return nil }
        let summary = try library.createNotebook(title: "Welcome to Margin", paper: .lined, coverColor: .inkBlue)
        let doc = try library.openNotebook(summary.id)
        let page = doc.notebook.pages[0].id
        try doc.apply(.add(Self.demoStrokes + [.text(TextElement(frame: CGRect(x: 80, y: 85, width: 430, height: 100), text: "A little room for big ideas.\nWrite, highlight, and make it yours.", fontSize: 24))]), to: page)
        try doc.save()
        try HistoryFixture.seed(library: library, document: doc)
        try TabsFixture.seed(library: library, document: doc)
        try AudioCardsFixture.seed(library: library, document: doc)
        try AIFixture.seed(library: library, document: doc)
        try FoldersFixture.seed(library: library, document: doc)
        try TransfersFixture.seed(library: library, document: doc)
        try ConvertTextFixture.seed(document: doc)
        try CaptureFixture.seed(library: library, document: doc)
        return doc.notebook.id
    }

    /// Three wavy lines of ink, at y 220, 285 and 350.
    static var demoStrokes: [CanvasElement] {
        (0..<3).map { row in
            .stroke(.wave(x: 85, y: 220 + Float(row * 65), count: 80, step: 4, height: 12, frequency: 0.3,
                          color: row == 1 ? .inkBlue : .black, width: 3))
        }
    }
}

extension Stroke {
    /// A wavy pen line of `count` points, `step` apart, `height` above and below `y`.
    static func wave(x: Float, y: Float, count: Int, step: Float, height: Float, frequency: Float, color: ColorRGBA, width: Float) -> Stroke {
        let points = (0..<count).map { i in StrokePoint(x: x + Float(i) * step, y: y + sin(Float(i) * frequency) * height) }
        return Stroke(tool: .pen, color: color, width: width, points: points)
    }
}
#endif
