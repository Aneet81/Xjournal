import Foundation
import XCTest
@testable import MirrorJournal

final class CloudSyncPayloadTests: XCTestCase {
    func testSameTimestampDifferentContentCannotShareSubmissionID() {
        let entry = DailyEntry(date: archiveDate("2026-10-03"))
        entry.updatedAt = archiveDate("2026-10-03")
        entry.journal = "First"
        let first = JournalSyncPayload(entry: entry, token: "test")
        XCTAssertEqual(first.submissionID, JournalSyncPayload(entry: entry, token: "test").submissionID)
        entry.journal = "First plus another recording"
        let second = JournalSyncPayload(entry: entry, token: "test")
        XCTAssertNotEqual(first.submissionID, second.submissionID)
        XCTAssertEqual(first.date, second.date)
    }

    func testPayloadMapsEveryJournalFieldAndRating() throws {
        let entry = DailyEntry(date: archiveDate("2026-09-27"))
        entry.wakeUp = "8:15 AM"
        entry.studyHours = "2.5"
        entry.workHours = "8"
        entry.didRight = "Finished the important task"
        entry.learned = "Small steps compound"
        entry.forTomorrow = "Start before checking messages"
        entry.journal = "A complete day"
        entry.didWrong = "Waited too long to begin"
        entry.bedtime = "11:30 PM"
        entry.rating = 4

        let data = try JSONEncoder().encode(JournalSyncPayload(entry: entry, token: "test-token"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(object["date"] as? String, "2026-09-27")
        XCTAssertEqual(object["wake_up"] as? String, entry.wakeUp)
        XCTAssertEqual(object["study_hours"] as? String, entry.studyHours)
        XCTAssertEqual(object["work_hours"] as? String, entry.workHours)
        XCTAssertEqual(object["did_right"] as? String, entry.didRight)
        XCTAssertEqual(object["learned"] as? String, entry.learned)
        XCTAssertEqual(object["for_tomorrow"] as? String, entry.forTomorrow)
        XCTAssertEqual(object["journal"] as? String, entry.journal)
        XCTAssertEqual(object["did_wrong"] as? String, entry.didWrong)
        XCTAssertEqual(object["bedtime"] as? String, entry.bedtime)
        XCTAssertEqual(object["rating"] as? Int, 4)
        XCTAssertEqual(object["token"] as? String, "test-token")
        XCTAssertNotNil(object["submission_id"] as? String)
    }

    func testSuccessfulReceiptMustMatchTheEntryDate() throws {
        let data = Data(#"{"ok":true,"date":"2026-09-27","row":2}"#.utf8)

        XCTAssertEqual(
            try CloudSyncService.decodeReceipt(data, expectedDate: "2026-09-27"),
            CloudSyncReceipt(date: "2026-09-27", row: 2)
        )
        XCTAssertThrowsError(
            try CloudSyncService.decodeReceipt(data, expectedDate: "2026-09-26")
        )
    }

    func testRejectedReceiptPreservesServerReason() throws {
        let data = Data(#"{"ok":false,"error":"unauthorized"}"#.utf8)

        XCTAssertThrowsError(
            try CloudSyncService.decodeReceipt(data, expectedDate: "2026-09-27")
        ) { error in
            XCTAssertEqual(
                error.localizedDescription,
                "Sync token mismatch · open cloud settings"
            )
        }
    }

    func testMissingDateCannotAcknowledgeAnEntry() {
        XCTAssertThrowsError(try CloudSyncService.decodeReceipt(
            Data(#"{"ok":true}"#.utf8), expectedDate: "2026-09-27"
        ))
    }

    private func archiveDate(_ value: String) -> Date {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "America/New_York")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: value)!
    }
}
