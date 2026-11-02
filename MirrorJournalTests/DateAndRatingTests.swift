import XCTest
@testable import MirrorJournal

final class DateAndRatingTests: XCTestCase {
    func testDayKeysIsolateAdjacentDates() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let first = calendar.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 23))!
        let second = calendar.date(byAdding: .hour, value: 2, to: first)!

        XCTAssertEqual(DateKeys.dayKey(for: first, calendar: calendar), "2026-09-25")
        XCTAssertEqual(DateKeys.dayKey(for: second, calendar: calendar), "2026-09-26")
        XCTAssertNotEqual(DateKeys.dayKey(for: first, calendar: calendar), DateKeys.dayKey(for: second, calendar: calendar))
    }

    func testRatingScaleHasExactlyFiveOrderedLevels() {
        XCTAssertEqual(RatingLevel.allCases.map(\.rawValue), [1, 2, 3, 4, 5])
        XCTAssertNil(RatingLevel(rawValue: 0))
        XCTAssertNil(RatingLevel(rawValue: 6))
        XCTAssertEqual(RatingLevel.storedLevel(for: 0), .one)
        XCTAssertNil(RatingLevel.storedLevel(for: -1))
        XCTAssertNil(RatingLevel.storedLevel(for: 6))
    }
}
