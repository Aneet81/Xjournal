import AppIntents
import Foundation
import os

enum WakeUpDiagnostics {
    static let log = Logger(subsystem: "com.aneet.mirrorjournal", category: "WakeUpControl")
}

@MainActor enum WakeUpBridge {
    static var save: ((Date, Calendar) async throws -> Void)?
}

struct LogWakeUpIntent: SetValueIntent {
    @Parameter(title: "Saved today") var value: Bool
    static var title: LocalizedStringResource = "I’m up"
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }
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

// The widget sees only the civil day of a committed save, never the journal or exact time.
enum WakeUpControlReceipt {
    static let kind = "com.aneet.mirrorjournal.wake-up"
    private static let group = "group.com.aneet.mirrorjournal.wakeup"

    static func dayStamp(for date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.era, .year, .month, .day], from: date)
        return [parts.era, parts.year, parts.month, parts.day]
            .map { $0.map(String.init) ?? "-" }.joined(separator: "/")
    }

    static func isSavedToday(date: Date = .now, calendar: Calendar = .current) -> Bool {
        guard let url, let data = try? Data(contentsOf: url) else { return false }
        return data == Data(dayStamp(for: date, calendar: calendar).utf8)
    }

    static func publish(date: Date, calendar: Calendar) throws {
        guard let url else { throw WakeUpUnavailable() }
        try Data(dayStamp(for: date, calendar: calendar).utf8).write(to: url, options: .atomic)
    }

    private static var url: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("wake-up-receipt")
    }
}
