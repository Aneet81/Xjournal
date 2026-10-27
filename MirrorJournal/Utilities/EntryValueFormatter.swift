import Foundation

enum EntryValueFormatter {
    static func isValidHourInput(_ value: String) -> Bool {
        guard !value.isEmpty else { return true }
        guard value.allSatisfy({ "0123456789.".contains($0) }), value.filter({ $0 == "." }).count <= 1 else { return false }
        if value == "." { return true }
        guard let number = Double(value) else { return false }
        return (0...24).contains(number)
    }
    static let hourValues: [String] = (0...48).map { step in
        let value = Double(step) / 2
        return value.rounded() == value ? String(Int(value)) : String(format: "%.1f", value)
    }

    static func hoursLabel(for value: String) -> String {
        value == "1" ? "1 hour" : "\(value) hours"
    }

    static func timeString(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "h:mm a"
        return formatter.string(from: date)
    }

    static func time(from storedValue: String, relativeTo date: Date, calendar: Calendar = .current) -> Date {
        let trimmed = storedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let formats = ["h:mm a", "h a", "H:mm", "H"]

        for format in formats {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = calendar.timeZone
            formatter.dateFormat = format
            if let parsed = formatter.date(from: trimmed) {
                let components = calendar.dateComponents([.hour, .minute], from: parsed)
                if let result = calendar.date(
                    bySettingHour: components.hour ?? 9,
                    minute: components.minute ?? 0,
                    second: 0,
                    of: date
                ) {
                    return result
                }
            }
        }

        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: date) ?? date
    }
}
