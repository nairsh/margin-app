import XCTest

/// Launches with `Seed.audioCards` in portrait (canvas coordinates assume the portrait page). The default toolbar is
/// Figma's 7 tools (N9); unless `extra` sets its own layout, the audio and recordings buttons are added.
@MainActor func launchAudioCards(_ test: XCTestCase, dark: Bool = false, extra: [String] = []) -> XCUIApplication {
    XCUIDevice.shared.orientation = .portrait
    var arguments = Seed.audioCards
    if !extra.contains("-MarginUITestToolbarLayout") {
        arguments += ["-MarginUITestToolbarLayout", "+pen,+highlighter,+eraser,+lasso,+shapes,+text,+image,+audio,+recordings"]
    }
    return test.launchApp(arguments + extra, dark: dark)
}

/// Audio recorded with the ink: playback follows the writing (hidden ink comes back as it was written), key moments,
/// tap ink to seek, follow the page being written. Data: `Seed.audioCards` (on the demo page, strokes written 0.5 s
/// and 5 s into a 6 s recording; `-MarginFakeRecorder` replaces the microphone, so no permission prompt).
@MainActor
final class AudioRecordingUITests: XCTestCase {
    /// Demo page: 3 strokes + text + highlight + 2 timed strokes.
    static let seededElements = 7

    func testRecordWhileDrawingSavesRecordingOnTheInkClock() {
        let app = launchAudioCards(self, extra: ["-MarginUITestToolbarLayout", "+pen,+audio,+recordings,-highlighter,-eraser,-lasso,-shapes,-text,-image"])
        let canvas = app.pageCanvas
        moreTools(app, for: "recordingsButton")
        XCTAssertTrue(app.buttons["recordingsButton"].appears(timeout: 3))
        XCTAssertEqual(app.buttons["recordingsButton"].value as? String, "1")
        app.buttons["recordButton"].tap()
        XCTAssertTrue(app.otherElements["recordingIndicator"].appears(timeout: 8))
        canvas.drag(from: (0.2, 0.62), to: (0.6, 0.66))
        XCTAssertTrue(wait("value BEGINSWITH '8 elements' AND value CONTAINS 'timed=true'", canvas))
        shot("recording bar", app)
        app.buttons["stopRecordingButton"].tap()
        moreTools(app, for: "recordingsButton")
        XCTAssertTrue(wait("value == '2'", app.buttons["recordingsButton"]))
        XCTAssertFalse(app.otherElements["recordingIndicator"].exists)
        // Same clock: in follow mode the stroke drawn while recording is hidden at 0:00 and back at the end.
        openPlayer(app, row: 0)
        let scrubber = app.sliders["playerScrubber"]
        scrubber.adjust(toNormalizedSliderPosition: 0)
        XCTAssertTrue(wait("value BEGINSWITH '7 elements'", canvas), "\(canvas.value ?? "")")
        scrubber.adjust(toNormalizedSliderPosition: 1)
        XCTAssertTrue(wait("value BEGINSWITH '8 elements'", canvas), "\(canvas.value ?? "")")
        // An older recording never hides ink written after it ended: at 0:00 of the seeded one, only its two timed
        // strokes are hidden and the new stroke shows.
        app.buttons["closePlayerButton"].tap()
        openPlayer(app, row: 1)
        scrubber.adjust(toNormalizedSliderPosition: 0)
        XCTAssertTrue(wait("value BEGINSWITH '6 elements'", canvas), "\(canvas.value ?? "")")
    }

    func testFollowModeKeyMomentsAndTapInkSeeks() {
        let app = launchAudioCards(self)
        let canvas = app.pageCanvas
        openPlayer(app, row: 0)
        let scrubber = app.sliders["playerScrubber"]
        scrubber.adjust(toNormalizedSliderPosition: 0)
        XCTAssertTrue(wait("value BEGINSWITH '5 elements'", canvas), "ink written later is hidden at 0:00: \(canvas.value ?? "")")
        shot("follow mode at start", app)
        scrubber.adjust(toNormalizedSliderPosition: 1)
        XCTAssertTrue(wait("value BEGINSWITH '\(Self.seededElements) elements'", canvas))
        // Tap the stroke written 5 s in: playback jumps there.
        canvas.point(250 / 595.28, 480 / 841.89).tap()
        let elapsed = app.staticTexts["playerElapsed"]
        XCTAssertTrue(wait("value == '0:05'", elapsed), "\(elapsed.value ?? "")")
        // Key moments: the first stroke, and the one after a pause in writing.
        XCTAssertTrue(app.buttons["keyMoment1"].appears(timeout: 5))
        // Through the slider: the marks lie on its track.
        app.buttons["keyMoment0"].point(0.5, 0.5).tap()
        XCTAssertTrue(wait("value == '0:00'", elapsed), "\(elapsed.value ?? "")")
        // Back and forward stop at the ends of these 6 s. The slider is level with the buttons beside it.
        app.buttons["skipForwardButton"].tap()
        XCTAssertTrue(wait("value == '0:06'", elapsed), "\(elapsed.value ?? "")")
        app.buttons["skipBackButton"].tap()
        XCTAssertTrue(wait("value == '0:00'", elapsed), "\(elapsed.value ?? "")")
        XCTAssertEqual(scrubber.frame.midY, app.buttons["playPauseButton"].frame.midY, accuracy: 2)
        // Show all ink turns follow mode off.
        app.buttons["showAllInkButton"].tap()
        XCTAssertTrue(wait("value BEGINSWITH '\(Self.seededElements) elements'", canvas))
        app.buttons["playbackSpeedButton"].tap()
        XCTAssertEqual(app.buttons["playbackSpeedButton"].value as? String, "1.5x")
        shot("player bar", app)
        app.buttons["closePlayerButton"].tap()
        XCTAssertFalse(app.otherElements["playerBar"].appears(timeout: 2))
    }

    /// Follow the page: playback scrolls to the page being written. `-MarginFollowPageTest` adds a page 2 written
    /// 3.5 s into a 10 s recording, between page 1 writing at 0.5 s and 7.5 s. Page 2 is the page being written for 4 s,
    /// longer than the 1–2 s XCTest takes between checks of a condition.
    func testPlaybackFollowsWritingToOtherPage() {
        let app = launchAudioCards(self, extra: ["-MarginFollowPageTest", "YES"])
        let pageLabel = app.staticTexts["currentPageLabel"]
        XCTAssertTrue(wait("label == 'Page 1 of 2'", pageLabel), pageLabel.label)
        openPlayer(app, row: 0)
        let scrubber = app.sliders["playerScrubber"]
        scrubber.adjust(toNormalizedSliderPosition: 0)
        XCTAssertTrue(wait("label == 'Page 1 of 2'", pageLabel), "nothing written yet: stays put: \(pageLabel.label)")
        app.buttons["playPauseButton"].tap()
        XCTAssertTrue(wait("label == 'Page 2 of 2'", pageLabel), "playback reached the page 2 writing: \(pageLabel.label)")
        shot("playback follows to page 2", app)
        XCTAssertTrue(wait("label == 'Page 1 of 2'", pageLabel), "and back to page 1 at 0:07.5: \(pageLabel.label)")
        // The recording ends at 0:10; scrubbing back into the page 2 writing jumps there too.
        XCTAssertTrue(wait("label == 'Play'", app.buttons["playPauseButton"]))
        scrubber.adjust(toNormalizedSliderPosition: 0.55)   // 0:05.5, mid-way between the page 2 stroke (3.5 s) and page 1 (7.5 s)
        XCTAssertTrue(wait("label == 'Page 2 of 2'", pageLabel), "scrubbing follows too: \(pageLabel.label)")
    }

    /// Pausing keeps one recording; what is written after it stays in step (`StudyToolsTests` checks the times).
    func testPauseAndResumeKeepOneRecording() {
        let app = launchAudioCards(self)
        moreTools(app, for: "recordButton")
        let canvas = app.pageCanvas
        let top = canvas.frame.minY
        app.buttons["recordButton"].tap()
        let elapsed = app.staticTexts["recordingElapsed"], pause = app.buttons["pauseRecordingButton"]
        XCTAssertTrue(pause.appears(timeout: 8))
        XCTAssertTrue(waitFor { abs(canvas.frame.minY - top) < 2 }, "the page stays under the pen: \(top) → \(canvas.frame.minY)")
        pause.tap()
        XCTAssertTrue(wait("label BEGINSWITH 'Paused'", elapsed), elapsed.label)
        XCTAssertEqual(pause.label, "Resume recording")
        shot("recording paused", app)
        let paused = elapsed.label
        XCTAssertFalse(waitFor(timeout: 2) { elapsed.label != paused }, "the time stands still")
        pause.tap()
        XCTAssertTrue(wait("label BEGINSWITH 'Recording'", elapsed), elapsed.label)
        app.buttons["stopRecordingButton"].tap()
        moreTools(app, for: "recordingsButton")
        XCTAssertTrue(wait("value == '2'", app.buttons["recordingsButton"]), "the seeded recording and this one")
    }

    func testRecordingShowsItsPageAndTakesAName() {
        let app = launchAudioCards(self)
        moreTools(app, for: "recordingsButton")
        app.buttons["recordingsButton"].tap()
        XCTAssertTrue(wait("label CONTAINS 'Page 1'", app.staticTexts["recordingDetails0"]), app.staticTexts["recordingDetails0"].label)
        app.buttons["recordingMenu0"].waitAndTap()
        app.buttons["renameRecording"].waitAndTap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.appears(timeout: 5))
        field.typeText("Lecture 1")
        app.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(wait("label == 'Lecture 1'", app.staticTexts["recordingName0"]))
        shot("named recording", app)
        app.buttons["playRecording0"].tap()
        XCTAssertTrue(wait("label == 'Lecture 1'", app.staticTexts["playerName"]))
    }

    func testDeleteRecordingAsksFirst() {
        let app = launchAudioCards(self)
        moreTools(app, for: "recordingsButton")
        app.buttons["recordingsButton"].tap()
        app.buttons["recordingMenu0"].waitAndTap()
        app.buttons["deleteRecording"].waitAndTap()
        let confirm = app.buttons["confirmDeleteRecording"].firstMatch
        XCTAssertTrue(confirm.appears(timeout: 5))
        shot("delete recording confirm", app)
        confirm.tap()
        XCTAssertTrue(app.staticTexts["No recordings yet"].appears(timeout: 5))
        app.buttons["recordingsDone"].tap()
        XCTAssertTrue(waitFor { !app.buttons["recordingsButton"].exists }, "the count shows only when there are recordings")
    }

    /// THE-12: the app is killed while recording. The next launch puts the audio into its notebook, once.
    /// (The fake recorder has a second of audio on disk from the start; a real one leaves what the crash left.)
    func testRecordingLeftByAKilledAppReturnsToItsNotebook() {
        let app = launchAudioCards(self)
        moreTools(app, for: "recordButton")
        app.buttons["recordButton"].tap()
        XCTAssertTrue(app.otherElements["recordingIndicator"].appears(timeout: 8))
        relaunch(app)
        XCTAssertTrue(app.pageCanvas.appears(timeout: 15))
        XCTAssertFalse(app.otherElements["recordingIndicator"].exists)
        moreTools(app, for: "recordingsButton")
        XCTAssertTrue(wait("value == '2'", app.buttons["recordingsButton"]), "the seeded recording and the recovered one")
        app.buttons["recordingsButton"].tap()
        XCTAssertTrue(app.buttons["playRecording1"].appears(timeout: 5))
        XCTAssertTrue(app.element("recordingRecovered0").exists, "saved by the sweep, not by a stop")
        shot("recovered recording", app)
    }

    /// THE-93: the system's audio service restarts. The recording ends, saved, and the user is told; a player keeps its place.
    func testAudioSystemRestartSavesTheRecordingAndKeepsThePlayer() {
        let app = launchAudioCards(self)
        moreTools(app, for: "recordButton")
        app.buttons["recordButton"].tap()
        let indicator = app.otherElements["recordingIndicator"]
        XCTAssertTrue(indicator.appears(timeout: 8))
        restartAudio()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'the audio system restarted'")).firstMatch.appears(timeout: 5))
        XCTAssertFalse(indicator.exists)
        shot("recording saved after an audio restart", app)
        moreTools(app, for: "recordingsButton")
        XCTAssertTrue(wait("value == '2'", app.buttons["recordingsButton"]), "the seeded recording and the one just saved")
        openPlayer(app, row: 1)
        let scrubber = app.sliders["playerScrubber"], canvas = app.otherElements["pageCanvas"].firstMatch
        // About 2.5 s in: the stroke written at 0.5 s shows, the one at 5 s doesn't. At 0:00 neither would, at the end
        // both. Well away from either, as the slider lands only near the asked place (0.1 stopped before 0.5 s on CI).
        scrubber.adjust(toNormalizedSliderPosition: 0.25)
        XCTAssertTrue(wait("value BEGINSWITH '6 elements'", canvas), "\(canvas.value ?? "")")
        let play = app.buttons["playPauseButton"]
        play.tap()
        restartAudio()
        XCTAssertTrue(wait("label == 'Play'", play, timeout: 3), "it stops at the restart, not at the end")
        XCTAssertTrue(wait("value BEGINSWITH '6 elements'", canvas), "and keeps its place: \(canvas.value ?? "")")
        play.tap()
        XCTAssertTrue(wait("value BEGINSWITH '7 elements'", canvas, timeout: 12), "it plays again: \(canvas.value ?? "")")
    }

    /// The same with a paused player on one side of a split and a recording on the other. The player hears of the restart
    /// first, while the recording still counts as running.
    func testAudioSystemRestartKeepsAPausedPlayerBesideARecording() {
        let app = launchAudioCards(self, extra: ["-MarginTabsFixture", "YES",
            "-MarginUITestToolbarLayout", "+pen,+audio,+recordings,-highlighter,-eraser,-lasso,-shapes,-text,-image"])
        openPlayer(app, row: 0)
        app.sliders["playerScrubber"].adjust(toNormalizedSliderPosition: 0.5)
        let place = app.staticTexts["playerElapsed"].value as? String
        let tab = app.documentTab("Chemistry")
        XCTAssertTrue(tab.appears(timeout: 8))
        tab.press(forDuration: 1)
        tapMenuItem("Open in Split", app)
        let right = app.otherElements["paneHeader_right"].firstMatch
        XCTAssertTrue(right.appears(timeout: 8))
        right.tap()
        XCTAssertTrue(wait("value == 'active pane'", right))
        // The right side's button, whether each side has its own toolbar or they share one.
        if !app.buttons["recordButton"].firstMatch.exists { moreTools(app, for: "recordButton") }
        XCTAssertTrue(app.buttons["recordButton"].firstMatch.appears(timeout: 5))
        app.buttons.matching(identifier: "recordButton").allElementsBoundByIndex.max { $0.frame.midX < $1.frame.midX }?.tap()
        XCTAssertTrue(app.otherElements["recordingIndicator"].appears(timeout: 8))
        restartAudio()
        XCTAssertTrue(waitFor { !app.otherElements["recordingIndicator"].exists }, "the recording ends")
        let play = app.buttons["playPauseButton"]
        XCTAssertTrue(play.appears(timeout: 3), "the player beside it stays open")
        XCTAssertEqual(app.staticTexts["playerElapsed"].value as? String, place, "at its place")
        play.tap()
        // The place moves only while it plays. The button may say Play again: 5 s are left, and a slow machine looks later.
        XCTAssertTrue(waitFor { app.staticTexts["playerElapsed"].value as? String != place }, "and plays")
    }

    /// What iOS sends when its audio service crashed and came back (`AudioResetTest` passes it on).
    private func restartAudio() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName("com.nairsh.margin.test.audioReset" as CFString), nil, nil, true)
    }

    /// THE-65: the app leaves the screen and comes back; it is still one recording. (The fake recorder has no audio
    /// session, so iOS may suspend the app here. That a real one records on is checked on an iPad.)
    func testRecordingGoesOnInTheBackground() {
        let app = launchAudioCards(self)
        moreTools(app, for: "recordButton")
        app.buttons["recordButton"].tap()
        XCTAssertTrue(app.otherElements["recordingIndicator"].appears(timeout: 8))
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(app.otherElements["recordingIndicator"].appears(timeout: 8))
        app.buttons["stopRecordingButton"].tap()
        moreTools(app, for: "recordingsButton")
        XCTAssertTrue(wait("value == '2'", app.buttons["recordingsButton"]), "the seeded recording and this one")
    }

    /// THE-65: a call 1 s into the recording, over 1 s later: the first part is saved and a second recording runs.
    func testRecordingStartsAgainAfterACall() {
        let app = launchAudioCards(self, extra: ["-MarginInterruptRecordingTest", "YES"])
        moreTools(app, for: "recordButton")
        app.buttons["recordButton"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'a new one is running'")).firstMatch.appears(timeout: 10))
        XCTAssertTrue(app.otherElements["recordingIndicator"].exists)
        shot("recording again after a call", app)
        app.buttons["stopRecordingButton"].tap()
        moreTools(app, for: "recordingsButton")
        XCTAssertTrue(wait("value == '3'", app.buttons["recordingsButton"]), "the seeded recording and both parts")
    }

    /// THE-21: opening a split, swapping its sides and unsplitting never end the recording of a notebook that stays on screen.
    func testRecordingGoesOnThroughSplitSwapAndUnsplit() {
        let app = launchApp(Seed.tabs + ["-MarginFakeRecorder", "YES", "-MarginUITestToolbarLayout", "+pen,+audio,+recordings"])
        let indicator = app.otherElements["recordingIndicator"]
        moreTools(app, for: "recordButton")
        app.buttons["recordButton"].tap()
        XCTAssertTrue(indicator.appears(timeout: 8))
        let tab = app.documentTab("Chemistry")
        XCTAssertTrue(tab.appears(timeout: 8))
        tab.press(forDuration: 1)
        tapMenuItem("Open in Split", app)
        let left = app.otherElements["paneHeader_left"].firstMatch, right = app.otherElements["paneHeader_right"].firstMatch
        XCTAssertTrue(left.appears(timeout: 8))
        XCTAssertTrue(indicator.exists, "splitting")
        // Work in the recording notebook, so it is the one that stays when the split ends.
        left.tap()
        XCTAssertTrue(wait("value == 'active pane'", left))
        app.buttons["splitTabMenuButton"].tap()
        tapMenuItem("Swap Sides", app)
        XCTAssertTrue(wait("value == 'active pane' AND label BEGINSWITH 'Welcome to Margin'", right))
        XCTAssertTrue(indicator.exists, "swapping sides")
        shot("recording in a split", app)
        // Focus Mode on the other side: the recording goes on, and its bar stays.
        left.tap()
        XCTAssertTrue(wait("value == 'active pane'", left))
        app.buttons["toolbarFocusModeButton"].waitAndTap()
        XCTAssertTrue(app.element("focusModeOverlay").appears(timeout: 5))
        XCTAssertTrue(indicator.appears(timeout: 5), "Focus Mode on the other side")
        shot("recording behind focus mode", app)
        app.buttons["exitFocusModeButton"].waitAndTap()
        XCTAssertTrue(right.appears(timeout: 8))
        XCTAssertTrue(indicator.appears(timeout: 5), "leaving Focus Mode")
        right.tap()
        XCTAssertTrue(wait("value == 'active pane'", right))
        app.buttons["splitTabMenuButton"].tap()
        tapMenuItem("Unsplit into Two Tabs", app)
        XCTAssertTrue(wait("exists == false", app.otherElements["splitDivider"].firstMatch))
        XCTAssertTrue(indicator.appears(timeout: 5), "unsplitting")
        app.buttons["stopRecordingButton"].tap()
        moreTools(app, for: "recordingsButton")
        XCTAssertTrue(wait("value == '1'", app.buttons["recordingsButton"]), "one recording, not one per change")
    }

}

/// The player bar, the flashcard deck and a review card at large text and in dark mode.
@MainActor
final class AudioFlashcardsAppearanceUITests: XCTestCase {
    func testLargeTextScreenshots() {
        let app = launchAudioCards(self, extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        playerAndReviewScreenshots(app, "large text")
        XCTAssertTrue(app.buttons["grade_easy"].isHittable, "grade buttons fit at large text sizes")
    }

    func testDarkModeScreenshots() {
        let app = launchAudioCards(self, dark: true)
        playerAndReviewScreenshots(app, "dark")
    }
}

/// A narrow iPad window (compact width). Its own class keeps the window size out of others; teardown restores it.
@MainActor
final class CompactAudioFlashcardsUITests: XCTestCase {
    func testCompactPlayerAndReviewScreenshots() {
        let app = launchApp(Seed.audioCards + ["-MarginUITestToolbarLayout", "+audio,+pen,+recordings"])
        narrowWindow(app)
        XCTAssertTrue(app.buttons["recordButton"].appears(timeout: 5), "the record button fits a narrow toolbar")
        playerAndReviewScreenshots(app, "compact")
    }

    /// THE-21: crossing the width where the window changes to the iPhone layout rebuilds the editor; the recording goes on.
    func testRecordingGoesOnWhenTheWindowGetsNarrow() {
        let app = launchApp(Seed.audioCards + ["-MarginUITestToolbarLayout", "+audio,+pen,+recordings"])
        moreTools(app, for: "recordButton")
        app.buttons["recordButton"].tap()
        XCTAssertTrue(app.otherElements["recordingIndicator"].appears(timeout: 8))
        narrowWindow(app)
        XCTAssertTrue(app.buttons["backToLibraryButton"].appears(timeout: 5), "the iPhone layout")
        XCTAssertTrue(app.otherElements["recordingIndicator"].exists)
        shot("recording compact", app)
        app.buttons["stopRecordingButton"].tap()
        moreTools(app, for: "recordingsButton")
        XCTAssertTrue(wait("value == '2'", app.buttons["recordingsButton"]))
    }
}

@MainActor
private extension XCTestCase {
    /// Opens a recording from the list and pauses it, so follow-mode checks never race the clock.
    func openPlayer(_ app: XCUIApplication, row: Int) {
        moreTools(app, for: "recordingsButton")
        app.buttons["recordingsButton"].tap()
        app.buttons["playRecording\(row)"].waitAndTap()
        let button = app.buttons["playPauseButton"]
        XCTAssertTrue(button.appears(timeout: 5))
        for _ in 0..<3 where button.label == "Pause" { button.tap() }
        XCTAssertTrue(wait("label == 'Play'", button), button.label)
    }

    func playerAndReviewScreenshots(_ app: XCUIApplication, _ variant: String) {
        openPlayer(app, row: 0)
        app.sliders["playerScrubber"].adjust(toNormalizedSliderPosition: 0.5)
        XCTAssertTrue(app.otherElements["playerBar"].exists)
        shot("player bar \(variant)")
        app.buttons["closePlayerButton"].tap()
        tapMoreItem("flashcardsButton", app)
        let study = app.buttons["studyNowButton"]
        XCTAssertTrue(study.appears(timeout: 5))
        shot("deck \(variant)")
        study.tap()
        app.buttons["showAnswerButton"].tap()
        XCTAssertTrue(app.buttons["grade_good"].appears(timeout: 5))
        shot("review \(variant)")
    }
}
