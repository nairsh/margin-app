import Foundation
import SwiftUI

/// UI-test and screenshot launch flags (`-MarginUITestReset YES -Margin… YES`), read once at launch. Only a DEBUG
/// build reads them, and only with `-MarginUITestReset` (a disposable library and settings domain). In release
/// `current` is the all-off value, so every check is a constant and the test paths compile away. The fixtures
/// themselves are in App/Debug/ (DEBUG only); MarginUITests/UITestSupport.swift `Seed` lists the flags tests pass.
struct TestHooks {
    /// `-MarginUITestReset`: a fresh disposable library and settings domain. Every other hook needs it.
    var reset = false
    /// `-MarginUITestResume`: reopen the previous test library instead of a fresh one.
    var resume = false
    /// `-MarginUITestLibraryPath`: the test library a resume reopens (written by the launch before it).
    var libraryPath: String?
    /// `-MarginUITestDark`, or `-MarginScreenshotAppearance light|dark` in a screenshot run.
    var colorScheme: ColorScheme?
    /// `-UIPreferredContentSizeCategoryName`: UIKit follows it, SwiftUI's environment does not.
    var contentSizeCategory: String?
    var liveTypeSize = false         // -MarginUITestLiveTypeSize: a button changes the text size while the app runs
    /// Stored into the test settings domain at launch: `-MarginUITestToolbarLayout "+pen,-lasso"`, `-MarginUITestHomeSections`.
    var toolbarLayout: String?
    var homeSections: String?
    /// `-MarginTestWidth 320`: the app in the middle of its window at this width. An iPad window can't get under 375 pt,
    /// an iPhone with Display Zoom has 320. Sheets keep the window's width.
    var width: CGFloat?
    /// `-MarginTestWidthSwitch 430`: this width too, on and off each time the test posts `com.nairsh.margin.test.switchWidth`.
    /// With the keyboard up, the corner that resizes the window is behind it.
    var switchWidth: CGFloat?
    /// Accessibility values carry geometry and state for the tests (`-MarginSpokenValues YES` keeps the spoken ones).
    var debugValues = false

    /// `-MarginScreenshotState <state>` (scripts/ui-shot.sh and a few UI tests): a fixed fixture library drawn in one
    /// state. controls: the controls gallery. library, library-list, library-home: the library. editor,
    /// editor-navigator (page sidebar), editor-split (two documents): the reference notebook, open.
    var screenshotState: String?
    /// `MARGIN_SCREENSHOT_LIBRARY_ROOT`: where the screenshot fixture library goes.
    var screenshotLibraryRoot: String?

    // Fixtures seeded into the demo notebook "Welcome to Margin" (`-MarginDemo`). App/Debug/*Fixture.swift.
    var demo = false
    var tabs = false                 // -MarginTabsFixture: Chemistry and Research Notes, all open as tabs
    var outline = false              // -MarginOutlineTest: a three-page PDF with an outline instead of blank pages
    var audioCards = false           // -MarginAudioCardsFixture: a timed recording and three due cards
    var followPage = false           // -MarginFollowPageTest: the recording's writing goes page 1, 2, 1
    var ai = false                   // -MarginAIFixture: typed pages and misspelled handwriting OCR
    var aiOn = false
    var spellcheckOn = false
    var folders = false              // -MarginFoldersFixture: School, Archive and Projects, and an image
    var selectMove = false
    var foldersPDF = false
    var largePage = false
    var shapeHoldStretch = false     // -MarginShapeHoldStretch: replays a drag while a shape is held
    var transfers = false            // -MarginTransfersFixture: import/export and reflow fixtures
    var reflow = false
    var reflowNoWords = false
    var unreadableExport = false
    var skippedTitle = false
    var convertText = false          // -MarginConvertFixture
    /// `-MarginCapturePage <kind>` and `-MarginManyNotebooks <n>`: recording runs (CaptureFixture).
    var capturePage: String?
    var manyNotebooks = 0
    /// `-MarginUITestAnimations YES`: keep UIKit's animations, which test launches switch off.
    var animations = false
    var history = false              // -MarginHistoryFixture: week-old versions, a deleted page, a linked notebook
    var recoveredNotice = false
    var recoveredNoticeCount = 0
    /// `-MarginSyncFixture <name>`: a sync or storage state (SyncStatesFixture).
    var syncFixture: String?

    // Stand-ins and switches.
    /// `-MarginTestPDFPages <n>` (≤ 500): Import offers a generated PDF; 500 is the benchmark.
    var pdfPages = 0
    var lockedPDF = false            // -MarginLockedPDF: that PDF opens only with the password "orchard"
    var testImage = false
    var scan = false                 // -MarginScanFixture: Scan gives two fixture pages instead of opening the camera
    /// `-MarginBackupTestFolder YES` (not the name of the stored folder: an argument hides a setting): choosing it takes one in the test library instead of the Files picker.
    var backupFolder = false
    var mixedImport = false
    /// `-MarginTransferTest`: exports wait 2 s (a cancel window) and stay in the sheet instead of sharing.
    var transferTest = false
    var fakeRecorder = false
    var interruptRecording = false   // -MarginInterruptRecordingTest: a "phone call" 1 s into the first recording, over 1 s later
    var fakeAI = false
    var fakeAIDelay: Double = 0
    var fakeAITooLongOnce = false
    var forceIndexFailure = false
    var forcePencilOnly = false
    var openSettings = false
    var reopenLeftPane = false
    /// `-MarginSlowMotion YES`: `DS.motion` takes 6 times as long, so a test can act in the middle of one.
    var slowMotion = false
    var stallsMidStroke = false      // -MarginStallsMidStroke: the app hangs for 1 s, 0.75 s into every stroke
    var strokePoints = false         // -MarginStrokePoints: the page's value lists the last stroke's samples (x, y, seconds)
    var selectionKeys = false        // -MarginSelectionKeysTest: a probe says whether Delete reaches the selection
    var damagedFiles = false         // -MarginDamagedFiles: library.json and notebook.json are cut off (DamageFixture)
    var sheetError = false           // -MarginSheetErrorTest: something fails 1 s after a sheet opens
    var laserFade: Double = 0
    var pencilGestures = false       // -MarginPencilGesturesTest: the test can send a Pencil double-tap or squeeze (PencilGestures)
    var scribble = false             // -MarginScribbleTest: a pen drag becomes a scribble 60 pt high along it (ScribbleFixture)
    var secondWindow = false         // -MarginSecondWindowTest: the test can open a window and close the others (SecondWindowTest)
    var memoryWarning = false        // -MarginMemoryWarningTest: the test can send a memory warning
    var tileLayout = false           // -MarginTileLayoutTest: a tile thread's commit asks for a view's layout (TileLayoutTest)

    #if DEBUG
    static let current = TestHooks(arguments: .standard, environment: ProcessInfo.processInfo.environment)
    #else
    static var current: TestHooks { TestHooks() }
    #endif
}

#if DEBUG
extension TestHooks {
    init(arguments d: UserDefaults, environment: [String: String]) {
        guard d.bool(forKey: "MarginUITestReset") else { return }
        func on(_ key: String) -> Bool { d.bool(forKey: key) }
        reset = true
        if on("MarginUITestDark") { colorScheme = .dark }
        if let state = d.string(forKey: "MarginScreenshotState") {
            screenshotState = state
            screenshotLibraryRoot = environment["MARGIN_SCREENSHOT_LIBRARY_ROOT"]
            switch d.string(forKey: "MarginScreenshotAppearance") {
            case "light": colorScheme = .light
            case "dark": colorScheme = .dark
            default: break
            }
        }
        contentSizeCategory = d.string(forKey: "UIPreferredContentSizeCategoryName")
        liveTypeSize = on("MarginUITestLiveTypeSize")
        resume = on("MarginUITestResume")
        libraryPath = d.string(forKey: "MarginUITestLibraryPath")
        toolbarLayout = d.string(forKey: "MarginUITestToolbarLayout")
        homeSections = d.string(forKey: "MarginUITestHomeSections")
        debugValues = !on("MarginSpokenValues")
        width = d.object(forKey: "MarginTestWidth") == nil ? nil : d.double(forKey: "MarginTestWidth")
        switchWidth = d.object(forKey: "MarginTestWidthSwitch") == nil ? nil : d.double(forKey: "MarginTestWidthSwitch")
        demo = on("MarginDemo")
        tabs = on("MarginTabsFixture"); outline = on("MarginOutlineTest")
        audioCards = on("MarginAudioCardsFixture"); followPage = on("MarginFollowPageTest")
        ai = on("MarginAIFixture"); aiOn = on("MarginAIOn"); spellcheckOn = on("MarginSpellcheckOn")
        folders = on("MarginFoldersFixture"); selectMove = on("MarginSelectMoveTest"); foldersPDF = on("MarginFoldersPDF")
        largePage = on("MarginLargePage"); shapeHoldStretch = on("MarginShapeHoldStretch")
        transfers = on("MarginTransfersFixture"); reflow = on("MarginReflowFixture"); reflowNoWords = on("MarginReflowNoWords")
        unreadableExport = on("MarginUnreadableExport"); skippedTitle = on("MarginSkippedTitle")
        convertText = on("MarginConvertFixture")
        animations = on("MarginUITestAnimations")
        capturePage = d.string(forKey: "MarginCapturePage"); manyNotebooks = min(500, max(0, d.integer(forKey: "MarginManyNotebooks")))
        history = on("MarginHistoryFixture")
        recoveredNotice = on("MarginRecoveredNoticeTest"); recoveredNoticeCount = d.integer(forKey: "MarginRecoveredNoticeCount")
        syncFixture = d.string(forKey: "MarginSyncFixture")
        pdfPages = min(500, max(0, d.integer(forKey: "MarginTestPDFPages")))
        lockedPDF = on("MarginLockedPDF")
        testImage = on("MarginTestImage"); scan = on("MarginScanFixture"); backupFolder = on("MarginBackupTestFolder")
        mixedImport = on("MarginMixedImportFixture")
        transferTest = on("MarginTransferTest")
        fakeRecorder = on("MarginFakeRecorder")
        fakeAI = on("MarginFakeAI"); fakeAIDelay = d.double(forKey: "MarginFakeAIDelay"); fakeAITooLongOnce = on("MarginFakeAITooLongOnce")
        forceIndexFailure = on("MarginForceIndexFailure"); forcePencilOnly = on("MarginForcePencilOnly")
        openSettings = on("MarginOpenSettings")
        reopenLeftPane = on("MarginReopenLeftPane")
        slowMotion = on("MarginSlowMotion")
        stallsMidStroke = on("MarginStallsMidStroke"); strokePoints = on("MarginStrokePoints")
        selectionKeys = on("MarginSelectionKeysTest"); sheetError = on("MarginSheetErrorTest")
        damagedFiles = on("MarginDamagedFiles")
        laserFade = d.double(forKey: "MarginLaserFade")
        memoryWarning = on("MarginMemoryWarningTest"); tileLayout = on("MarginTileLayoutTest")
        pencilGestures = on("MarginPencilGesturesTest")
        scribble = on("MarginScribbleTest")
        interruptRecording = on("MarginInterruptRecordingTest")
        secondWindow = on("MarginSecondWindowTest")
    }
}
#endif
