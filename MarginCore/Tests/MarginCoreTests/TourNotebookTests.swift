import XCTest
@testable import MarginCore

/// The first-launch tour (N15b): four pages of real content, written with the ordinary notebook APIs.
final class TourNotebookTests: XCTestCase {
    func testTourHasFourNamedPages() {
        XCTAssertEqual(TourNotebook.pages.count, 4, "the card promises 4 pages · \(TourNotebook.minutes) min")
        XCTAssertEqual(Set(TourNotebook.pages.map(\.heading)).count, TourNotebook.pages.count, "each page says something else")
        for page in TourNotebook.pages {
            XCTAssertFalse(page.heading.isEmpty)
            XCTAssertFalse(page.body.isEmpty)
        }
    }

    func testElementsPutHeadingAboveBody() {
        for page in TourNotebook.pages {
            let elements = TourNotebook.elements(for: page)
            XCTAssertEqual(elements.count, 2)
            guard case .text(let heading) = elements[0], case .text(let body) = elements[1] else {
                return XCTFail("tour pages are text: \(elements)")
            }
            XCTAssertEqual(heading.text, page.heading)
            XCTAssertEqual(body.text, page.body)
            XCTAssertLessThan(heading.frame.maxY, body.frame.minY)
            XCTAssertGreaterThan(heading.fontSize, body.fontSize)
        }
    }

    /// The page's practice ink stays on the page and clear of its text.
    func testPracticeFitsUnderTheText() {
        for (index, page) in TourNotebook.pages.enumerated() {
            let text = TourNotebook.elements(for: page).map(\.bounds).reduce(CGRect.null) { $0.union($1) }
            for element in TourNotebook.practice(onPage: index) {
                XCTAssertGreaterThan(element.bounds.minY, text.maxY, "page \(index + 1)")
                XCTAssertTrue(CGRect(x: 40, y: 0, width: PageSize.a4.width - 80, height: PageSize.a4.height - 60).contains(element.bounds), "page \(index + 1)")
            }
        }
        XCTAssertFalse(TourNotebook.practice(onPage: 0).isEmpty, "the first page is there to be written on")
        // Every page but the last says how to get to the next one.
        for index in TourNotebook.pages.indices {
            let says = TourNotebook.elements(onPage: index).contains { if case .text(let t) = $0 { t.text.contains("two fingers") } else { false } }
            XCTAssertEqual(says, index < TourNotebook.pages.count - 1, "page \(index + 1)")
        }
    }

    /// The tour lands in the library like any other notebook: pages exist and the text is on them.
    @MainActor func testWrittenTourOpensWithItsContent() throws {
        let library = try freshStore()
        let summary = try TourNotebook.write(to: library)
        let reopened = try library.openNotebook(summary.id)
        XCTAssertEqual(reopened.notebook.title, TourNotebook.title)
        XCTAssertEqual(reopened.notebook.pages.count, TourNotebook.pages.count)
        for (index, page) in TourNotebook.pages.enumerated() {
            let elements = try reopened.content(for: reopened.notebook.pages[index].id).elements
            XCTAssertTrue(elements.contains { if case .text(let t) = $0 { t.text == page.body } else { false } }, "page \(index + 1) lost its body")
            XCTAssertEqual(elements.count, 2 + TourNotebook.practice(onPage: index).count, "page \(index + 1) lost what there is to practise on")
        }
    }

    func testSettingsSectionsRestoreAndTitles() {
        XCTAssertEqual(SettingsSection.restored(nil), .general)
        XCTAssertEqual(SettingsSection.restored("nonsense"), .general)
        XCTAssertEqual(SettingsSection.restored("appearance"), .appearance)
        XCTAssertEqual(SettingsSection.allCases.first, .general)
        XCTAssertEqual(Set(SettingsSection.allCases.map(\.title)).count, SettingsSection.allCases.count)
    }

    func testGettingStartedStaysForTheFirstDocuments() {
        XCTAssertFalse(FirstLaunch.showsGettingStarted(documentCount: 0, closed: false), "the welcome page has it")
        XCTAssertTrue(FirstLaunch.showsGettingStarted(documentCount: 1, closed: false))
        XCTAssertTrue(FirstLaunch.showsGettingStarted(documentCount: 5, closed: false))
        XCTAssertFalse(FirstLaunch.showsGettingStarted(documentCount: 6, closed: false))
        XCTAssertFalse(FirstLaunch.showsGettingStarted(documentCount: 1, closed: true))
    }

    func testWelcomeOnlyForAnEmptyLibrary() {
        XCTAssertTrue(FirstLaunch.showsWelcome(documentCount: 0, folderCount: 0))
        XCTAssertFalse(FirstLaunch.showsWelcome(documentCount: 1, folderCount: 0))
        XCTAssertFalse(FirstLaunch.showsWelcome(documentCount: 0, folderCount: 0, damaged: true))
        XCTAssertFalse(FirstLaunch.showsWelcome(documentCount: 0, folderCount: 1))
    }
}
