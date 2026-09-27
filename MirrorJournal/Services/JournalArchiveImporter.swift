import Foundation
import SwiftData

struct JournalArchive: Decodable {
    let version: Int
    let entries: [ArchivedJournalEntry]
}

struct ArchivedJournalEntry: Decodable {
    let date: String
    let wakeUp: String
    let studyHours: String
    let workHours: String
    let didRight: String
    let learned: String
    let forTomorrow: String
    let journal: String
    let didWrong: String
    let bedtime: String
}

@MainActor
enum JournalArchiveImporter {
    static func importBundledArchive(into modelContext: ModelContext) throws -> Int {
        let resourceURL = Bundle.main.url(
            forResource: "JournalEntries2025",
            withExtension: "json",
            subdirectory: "Resources"
        ) ?? Bundle.main.url(forResource: "JournalEntries2025", withExtension: "json")

        guard let resourceURL else { throw JournalArchiveImportError.missingResource }
        return try importArchive(Data(contentsOf: resourceURL), into: modelContext)
    }

    static func decodeArchive(_ data: Data) throws -> JournalArchive {
        let archive = try JSONDecoder().decode(JournalArchive.self, from: data)
        guard archive.version == 1 else { throw JournalArchiveImportError.unsupportedVersion }
        return archive
    }

    static func importArchive(_ data: Data, into modelContext: ModelContext) throws -> Int {
        let archive = try decodeArchive(data)
        let existingEntries = try modelContext.fetch(FetchDescriptor<DailyEntry>())
        var existingKeys = Set(existingEntries.map(\.dayKey))
        var importedCount = 0

        for archived in archive.entries {
            guard let date = archiveDateFormatter.date(from: archived.date) else {
                throw JournalArchiveImportError.invalidDate(archived.date)
            }

            let entry = DailyEntry(date: date, calendar: archiveCalendar)
            guard existingKeys.insert(entry.dayKey).inserted else { continue }

            entry.wakeUp = archived.wakeUp
            entry.studyHours = archived.studyHours
            entry.workHours = archived.workHours
            entry.didRight = archived.didRight
            entry.learned = archived.learned
            entry.forTomorrow = archived.forTomorrow
            entry.journal = archived.journal
            entry.didWrong = archived.didWrong
            entry.bedtime = archived.bedtime
            entry.updatedAt = date
            entry.needsCloudSync = false
            modelContext.insert(entry)
            importedCount += 1
        }

        if importedCount > 0 {
            try modelContext.save()
        }
        return importedCount
    }

    private static var archiveCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private static let archiveDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = archiveCalendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = archiveCalendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

enum JournalArchiveImportError: LocalizedError {
    case missingResource
    case unsupportedVersion
    case invalidDate(String)

    var errorDescription: String? {
        switch self {
        case .missingResource: "The bundled 2025 journal archive is missing."
        case .unsupportedVersion: "The bundled journal archive uses an unsupported format."
        case .invalidDate(let value): "The journal archive contains an invalid date: \(value)."
        }
    }
}
