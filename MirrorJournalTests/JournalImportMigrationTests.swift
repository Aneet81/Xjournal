import Foundation
import SwiftData
import XCTest
@testable import MirrorJournal

/// Exact DailyEntry shape at pre-import main 7b6d10f; other model types are unchanged by PR #65.
/// Uses the same nested entity-name strategy as LegacyMigrationTests and DayIdentityMigrationTests.
private enum BeforeDocumentImports {
    @Model
    final class DailyEntry {
        @Attribute(.unique) var dayKey: String
        var date: Date
        var wakeCapturedAt: Date? = nil
        var sleepCapturedAt: Date? = nil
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
        // Original typed additions remain separate from organized fields and survive cloud restoration.
        var originalTypedSourcesData: Data? = nil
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

@MainActor
final class JournalImportMigrationTests: XCTestCase {
    private let day = "2024-01-01"
    private let sourceBytes = Data("[]".utf8)
    private let editBytes = Data(#"{"journal":2}"#.utf8)
    private let pendingBytes = Data("Synthetic pending organization bytes".utf8)
    private let stamp = Date(timeIntervalSince1970: 1704153600)

    private func checkOriginal(_ entry: DailyEntry) {
        XCTAssertEqual(entry.dayKey, day)
        XCTAssertEqual(entry.journal, "Existing synthetic journal must survive.")
        XCTAssertEqual(entry.wakeUp, "07:15")
        XCTAssertEqual(entry.studyHours, "2")
        XCTAssertEqual(entry.workHours, "6")
        XCTAssertEqual(entry.learned, "An existing lesson.")
        XCTAssertEqual(entry.rating, 2)
        XCTAssertEqual(entry.ratingNumber, 2.5)
        XCTAssertEqual(entry.updatedAt, stamp)
        XCTAssertEqual(entry.lastCloudSyncAt, stamp)
        XCTAssertEqual(entry.wakeCapturedAt, stamp)
        XCTAssertEqual(entry.sleepCapturedAt, stamp)
        XCTAssertEqual(entry.wakeEditedAt, stamp)
        XCTAssertEqual(entry.sleepEditedAt, stamp)
        XCTAssertEqual(entry.originalTypedSourcesData, sourceBytes)
        XCTAssertEqual(entry.manualEditVersionsData, editBytes)
        XCTAssertEqual(entry.typedOrganizationData, pendingBytes)
        XCTAssertFalse(entry.needsCloudSync)
        XCTAssertEqual(entry.archiveImportVersion, 3)
        XCTAssertFalse(entry.documentImportCloudHold, "An upgrade must not silently hold ordinary journals")
        XCTAssertNil(entry.documentImportSourceIDsData)
    }

    func testPreImportStoreUpgradesPreservesFieldsAndReopensWithLocalImport() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "journal-import-migration-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "synthetic.store")
        try autoreleasepool {
            let schema = Schema([BeforeDocumentImports.DailyEntry.self, AIFinding.self, JournalRecordingDraft.self,
                OfflineRecording.self, VoiceConversation.self, VoiceTranscriptFragment.self, VoiceJournalContribution.self])
            let old = try ModelContainer(for: schema, configurations: ModelConfiguration(url: url))
            let entry = BeforeDocumentImports.DailyEntry(date: DateKeys.date(forDayKey: day)!)
            entry.journal = "Existing synthetic journal must survive."
            entry.wakeUp = "07:15"; entry.studyHours = "2"; entry.workHours = "6"; entry.learned = "An existing lesson."
            entry.rating = 2; entry.ratingNumber = 2.5
            entry.updatedAt = stamp; entry.lastCloudSyncAt = stamp
            entry.wakeCapturedAt = stamp; entry.sleepCapturedAt = stamp
            entry.wakeEditedAt = stamp; entry.sleepEditedAt = stamp
            entry.originalTypedSourcesData = sourceBytes; entry.manualEditVersionsData = editBytes
            entry.typedOrganizationData = pendingBytes
            entry.needsCloudSync = false; entry.archiveImportVersion = 3
            old.mainContext.insert(entry); try old.mainContext.save()
        }
        try autoreleasepool {
            let upgraded = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(url: url))
            let entries = try upgraded.mainContext.fetch(FetchDescriptor<DailyEntry>())
            XCTAssertEqual(entries.count, 1); checkOriginal(try XCTUnwrap(entries.first))
            var fields = HistoricalJournalImporter.paths.mapValues { _ in "" }
            fields["journal"] = "A newly imported synthetic day."
            _ = try HistoricalJournalImporter.applyReviewed(
                [.init(date: "2024-01-02", expected: nil, desired: .init(fields: fields))],
                batchID: "synthetic-migration", container: upgraded,
                sourceIDs: ["2024-01-02": ["synthetic-source"]], holdCloud: true)
        }
        try autoreleasepool {
            let reopened = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(url: url))
            let entries = try reopened.mainContext.fetch(FetchDescriptor<DailyEntry>())
            XCTAssertEqual(entries.count, 2)
            checkOriginal(try XCTUnwrap(entries.first { $0.dayKey == day }))
            let imported = try XCTUnwrap(entries.first { $0.dayKey == "2024-01-02" })
            XCTAssertEqual(imported.journal, "A newly imported synthetic day.")
            XCTAssertTrue(imported.documentImportCloudHold)
            XCTAssertEqual(try JSONDecoder().decode([String].self, from: XCTUnwrap(imported.documentImportSourceIDsData)), ["synthetic-source"])
            let active = try SupabaseSnapshots.captureWithDayHolds(ModelContext(reopened), selection: .activeBackup)
            XCTAssertEqual(active.records.filter { $0.table == "journal_entries" }.map(\.day_key), [day])
            XCTAssertEqual(try SupabaseSnapshots.capture(ModelContext(reopened)).filter { $0.table == "journal_entries" }.count, 2)
        }
    }
}
