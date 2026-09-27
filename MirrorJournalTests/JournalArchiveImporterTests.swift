import SwiftData
import XCTest
@testable import MirrorJournal

@MainActor
final class JournalArchiveImporterTests: XCTestCase {
    func testImportIsDuplicateSafeAndPreservesEmptyFields() throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: DailyEntry.self, configurations: configuration)
        let context = ModelContext(container)
        let data = Data(sampleArchive.utf8)

        XCTAssertEqual(try JournalArchiveImporter.importArchive(data, into: context), 2)
        XCTAssertEqual(try JournalArchiveImporter.importArchive(data, into: context), 0)

        let entries = try context.fetch(FetchDescriptor<DailyEntry>())
            .sorted { $0.dayKey < $1.dayKey }
        XCTAssertEqual(entries.map(\.dayKey), ["2025-08-26", "2025-08-27"])
        XCTAssertEqual(entries[0].journal, "First archived day")
        XCTAssertEqual(entries[1].journal, "")
        XCTAssertFalse(entries[0].needsCloudSync)
        XCTAssertNil(entries[0].rating)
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
