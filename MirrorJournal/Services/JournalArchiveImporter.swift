import Foundation
import CryptoKit
import SwiftData

struct JournalArchive: Decodable {
    let version: Int
    let entries: [ArchivedJournalEntry]
}

struct JournalArchiveImportReport: Equatable {
    let archiveCount: Int
    let insertedCount: Int
    let mergedCount: Int

    var existingCount: Int { archiveCount - insertedCount }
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
    let replacesJournalSHA256: String?
}

@MainActor
enum JournalArchiveImporter {
    static func importAvailableBundledArchive(into modelContext: ModelContext, allowPrivateBootstrap: Bool = false, resourceURL: URL? = Bundle.main.url(forResource:"JournalEntries2025",withExtension:"json",subdirectory:"Resources") ?? Bundle.main.url(forResource:"JournalEntries2025",withExtension:"json")) throws -> JournalArchiveImportReport? {
        #if !DEBUG
        return nil
        #else
        // Personal migration is explicit and account-bound at startup, never a new-user seed.
        guard allowPrivateBootstrap, let resourceURL else {return nil}
        let importContext=ModelContext(modelContext.container);importContext.autosaveEnabled=false
        return try importArchive(Data(contentsOf:resourceURL),into:importContext)
        #endif
    }
    nonisolated static func privateBootstrapAllowed(environment: [String: String], ownerScope: String?) -> Bool {
        #if DEBUG
        guard let raw = environment["JOURNAL_IMPORT_PRIVATE_ARCHIVE_OWNER"],
              let owner = UUID(uuidString: raw), let ownerScope else { return false }
        return ownerScope.lowercased() == "account:" + owner.uuidString.lowercased()
        #else
        return false
        #endif
    }
    nonisolated static var bundledImportEnabled: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }
    static func importBundledArchive(into modelContext: ModelContext, allowBundledImport: Bool = false) throws -> JournalArchiveImportReport? {
        guard bundledImportEnabled, allowBundledImport else { return nil }

        let resourceURL = Bundle.main.url(
            forResource: "JournalEntries2025",
            withExtension: "json",
            subdirectory: "Resources"
        ) ?? Bundle.main.url(forResource: "JournalEntries2025", withExtension: "json")

        guard let resourceURL else { throw JournalArchiveImportError.missingResource }
        // Keep a failed import isolated from unsaved journal edits.
        let importContext = ModelContext(modelContext.container)
        importContext.autosaveEnabled = false
        return try importArchive(Data(contentsOf: resourceURL), into: importContext)
    }

    static func decodeArchive(_ data: Data) throws -> JournalArchive {
        let archive = try JSONDecoder().decode(JournalArchive.self, from: data)
        guard (1...2).contains(archive.version) else { throw JournalArchiveImportError.unsupportedVersion }
        return archive
    }

    static func importArchive(_ data: Data, into modelContext: ModelContext) throws -> JournalArchiveImportReport {
        let archive = try decodeArchive(data)
        // Validate the entire input before mutating any records.
        var validatedKeys = Set<String>()
        for archived in archive.entries {
            guard let date = archiveDateFormatter.date(from: archived.date),
                  archiveDateFormatter.string(from: date) == archived.date else {
                throw JournalArchiveImportError.invalidDate(archived.date)
            }
            guard validatedKeys.insert(archived.date).inserted else {
                throw JournalArchiveImportError.duplicateDate(archived.date)
            }
        }
        let existingEntries = try modelContext.fetch(FetchDescriptor<DailyEntry>())
        var entriesByKey = Dictionary(uniqueKeysWithValues: existingEntries.map { ($0.dayKey, $0) })
        var archiveKeys = Set<String>()
        var importedCount = 0
        var mergedCount = 0

        for archived in archive.entries {
            guard let date = archiveDateFormatter.date(from: archived.date) else {
                throw JournalArchiveImportError.invalidDate(archived.date)
            }

            let entry = DailyEntry(date: date, calendar: archiveCalendar)
            guard archiveKeys.insert(entry.dayKey).inserted else {
                throw JournalArchiveImportError.duplicateDate(entry.dayKey)
            }

            if let existing = entriesByKey[entry.dayKey] {
                guard existing.archiveImportVersion < archive.version else { continue }
                var changed = false
                if let previousHash = archived.replacesJournalSHA256,
                   SHA256.hash(data: Data(existing.journal.utf8)).map({ String(format: "%02x", $0) }).joined() == previousHash {
                    existing.journal = archived.journal
                    changed = true
                }
                if existing.archiveImportVersion == 0 {
                    changed = mergeEmptyFields(from: archived, into: existing) || changed
                }
                if changed {
                    mergedCount += 1
                }
                existing.archiveImportVersion = archive.version
                continue
            }

            _ = mergeEmptyFields(from: archived, into: entry)
            entry.updatedAt = date
            entry.needsCloudSync = false
            entry.archiveImportVersion = archive.version
            modelContext.insert(entry)
            entriesByKey[entry.dayKey] = entry
            importedCount += 1
        }

        if modelContext.hasChanges {
            try modelContext.save()
        }
        return JournalArchiveImportReport(
            archiveCount: archive.entries.count,
            insertedCount: importedCount,
            mergedCount: mergedCount
        )
    }

    private static func mergeEmptyFields(
        from archived: ArchivedJournalEntry,
        into entry: DailyEntry
    ) -> Bool {
        var changed = false

        func merge(_ keyPath: ReferenceWritableKeyPath<DailyEntry, String>, _ source: String) {
            guard entry[keyPath: keyPath].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            entry[keyPath: keyPath] = source
            changed = true
        }

        merge(\.wakeUp, archived.wakeUp)
        merge(\.studyHours, archived.studyHours)
        merge(\.workHours, archived.workHours)
        merge(\.didRight, archived.didRight)
        merge(\.learned, archived.learned)
        merge(\.forTomorrow, archived.forTomorrow)
        merge(\.journal, archived.journal)
        merge(\.didWrong, archived.didWrong)
        merge(\.bedtime, archived.bedtime)
        return changed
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
    case duplicateDate(String)

    var errorDescription: String? {
        switch self {
        case .missingResource: "The bundled 2025 journal archive is missing."
        case .unsupportedVersion: "The bundled journal archive uses an unsupported format."
        case .invalidDate(let value): "The journal archive contains an invalid date: \(value)."
        case .duplicateDate(let value): "The journal archive contains a duplicate date: \(value)."
        }
    }
}
