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
