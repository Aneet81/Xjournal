import XCTest

final class JournalFlowTests: XCTestCase {
    @MainActor
    func testVoiceHomeKeepsTranscriptPrivateAndSettingsPushNormally() {
        let app = launch()
        let start = app.buttons["live-voice-toggle"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        XCTAssertEqual(start.frame.width, start.frame.height, accuracy: 1)
        XCTAssertEqual(start.frame.midX, app.frame.midX, accuracy: 2)
        XCTAssertEqual(app.textViews.count, 0)
        XCTAssertEqual(app.sheets.count, 0)
        app.buttons["Settings"].tap()
        app.buttons["OpenAI key"].tap()
        XCTAssertTrue(app.secureTextFields["Paste key"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.sheets.count, 0)
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(start.exists)
        app.buttons["Today’s Journal"].tap()
        XCTAssertTrue(app.buttons["Today"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["talk-about-day"].exists)
        XCTAssertEqual(app.textViews.count, 0)
    }

    @MainActor
    func testJournalRatingHistoryAndCloudSettingsStayAvailable() {
        let app = launch(journal: true)
        let today = app.buttons["day-\(dateKey(.now))"]
        XCTAssertTrue(today.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["inline-rating"].exists)
        reveal(app.buttons["manual-input"], in: app, upwards: true)
        app.buttons["manual-input"].tap()
        let rating = app.buttons["inline-rating"]
        reveal(rating, in: app, upwards: false)
        rating.tap()
        app.segmentedControls["rating-picker"].buttons["4"].tap()
        reveal(today, in: app, upwards: false)
        XCTAssertTrue(today.label.contains("rating 4"))
        today.tap()
        XCTAssertFalse(rating.exists)
        XCTAssertEqual(app.sheets.count, 0)
        let oldDate = Calendar.current.date(byAdding: .day, value: -3, to: .now)!
        let row = app.buttons["history-\(dateKey(oldDate))"]
        reveal(row, in: app, upwards: true)
        row.tap()
        XCTAssertTrue(app.buttons["Today"].isHittable, "Selecting history must return to the inline reader.")
        let words = app.staticTexts["read-journal-\(dateKey(oldDate))"]
        XCTAssertTrue(words.waitForExistence(timeout: 5))
        XCTAssertEqual(words.label, "Historical journal fixture: every saved section can be read.")
        if !words.frame.intersects(app.frame) { app.swipeUp() }
        XCTAssertTrue(
            words.frame.intersects(app.frame),
            "The selected journal must be visible, independently of the table preview.")
        XCTAssertEqual(app.textViews.count, 0)
        XCTAssertEqual(app.textFields.count, 0)
        XCTAssertEqual(app.sheets.count, 0)
        app.buttons["Let’s Talk"].tap()
        app.buttons["Settings"].tap()
        app.buttons["Cloud backup"].tap()
        XCTAssertTrue(app.textFields["Apps Script deployment URL"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.secureTextFields["Sync token"].exists)
    }

    @MainActor
    private func launch(journal: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["JOURNAL_UI_TEST_ID"] = UUID().uuidString
        if journal { app.launchEnvironment["MIRROR_INITIAL_TAB"] = "journal" }
        app.launch()
        return app
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication, upwards: Bool) {
        for _ in 0..<6 where !element.isHittable {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: upwards ? 0.75 : 0.3))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: upwards ? 0.3 : 0.75))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(element.isHittable)
    }

    private func dateKey(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
