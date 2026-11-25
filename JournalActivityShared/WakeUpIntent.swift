import AppIntents
import Foundation
import os

enum WakeUpDiagnostics {
    static let log = Logger(subsystem: "com.aneet.mirrorjournal", category: "WakeUpControl")
}

@MainActor enum WakeUpBridge {
    static var edit: ((LogWakeUpIntent, String) async throws -> Void)?
    static var save: ((Date, Calendar) async throws -> Void)?
}

struct LogWakeUpIntent: AppIntent {
    @Parameter(title: "Edit journal day") var editDay: String?
    init() {}
    init(editDay: String?) { self.editDay = editDay }

    static var title: LocalizedStringResource = "I’m up"
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @MainActor func perform() async throws -> some IntentResult {
        if let editDay {
            guard let edit = WakeUpBridge.edit else { throw WakeUpUnavailable() }
            try await edit(self, editDay)
            return .result()
        }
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

    static var quietFocus: Bool {
        get { UserDefaults(suiteName: group)?.bool(forKey: "wakeQuietFocus") ?? false }
        set { UserDefaults(suiteName: group)?.set(newValue, forKey: "wakeQuietFocus") }
    }

    static func dayStamp(for date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.era, .year, .month, .day], from: date)
        return [parts.era, parts.year, parts.month, parts.day]
            .map { $0.map(String.init) ?? "-" }.joined(separator: "/")
    }

    static func isSavedToday(date: Date = .now, calendar: Calendar = .current) -> Bool {
        guard let url, let data = try? Data(contentsOf: url) else { return false }
        guard let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              confirmationVisible(published: modified, now: date) else { return false }
        return data == Data(dayStamp(for: date, calendar: calendar).utf8)
    }

    static let confirmationSeconds: TimeInterval = 10

    static func confirmationVisible(published: Date, now: Date) -> Bool {
        (0..<confirmationSeconds).contains(now.timeIntervalSince(published))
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
