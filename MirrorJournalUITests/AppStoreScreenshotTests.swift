import XCTest

/// Draft evidence only. Existing DEBUG Simulator launch path isolates each synthetic store.
final class AppStoreScreenshotTests: XCTestCase {
    @MainActor func testCaptureSyntheticListingReferencesWithoutStartingVoice() {
        let app = XCUIApplication()
        app.launchEnvironment["JOURNAL_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["JOURNAL_LISTING_PREVIEW"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["live-voice-toggle"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["live-voice-toggle"].label, "Record on this phone")
        XCTAssertTrue(app.navigationBars["SELF TALK"].exists)
        capture(app, "01-voice-home-synthetic") // Never tap Talk or grant a microphone permission.
        app.terminate()
        app.launchEnvironment["MIRROR_INITIAL_TAB"] = "journal"
        app.launch()
        XCTAssertTrue(app.buttons["Today"].waitForExistence(timeout: 10))
        capture(app, "02-calendar-synthetic")
        let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let journal = app.staticTexts["read-journal-" + formatter.string(from: .now)]
        reveal(journal, app: app)
        XCTAssertTrue(journal.label.contains("I walked through the park this morning."))
        XCTAssertFalse(journal.label.contains("synthetic day for testing"))
        let plus = app.buttons["add-to-journal"]; reveal(plus, app: app); plus.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let editor = app.textViews["journal-addition-text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap(); editor.typeText("I want to make more time for quiet mornings.")
        capture(app, "03-manual-addition-synthetic")
        // No save/model/cloud call or success acknowledgment is fabricated for the screenshot.
        app.terminate()
    }
    @MainActor private func reveal(_ element: XCUIElement, app: XCUIApplication) {
        for _ in 0..<6 where !element.isHittable {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.75))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.3))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(element.waitForExistence(timeout: 5)); XCTAssertTrue(element.isHittable)
    }
    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(screenshot: app.screenshot()); image.name = name
        image.lifetime = .keepAlways; add(image)
    }
}
