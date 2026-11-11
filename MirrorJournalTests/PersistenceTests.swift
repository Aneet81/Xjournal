import SwiftData
import XCTest
@testable import MirrorJournal

@MainActor
final class PersistenceTests: XCTestCase {
    func testDailyEntriesPersistAndRemainIsolatedByDate() throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: DailyEntry.self,
            AIFinding.self,
            configurations: configuration
        )
        let context = container.mainContext
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let firstDate = calendar.date(from: DateComponents(year: 2026, month: 9, day: 25))!
        let secondDate = calendar.date(byAdding: .day, value: 1, to: firstDate)!

        let first = DailyEntry(date: firstDate, calendar: calendar)
        first.journal = "First day"
        first.rating = 2
        let second = DailyEntry(date: secondDate, calendar: calendar)
        second.journal = "Second day"
        second.rating = 5
        context.insert(first)
        context.insert(second)
        try context.save()

        let saved = try context.fetch(FetchDescriptor<DailyEntry>(sortBy: [SortDescriptor(\.date)]))
        XCTAssertEqual(saved.count, 2)
        XCTAssertEqual(saved[0].dayKey, "2026-09-25")
        XCTAssertEqual(saved[0].journal, "First day")
        XCTAssertEqual(saved[0].rating, 2)
        XCTAssertEqual(saved[1].dayKey, "2026-09-26")
        XCTAssertEqual(saved[1].journal, "Second day")
        XCTAssertEqual(saved[1].rating, 5)
    }

    func testDefaultStoreLocationDoesNotFollowProductDisplayName() {
        // Inspect configuration only: never open or mutate the app's existing journal store.
        let configuration = ModelConfiguration(schema: VoiceDatabase.schema)
        XCTAssertEqual(configuration.url.standardizedFileURL,
                       URL.applicationSupportDirectory.appending(path: "default.store").standardizedFileURL)
    }

    func testReadinessCountsOnlyUserValues() {
        let entry = DailyEntry(date: .now)
        entry.journal = Array(repeating: "word", count: 49).joined(separator: " ")
        XCTAssertFalse(AnalysisPolicy.isReady(text: entry.userText))

        entry.learned = "final"
        XCTAssertTrue(AnalysisPolicy.isReady(text: entry.userText))
    }
}
