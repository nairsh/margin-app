import CoreGraphics
import Foundation

/// The "Tour of Margin" notebook behind the first-launch "Start here" card (Figma N15b `136:44826`): four short
/// pages that teach by being written on. Content only — the app writes it with the ordinary notebook APIs, so the tour
/// is a real notebook the reader can edit, delete and sync like any other.
public enum TourNotebook {
    public static let title = "Tour of Margin"
    /// Reading time shown on the card ("4 pages · 2 min").
    public static let minutes = 2

    /// One tour page: a heading and a few lines of body text.
    public struct PageContent: Equatable, Sendable {
        public var heading: String
        public var body: String
        public init(heading: String, body: String) {
            self.heading = heading
            self.body = body
        }
    }

    /// Every page asks for something to be done on it, with the first thing to do drawn there (`practice(onPage:)`).
    public static let pages: [PageContent] = [
        PageContent(heading: "Write here",
                    body: "Trace the gray wave with your Pencil or a finger. Then write your name on the line. "
                        + "Not happy with it? Tap Undo: every step can be taken back."),
        PageContent(heading: "Mark, erase, move",
                    body: "1. Highlight the sentence below.\n2. Rub out the scribble with the eraser.\n"
                        + "3. Circle the star with the lasso, then drag it into the box."),
        PageContent(heading: "Find it again",
                    body: "Write your favorite animal on the line. Go back to the library, wait a moment and search for it. "
                        + "Margin reads handwriting, typed text and PDFs, and takes you back to this spot."),
        PageContent(heading: "Make it yours",
                    body: "Import a PDF and write on it, or put your notes in folders and give them tags. "
                        + "This tour is a normal notebook. Delete it whenever you like. You can open it again from Settings, under About."),
    ]

    /// Everything on a page: its text and what there is to practise on.
    public static func elements(onPage index: Int) -> [CanvasElement] { elements(for: pages[index]) + practice(onPage: index) }

    /// What a page has to practise on, under its text, and at the bottom the way to the next page: with a finger that
    /// draws, one finger never gets there (UX-025).
    static func practice(onPage index: Int) -> [CanvasElement] {
        guard index < pages.count - 1 else { return [] }
        let next = TextElement(frame: CGRect(x: 80, y: 730, width: 430, height: 30), text: "Next page ↓   Scroll with two fingers", fontSize: 17)
        return exercises(onPage: index) + [.text(next)]
    }

    private static func exercises(onPage index: Int) -> [CanvasElement] {
        let grey = ColorRGBA(r: 176, g: 182, b: 192)
        func ink(_ points: [(Float, Float)], _ color: ColorRGBA = .black, width: Float = 2.5) -> CanvasElement {
            .stroke(Stroke(tool: .pen, color: color, width: width, points: points.map { StrokePoint(x: $0.0, y: $0.1) }))
        }
        /// Straight strokes need points along the way, or the eraser and the lasso find only their ends.
        func path(_ corners: [(Float, Float)], _ color: ColorRGBA = .black, width: Float = 2.5) -> CanvasElement {
            var points: [(Float, Float)] = []
            for (a, b) in zip(corners, corners.dropFirst()) {
                for i in 0...20 {
                    let along = Float(i) / 20
                    points.append((a.0 + (b.0 - a.0) * along, a.1 + (b.1 - a.1) * along))
                }
            }
            return ink(points, color, width: width)
        }
        /// Built in small typed steps: as one expression, slower machines give up on type-checking it.
        func wave(steps: Int, from start: (Float, Float), step: Float, frequency: Float, height: Float) -> [(Float, Float)] {
            (0...steps).map { i -> (Float, Float) in
                let along = Float(i)
                let x: Float = start.0 + along * step
                let y: Float = start.1 + sin(along * frequency) * height
                return (x, y)
            }
        }
        switch index {
        case 0:
            return [ink(wave(steps: 110, from: (80, 350), step: 4, frequency: 0.17, height: 30), grey, width: 5),
                    path([(80, 480), (510, 480)], grey, width: 1.5)]
        case 1:
            let star = (0...10).map { i -> (Float, Float) in
                let angle: Float = Float(i) * .pi / 5 - .pi / 2
                let radius: Float = i.isMultiple(of: 2) ? 34 : 14
                let x: Float = 130 + cos(angle) * radius
                let y: Float = 560 + sin(angle) * radius
                return (x, y)
            }
            return [.text(TextElement(frame: CGRect(x: 80, y: 320, width: 430, height: 30),
                                      text: "This is the one sentence worth remembering.", fontSize: 17)),
                    ink(wave(steps: 90, from: (90, 430), step: 1.6, frequency: 0.9, height: 22), .inkBlue),
                    path(star, .inkBlue),
                    path([(330, 500), (490, 500), (490, 620), (330, 620), (330, 500)], grey)]
        case 2:
            return [path([(80, 380), (510, 380)], grey, width: 1.5)]
        default:
            return []
        }
    }

    /// The text boxes of a page: heading at the top, body under it (page coordinates in points).
    public static func elements(for page: PageContent) -> [CanvasElement] {
        [
            .text(TextElement(frame: CGRect(x: 80, y: 90, width: 430, height: 44), text: page.heading, fontSize: 28)),
            .text(TextElement(frame: CGRect(x: 80, y: 150, width: 430, height: 160), text: page.body, fontSize: 17)),
        ]
    }
}

extension TourNotebook {
    /// Writes the tour into `library` as an ordinary notebook (one page per `pages` entry) and returns it.
    @MainActor @discardableResult
    public static func write(to library: LibraryStore, coverColor: ColorRGBA = .inkBlue) throws -> NotebookSummary {
        let summary = try library.createNotebook(title: title, coverColor: coverColor)
        let document = try library.openNotebook(summary.id)
        var pageIDs = document.notebook.pages.map(\.id)
        for index in pages.indices {
            if index >= pageIDs.count { pageIDs.append(try document.addPage().id) }
            try document.apply(.add(elements(onPage: index)), to: pageIDs[index])
        }
        try document.save()
        return library.notebooks.first { $0.id == summary.id } ?? summary
    }
}
