import Foundation
import SwiftData
import XCTest
@testable import MirrorJournal

// Exact pre-cloud DailyEntry attributes from the original on-device schema.
private enum PreCloudSchema {
    @Model final class DailyEntry {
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
        var updatedAt: Date

        init() {
            dayKey = "2026-09-26"
            date = .now
            wakeUp = "8:30 AM"
            studyHours = "2"
            workHours = "8"
            didRight = "A preserved success"
            learned = "A preserved lesson"
            forTomorrow = "A preserved plan"
            journal = "This existing journal must survive the upgrade."
            didWrong = "A preserved reflection"
            bedtime = "11:30 PM"
            rating = 3
            updatedAt = .now
        }
    }
}

@MainActor
final class LegacyMigrationTests: XCTestCase {
    func testOriginalPhoneSchemaMigratesWithoutErasingJournalOrRating() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "journal-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "default.store")
        try autoreleasepool {
            let old = try ModelContainer(for: PreCloudSchema.DailyEntry.self, AIFinding.self,
                                         configurations: ModelConfiguration(url: url))
            old.mainContext.insert(PreCloudSchema.DailyEntry())
            try old.mainContext.save()
        }
        let upgraded = try ModelContainer(for: DailyEntry.self, AIFinding.self, JournalRecordingDraft.self,
                                          configurations: ModelConfiguration(url: url))
        let entries = try upgraded.mainContext.fetch(FetchDescriptor<DailyEntry>())
        XCTAssertEqual(entries.count, 1)
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entry.dayKey, "2026-09-26")
        XCTAssertEqual(entry.journal, "This existing journal must survive the upgrade.")
        XCTAssertEqual(entry.rating, 3)
        XCTAssertEqual(entry.wakeUp, "8:30 AM")
        XCTAssertEqual(entry.studyHours, "2")
        XCTAssertTrue(entry.needsCloudSync)
        XCTAssertNil(entry.lastCloudSyncAt)
        XCTAssertEqual(entry.archiveImportVersion, 0)
    }
}
