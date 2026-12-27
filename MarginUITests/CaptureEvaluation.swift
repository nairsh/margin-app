import XCTest

/// Longer visits to the app as a student and as someone who works with documents, recorded for review
/// (`scripts/capture.sh`). They check nothing: what isn't on screen is logged and the visit goes on.
@MainActor
final class CaptureEvaluation: CaptureCase {
    private var app: XCUIApplication!

    // MARK: Steps

    private func start(_ arguments: [String], dark: Bool = false, landscape: Bool = false, canvas: Bool = true) {
        if landscape { useLandscape() }
        mark("launch")
        app = launchApp(arguments + ["-MarginUITestAnimations", "YES"], dark: dark, canvasTimeout: canvas ? 30 : nil)
        continueAfterFailure = true
        pause(1)
    }
    @discardableResult private func tap(_ element: XCUIElement, _ name: String, wait seconds: TimeInterval = 5) -> Bool {
        guard element.appears(timeout: seconds) else { mark("MISSING \(name)"); return false }
        pause(0.4)   // what opens has stopped moving
        mark("tap \(name)", element)
        guard element.isHittable else {
            mark("COVERED \(name)", element)
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap(); pause(0.5); return true
        }
        element.tap(); pause(0.5)
        return true
    }
    @discardableResult private func tap(id: String, wait seconds: TimeInterval = 5) -> Bool { tap(app.buttons[id].firstMatch, id, wait: seconds) }
    @discardableResult private func tap(label: String) -> Bool { tap(app.button(where: "label == %@", label), label) }
    private func hold(_ element: XCUIElement, _ name: String) {
        guard element.appears(timeout: 5) else { mark("MISSING \(name)"); return }
        mark("hold \(name)", element); element.press(forDuration: 1); pause(0.8)
    }
    private func enter(_ text: String, into field: XCUIElement, _ name: String) {
        guard field.appears(timeout: 5) else { mark("MISSING \(name)"); return }
        mark("type in \(name)", field); field.tap(); field.typeText(text); pause(0.4)
    }
    private func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        let frame = app.windows.firstMatch.frame
        return CGPoint(x: frame.width * x, y: frame.height * y)
    }
    private func beside() { mark("tap beside"); app.point(0.97, 0.97).tap(); pause(0.6) }
    /// Opens "…" and scrolls to a row, if it is there.
    private func more(_ id: String) {
        tap(id: "editorMoreButton")
        let item = app.buttons[id].firstMatch
        for _ in 0..<8 where !(item.exists && item.isHittable) { scrollMenu() }
        tap(item, id, wait: 1)
    }
    private func scrollMenu() {
        let menu = app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN %@", ["documentMoreMenu", "newMenu", "menuPanel"])).firstMatch
        guard menu.exists else { return }
        let frame = menu.frame
        let from = app.point(0, 0).withOffset(CGVector(dx: frame.midX, dy: frame.minY + frame.height * 0.8))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -frame.height * 0.55)), withVelocity: .slow, thenHoldForDuration: 0.1)
        pause(0.3)
    }
    private func write(_ text: String, _ x: CGFloat, _ y: CGFloat, height: Double = 26, lift: Double = 0.42) {
        mark("write: \(text)"); Handwriter.write(text, at: CGPoint(x: x, y: y), height: height, lift: lift); pause(0.6)
    }
    private func line(_ from: CGPoint, _ to: CGPoint, seconds: TimeInterval = 0.8, hold: TimeInterval = 0) {
        let steps = 24
        var path: Fingers.Path = (0...steps).map { (i: Int) -> (at: TimeInterval, to: CGPoint) in
            let t: Double = Double(i) / Double(steps)
            return (seconds * t, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
        }
        if hold > 0 { path.append((seconds + hold, to)) }
        Fingers.play([path]); pause(0.5)
    }
    private func home() { tap(app.buttons.matching(NSPredicate(format: "identifier IN %@", ["libraryHomeButton", "backToLibraryButton"])).firstMatch, "library"); pause(1.2) }
    private func tile(_ title: String) -> XCUIElement { app.buttons["notebookTile_\(title)"].firstMatch }
    private func newDocument(_ title: String, template: String? = nil) {
        tap(id: "newButton"); tap(id: "newDocumentMenuItem")
        if let template { tap(id: "template_\(template)") }
        if !title.isEmpty { enter(title, into: app.textFields["notebookTitleField"], "title") }
        step("new document \(title.prefix(20))")
        tap(id: "newDocumentCreate")
        _ = app.pageCanvas.appears(timeout: 10); pause(1)
    }

    // MARK: Student

    func testFirstDay() {
        start([], canvas: false)
        step("first launch")
        tap(id: "tourCard"); pause(1.5); step("tour page 1")
        for i in 2...4 { mark("next tour page"); app.swipeUp(); pause(0.8); step("tour page \(i)") }
        home(); step("home after the tour")
        tap(id: "homeNewButton"); step("plus menu")
        tap(id: "newFolderMenuItem"); step("new folder sheet")
        enter("Biology\n", into: app.textFields["folderNameField"], "folder name")
        tap(id: "folderColour2"); tap(id: "createFolderButton"); pause(1); step("folder on home")
        tap(id: "folderTile_Biology"); pause(1); step("empty folder")
        tap(id: "emptyFolderNewNotebook"); pause(1.5); step("notebook made in the folder")
        home(); step("home with an untitled notebook")
        tap(id: "homeNewButton"); tap(id: "newDocumentMenuItem"); step("new document sheet")
        tap(id: "newDocumentLocation"); step("location menu")
        tap(app.element("newDocumentLocation_Biology"), "Biology as the location")
        enter("Lecture 1 Photosynthesis", into: app.textFields["notebookTitleField"], "title")
        tap(id: "template_lined"); step("sheet filled in"); tap(id: "newDocumentCreate"); pause(1.5); step("document open")
        home(); step("home at the end")
        tap(id: "sidebarFolder_Biology"); pause(1); step("folder at the end")
    }

    func testLectureNotes() {
        start(Seed.testImage, canvas: false)
        newDocument("Lecture 1 Photosynthesis", template: "lined")
        step("empty page")
        write("Photosynthesis", 160, 300, height: 40)
        write("light + water = sugar", 160, 380)
        write("happens in the leaf", 160, 440)
        step("handwriting")
        tap(id: "toolHighlighter"); mark("highlight the heading"); line(CGPoint(x: 150, y: 285), CGPoint(x: 560, y: 285)); step("heading highlighted")
        tap(id: "toolPen"); mark("underline and hold"); line(CGPoint(x: 160, y: 320), CGPoint(x: 540, y: 326), hold: 1.2); step("underline snapped")
        tap(id: "toolEraser"); mark("erase one word"); line(CGPoint(x: 160, y: 430), CGPoint(x: 330, y: 430)); step("erased")
        tap(id: "undoButton"); step("erase undone")
        tap(id: "insertImageButton"); step("image menu"); tap(id: "insertImageFixture"); pause(1); step("image inserted")
        let box = app.otherElements["selectionBox"].firstMatch
        if box.appears(timeout: 3) {
            let middle = CGPoint(x: box.frame.midX, y: box.frame.midY)
            mark("drag the image", box); line(middle, CGPoint(x: middle.x + 120, y: middle.y + 260), seconds: 1.5); step("image moved", box)
            let corner = app.descendants(matching: .any)["selectionHandle_bottomRight"].firstMatch
            if corner.exists {
                let c = CGPoint(x: corner.frame.midX, y: corner.frame.midY)
                mark("resize the image", corner); line(c, CGPoint(x: c.x - 90, y: c.y - 90), seconds: 1.2); step("image resized", box)
            } else { mark("MISSING corner handle") }
        }
        mark("tap away"); app.point(0.15, 0.9).tap(); pause(0.6); step("image let go")
        tap(id: "toolPen"); write("a leaf", 180, 1150); step("caption")
        more("addPageButton"); pause(1); step("second page")
        write("Calvin cycle", 160, 320, height: 34); step("second page written")
        home(); step("library after the lecture")
        tap(tile("Lecture 1 Photosynthesis"), "open again"); pause(1.5); step("opened again")
    }

    func testTypedNotes() {
        start([], canvas: false)
        newDocument("Essay plan", template: "blank")
        tap(id: "toolText"); step("text tool")
        mark("tap the page"); app.point(0.2, 0.25).tap(); pause(0.8)
        let box = app.textViews["inlineTextEditor"].firstMatch
        guard box.appears(timeout: 5) else { mark("MISSING text box"); return }
        box.typeText("Essay plan"); step("title typed")
        mark("select all"); box.typeKey("a", modifierFlags: .command); tap(id: "textBoldButton"); tap(id: "textSizeButton"); step("size menu"); beside()
        mark("new line"); box.typeKey(.rightArrow, modifierFlags: []); box.typeText("\n"); tap(id: "textBulletsButton")
        box.typeText("First argument\nSecond argument\nA very long bullet that keeps going so that it has to wrap onto the next line of the box, as notes in a real essay plan do")
        step("bullets")
        tap(id: "finishTextButton"); pause(0.5); step("text finished")
        mark("tap low on the page"); app.point(0.2, 0.85).tap(); pause(1); step("box low on the page")
        if box.appears(timeout: 3) { box.typeText("Typed at the bottom of the page\nsecond line\nthird line\nfourth line"); step("typed low on the page", box) }
        tap(id: "finishTextButton"); step("low text finished")
        mark("tap the first text again"); app.point(0.25, 0.27).tap(); pause(0.8); step("first text open again")
        tap(id: "finishTextButton")
        tap(id: "toolLasso"); mark("circle the text"); line(CGPoint(x: 150, y: 300), CGPoint(x: 700, y: 700)); step("text selected")
    }

    func testStudyTools() {
        start([], canvas: false)
        newDocument("Vocabulary")
        write("la maison = house", 160, 320); step("a word pair")
        more("flashcardsButton"); pause(0.8); step("flashcards without cards")
        note("deck tree", app.debugDescription); tap(id: "deckDone")
        app.terminate()
        start(Seed.ai() + ["-MarginShowPages", "NO"])
        more("askAINotebookButton"); pause(0.8); step("ask ai")
        enter("What does photosynthesis do?", into: app.textFields["askAIQuestionField"], "question")
        tap(id: "askAISendButton"); pause(3); step("answer")
        tap(id: "citationChip0"); pause(1); step("citation opened")
        tap(id: "askAICloseButton")
        more("makeFlashcardsButton"); pause(1); step("make flashcards")
    }

    // MARK: PDF

    func testPDFWorksheet() {
        start(Seed.demoNoPages + ["-MarginTestPDFPages", "12", "-MarginTransferTest", "YES"])
        home(); tap(id: "newButton"); step("plus menu"); tap(id: "importPDFFixture"); pause(3); step("import report")
        tap(id: "importShowInLibrary"); pause(1); step("in the library")
        tap(tile("Orchard"), "Orchard"); pause(2); step("worksheet open")
        tap(id: "toolHighlighter"); mark("highlight a sentence")
        line(CGPoint(x: 170, y: 420), CGPoint(x: 760, y: 424)); step("sentence highlighted")
        tap(id: "toolHighlighter"); step("highlighter options")
        if app.switches["highlighterSnapToText"].exists { flip(app.switches["highlighterSnapToText"].firstMatch); mark("snap to text switched") }
        beside(); mark("highlight across two lines"); line(CGPoint(x: 170, y: 480), CGPoint(x: 760, y: 512)); step("two lines highlighted")
        tap(id: "toolPen"); write("stomata close", 170, 880); step("answer written")
        more("bookmarkPageButton"); step("bookmarked")
        tap(app.staticTexts["currentPageLabel"].firstMatch, "page number"); step("go to page")
        enter("7\n", into: app.textFields["goToPageField"], "page field"); pause(1); step("page 7")
        more("addPageButton"); pause(1); step("blank page inserted")
        tap(id: "pageSidebarButton"); pause(1); step("page sidebar")
        hold(app.buttons["pageThumbnail2"].firstMatch, "thumbnail 2"); step("thumbnail menu"); beside()
        tap(id: "pageSidebarButton")
        openFind(app, typing: "stomata"); pause(2.5); step("find"); tap(id: "findNext"); pause(1); step("next match"); tap(id: "findDone")
        tap(id: "documentTitleMenu"); step("title menu"); beside()
        more("exportMenuButton"); pause(1); step("export sheet")
        tap(id: "exportRange_custom"); enter("1-3", into: app.textFields["exportRangeField"], "range"); step("export a range")
        tap(id: "exportConfirm"); pause(4); step("exported"); tap(id: "exportDone")
        more("command.document.share"); pause(2); step("share"); beside()
        home(); step("home at the end")
    }

    func testReadingAndSearching() {
        start(Seed.ai() + ["-MarginShowPages", "NO", "-MarginTestPDFPages", "12"])
        write("chlorophyll", 160, 1050, height: 34)
        home(); tap(id: "newButton"); tap(id: "importPDFFixture"); pause(4); tap(id: "importShowInLibrary")
        let field = librarySearchField(app); step("search page")
        for word in ["stomata", "chlorophyll", "walls", "photosyntesis", "qqqq"] {
            enter(word, into: field, "search"); pause(5); step("search \(word)")
            mark("clear"); field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: word.count))
        }
        pause(1); step("search cleared")
        enter("stomata", into: field, "search"); pause(3)
        tap(app.buttons["librarySearchResult"].firstMatch, "first result"); pause(1.5); step("result opened")
        home(); step("back from the result")
    }

    // MARK: Organising

    func testOrganising() {
        start(Seed.folders)
        home(); step("home")
        for title in ["Analysis", "A very long notebook title that nobody would type but an imported file can have 2026-12-27 final version", ""] { newDocument(title); home() }
        step("home with new documents")
        hold(tile("Analysis"), "Analysis"); step("document menu"); note("document menu tree", app.debugDescription)
        tap(label: "Rename"); pause(0.8); step("rename"); app.typeText(" II\n"); pause(1); step("renamed")
        hold(tile("Welcome to Margin"), "Welcome"); tap(label: "Tags…"); step("tags")
        tap(id: "tagNewButton"); app.typeText("Exam\n"); pause(0.5); step("tag made"); tap(id: "tagEditorDone")
        hold(tile("Welcome to Margin"), "Welcome"); tap(label: "Add to Favorites"); step("home with a tag and a favorite")
        let from = tile("Welcome to Margin"), folder = app.buttons["folderTile_School"].firstMatch
        if from.exists, folder.exists {
            mark("drag onto a folder", from); from.press(forDuration: 0.7, thenDragTo: folder, withVelocity: .slow, thenHoldForDuration: 0.6)
            pause(1); step("dropped on a folder")
        } else { mark("MISSING drag to a folder") }
        tap(id: "customizeSidebarButton"); step("customize sidebar")
        let a = app.switches["sidebarItem_tags"].firstMatch, b = app.switches["sidebarItem_recents"].firstMatch
        if a.exists, b.exists {
            mark("drag Tags above Recents", a)
            a.point(0.2, 0.5).press(forDuration: 0.6, thenDragTo: b.point(0.2, 0.15), withVelocity: .slow, thenHoldForDuration: 1.2)
            pause(0.6); step("sidebar order changed")
        }
        beside()
        tap(id: "customizeHomeButton"); step("customize home"); beside()
        tap(id: "libraryFilterButton"); step("filter menu"); beside()
        tap(id: "sidebarFolder_School"); pause(1); step("folder School")
        tap(id: "sortButton"); step("sort menu"); beside()
        tap(id: "listViewButton"); step("list view"); tap(id: "gridViewButton")
        tap(id: "folderNewButton"); step("new in a folder"); beside()
        hold(app.buttons["sidebarFolder_School"].firstMatch, "School in the sidebar"); step("folder menu")
        tap(label: "Delete Folder…"); pause(0.8); step("delete folder question")
        tap(app.alerts.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Delete'")).firstMatch, "confirm delete"); pause(1); step("folder deleted")
        home(); step("home at the end")
        tap(id: "sidebarTrash"); step("recently deleted")
    }

    func testSettings() {
        start(Seed.demoNoPages, landscape: true)
        home(); step("home in landscape")
        tap(id: "settingsButton"); pause(0.6)
        let sections = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'settingsSection_'"))
        for i in 0..<sections.count {
            let section = sections.element(boundBy: i), name = section.label
            tap(section, "settings \(name)"); step("settings \(name)")
            mark("scroll"); app.element("settingsSheet").swipeUp(); pause(0.6); step("settings \(name) scrolled")
        }
        tap(id: "settingsDone"); step("settings closed")
    }

    // MARK: Page tools

    func testMenus() {
        start(Seed.tabs + ["-MarginShowPages", "NO"])
        for tool in ["toolPen", "toolHighlighter", "toolEraser", "toolLasso", "toolText"] {
            tap(id: tool); step("\(tool) chosen"); if tool != "toolText" { mark("second tap"); retapTool(tool, app); pause(0.8); step("\(tool) options"); retapTool(tool, app); pause(0.6) }
        }
        tap(id: "toolPen"); if app.element("penPopover").exists { retapTool("toolPen", app); pause(0.5) }
        tap(id: "editorMoreButton"); step("more menu 1")
        for i in 2...4 { scrollMenu(); step("more menu \(i)") }
        beside()
        for id in ["insertMenu", "zoomMenu", "rotatePageMenu"] { more(id); step("submenu \(id)"); beside(); beside() }
        tap(id: "accessoriesMenu"); step("more tools"); beside()
        hold(app.documentTab("Chemistry"), "tab"); step("tab menu"); beside()
        tap(app.documentTab("Welcome to Margin"), "tab"); tap(app.documentTab("Welcome to Margin"), "tab again"); step("title menu from the tab"); beside()
        hold(app.staticTexts["currentPageLabel"].firstMatch, "page number"); step("page number menu"); beside()
        tap(id: "newTabButton"); step("new tab"); beside()
        more("customizeToolbarMenuItem"); pause(0.8); step("customize toolbar")
    }

    func testPages() {
        start(Seed.tabs, landscape: true)
        step("page sidebar")
        hold(app.buttons["pageThumbnail1"].firstMatch, "thumbnail"); step("page menu"); beside()
        let a = app.buttons["pageThumbnail1"].firstMatch, b = app.buttons["pageThumbnail3"].firstMatch
        if a.exists, b.exists {
            mark("drag page 1 below page 3", a); a.point(0.5, 0.5).press(forDuration: 0.7, thenDragTo: b.point(0.5, 0.9), withVelocity: .slow, thenHoldForDuration: 1)
            pause(1); step("page moved")
        }
        more("newPageTemplateButton"); pause(0.8); step("template sheet"); tap(id: "template_grid"); tap(id: "applyTemplateButton"); pause(1); step("grid page")
        tap(app.staticTexts["currentPageLabel"].firstMatch, "page number"); step("page strip")
        tap(id: "showAllPagesButton"); pause(1); step("all pages")
        tap(id: "managePagesSelect"); tap(id: "pageThumb_1"); tap(id: "pageThumb_2"); step("two pages selected")
        tap(id: "actionBar_copyTo"); step("copy to notebook"); tap(app.buttons["sendPagesTo_Chemistry"].firstMatch, "Chemistry"); tap(id: "sendPagesConfirm"); pause(1.5); step("copied")
        tap(id: "managePagesSelect"); tap(id: "pageThumb_1"); tap(id: "actionBar_delete"); step("delete question")
        tap(app.alerts.buttons["confirmDeletePages"].firstMatch, "confirm"); pause(1); step("page deleted")
        tap(id: "allPagesUndoButton"); pause(1); step("page back"); tap(id: "allPagesSelectDone"); tap(id: "allPagesDone"); pause(1); step("editor again")
        more("pageDirection_horizontal"); pause(1); step("left to right")
        mark("swipe"); app.swipeLeft(); pause(1); step("next page sideways")
    }

    func testLinesAndScribbles() {
        start(Seed.demoNoPages + ["-MarginUITestToolbarLayout", "+pen,+eraser,+lasso,+shapes,+shapesSnap"])
        more("addPageButton"); pause(1)
        tap(id: "shapeToolButton"); mark("draw a slanted line"); line(CGPoint(x: 200, y: 500), CGPoint(x: 700, y: 650)); step("line drawn")
        tap(id: "toolLasso"); mark("tap the line"); app.point(0, 0).withOffset(CGVector(dx: 450, dy: 575)).tap(); pause(0.8); step("line tapped")
        for id in ["lineToolbar_color", "lineToolbar_thickness", "lineToolbar_style"] { tap(id: id); step(id); beside()
            if !app.buttons["lineToolbar_style"].exists { app.point(0, 0).withOffset(CGVector(dx: 450, dy: 575)).tap(); pause(0.6) } }
        mark("drag the line"); line(CGPoint(x: 450, y: 575), CGPoint(x: 520, y: 800), seconds: 1.5); step("line moved")
        app.point(0.9, 0.9).tap(); pause(0.5)
        tap(id: "toolPen"); tap(id: "toolPen")
        let toggle = app.switches["penScribbleErases"].firstMatch
        if toggle.appears(timeout: 3) { step("pen options"); if toggle.value as? String == "0" { flip(toggle); pause(0.3) }; step("scribble to erase on") } else { mark("MISSING scribble switch") }
        retapTool("toolPen", app); pause(0.6)
        for (i, name) in ["quick zigzag", "slow zigzag", "round loops", "small zigzag", "slanted zigzag"].enumerated() {
            let y: Double = 420 + Double(i % 2) * 40
            write("plant", 200, y + 20, height: 36); step("word before \(name)")
            mark("scribble: \(name)")
            let sweeps = 7, seconds = [0.8, 2.4, 1.2, 0.7, 1.0][i], count = 70
            Fingers.play([(0...count).map { (k: Int) -> (at: TimeInterval, to: CGPoint) in
                let t: Double = Double(k) / Double(count), phase = t * Double(sweeps)
                let zig: Double = abs(phase.truncatingRemainder(dividingBy: 2) - 1)
                var point = CGPoint(x: 195 + 120 * zig, y: y - 18 + 40 * t)
                if name == "round loops" { point = CGPoint(x: 205 + 100 * t + 28 * sin(phase * 2 * .pi), y: y + 2 + 24 * cos(phase * 2 * .pi)) }
                if name == "small zigzag" { point = CGPoint(x: 200 + 105 * t, y: y + 4 - 22 * zig) }
                if name == "slanted zigzag" { point.y -= 25 * zig }
                return (seconds * t, point)
            }], paced: false)
            pause(1.2); step("after \(name)")
            // Clear what is left for the next one.
            for _ in 0..<12 where app.buttons["undoButton"].isEnabled { app.buttons["undoButton"].tap() }
            pause(0.4)
        }
    }

    func testMotion() {
        start(Seed.tabs + ["-MarginShowPages", "NO"])
        for id in ["toggleSidebarButton", "toggleSidebarButton", "pageSidebarButton", "pageSidebarButton", "toolbarFocusModeButton", "exitFocusModeButton"] { tap(id: id); pause(1) }
        step("after the transitions")
        more("focusModeButton"); pause(1); step("focus mode"); write("focus", 300, 500); step("written in focus mode"); tap(id: "exitFocusModeButton"); pause(1)
        more("presentButton"); pause(1); step("presenting"); tap(id: "endPresentationButton")
        home(); mark("double tap plus"); app.buttons["homeNewButton"].firstMatch.doubleTap(); pause(1.5); step("quick note")
    }

    func testPullToAdd() {
        start(Seed.demoNoPages + ["-MarginForcePencilOnly", "YES"])
        mark("short pull"); line(at(0.5, 0.8), at(0.5, 0.45), seconds: 0.5); pause(1); step("after a short pull")
        for _ in 0..<2 { app.swipeUp() }
        mark("pull and hold"); line(at(0.5, 0.85), at(0.5, 0.25), seconds: 0.8, hold: 1.6); pause(1.2); step("page added")
        tap(id: "undoButton"); pause(0.8); step("page undone")
    }

    // MARK: Second looks

    func testFingerWritingSpeed() {
        start([], canvas: false)
        newDocument("Finger writing", template: "lined")
        write("photosynthesis", 160, 300, height: 40); step("written slowly")
        write("photosynthesis", 160, 420, height: 40, lift: 0.2); step("written at a normal speed")
        write("photosynthesis", 160, 540, height: 40, lift: 0.1); step("written fast")
        mark("zoom in"); Fingers.pinch(at: at(0.4, 0.5), from: 150, to: 330, seconds: 0.8); pause(1); step("zoomed in")
        write("plant", 200, 700, height: 40, lift: 0.2); step("written while zoomed in")
    }

    func testTextNearTheKeyboard() {
        start(Seed.demoNoPages)
        for (name, y) in [("middle", 0.6), ("low", 0.85)] {
            tap(id: "toolText"); mark("tap the page: \(name)"); app.point(0.2, y).tap()
            let editor = app.textViews["inlineTextEditor"].firstMatch
            guard editor.appears(timeout: 5) else { mark("MISSING text editor"); continue }
            pause(1); step("text box opened, \(name)")
            for part in ["The light reactions make ATP. ", "The Calvin cycle uses it to fix carbon. ", "On a hot day the stomata close, ", "so less carbon dioxide gets in and the rate falls."] { mark("type"); editor.typeText(part); pause(0.6) }
            step("four sentences typed, \(name)"); tap(id: "finishTextButton"); pause(1); step("text box closed, \(name)")
        }
    }

    func testNewDocumentBars() {
        for (i, template) in ["lined", "dotted", "blank"].enumerated() {
            start([], canvas: false)
            newDocument("Notebook \(i + 1)", template: template); pause(1); step("first notebook, \(template)")
            home(); newDocument("Notebook \(i + 1) again", template: template); step("second notebook, \(template)")
            app.terminate()
        }
    }

    func testUndoAfterRestoring() {
        start(Seed.folders)
        home(); newDocument("Chapter one"); home(); newDocument("Chapter two"); home(); step("three documents")
        for title in ["Chapter one", "Chapter two"] { hold(tile(title), title); tap(app.button(where: "label IN %@", ["Delete", "Delete…", "Move to Recently Deleted"]), "delete"); pause(0.8) }
        step("two deleted"); tap(id: "sidebarTrash"); pause(1); step("recently deleted")
        tap(label: "Restore"); pause(1); step("one restored")
        tap(label: "Undo"); pause(1); step("undo after restoring"); home(); step("home after that")
    }

    func testLectureRecording() {
        start(Seed.audioCards + ["-MarginUITestToolbarLayout", "+pen,+highlighter,+eraser,+lasso,+shapes,+text,+image,+audio,+recordings"])
        step("toolbar with the recording tools")
        tap(id: "recordButton"); pause(2); step("recording")
        write("carbon", 170, 1000, height: 34); step("written while recording")
        tap(id: "stopRecordingButton"); pause(1); step("stopped")
        tap(id: "recordingsButton"); pause(1); step("recordings")
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play'")).firstMatch, "play"); pause(2); step("playing")
        tap(id: "recordingsDone"); pause(1); step("page while playing")
    }

    // MARK: Interruptions

    func testInterruptions() {
        start(Seed.demoNoPages)
        write("before the phone rings", 160, 900); mark("home button"); XCUIDevice.shared.press(.home); pause(2); app.activate(); pause(1.5); step("back in the app")
        write("and after", 160, 980)
        mark("rotate"); XCUIDevice.shared.orientation = .landscapeLeft; pause(2); step("landscape"); XCUIDevice.shared.orientation = .portrait; pause(2); step("portrait again")
        pause(3); mark("app killed"); app.terminate(); app.launchArguments += ["-MarginUITestResume", "YES"]; app.launch(); pause(3); step("opened again")
        tap(id: "editorMoreButton"); for _ in 0..<3 { scrollMenu() }; beside()
        hold(app.pageCanvas, "the page"); step("long press on the page")
        app.terminate(); start(Seed.history)
        if !app.buttons["versionHistoryButton"].isHittable { moreTools(app) }
        tap(id: "versionHistoryButton"); pause(1.5); step("version history")
    }

    func testDarkNotes() {
        start(Seed.testImage, dark: true, canvas: false)
        step("dark first launch"); newDocument("Night notes", template: "lined")
        write("written at night", 160, 320, height: 34); step("dark page")
        tap(id: "toolHighlighter"); line(CGPoint(x: 150, y: 308), CGPoint(x: 620, y: 308)); step("dark highlight")
        tap(id: "toolPen"); tap(id: "toolPen"); step("dark pen options"); beside()
        home(); step("dark home")
    }

    func testLandscapeNotes() {
        start([], landscape: true, canvas: false)
        newDocument("Seminar"); step("landscape page")
        write("Seminar notes", 420, 420, height: 34); step("landscape writing")
        tap(id: "toggleSidebarButton"); pause(1); step("sidebar beside the page")
        tap(id: "pageSidebarButton"); pause(1); step("both sidebars")
        tap(id: "toolText"); mark("tap low"); app.point(0.6, 0.8).tap(); pause(1); app.typeText("typed low"); step("typed low in landscape")
    }
}
