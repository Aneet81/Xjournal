import SwiftData
import XCTest
@testable import MirrorJournal

@MainActor
final class ReliabilityTests: XCTestCase {
    func testRetiredSheetsMetadataSurvivesReopenAndDoesNotChangeSupabasePayload() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "sheets-retirement-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "fixture.store")
        let timestamp = Date(timeIntervalSince1970: 1_800_000_000)
        try autoreleasepool {
            let db = try ModelContainer(for: DailyEntry.self, configurations: ModelConfiguration(url: url))
            let entry = DailyEntry(date: timestamp)
            entry.journal = "Synthetic retained journal"
            entry.needsCloudSync = true
            entry.lastCloudSyncAt = timestamp
            db.mainContext.insert(entry)
            try db.mainContext.save()
        }
        let db = try ModelContainer(for: DailyEntry.self, configurations: ModelConfiguration(url: url))
        let entry = try XCTUnwrap(db.mainContext.fetch(FetchDescriptor<DailyEntry>()).first)
        XCTAssertEqual(entry.journal, "Synthetic retained journal")
        XCTAssertTrue(entry.needsCloudSync)
        XCTAssertEqual(entry.lastCloudSyncAt, timestamp)
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let before = try encoder.encode(JournalBackup(entry))
        entry.needsCloudSync = false; entry.lastCloudSyncAt = nil
        XCTAssertEqual(try encoder.encode(JournalBackup(entry)), before)
    }

    func testHWMTBackgroundRequestDoesNotRequireSheetsConfiguration() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(NightlyBackup.requestedDate(after: now, hwmtEnabled: true), NightlyBackup.nextHWMTDate(after: now))
        XCTAssertNil(NightlyBackup.requestedDate(after: now, hwmtEnabled: false))
    }

    func testSaveFailureIsVisibleAndOnlySuccessfulRetryClearsIt() {
        let persistence = JournalPersistence()
        XCTAssertFalse(persistence.save { throw CocoaError(.fileWriteOutOfSpace) })
        XCTAssertNotNil(persistence.errorMessage)
        XCTAssertTrue(persistence.save {})
        XCTAssertNil(persistence.errorMessage)
    }

    func testNightlyRequestUsesNext1159PMInLocalCalendar() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 9, day: 27, hour: 23, minute: 59, second: 30))!
        let next = try XCTUnwrap(NightlyBackup.nextDate(after: now, calendar: calendar))
        let parts = calendar.dateComponents([.day, .hour, .minute], from: next)
        XCTAssertEqual(parts.day, 28)
        XCTAssertEqual(parts.hour, 23)
        XCTAssertEqual(parts.minute, 59)
    }
}
