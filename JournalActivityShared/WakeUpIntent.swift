import AppIntents
import Foundation
import os

enum WakeUpDiagnostics {
    static let log = Logger(subsystem: "com.aneet.mirrorjournal", category: "WakeUpControl")
}

@MainActor enum WakeUpBridge {
    static var save: ((Date, Calendar) async throws -> Void)?
}

struct LogWakeUpIntent: AppIntent {
    static var title: LocalizedStringResource = "I’m up"
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @MainActor func perform() async throws -> some IntentResult {
        let firedAt = Date()
        let calendar = Calendar.current
        WakeUpDiagnostics.log.notice("Wake-up intent started")
        guard let save = WakeUpBridge.save else {
            WakeUpDiagnostics.log.error("Wake-up storage binding unavailable")
            throw WakeUpUnavailable()
        }
        try await save(firedAt, calendar)
        return .result()
    }
}

struct WakeUpUnavailable: LocalizedError {
    var errorDescription: String? { "Wake-up time could not be saved. Open Xjournal when unlocked to check storage." }
}

// The widget sees the civil day and whether the most recent press was a repeat.
enum WakeUpControlReceipt {
    static let kind = "com.aneet.mirrorjournal.wake-up"
    private static let group = "group.com.aneet.mirrorjournal.wakeup"

    static var quietFocus: Bool {
        get { UserDefaults(suiteName: group)?.bool(forKey: "wakeQuietFocus") ?? false }
        set { UserDefaults(suiteName: group)?.set(newValue, forKey: "wakeQuietFocus") }
    }

    static func dayStamp(for date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.era, .year, .month, .day], from: date)
        return [parts.era, parts.year, parts.month, parts.day]
            .map { $0.map(String.init) ?? "-" }.joined(separator: "/")
    }

    enum State: Equatable { case ready, saved, alreadySaved }

    static func currentState(date: Date = .now, calendar: Calendar = .current) -> State {
        guard let url, let data = try? Data(contentsOf: url) else { return .ready }
        return state(for: data, date: date, calendar: calendar)
    }

    static func state(for data: Data, date: Date, calendar: Calendar) -> State {
        let day = dayStamp(for: date, calendar: calendar)
        if data == Data(day.utf8) { return .saved }
        if data == Data((day + ":repeat").utf8) { return .alreadySaved }
        return .ready
    }

    static func publish(date: Date, calendar: Calendar, alreadySaved: Bool) throws {
        guard let url else { throw WakeUpUnavailable() }
        let day = dayStamp(for: date, calendar: calendar)
        try Data((day + (alreadySaved ? ":repeat" : "")).utf8).write(to: url, options: .atomic)
    }

    private static var url: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("wake-up-receipt")
    }
}
