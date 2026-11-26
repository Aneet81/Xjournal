import SwiftData
import CryptoKit
import XCTest
@testable import MirrorJournal

@MainActor
final class JournalArchiveImporterTests: XCTestCase {
    func testAbsentOptionalArchiveDoesNotBlockExistingJournalOrHideCorruptArchive() throws {
        let db=try ModelContainer(for:DailyEntry.self,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        let e=DailyEntry(date:.now);e.journal="Existing synthetic journal.";db.mainContext.insert(e);try db.mainContext.save()
        XCTAssertNil(try JournalArchiveImporter.importAvailableBundledArchive(into:db.mainContext,resourceURL:nil))
        XCTAssertEqual(e.journal,"Existing synthetic journal.")
        let url=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString+".json")
        defer {try? FileManager.default.removeItem(at:url)}
        try Data("invalid synthetic archive".utf8).write(to:url)
        XCTAssertNil(try JournalArchiveImporter.importAvailableBundledArchive(into:db.mainContext,resourceURL:url))
        XCTAssertThrowsError(try JournalArchiveImporter.importAvailableBundledArchive(into:db.mainContext,allowPrivateBootstrap:true,resourceURL:url))
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()),1)
    }
    func testPrivateBootstrapRequiresExplicitMatchingAccount() {
        let owner = UUID(), other = UUID()
        let environment = ["JOURNAL_IMPORT_PRIVATE_ARCHIVE_OWNER": owner.uuidString]
        XCTAssertFalse(JournalArchiveImporter.privateBootstrapAllowed(environment: [:], ownerScope: "account:" + owner.uuidString))
        XCTAssertFalse(JournalArchiveImporter.privateBootstrapAllowed(environment: environment, ownerScope: nil))
        XCTAssertFalse(JournalArchiveImporter.privateBootstrapAllowed(environment: environment, ownerScope: "device"))
        XCTAssertFalse(JournalArchiveImporter.privateBootstrapAllowed(environment: environment, ownerScope: "account:" + other.uuidString))
        XCTAssertFalse(JournalArchiveImporter.privateBootstrapAllowed(environment: ["JOURNAL_IMPORT_PRIVATE_ARCHIVE_OWNER": "invalid"], ownerScope: "account:invalid"))
        #if DEBUG
        XCTAssertTrue(JournalArchiveImporter.privateBootstrapAllowed(environment: environment, ownerScope: "account:" + owner.uuidString.lowercased()))
        #else
        XCTAssertFalse(JournalArchiveImporter.privateBootstrapAllowed(environment: environment, ownerScope: "account:" + owner.uuidString))
        #endif
    }

    func testExplicitPrivateBootstrapImportsSyntheticArchiveOnce() throws {
        let db = try ModelContainer(for: DailyEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(sampleArchive.utf8).write(to: url)
        let owner = UUID()
        let environment = ["JOURNAL_IMPORT_PRIVATE_ARCHIVE_OWNER": owner.uuidString]
        for scope in [String?.none, "device", "account:" + UUID().uuidString] {
            let allowed = JournalArchiveImporter.privateBootstrapAllowed(environment: environment, ownerScope: scope)
            XCTAssertNil(try JournalArchiveImporter.importAvailableBundledArchive(into: db.mainContext, allowPrivateBootstrap: allowed, resourceURL: url))
            XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 0)
        }
        let allowed = JournalArchiveImporter.privateBootstrapAllowed(environment: environment, ownerScope: "account:" + owner.uuidString)
        let first = try JournalArchiveImporter.importAvailableBundledArchive(into: db.mainContext, allowPrivateBootstrap: allowed, resourceURL: url)
        #if DEBUG
        XCTAssertEqual(first?.insertedCount, 2)
        let retry = try JournalArchiveImporter.importAvailableBundledArchive(into: db.mainContext, allowPrivateBootstrap: allowed, resourceURL: url)
        XCTAssertEqual(retry?.insertedCount, 0)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 2)
        #else
        XCTAssertNil(first)
        #endif
    }

    func testSyntheticArchivePreservesDateRangeCountsAndExactFields() throws {
        let archive = try JournalArchiveImporter.decodeArchive(Data(sampleArchive.utf8))
        XCTAssertEqual(archive.version, 1)
        XCTAssertEqual(archive.entries.map(\.date), ["2025-08-26", "2025-08-27"])
        XCTAssertEqual(archive.entries.filter { !$0.journal.isEmpty }.count, 1)
        let first = try XCTUnwrap(archive.entries.first)
        XCTAssertEqual([first.wakeUp, first.studyHours, first.workHours, first.didRight, first.learned,
                        first.forTomorrow, first.journal, first.didWrong, first.bedtime],
                       ["6:30", "", "", "Woke up on time", "", "", "First archived day", "", ""])
        let container = try ModelContainer(for: DailyEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let report = try JournalArchiveImporter.importArchive(Data(sampleArchive.utf8), into: context)
        XCTAssertEqual(report.archiveCount, 2); XCTAssertEqual(report.insertedCount, 2)
        let entries = try context.fetch(FetchDescriptor<DailyEntry>()).sorted { $0.dayKey < $1.dayKey }
        XCTAssertEqual(entries.map(\.journal), ["First archived day", ""])
        XCTAssertEqual(entries.map(\.dayKey), ["2025-08-26", "2025-08-27"])
    }

    func testDisabledPrivateBootstrapPreservesLocalJournal() throws {
        let container = try ModelContainer(for: DailyEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let entry = DailyEntry(date: .now); entry.journal = "Synthetic existing journal."; context.insert(entry); try context.save()
        XCTAssertNil(try JournalArchiveImporter.importBundledArchive(into: context, allowBundledImport: false))
        XCTAssertEqual(try context.fetch(FetchDescriptor<DailyEntry>()).count, 1)
        XCTAssertEqual(entry.journal, "Synthetic existing journal.")
        XCTAssertFalse(context.hasChanges)
    }
    func testOwnerPrivateArchiveMetadataOptIn() throws {
        guard ProcessInfo.processInfo.environment["JOURNAL_VERIFY_PRIVATE_ARCHIVE"] == "1" else {
            throw XCTSkip("Owner-only private archive metadata gate; normal tests use synthetic fixtures.")
        }
        let resourceURL = try XCTUnwrap(
            Bundle.main.url(
                forResource: "JournalEntries2025",
                withExtension: "json",
                subdirectory: "Resources"
            ) ?? Bundle.main.url(forResource: "JournalEntries2025", withExtension: "json")
        )
        let archive = try JournalArchiveImporter.decodeArchive(Data(contentsOf: resourceURL))

        XCTAssertEqual(archive.entries.count, 128)
        XCTAssertEqual(archive.entries.first?.date, "2025-08-26")
        XCTAssertEqual(archive.entries.last?.date, "2025-12-31")
        XCTAssertEqual(archive.entries.filter { !$0.journal.isEmpty }.count, 116)
        XCTAssertEqual(
            archive.entries.filter {
                [
                    $0.wakeUp, $0.studyHours, $0.workHours, $0.didRight, $0.learned,
                    $0.forTomorrow, $0.journal, $0.didWrong, $0.bedtime
                ].contains { !$0.isEmpty }
            }.count,
            119
        )
    }

    func testImportIsDuplicateSafeAndPreservesEmptyFields() throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: DailyEntry.self, configurations: configuration)
        let context = ModelContext(container)
        let data = Data(sampleArchive.utf8)

        XCTAssertEqual(
            try JournalArchiveImporter.importArchive(data, into: context),
            JournalArchiveImportReport(archiveCount: 2, insertedCount: 2, mergedCount: 0)
        )
        XCTAssertEqual(
            try JournalArchiveImporter.importArchive(data, into: context),
            JournalArchiveImportReport(archiveCount: 2, insertedCount: 0, mergedCount: 0)
        )

        let entries = try context.fetch(FetchDescriptor<DailyEntry>())
            .sorted { $0.dayKey < $1.dayKey }
        XCTAssertEqual(entries.map(\.dayKey), ["2025-08-26", "2025-08-27"])
        XCTAssertEqual(entries[0].journal, "First archived day")
        XCTAssertEqual(entries[1].journal, "")
        XCTAssertFalse(entries[0].needsCloudSync)
        XCTAssertNil(entries[0].rating)
    }

    func testImportFillsMissingHistoricalFieldsWithoutOverwritingExistingText() throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: DailyEntry.self, configurations: configuration)
        let context = ModelContext(container)
        let existing = DailyEntry(date: archiveDate("2025-08-26"))
        existing.journal = "Keep my edited journal"
        context.insert(existing)
        try context.save()

        let report = try JournalArchiveImporter.importArchive(Data(sampleArchive.utf8), into: context)

        XCTAssertEqual(
            report,
            JournalArchiveImportReport(archiveCount: 2, insertedCount: 1, mergedCount: 1)
        )
        let entries = try context.fetch(FetchDescriptor<DailyEntry>())
        let restored = try XCTUnwrap(entries.first { $0.dayKey == "2025-08-26" })
        XCTAssertEqual(restored.journal, "Keep my edited journal")
        XCTAssertEqual(restored.wakeUp, "6:30")
        XCTAssertEqual(restored.didRight, "Woke up on time")
    }

    private func archiveDate(_ value: String) -> Date {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "America/New_York")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: value)!
    }

    func testClearedImportedTextStaysClearedOnNextLaunch() throws {
        let container = try ModelContainer(for: DailyEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let data = Data(sampleArchive.utf8)
        _ = try JournalArchiveImporter.importArchive(data, into: context)
        let entry = try XCTUnwrap(context.fetch(FetchDescriptor<DailyEntry>()).first { $0.dayKey == "2025-08-26" })
        entry.journal = ""
        entry.wakeUp = ""
        try context.save()
        _ = try JournalArchiveImporter.importArchive(data, into: context)
        XCTAssertEqual(entry.journal, "")
        XCTAssertEqual(entry.wakeUp, "")
    }

    func testInvalidLaterRowDoesNotPartiallyImportEarlierRows() throws {
        let container = try ModelContainer(for: DailyEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let invalid = sampleArchive.replacingOccurrences(of: "2025-08-27", with: "2025-02-31")
        XCTAssertThrowsError(try JournalArchiveImporter.importArchive(Data(invalid.utf8), into: context))
        XCTAssertTrue(try context.fetch(FetchDescriptor<DailyEntry>()).isEmpty)
        XCTAssertFalse(context.hasChanges)
    }

    func testArchiveCorrectionOnlyReplacesExactOldImport() throws {
        let container = try ModelContainer(for: DailyEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        _ = try JournalArchiveImporter.importArchive(Data(sampleArchive.utf8), into: context)
        let entries = try context.fetch(FetchDescriptor<DailyEntry>()).sorted { $0.dayKey < $1.dayKey }
        let old = "First archived day"
        let hash = SHA256.hash(data: Data(old.utf8)).map { String(format: "%02x", $0) }.joined()
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(sampleArchive.utf8)) as? [String: Any])
        var rows = try XCTUnwrap(json["entries"] as? [[String: Any]])
        rows[0]["journal"] = "First archived day with restored hyperlink words"
        rows[0]["replacesJournalSHA256"] = hash
        rows[1]["journal"] = "Never restore intentionally cleared content"
        json["entries"] = rows
        json["version"] = 2
        let corrected = try JSONSerialization.data(withJSONObject: json)
        _ = try JournalArchiveImporter.importArchive(corrected, into: context)
        XCTAssertEqual(entries[0].journal, "First archived day with restored hyperlink words")
        XCTAssertEqual(entries[1].journal, "")
        entries[0].archiveImportVersion = 1
        entries[0].journal = "My manual correction"
        _ = try JournalArchiveImporter.importArchive(corrected, into: context)
        XCTAssertEqual(entries[0].journal, "My manual correction")
    }

    private let sampleArchive = #"""
    {
      "version": 1,
      "entries": [
        {
          "date": "2025-08-26",
          "wakeUp": "6:30",
          "studyHours": "",
          "workHours": "",
          "didRight": "Woke up on time",
          "learned": "",
          "forTomorrow": "",
          "journal": "First archived day",
          "didWrong": "",
          "bedtime": ""
        },
        {
          "date": "2025-08-27",
          "wakeUp": "",
          "studyHours": "",
          "workHours": "",
          "didRight": "",
          "learned": "",
          "forTomorrow": "",
          "journal": "",
          "didWrong": "",
          "bedtime": ""
        }
      ]
    }
    """#
}
