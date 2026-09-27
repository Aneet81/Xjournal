import Foundation

enum AnalysisPolicy {
    static let minimumWordCount = 50

    static func wordCount(in text: String) -> Int {
        text.split { $0.isWhitespace || $0.isNewline }.count
    }

    static func isReady(text: String) -> Bool {
        wordCount(in: text) >= minimumWordCount
    }

    static func hasFindingToday(_ findings: [AIFinding], now: Date = .now, calendar: Calendar = .current) -> Bool {
        let key = DateKeys.dayKey(for: now, calendar: calendar)
        return findings.contains { $0.dayKey == key }
    }
}
