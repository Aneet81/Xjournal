import XCTest
@testable import MirrorJournal

final class InlineDayInputTests: XCTestCase {
    func testHoursAcceptNumbersAndBlankButRejectTextAndInvalidDurations() {
        for value in ["", ".", "0", "0.5", "12", "24"] {
            XCTAssertTrue(EntryValueFormatter.isValidHourInput(value), value)
        }
        for value in ["worked 3", "1-2", "-1", "25", "1.2.3"] {
            XCTAssertFalse(EntryValueFormatter.isValidHourInput(value), value)
        }
    }
}
