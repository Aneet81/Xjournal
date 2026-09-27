import XCTest
@testable import MirrorJournal

final class DateEditPolicyTests: XCTestCase {
    func testOnlyTodayAndYesterdayAreEditable() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 9, day: 26, hour: 12)))
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: now))
        let older = try XCTUnwrap(calendar.date(byAdding: .day, value: -2, to: now))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: now))

        XCTAssertTrue(DateEditPolicy.isEditable(now, now: now, calendar: calendar))
        XCTAssertTrue(DateEditPolicy.isEditable(yesterday, now: now, calendar: calendar))
        XCTAssertFalse(DateEditPolicy.isEditable(older, now: now, calendar: calendar))
        XCTAssertFalse(DateEditPolicy.isEditable(tomorrow, now: now, calendar: calendar))
        XCTAssertTrue(DateEditPolicy.isFuture(tomorrow, now: now, calendar: calendar))
    }

    func testCloudPayloadKeepsEveryFieldUnderItsHeading() throws {
        let entry = DailyEntry(date: Date(timeIntervalSince1970: 0))
        entry.wakeUp = "8:30 AM"
        entry.studyHours = "2"
        entry.workHours = "7.5"
        entry.didRight = "Focused"
        entry.learned = "Pause before reacting"
        entry.forTomorrow = "Start early"
        entry.journal = "A complete day."
        entry.didWrong = "Scrolled too long"
        entry.bedtime = "11:45 PM"
        entry.rating = 4

        let payload = JournalSyncPayload(entry: entry, token: "secret")
        XCTAssertEqual(payload.wakeUp, "8:30 AM")
        XCTAssertEqual(payload.studyHours, "2")
        XCTAssertEqual(payload.workHours, "7.5")
        XCTAssertEqual(payload.didRight, "Focused")
        XCTAssertEqual(payload.learned, "Pause before reacting")
        XCTAssertEqual(payload.forTomorrow, "Start early")
        XCTAssertEqual(payload.journal, "A complete day.")
        XCTAssertEqual(payload.didWrong, "Scrolled too long")
        XCTAssertEqual(payload.bedtime, "11:45 PM")
        XCTAssertEqual(payload.rating, 4)
    }
}
