import XCTest
import SwiftData
@testable import MirrorJournal

@MainActor final class WakeUpLoggingTests: XCTestCase {
    private func store() throws -> ModelContainer {
        try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/New_York")!; return c
    }
    func testFirstSaveAndRepeatPreserveExactTimestamp() throws {
        let db = try store(), date = Date(timeIntervalSince1970: 1_800_000_000.125)
        let first = try WakeUpLogging.save(date: date, calendar: calendar, context: db.mainContext)
        let repeatSave = try WakeUpLogging.save(date: date.addingTimeInterval(120), calendar: calendar, context: db.mainContext)
        XCTAssertEqual(first.timestamp, repeatSave.timestamp)
        XCTAssertEqual(first.displayTime, repeatSave.displayTime)
        XCTAssertFalse(first.alreadySaved)
        XCTAssertTrue(repeatSave.alreadySaved)
        XCTAssertEqual(repeatSave.confirmationTitle, "Wake time already saved at " + first.displayTime)
        let entries = try db.mainContext.fetch(FetchDescriptor<DailyEntry>())
        XCTAssertEqual(entries.count, 1); XCTAssertEqual(entries.first?.wakeCapturedAt, date)
        XCTAssertEqual(entries.first?.wakeUp, first.displayTime)
    }
    func testSaveFailureDoesNotRetainWakeTime() throws {
        let db = try store()
        XCTAssertThrowsError(try WakeUpLogging.save(date: .now, calendar: calendar, context: db.mainContext, persist: { throw WakeUpUnavailable() }))
        try db.mainContext.save()
        XCTAssertTrue(try db.mainContext.fetch(FetchDescriptor<DailyEntry>()).isEmpty)
    }
    func testSharedReceiptShowsSavedAndRepeatRegardlessOfFocus() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let stamp = WakeUpControlReceipt.dayStamp(for: date, calendar: calendar)
        XCTAssertEqual(WakeUpControlReceipt.state(for: Data(stamp.utf8), date: date, calendar: calendar), .saved)
        let repeatReceipt = Data((stamp + ":repeat").utf8)
        XCTAssertEqual(WakeUpControlReceipt.state(for: repeatReceipt, date: date, calendar: calendar), .alreadySaved)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: date)!
        XCTAssertEqual(WakeUpControlReceipt.state(for: repeatReceipt, date: tomorrow, calendar: calendar), .ready)
    }

    func testControlReceiptExpiresAtLocalMidnight() throws {
        let midnight = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 21)))
        let before = WakeUpControlReceipt.dayStamp(for: midnight.addingTimeInterval(-1), calendar: calendar)
        let after = WakeUpControlReceipt.dayStamp(for: midnight, calendar: calendar)
        XCTAssertNotEqual(before, after)
        XCTAssertEqual(after, WakeUpControlReceipt.dayStamp(for: midnight.addingTimeInterval(120), calendar: calendar))
    }

    func testLocalMidnightCreatesSeparateDays() throws {
        let db = try store()
        let midnight = calendar.date(from: DateComponents(year: 2026, month: 11, day: 21))!
        let before = try WakeUpLogging.save(date: midnight.addingTimeInterval(-1), calendar: calendar, context: db.mainContext)
        let after = try WakeUpLogging.save(date: midnight, calendar: calendar, context: db.mainContext)
        XCTAssertEqual(before.day, "2026-11-20"); XCTAssertEqual(after.day, "2026-11-21")
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 2)
    }
    func testNotificationFollowsSaveAndFailureNeverNotifies() async throws {
        let db = try store()
        var notified = false
        do {
            try await WakeUpLogging.record(date: .now, calendar: calendar, context: db.mainContext,
                                           persist: { throw WakeUpUnavailable() }) { _ in notified = true }
            XCTFail("Save should fail")
        } catch {}
        XCTAssertFalse(notified)
        try await WakeUpLogging.record(date: .now, calendar: calendar, context: db.mainContext) { saved in
            XCTAssertFalse(db.mainContext.hasChanges)
            XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 1)
            XCTAssertFalse(saved.displayTime.isEmpty)
            notified = true
        }
        XCTAssertTrue(notified)
    }

    func testNotificationFailureKeepsCommittedWakeTimeAndAllowsRepeat() async throws {
        let db = try store()
        let firedAt = Date(timeIntervalSince1970: 1_800_000_000.125)
        try await WakeUpLogging.record(date: firedAt, calendar: calendar, context: db.mainContext) { _ in
            throw WakeUpUnavailable()
        }

        let reader = ModelContext(db)
        let saved = try XCTUnwrap(reader.fetch(FetchDescriptor<DailyEntry>()).first)
        XCTAssertEqual(saved.wakeCapturedAt, firedAt)
        try await WakeUpLogging.record(date: firedAt.addingTimeInterval(120), calendar: calendar,
                                       context: db.mainContext) { confirmation in
            XCTAssertEqual(confirmation.timestamp, firedAt)
            XCTAssertEqual(confirmation.displayTime, saved.wakeUp)
        }
        XCTAssertEqual(try reader.fetchCount(FetchDescriptor<DailyEntry>()), 1)
    }

    func testConcurrentCallsPreserveFirstWhileNotificationSuspends() async throws {
        let db = try store(), date = Date(timeIntervalSince1970: 1_800_000_000.125)
        var continuation: CheckedContinuation<Void, Never>?
        let first = Task { @MainActor in
            try await WakeUpLogging.record(date: date, calendar: calendar, context: db.mainContext) { saved in
                XCTAssertEqual(saved.timestamp, date)
                await withCheckedContinuation { continuation = $0 }
            }
        }
        while continuation == nil { await Task.yield() }
        let second = Task { @MainActor in
            try await WakeUpLogging.record(date: date.addingTimeInterval(90), calendar: calendar, context: db.mainContext) { saved in
                XCTAssertEqual(saved.timestamp, date)
            }
        }
        try await second.value
        continuation?.resume()
        try await first.value
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 1)
    }

    func testFailurePreservesExistingJournalAndEditMetadata() throws {
        let db = try store(), date = Date.now
        let entry = DailyEntry(date: date, calendar: calendar)
        entry.journal = "Synthetic existing journal"
        _ = ManualJournalEdit.recordEdit("journal", entry: entry)
        let edits = entry.manualEditVersionsData
        db.mainContext.insert(entry); try db.mainContext.save()
        XCTAssertThrowsError(try WakeUpLogging.save(date: date, calendar: calendar, context: db.mainContext,
                                                   persist: { throw WakeUpUnavailable() }))
        try db.mainContext.save()
        XCTAssertEqual(entry.journal, "Synthetic existing journal")
        XCTAssertEqual(entry.manualEditVersionsData, edits)
        XCTAssertEqual(entry.wakeUp, ""); XCTAssertNil(entry.wakeCapturedAt)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 1)
    }

    func testReopenPreservesFirstTimestamp() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("journal.store")
        let date = Date(timeIntervalSince1970: 1_800_000_000.125)
        do {
            let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(url: url))
            _ = try WakeUpLogging.save(date: date, calendar: calendar, context: db.mainContext)
        }
        let reopened = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(url: url))
        let saved = try WakeUpLogging.save(date: date.addingTimeInterval(120), calendar: calendar, context: reopened.mainContext)
        XCTAssertEqual(saved.timestamp, date)
        XCTAssertEqual(try reopened.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 1)
    }

    func testExistingManualTimeIsPreserved() throws {
        let db = try store(), date = Date.now
        let entry = DailyEntry(date: date, calendar: calendar)
        entry.wakeUp = "5:12 AM"; db.mainContext.insert(entry); try db.mainContext.save()
        let saved = try WakeUpLogging.save(date: date, calendar: calendar, context: db.mainContext)
        XCTAssertEqual(saved.displayTime, "5:12 AM")
        XCTAssertNil(saved.timestamp)
    }
    func testUpgradeFromPreWakeTimestampSchemaPreservesJournal() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("legacy.store"), date = Date.now
        do {
            let schema = Schema([BeforeWakeControl.DailyEntry.self, AIFinding.self, JournalRecordingDraft.self,
                                 OfflineRecording.self, VoiceConversation.self, VoiceTranscriptFragment.self,
                                 VoiceJournalContribution.self])
            let legacy = try ModelContainer(for: schema, configurations: ModelConfiguration(url: url))
            let entry = BeforeWakeControl.DailyEntry(date: date, calendar: calendar)
            entry.journal = "Synthetic prior-version journal"
            legacy.mainContext.insert(entry); try legacy.mainContext.save()
        }
        let upgraded = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(url: url))
        let prior = try XCTUnwrap(upgraded.mainContext.fetch(FetchDescriptor<DailyEntry>()).first)
        XCTAssertEqual(prior.journal, "Synthetic prior-version journal")
        XCTAssertNil(prior.wakeCapturedAt)
        _ = try WakeUpLogging.save(date: date, calendar: calendar, context: upgraded.mainContext)
        XCTAssertEqual(prior.wakeCapturedAt, date)
        XCTAssertEqual(prior.journal, "Synthetic prior-version journal")
    }
}

// Frozen pre-feature model; keeps the entity name and all original stored attributes.
private enum BeforeWakeControl {

@Model
final class DailyEntry {
    @Attribute(.unique) var dayKey: String
    var date: Date
    var wakeUp: String
    var studyHours: String
    var workHours: String
    var didRight: String
    var learned: String
    var forTomorrow: String
    var journal: String
    var didWrong: String
    var bedtime: String
    var rating: Int?
    var wakeEditedAt: Date? = nil
    var sleepEditedAt: Date? = nil
    // Local-only durable typed-organization work; journal backup carries the saved fields.
    var typedOrganizationData: Data? = nil
    var manualEditVersionsData: Data? = nil
    var ratingNumber: Double? = nil
    var ratingText: String {
        if let number = ratingNumber {
            return number.rounded() == number && abs(number) < Double(Int.max) ? String(Int(number)) : String(number)
        }
        return rating.map { String($0) } ?? ""
    }
    var hasRating: Bool { rating != nil || ratingNumber != nil }
    var updatedAt: Date
    // Legacy Sheets metadata retained unchanged for SwiftData store compatibility.
    // No runtime sender consumes these fields.
    var lastCloudSyncAt: Date?
    // Legacy stores predate this field. Queue their existing records on upgrade;
    // newly created blank entries explicitly start false in init below.
    var needsCloudSync: Bool = true
    var archiveImportVersion: Int = 0

    init(date: Date, calendar: Calendar = .current) {
        let normalizedDate = DateKeys.startOfDay(for: date, calendar: calendar)
        self.dayKey = DateKeys.dayKey(for: normalizedDate, calendar: calendar)
        self.date = normalizedDate
        self.wakeUp = ""
        self.studyHours = ""
        self.workHours = ""
        self.didRight = ""
        self.learned = ""
        self.forTomorrow = ""
        self.journal = ""
        self.didWrong = ""
        self.bedtime = ""
        self.rating = nil
        self.updatedAt = .now
        self.lastCloudSyncAt = nil
        self.needsCloudSync = false
    }

    /// Calendar rendering follows the stored civil day; source `date` remains byte-compatible with backups.
    func displayDate(calendar: Calendar = .current) -> Date {
        DateKeys.date(forDayKey: dayKey, calendar: calendar) ?? date
    }

    var labeledText: String {
        labeledValues
            .filter { !$0.1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { "\($0.0): \($0.1)" }
            .joined(separator: "\n")
    }

    var userText: String {
        labeledValues
            .map(\.1)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n")
    }

    private var labeledValues: [(String, String)] {
        [
            ("Wake up", wakeUp),
            ("Study hours", studyHours),
            ("Work hours", workHours),
            ("Things I did right", didRight),
            ("What I learned", learned),
            ("For tomorrow", forTomorrow),
            ("Journal", journal),
            ("Things I did wrong", didWrong),
            ("Bedtime", bedtime)
        ]
    }
}

}
