import XCTest

final class JournalFlowTests: XCTestCase {
    @MainActor
    func testHistoryRatingPersistenceAndCloudSetup() throws {
        let app = XCUIApplication()
        app.launchEnvironment["JOURNAL_UI_TEST_ID"] = UUID().uuidString
        app.launch()
        let today = dateKey(.now)
        XCTAssertTrue(app.buttons["day-\(today)"].waitForExistence(timeout: 10))
        app.buttons["Today"].tap()
        let rating = app.buttons["Rate day 4 out of 5"]
        XCTAssertTrue(rating.waitForExistence(timeout: 5))
        rating.tap()
        XCTAssertTrue(app.buttons["day-\(today)"].label.contains("rating 4"))
        app.buttons["Done"].tap()
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["day-\(today)"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["day-\(today)"].label.contains("rating 4"))

        let oldDate = Calendar.current.date(byAdding: .day, value: -3, to: .now)!
        let old = app.buttons["day-\(dateKey(oldDate))"]
        if !old.exists { app.buttons["Previous month"].tap() }
        XCTAssertTrue(old.exists)
        old.tap()
        XCTAssertTrue(app.staticTexts["Historical success fixture"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Historical journal fixture: every saved section can be read."].exists)
        XCTAssertEqual(app.textViews.count, 0)
        app.buttons["Done"].tap()

        app.buttons["Cloud backup"].tap()
        XCTAssertTrue(app.textFields["Apps Script deployment URL"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.secureTextFields["Sync token"].exists)
        app.buttons["Close"].tap()
        app.buttons["AI Findings"].tap()
        XCTAssertTrue(app.buttons["Analyze today"].waitForExistence(timeout: 5))
        if ProcessInfo.processInfo.environment["JOURNAL_LIVE_AI"] == "1" {
            app.buttons["Analyze today"].tap()
            XCTAssertTrue(app.staticTexts["Today's finding is saved locally."].waitForExistence(timeout: 120))
            XCTAssertFalse(app.buttons["Analyze today"].isEnabled)
            app.terminate()
            app.launch()
            app.buttons["AI Findings"].tap()
            XCTAssertTrue(app.staticTexts["What helped"].waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["Analyze today"].isEnabled)
        }
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func dateKey(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
