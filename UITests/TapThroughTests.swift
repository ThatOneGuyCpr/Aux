import XCTest

/// Uses the app the way a person does: opens the demo library, taps around and checks what shows up.
final class TapThroughTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    override func tearDown() {
        if testRun?.hasSucceeded == false {
            let picture = XCTAttachment(screenshot: app.screenshot())
            picture.lifetime = .keepAlways
            add(picture)
            print("UI at failure:\n\(app.debugDescription.prefix(9000))")
        }
        app.terminate()
    }

    private func open(_ screen: String = "shows") {
        app.launchEnvironment["AUX_SCREEN"] = screen
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 90), "Aux should open")
    }

    @discardableResult
    private func find(_ element: XCUIElement, _ what: String, timeout: Double = 30, line: UInt = #line) -> XCUIElement {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "Should see \(what)", line: line)
        return element
    }

    private func tap(_ element: XCUIElement, _ what: String, line: UInt = #line) {
        find(element, what, line: line)
        // Give an animation that's still running a moment.
        let end = Date().addingTimeInterval(10)
        while !onScreen(element), Date() < end { usleep(200_000) }
        XCTAssertTrue(onScreen(element), "\(what) should be on screen", line: line)
        element.tap()
    }

    /// `isHittable` fails the test outright for something scrolled out of view, so go by where it is.
    private func onScreen(_ element: XCUIElement) -> Bool {
        guard element.exists else { return false }
        let frame = element.frame
        return !frame.isEmpty && app.windows.firstMatch.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    /// Slides the row of filters along until one shows.
    private func slideFilters(to element: XCUIElement) {
        for _ in 0..<6 where !onScreen(element) {
            let row = button("New").firstMatch.frame.midY
            let y = row > 0 && row < 300 ? row : 181
            let from = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 320, dy: y))
            from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 60, dy: y)))
        }
    }

    private func anything(_ name: String) -> XCUIElement { app.descendants(matching: .any)[name].firstMatch }

    private func button(_ name: String) -> XCUIElement { app.buttons[name].firstMatch }
    private func text(_ name: String) -> XCUIElement { app.staticTexts[name].firstMatch }

    /// Scrolls a list until something shows up.
    private func scrollTo(_ element: XCUIElement, _ what: String, tries: Int = 8, line: UInt = #line) {
        var left = tries
        // Low enough to be under the mini player doesn't count.
        while !(onScreen(element) && element.frame.midY < app.windows.firstMatch.frame.height * 0.72), left > 0 {
            app.swipeUp(velocity: .slow)
            left -= 1
        }
        XCTAssertTrue(element.exists, "Should be able to scroll to \(what)", line: line)
    }

    func testEveryTabOpens() {
        open()
        for name in ["New", "Browse", "Audiobooks", "Shows"] {
            tap(app.tabBars.buttons[name].firstMatch, "the \(name) tab")
            find(app.navigationBars[name].firstMatch, "the \(name) screen")
        }
        tap(app.tabBars.buttons["Search"].firstMatch, "the Search tab")
        find(app.searchFields.firstMatch, "the search field")
    }

    func testPlayPauseSkipAndClose() {
        open()
        tap(button("Play"), "Play in the mini player")
        find(button("Pause"), "Pause once it's playing")
        tap(text("The Vending Machine Incident"), "the mini player")
        find(button("Close player"), "the player")
        let slider = app.descendants(matching: .any)["Playback position"].firstMatch
        find(slider, "the scrubber")
        let before = slider.value as? String
        tap(button("Forward 30 seconds"), "Skip Forward")
        let moved = expectation(for: NSPredicate { _, _ in (slider.value as? String) != before }, evaluatedWith: nil)
        wait(for: [moved], timeout: 20)
        tap(button("Pause"), "Pause")
        find(button("Play"), "Play after pausing")
        tap(button("Close player"), "the handle")
        find(app.navigationBars["Shows"].firstMatch, "Shows again")
    }

    func testSheetsInThePlayer() {
        open("player")
        find(button("Close player"), "the player")
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Playback speed'")).firstMatch, "the speed button")
        tap(button("1.5×"), "1.5×")
        find(app.staticTexts["1.5×"].firstMatch, "the new speed")
        app.swipeDown(velocity: .fast)
        tap(button("Transcript"), "the transcript button")
        find(app.navigationBars["Transcript"].firstMatch, "the transcript")
        find(anything("Anyway, back to the show."), "what was said")
        tap(button("Done"), "Done")
        tap(button("Up Next"), "the Up Next button")
        find(app.navigationBars["Up Next"].firstMatch, "Up Next")
        tap(button("Done"), "Done")
    }

    func testUpNextAddRemoveAndUndo() {
        open("episode")
        tap(button("Add to Up Next"), "Add to Up Next")
        find(button("Remove from Up Next"), "the button to change")
        tap(app.tabBars.buttons["New"].firstMatch, "the New tab")
        tap(button("Up Next"), "the Up Next filter")
        find(text("The Water Bill Nobody Read"), "the episode in Up Next")
        tap(button("Clear"), "Clear")
        find(text("Up Next Is Empty"), "an empty Up Next")
        tap(button("Undo"), "Undo")
        find(text("The Water Bill Nobody Read"), "the episode back in Up Next")
    }

    func testSelectSeveralAndArchive() {
        open("show")
        tap(button("More options"), "the menu")
        tap(button("Select Episodes"), "Select Episodes")
        scrollTo(button("Special Session, Explained"), "an episode")
        tap(button("Special Session, Explained"), "an episode")
        tap(button("The Water Bill Nobody Read"), "another episode")
        find(text("2 selected"), "a count of two")
        tap(button("Archive"), "Archive")
        find(text("Archived 2 episodes"), "the note")
        XCTAssertFalse(text("The Water Bill Nobody Read").exists)
        tap(button("Undo"), "Undo")
        find(text("The Water Bill Nobody Read"), "the episodes back")
    }

    func testMakeAPlaylist() {
        open("new")
        let plus = button("New playlist")
        find(plus, "the filters")
        slideFilters(to: plus)
        tap(plus, "New Playlist")
        let name = app.textFields.firstMatch
        tap(name, "the name")
        name.typeText("Road Trip")
        tap(button("Save"), "Save")
        find(app.navigationBars["Road Trip"].firstMatch, "the new playlist")
    }

    func testSettingsPagesAndStats() {
        open()
        tap(button("Settings"), "Settings")
        find(app.navigationBars["Settings"].firstMatch, "Settings")
        for page in ["Appearance", "Playback", "Library", "For You", "Diagnostics"] {
            tap(button(page), page)
            find(app.navigationBars[page].firstMatch, "the \(page) page")
            app.navigationBars[page].buttons.element(boundBy: 0).tap()
            find(app.navigationBars["Settings"].firstMatch, "Settings again")
        }
        tap(button("Listening Stats"), "Listening Stats")
        find(app.navigationBars["Listening Stats"].firstMatch, "stats")
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = "stats"
        picture.lifetime = .keepAlways
        add(picture)
        let recap = app.buttons.matching(NSPredicate(format: "label ENDSWITH 'Recap'")).firstMatch
        scrollTo(recap, "the recap")
        tap(recap, "the recap")
        tap(button("Close"), "Close")
        find(app.navigationBars["Listening Stats"].firstMatch, "stats again")
    }

    func testBookPage() {
        open("book")
        find(text("Salt and Signal"), "the book")
        tap(button("More options"), "the menu")
        tap(button("Edit Details and Series"), "Edit Details")
        find(app.navigationBars["Edit Details"].firstMatch, "the editor")
        tap(button("Cancel"), "Cancel")
        find(text("Salt and Signal"), "the book again")
    }

    func testSearchFindsYourLibraryAndWhatWasSaid() {
        open("search")
        let field = app.searchFields.firstMatch
        tap(field, "the search field")
        if !app.keyboards.firstMatch.waitForExistence(timeout: 15) { field.tap() }
        find(app.keyboards.firstMatch, "the keyboard")
        field.typeText("forty dollars")
        find(text("Said in Episodes"), "a transcript match")
    }

    func testBookmarkFromThePlayer() {
        open("player")
        tap(button("More options"), "the player's menu")
        tap(button("Add Bookmark"), "Add Bookmark")
        find(app.navigationBars["New Bookmark"].firstMatch, "the bookmark sheet")
        tap(button("Save"), "Save")
        tap(button("Close player"), "the handle")
        tap(app.tabBars.buttons["New"].firstMatch, "the New tab")
        let filter = button("Bookmarks")
        find(filter, "the filters")
        slideFilters(to: filter)
        tap(filter, "the Bookmarks filter")
        find(text("Good line about the drone"), "the bookmarks")
    }
}
