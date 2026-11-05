import Foundation

enum DateEditPolicy {
    static func isEditable(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> Bool {
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else { return false }
        return day == today || day == yesterday
    }

    static func isEditable(dayKey: String, now: Date = .now, calendar: Calendar = .current) -> Bool {
        guard DateKeys.isValidDayKey(dayKey),
              let yesterday = calendar.date(byAdding: .day, value: -1, to: now) else { return false }
        return dayKey == DateKeys.dayKey(for: now, calendar: calendar)
            || dayKey == DateKeys.dayKey(for: yesterday, calendar: calendar)
    }

    static func isFuture(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> Bool {
        calendar.startOfDay(for: date) > calendar.startOfDay(for: now)
    }
}
