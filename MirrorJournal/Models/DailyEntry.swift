import Foundation
import SwiftData

@Model
final class DailyEntry {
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
    var ratingNumber: Double? = nil
    var ratingText: String {
        if let number = ratingNumber {
            return number.rounded() == number && abs(number) < Double(Int.max) ? String(Int(number)) : String(number)
        }
        return rating.map { String($0) } ?? ""
    }
    var hasRating: Bool { rating != nil || ratingNumber != nil }
    var updatedAt: Date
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
