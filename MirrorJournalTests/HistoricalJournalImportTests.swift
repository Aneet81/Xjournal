import Foundation
import SwiftData
import XCTest

@testable import MirrorJournal

@MainActor
final class HistoricalJournalImportTests: XCTestCase {
    private func fixture() throws -> ModelContainer {
        try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    private func snapshot(_ journal: String, rating: Int? = nil) -> HistoricalJournalBatch.Snapshot {
        var fields = HistoricalJournalImporter.paths.mapValues { _ in "" }
        fields["journal"] = journal
        return .init(fields: fields, rating: rating)
    }

    private func data(_ rows: [HistoricalJournalBatch.Row]) throws -> Data {
        try JSONEncoder().encode(HistoricalJournalBatch(version: 1, batchID: "synthetic-import", year: 2026, entries: rows))
    }

    private func entries(_ container: ModelContainer) throws -> [DailyEntry] {
        try ModelContext(container).fetch(FetchDescriptor<DailyEntry>(sortBy: [SortDescriptor(\.dayKey)]))
    }

    func testExplicitHistoricalImportPreservesFieldsRatingsAndReplaysWithoutDuplicates() throws {
        let db = try fixture()
        let fields = snapshot("Exact first line\nSecond line 👟", rating: 4)
        let input = try data([.init(date: "2026-01-02", expected: nil, desired: fields), .init(date: "2026-01-01", expected: nil, desired: snapshot("Another day", rating: 0))])
        let report = try HistoricalJournalImporter.apply(input, container: db)
        XCTAssertEqual(report.inserted, 2)
        XCTAssertEqual(report.dates, ["2026-01-01", "2026-01-02"])
        let saved = try entries(db)
        XCTAssertEqual(saved[1].journal, fields.fields["journal"])
        XCTAssertEqual(saved[1].rating, 4)
        XCTAssertEqual(saved[0].rating, 0)
        XCTAssertTrue(saved.allSatisfy(\.needsCloudSync))
        let replay = try HistoricalJournalImporter.apply(input, container: db)
        XCTAssertEqual(replay.unchanged, 2)
        XCTAssertEqual(replay.inserted, 0)
        XCTAssertEqual(try entries(db).count, 2)
    }

    func testStaleBaselineRejectsEntireBatchBeforeAnyChanges() throws {
        let db = try fixture()
        let existing = DailyEntry(date: Calendar.current.date(byAdding: .day, value: -3, to: .now)!)
        existing.journal = "Owner changed this"
        db.mainContext.insert(existing)
        try db.mainContext.save()
        let input = try data([
            .init(date: "2026-01-01", expected: nil, desired: snapshot("Must not be partially inserted")),
            .init(date: existing.dayKey, expected: snapshot("Older baseline"), desired: snapshot("Reviewed merge")),
        ])
        XCTAssertThrowsError(try HistoricalJournalImporter.apply(input, container: db))
        let saved = try entries(db)
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first?.journal, "Owner changed this")
    }

    func testReviewedMergeUpdatesOnlyTheChosenDayAndPreserves2025Archive() throws {
        let db = try fixture()
        let old = DailyEntry(date: Calendar.current.date(from: DateComponents(year: 2025, month: 12, day: 31))!)
        old.journal = "Untouched archive"
        old.archiveImportVersion = 2
        let day = DailyEntry(date: Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 1))!)
        day.journal = "Phone entry"
        day.wakeUp = "8 AM"
        day.rating = 3
        db.mainContext.insert(old)
        db.mainContext.insert(day)
        try db.mainContext.save()
        let baseline = HistoricalJournalBatch.Snapshot(day)
        var desired = baseline
        desired.fields["journal"] = "Phone entry\n\nDocument entry"
        let input = try data([.init(date: day.dayKey, expected: baseline, desired: desired)])
        XCTAssertEqual(try HistoricalJournalImporter.apply(input, container: db).updated, 1)
        let saved = try entries(db)
        XCTAssertEqual(saved[0].journal, "Untouched archive")
        XCTAssertEqual(saved[0].archiveImportVersion, 2)
        XCTAssertEqual(saved[1].wakeUp, "8 AM")
        XCTAssertEqual(saved[1].rating, 3)
        XCTAssertEqual(saved[1].journal, desired.fields["journal"])
    }

    func testDuplicateInvalidYearAndFutureDatesAreRejectedWithoutMutation() throws {
        for rows in [
            [HistoricalJournalBatch.Row(date: "2026-02-30", expected: nil, desired: snapshot("Invalid"))],
            [.init(date: "2025-01-01", expected: nil, desired: snapshot("Wrong year"))],
            [.init(date: "2026-12-31", expected: nil, desired: snapshot("Future"))],
            [.init(date: "2026-01-01", expected: nil, desired: snapshot("One")), .init(date: "2026-01-01", expected: nil, desired: snapshot("Two"))],
        ] {
            let db = try fixture()
            XCTAssertThrowsError(try HistoricalJournalImporter.apply(try data(rows), container: db))
            XCTAssertTrue(try entries(db).isEmpty)
        }
    }

    func testMissingFieldsAndUnsupportedRatingsCannotClearData() throws {
        for desired in [HistoricalJournalBatch.Snapshot(fields: ["journal": "Incomplete"]), snapshot("Bad rating", rating: 6)] {
            let db = try fixture()
            XCTAssertThrowsError(try HistoricalJournalImporter.apply(try data([.init(date: "2026-01-01", expected: nil, desired: desired)]), container: db))
            XCTAssertTrue(try entries(db).isEmpty)
        }
    }
}
