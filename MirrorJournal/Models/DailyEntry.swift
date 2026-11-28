import Foundation
import SwiftData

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
    // Phone-only import phase: imported text must not enter cloud/AI until backend connection is approved.
    var documentImportCloudHold: Bool = false
    var documentImportSourceIDsData: Data? = nil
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

/// Manual saves do not invoke organization. Only a successful local commit consumes a time edit.
@MainActor
enum ManualJournalEdit {
    enum Section: String, CaseIterable, Identifiable {
        case journal = "Journal", learned = "Learned", tomorrow = "Tomorrow"
        case right = "Things I did right", wrong = "Things I did wrong"
        var id: String { rawValue }
        var path: ReferenceWritableKeyPath<DailyEntry, String> {
            switch self {
            case .journal: \.journal
            case .learned: \.learned
            case .tomorrow: \.forTomorrow
            case .right: \.didRight
            case .wrong: \.didWrong
            }
        }
    }
    static let fieldPaths:[String:ReferenceWritableKeyPath<DailyEntry,String>] = ["journal":\.journal,"learned":\.learned,"forTomorrow":\.forTomorrow,"didRight":\.didRight,"didWrong":\.didWrong,"wakeUp":\.wakeUp,"bedtime":\.bedtime,"studyHours":\.studyHours,"workHours":\.workHours]
    static func editVersions(_ entry:DailyEntry) throws -> [String:Int] {
        let result=try entry.manualEditVersionsData.map {try JSONDecoder().decode([String:Int].self,from:$0)} ?? [:]
        guard result.values.allSatisfy({$0>=0 && $0<Int.max}) else {throw TypedJournalOrganization.Failure.invalidState}
        return result
    }
    static func recordEdit(_ field:String,entry:DailyEntry) -> Bool {
        do {
            var versions=try editVersions(entry);versions[field]=(versions[field] ?? 0)+1
            entry.manualEditVersionsData=try JSONEncoder().encode(versions);return true
        } catch {return false}
    }
    static func saveTime(_ value: String, wake: Bool, entry: DailyEntry, save: () -> Bool) -> Bool {
        guard DateEditPolicy.isEditable(dayKey: entry.dayKey),
              (wake ? entry.wakeEditedAt : entry.sleepEditedAt) == nil else { return false }
        let path: ReferenceWritableKeyPath<DailyEntry, String> = wake ? \.wakeUp : \.bedtime
        let old = entry[keyPath: path], updated = entry.updatedAt, pending = entry.needsCloudSync
        if old == value { return save() } // Opening/saving the same value is not a correction.
        let oldVersions=entry.manualEditVersionsData
        guard recordEdit(wake ? "wakeUp":"bedtime",entry:entry) else {return false}
        entry[keyPath: path] = value
        if !old.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if wake { entry.wakeEditedAt = .now } else { entry.sleepEditedAt = .now }
        }
        entry.updatedAt = .now; entry.needsCloudSync = true
        if save() { return true }
        entry[keyPath: path] = old; entry.updatedAt = updated; entry.needsCloudSync = pending
        entry.manualEditVersionsData=oldVersions
        if wake { entry.wakeEditedAt = nil } else { entry.sleepEditedAt = nil }
        return false
    }
    static func append(_ text: String, to section: Section, entry: DailyEntry, save: () -> Bool) -> Bool {
        guard DateEditPolicy.isEditable(dayKey: entry.dayKey),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let old = entry[keyPath: section.path], updated = entry.updatedAt, pending = entry.needsCloudSync
        entry[keyPath: section.path] = old.isEmpty ? text : old + "\n" + text
        entry.updatedAt = .now; entry.needsCloudSync = true
        if save() { return true }
        entry[keyPath: section.path] = old; entry.updatedAt = updated; entry.needsCloudSync = pending
        return false
    }
}

struct TypedJournalSource: Codable, Equatable {
    let id: UUID
    let text: String
    let createdAt: Date

    static func load(_ data: Data?) throws -> [TypedJournalSource] {
        let values = try data.map { try JSONDecoder().decode([TypedJournalSource].self, from: $0) } ?? []
        guard Set(values.map(\.id)).count == values.count,
              values.allSatisfy({ !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.createdAt.timeIntervalSinceReferenceDate.isFinite }) else {
            throw TypedJournalOrganization.Failure.invalidState
        }
        return values
    }
}
