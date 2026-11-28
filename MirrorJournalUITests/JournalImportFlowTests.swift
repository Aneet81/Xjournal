import XCTest

final class JournalImportFlowTests: XCTestCase {
    @MainActor
    func testReviewFixDateSaveAndReopen() throws {
        let app = XCUIApplication()
        app.launchEnvironment["JOURNAL_UI_TEST_ID"] = "import-flow-" + UUID().uuidString
        app.launchEnvironment["JOURNAL_IMPORT_PREVIEW"] = "1"
        app.launch()
        openImporter(app)
        capture(app, "Import journal files")
        let sample = app.buttons["import-ui-sample"]
        XCTAssertTrue(sample.waitForExistence(timeout: 5)); sample.tap()
        let summary = app.staticTexts["import-extraction-summary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 10))
        capture(app, "Extraction and date review")
        let dateNeeded = app.staticTexts["Date needed"]
        for _ in 0..<6 where !dateNeeded.isHittable { app.swipeUp() }
        XCTAssertTrue(dateNeeded.exists); dateNeeded.tap()
        let date = app.textFields["import-entry-date"]
        XCTAssertTrue(date.waitForExistence(timeout: 3)); date.tap(); date.typeText("2024-04-03")
        app.buttons["import-save-review"].tap()
        let save = app.buttons["import-save"]
        for _ in 0..<6 where !save.isHittable { app.swipeUp() }
        XCTAssertTrue(save.isEnabled); save.tap()
        app.buttons["Save to journal"].tap()
        XCTAssertTrue(app.staticTexts["import-completion"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["import-completion"].label, "3 journal days saved on this phone.")
        capture(app, "Import saved locally")
        app.terminate(); app.launch(); openImporter(app)
        XCTAssertTrue(app.staticTexts["import-completion"].waitForExistence(timeout: 5))
        app.buttons["View imported dates"].tap()
        app.buttons["2024-04-03"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Read a book.")).firstMatch.waitForExistence(timeout: 3))
    }
    @MainActor
    func testSystemFilePickerCanBeCancelledWithoutChangingJournals() throws {
        let app = XCUIApplication()
        app.launchEnvironment["JOURNAL_UI_TEST_ID"] = UUID().uuidString
        app.launchEnvironment["JOURNAL_IMPORT_PREVIEW"] = "1"
        app.launch(); openImporter(app)
        app.buttons["import-choose-files"].tap()
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5)); cancel.tap()
        XCTAssertTrue(app.buttons["import-choose-files"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["import-extraction-summary"].exists)
    }
    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    @MainActor private func openImporter(_ app: XCUIApplication) {
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8)); settings.tap()
        let importer = app.buttons["Import journals"]
        XCTAssertTrue(importer.waitForExistence(timeout: 5)); importer.tap()
    }
}
