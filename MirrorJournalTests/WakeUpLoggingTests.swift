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
    private func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }
    private func at(_ hour: Int, _ minute: Int = 0) -> Date { at(2026,11,21,hour,minute) }
    func testDefaultBoundariesUseLocalClockWithoutOverlap() {
        let schedule = SleepWakeSchedule.standard
        for (hour, minute, expected) in [(2,59,SleepWakeSchedule.Kind.sleep),(3,0,.wake),(19,59,.wake),(20,0,.sleep),(0,0,.sleep)] {
            XCTAssertEqual(schedule.kind(at: at(hour, minute), calendar: calendar), expected)
        }
        var utc = calendar; utc.timeZone = TimeZone(secondsFromGMT: 0)!
        XCTAssertEqual(schedule.kind(at: at(19,59), calendar: utc), .sleep)
    }
    func testSharedReceiptDistinguishesModeAccountRepeatAndNextSleepWindow() throws {
        let schedule = SleepWakeSchedule.standard, date = at(23)
        let receipt = WakeUpControlReceipt.Receipt(scope: "device", day: WakeUpControlReceipt.dayStamp(for: date, calendar: calendar), kind: .sleep, repeated: true)
        let data = try JSONEncoder().encode(receipt)
        XCTAssertEqual(WakeUpControlReceipt.state(for: data, date: date, calendar: calendar, scope: "device", schedule: schedule), .alreadySaved)
        XCTAssertEqual(WakeUpControlReceipt.state(for: data, date: at(2026,11,22,1), calendar: calendar, scope: "device", schedule: schedule), .alreadySaved)
        XCTAssertEqual(WakeUpControlReceipt.state(for: data, date: at(2026,11,22,3), calendar: calendar, scope: "device", schedule: schedule), .ready)
        XCTAssertEqual(WakeUpControlReceipt.state(for: data, date: at(2026,11,22,20), calendar: calendar, scope: "device", schedule: schedule), .ready)
        XCTAssertEqual(WakeUpControlReceipt.state(for: data, date: date, calendar: calendar, scope: "another", schedule: schedule), .ready)
        XCTAssertEqual(WakeUpControlReceipt.state(for: Data("legacy".utf8), date: date, calendar: calendar, scope: "device", schedule: schedule), .ready)
    }
    func testMidnightSleepKeepsPreviousDayAndMorningGetsNewDay() throws {
        let db = try store()
        let first = try WakeUpLogging.save(date: at(23,59), calendar: calendar, context: db.mainContext)
        let after = try WakeUpLogging.save(date: at(2026,11,22,0), calendar: calendar, context: db.mainContext)
        XCTAssertEqual(first.day, "2026-11-21"); XCTAssertEqual(after.day, first.day)
        XCTAssertTrue(after.alreadySaved); XCTAssertEqual(after.timestamp, first.timestamp)
        let wake = try WakeUpLogging.save(date: at(2026,11,22,3), calendar: calendar, context: db.mainContext)
        XCTAssertEqual(wake.day, "2026-11-22"); XCTAssertEqual(wake.kind, .wake)
        XCTAssertFalse(wake.alreadySaved)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 2)
    }
    func testWakeAndSleepSaveIndependentlyOnOneJournalDayAndRoundTrip() throws {
        let db = try store()
        let wake = try WakeUpLogging.save(date: at(8,12), calendar: calendar, context: db.mainContext)
        let sleep = try WakeUpLogging.save(date: at(23,17), calendar: calendar, context: db.mainContext)
        let repeatSleep = try WakeUpLogging.save(date: at(2026,11,22,1), calendar: calendar, context: db.mainContext)
        XCTAssertFalse(sleep.alreadySaved); XCTAssertTrue(repeatSleep.alreadySaved)
        XCTAssertEqual(sleep.confirmationTitle, "Bedtime saved at 11:17 PM")
        XCTAssertEqual(repeatSleep.confirmationTitle, "Sleep time already saved at 11:17 PM")
        let entry = try XCTUnwrap(db.mainContext.fetch(FetchDescriptor<DailyEntry>()).first)
        XCTAssertEqual(entry.wakeUp, wake.displayTime); XCTAssertEqual(entry.bedtime, sleep.displayTime)
        XCTAssertEqual(entry.sleepCapturedAt, at(23,17)); XCTAssertEqual(entry.wakeCapturedAt, at(8,12))
        XCTAssertEqual(try ManualJournalEdit.editVersions(entry)["wakeUp"], 1)
        XCTAssertEqual(try ManualJournalEdit.editVersions(entry)["bedtime"], 1)
        let cloud = try JournalBackup(entry)
        XCTAssertEqual(cloud.bedtime, "11:17 PM"); XCTAssertEqual(cloud.wakeUp, "8:12 AM")
        XCTAssertTrue(entry.needsCloudSync)
    }
    func testCustomRangesAndNightShiftUseSleepWindowStartDate() {
        let schedule = SleepWakeSchedule(wakeMinute: 600, sleepMinute: 120)
        XCTAssertEqual(schedule.kind(at: at(1,59), calendar: calendar), .wake)
        XCTAssertEqual(schedule.kind(at: at(2), calendar: calendar), .sleep)
        XCTAssertEqual(schedule.kind(at: at(9,59), calendar: calendar), .sleep)
        XCTAssertEqual(schedule.kind(at: at(10), calendar: calendar), .wake)
        XCTAssertEqual(DateKeys.dayKey(for: schedule.journalDate(at: at(3), calendar: calendar), calendar: calendar), "2026-11-21")
    }
    func testDSTAndYearBoundaryUseCalendarDayNotSeconds() {
        let schedule = SleepWakeSchedule.standard
        for (date, expected) in [(at(2026,3,8,1,59),"2026-03-07"),(at(2026,11,1,1,30),"2026-10-31"),(at(2027,1,1,1),"2026-12-31")] {
            XCTAssertEqual(DateKeys.dayKey(for: schedule.journalDate(at: date, calendar: calendar), calendar: calendar), expected)
        }
        let fallSecond = at(2026,11,1,1,30).addingTimeInterval(3600)
        XCTAssertEqual(schedule.kind(at: fallSecond, calendar: calendar), .sleep)
        XCTAssertEqual(DateKeys.dayKey(for: schedule.journalDate(at: fallSecond, calendar: calendar), calendar: calendar), "2026-10-31")
        XCTAssertEqual(schedule.kind(at: at(2026,3,8,3), calendar: calendar), .wake)
    }
    func testSchedulePersistsPerUserAndInvalidValuesDoNotReplaceSavedChoice() throws {
        let name = "sleep-wake-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name)); defer { defaults.removePersistentDomain(forName: name) }
        let schedule = SleepWakeSchedule(wakeMinute: 420, sleepMinute: 1320)
        try schedule.save(scope: "account:A", defaults: defaults)
        XCTAssertEqual(SleepWakeSchedule.load(scope: "account:A", defaults: UserDefaults(suiteName: name)), schedule)
        XCTAssertEqual(SleepWakeSchedule.load(scope: "account:B", defaults: defaults), .standard)
        XCTAssertThrowsError(try SleepWakeSchedule(wakeMinute: 420, sleepMinute: 420).save(scope: "account:A", defaults: defaults))
        XCTAssertEqual(SleepWakeSchedule.load(scope: "account:A", defaults: defaults), schedule)
        defaults.set(Data("broken".utf8), forKey: "sleepWake.schedule.account:B")
        XCTAssertEqual(SleepWakeSchedule.load(scope: "account:B", defaults: defaults), .standard)
    }
    func testControlRequiresCurrentRuntimeAuthorityRatherThanCachedOwner() throws {
        XCTAssertEqual(try WakeUpLogging.captureScope { "device" }, "device")
        let id = UUID()
        XCTAssertEqual(try WakeUpLogging.captureScope { "account:" + id.uuidString }, "account:" + id.uuidString)
        XCTAssertThrowsError(try WakeUpLogging.captureScope { nil })
        XCTAssertThrowsError(try WakeUpLogging.captureScope { "account:malformed" })
    }
    func testSleepFailureRestoresExistingWakeAndJournal() throws {
        let db = try store(), date = at(23)
        let entry = DailyEntry(date: date, calendar: calendar); entry.wakeUp = "8:12 AM"; entry.journal = "Synthetic prior journal"
        db.mainContext.insert(entry); try db.mainContext.save()
        let old = entry.manualEditVersionsData
        XCTAssertThrowsError(try WakeUpLogging.save(date: date, calendar: calendar, context: db.mainContext, persist: { throw WakeUpUnavailable() }))
        try db.mainContext.save()
        XCTAssertEqual(entry.wakeUp, "8:12 AM"); XCTAssertEqual(entry.journal, "Synthetic prior journal")
        XCTAssertEqual(entry.bedtime, ""); XCTAssertNil(entry.sleepCapturedAt); XCTAssertEqual(entry.manualEditVersionsData, old)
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
        let db = try store(), date = at(8)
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
        let db = try store(), date = at(8)
        let entry = DailyEntry(date: date, calendar: calendar)
        entry.wakeUp = "5:12 AM"; db.mainContext.insert(entry); try db.mainContext.save()
        let saved = try WakeUpLogging.save(date: date, calendar: calendar, context: db.mainContext)
        XCTAssertEqual(saved.displayTime, "5:12 AM")
        XCTAssertNil(saved.timestamp)
    }
    func testConcurrentSleepCallsAcrossMidnightKeepOneBedtime() async throws {
        let db = try store(), date = at(23,59)
        var continuation: CheckedContinuation<Void, Never>?
        let first = Task { @MainActor in
            try await WakeUpLogging.record(date: date, calendar: calendar, context: db.mainContext) { _ in
                await withCheckedContinuation { continuation = $0 }
            }
        }
        while continuation == nil { await Task.yield() }
        try await WakeUpLogging.record(date: at(2026,11,22,1), calendar: calendar, context: db.mainContext) { saved in
            XCTAssertEqual(saved.kind, .sleep); XCTAssertEqual(saved.timestamp, date); XCTAssertTrue(saved.alreadySaved)
        }
        continuation?.resume(); try await first.value
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 1)
    }
    func testSleepReopenPreservesFirstInstantAndManualBedtime() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("sleep.store"), date = at(23,17)
        do {
            let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(url: url))
            _ = try WakeUpLogging.save(date: date, calendar: calendar, context: db.mainContext)
        }
        let reopened = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(url: url))
        let repeated = try WakeUpLogging.save(date: at(2026,11,22,1), calendar: calendar, context: reopened.mainContext)
        XCTAssertTrue(repeated.alreadySaved); XCTAssertEqual(repeated.timestamp, date)
        let entry = try XCTUnwrap(reopened.mainContext.fetch(FetchDescriptor<DailyEntry>()).first)
        entry.bedtime = "10:30 PM"; try reopened.mainContext.save()
        let manual = try WakeUpLogging.save(date: at(2026,11,22,2), calendar: calendar, context: reopened.mainContext)
        XCTAssertEqual(manual.displayTime, "10:30 PM"); XCTAssertEqual(manual.timestamp, date)
    }
    func testBoundControlCannotSaveWhenRuntimeScopeIsUnavailable() async throws {
        let db = try store()
        let oldSave = WakeUpBridge.save, oldScope = WakeUpBridge.scope
        defer { WakeUpBridge.save = oldSave; WakeUpBridge.scope = oldScope }
        WakeUpBridge.scope = { nil }
        WakeUpLogging.install(container: db)
        do { try await WakeUpBridge.save?(at(23), calendar); XCTFail("Denied scope recorded a time") } catch { }
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 0)
    }
    func testUpgradeFromPreWakeTimestampSchemaPreservesJournal() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("legacy.store"), date = at(8)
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
        XCTAssertNil(prior.wakeCapturedAt); XCTAssertNil(prior.sleepCapturedAt)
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
