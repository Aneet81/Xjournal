import XCTest
import SwiftData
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

@MainActor
final class ManualJournalEditTests: XCTestCase {
    func testTimeLimitIsIndependentAndFailedSaveDoesNotConsumeIt() throws {
        let e = DailyEntry(date: .now)
        e.wakeUp = "8 AM"
        XCTAssertFalse(ManualJournalEdit.saveTime("9 AM", wake: true, entry: e, save: { false }))
        XCTAssertEqual(e.wakeUp, "8 AM")
        XCTAssertNil(e.wakeEditedAt)
        XCTAssertTrue(ManualJournalEdit.saveTime("9 AM", wake: true, entry: e, save: { true }))
        XCTAssertFalse(ManualJournalEdit.saveTime("10 AM", wake: true, entry: e, save: { XCTFail(); return true }))
        XCTAssertTrue(ManualJournalEdit.saveTime("11 PM", wake: false, entry: e, save: { true }))
        let backup = try JSONDecoder().decode(JournalBackup.self, from: JSONEncoder().encode(JournalBackup(e)))
        XCTAssertEqual(backup.wakeEditedAt, e.wakeEditedAt)
        XCTAssertEqual(backup.sleepEditedAt, e.sleepEditedAt)
    }

    func testTimeLocksSurviveStoreReopenAndCloudRestoreAndOldPayload() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let config = ModelConfiguration(url: folder.appendingPathComponent("test.store"))
        var payload: Data!
        do {
            let container = try ModelContainer(for: DailyEntry.self, configurations: config)
            let c = ModelContext(container)
            let e = DailyEntry(date: .now); c.insert(e)
            XCTAssertTrue(ManualJournalEdit.saveTime("8:15 AM", wake: true, entry: e, save: { (try? c.save()) != nil }))
            payload = try JSONEncoder().encode(JournalBackup(e))
        }
        let reopened = try ModelContainer(for: DailyEntry.self, configurations: config)
        let entry = try ModelContext(reopened).fetch(FetchDescriptor<DailyEntry>()).first!
        XCTAssertNotNil(entry.wakeEditedAt)
        XCTAssertFalse(ManualJournalEdit.saveTime("9 AM", wake: true, entry: entry, save: { XCTFail(); return true }))
        let restored = try ModelContainer(for: DailyEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(restored)
        try JSONDecoder().decode(JournalBackup.self, from: payload).restore(context)
        try context.save()
        XCTAssertNotNil(try context.fetch(FetchDescriptor<DailyEntry>()).first?.wakeEditedAt)
        var old = try JSONSerialization.jsonObject(with: payload) as! [String: Any]
        old.removeValue(forKey: "wakeEditedAt"); old.removeValue(forKey: "sleepEditedAt")
        let legacy = try JSONDecoder().decode(JournalBackup.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(legacy.wakeEditedAt)
    }

    func testAppendPreservesExactTextAndFailureAndLockedDates() {
        let e = DailyEntry(date: .now)
        e.learned = "Earlier words"
        let text = "  My new words.\nAnother line.  "
        XCTAssertFalse(ManualJournalEdit.append(text, to: .learned, entry: e, save: { false }))
        XCTAssertEqual(e.learned, "Earlier words")
        XCTAssertTrue(ManualJournalEdit.append(text, to: .learned, entry: e, save: { true }))
        XCTAssertEqual(e.learned, "Earlier words\n" + text)
        XCTAssertEqual(e.journal, "")
        XCTAssertFalse(ManualJournalEdit.append(" \n", to: .journal, entry: e, save: { XCTFail(); return true }))
        e.dayKey = "2000-01-01"
        XCTAssertFalse(ManualJournalEdit.append(text, to: .journal, entry: e, save: { XCTFail(); return true }))
        XCTAssertFalse(ManualJournalEdit.saveTime("9 AM", wake: false, entry: e, save: { XCTFail(); return true }))
    }
}
