import Foundation
import SwiftData

/// Reviewed owner import, separate from the ordinary today/yesterday editing path.
/// No guessing or semantic merging happens on the phone: every row has an expected baseline.
struct HistoricalJournalBatch: Codable {
    let version: Int
    let batchID: String
    let year: Int
    let entries: [Row]

    struct Row: Codable {
        let date: String
        let expected: Snapshot?
        let desired: Snapshot
    }

    struct Snapshot: Codable, Equatable {
        var fields: [String: String]
        var rating: Int?

        @MainActor init(_ entry: DailyEntry) {
            fields = HistoricalJournalImporter.paths.mapValues { entry[keyPath: $0] }
            rating = entry.rating
        }

        init(fields: [String: String], rating: Int? = nil) {
            self.fields = fields
            self.rating = rating
        }
    }
}

struct HistoricalJournalImportReport: Codable, Equatable {
    let batchID: String
    let inserted: Int
    let updated: Int
    let unchanged: Int
    let dates: [String]
}

@MainActor
enum HistoricalJournalImporter {
    static let paths: [String: ReferenceWritableKeyPath<DailyEntry, String>] = [
        "wakeUp": \.wakeUp, "studyHours": \.studyHours, "workHours": \.workHours,
        "didRight": \.didRight, "learned": \.learned, "forTomorrow": \.forTomorrow,
        "journal": \.journal, "didWrong": \.didWrong, "bedtime": \.bedtime,
    ]

    static func apply(_ data: Data, container: ModelContainer, now: Date = .now) throws -> HistoricalJournalImportReport {
        let batch = try JSONDecoder().decode(HistoricalJournalBatch.self, from: data)
        guard batch.version == 1, !batch.batchID.isEmpty, batch.batchID.count <= 128,
            (2000...Calendar.current.component(.year, from: now)).contains(batch.year) else {
            throw failure("Unsupported journal import.")
        }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let existing = try context.fetch(FetchDescriptor<DailyEntry>())
        let groups = Dictionary(grouping: existing, by: \.dayKey)
        guard groups.values.allSatisfy({ $0.count == 1 }) else { throw failure("Duplicate stored dates; import stopped.") }
        let byDay = groups.compactMapValues(\.first)
        var seen = Set<String>()
        var dates: [String: Date] = [:]
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false

        // Validate every row/baseline before any mutation, including on a replay after a crash.
        for row in batch.entries {
            guard row.date.hasPrefix("\(batch.year)-"), let date = formatter.date(from: row.date),
                formatter.string(from: date) == row.date, !DateEditPolicy.isFuture(date, now: now),
                seen.insert(row.date).inserted else { throw failure("Invalid or duplicate import date: \(row.date).") }
            dates[row.date] = date
            try validate(row.desired)
            if let expected = row.expected { try validate(expected) }
            let actual = byDay[row.date].map { HistoricalJournalBatch.Snapshot($0) }
            guard actual == row.desired || actual == row.expected else {
                throw failure("The entry for \(row.date) changed. Nothing was imported; review it again.")
            }
        }
        var inserted = 0
        var updated = 0
        var unchanged = 0
        do {
            for row in batch.entries {
                if let entry = byDay[row.date], HistoricalJournalBatch.Snapshot(entry) == row.desired {
                    unchanged += 1
                    continue
                }
                let entry: DailyEntry
                if let old = byDay[row.date] { entry = old; updated += 1 }
                else {
                    entry = DailyEntry(date: dates[row.date]!)
                    context.insert(entry)
                    inserted += 1
                }
                for (name, path) in paths { entry[keyPath: path] = row.desired.fields[name]! }
                entry.rating = row.desired.rating
                entry.updatedAt = now
                entry.needsCloudSync = true
            }
            if context.hasChanges { try context.save() }
        } catch {
            context.rollback()
            throw error
        }
        return .init(batchID: batch.batchID, inserted: inserted, updated: updated, unchanged: unchanged, dates: batch.entries.map(\.date).sorted())
    }

    private static func validate(_ value: HistoricalJournalBatch.Snapshot) throws {
        guard Set(value.fields.keys) == Set(paths.keys),
            value.fields.values.allSatisfy({ $0.count <= 50_000 }),
            value.rating.map({ (0...5).contains($0) }) ?? true else {
            throw failure("Incomplete fields or invalid rating; import stopped.")
        }
    }

    private static func failure(_ text: String) -> JournalRecordingError { .message(text) }

    #if DEBUG
    static func importTransferIfPresent(container: ModelContainer) throws {
        let directory = URL.cachesDirectory
        let source = directory.appending(path: "JournalDocumentImport.json")
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        let report = try apply(Data(contentsOf: source), container: container)
        try JSONEncoder().encode(report).write(to: directory.appending(path: "JournalDocumentImportReport.json"), options: .atomic)
        // Delete only after the database and receipt are durable. A replay is idempotent.
        try FileManager.default.removeItem(at: source)
    }
    #endif
}
