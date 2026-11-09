import XCTest
import SwiftData
@testable import MirrorJournal

final class InlineDayInputTests: XCTestCase {
    @MainActor func testSourceReviewToastIsOncePerHeldRevisionAcrossReopen() throws {
        let suite = "review-toast-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let feedback = AppFeedback(defaults: defaults)
        feedback.showSourceReviewIfNeeded(key: nil); XCTAssertNil(feedback.current)
        feedback.showSourceReviewIfNeeded(key: "synthetic-session:231:230")
        XCTAssertEqual(feedback.current?.message, .sourceReview)
        feedback.clear()
        feedback.showSourceReviewIfNeeded(key: "synthetic-session:231:230"); XCTAssertNil(feedback.current)
        let reopened = AppFeedback(defaults: defaults)
        reopened.showSourceReviewIfNeeded(key: "synthetic-session:231:230"); XCTAssertNil(reopened.current)
        reopened.showSourceReviewIfNeeded(key: "synthetic-session:232:230")
        XCTAssertEqual(reopened.current?.message, .sourceReview)
    }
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
            let e = DailyEntry(date: .now); e.wakeUp = "7 AM"; c.insert(e)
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

    func testBlankFirstEntryLeavesOneCorrectionAndSameValueDoesNotConsumeIt() {
        let e = DailyEntry(date: .now)
        XCTAssertTrue(ManualJournalEdit.saveTime("11 PM", wake: false, entry: e, save: { true }))
        XCTAssertNil(e.sleepEditedAt)
        XCTAssertTrue(ManualJournalEdit.saveTime("11 PM", wake: false, entry: e, save: { true }))
        XCTAssertNil(e.sleepEditedAt)
        XCTAssertFalse(ManualJournalEdit.saveTime("10 PM", wake: false, entry: e, save: { false }))
        XCTAssertEqual(e.bedtime, "11 PM"); XCTAssertNil(e.sleepEditedAt)
        XCTAssertTrue(ManualJournalEdit.saveTime("10 PM", wake: false, entry: e, save: { true }))
        XCTAssertNotNil(e.sleepEditedAt)
        XCTAssertFalse(ManualJournalEdit.saveTime("9 PM", wake: false, entry: e, save: { XCTFail(); return true }))
    }

    func testFeedbackReplacementCannotBeDismissedByPreviousTimer() {
        let feedback = AppFeedback()
        feedback.show(.timeSaved); let first = feedback.current!.id
        feedback.show(.editUsed); feedback.dismiss(id: first)
        XCTAssertEqual(feedback.current?.message, .editUsed)
        feedback.dismiss(id: feedback.current!.id); XCTAssertNil(feedback.current)
        feedback.show(.saveFailed); feedback.clear(); XCTAssertNil(feedback.current)
    }

    func testVerifiedRepairIsOwnerAndValueBoundAndCannotUnlockLaterCorrection() throws {
        let c = ModelContext(try ModelContainer(for: DailyEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
        let e = DailyEntry(date: .now); e.bedtime = "11 PM"; e.sleepEditedAt = .now; c.insert(e); try c.save()
        let owner = UUID()
        let item = ManualTimeEditRepair.Item(owner: owner, dayKey: e.dayKey, wake: false, expectedUsedAt: e.sleepEditedAt!, expectedValueSHA256: ManualTimeEditRepair.hash(e.bedtime))
        XCTAssertThrowsError(try ManualTimeEditRepair.apply(item, owner: UUID(), context: c))
        e.bedtime = "10 PM"
        XCTAssertThrowsError(try ManualTimeEditRepair.apply(item, owner: owner, context: c))
        e.bedtime = "11 PM"
        XCTAssertTrue(try ManualTimeEditRepair.apply(item, owner: owner, context: c))
        XCTAssertEqual(e.bedtime, "11 PM"); XCTAssertNil(e.sleepEditedAt)
        XCTAssertFalse(try ManualTimeEditRepair.apply(item, owner: owner, context: c))
        XCTAssertTrue(ManualJournalEdit.saveTime("10 PM", wake: false, entry: e, save: { (try? c.save()) != nil }))
        XCTAssertThrowsError(try ManualTimeEditRepair.apply(item, owner: owner, context: c))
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
