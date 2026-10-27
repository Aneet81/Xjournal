import ActivityKit
import AppIntents
import Foundation

struct JournalVoiceAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var phase: String
    }
    var sessionID: String
    var startedAt: Date
}

/// LiveActivityIntent runs in the app process; the widget shares only this narrow action.
@MainActor
enum JournalVoiceActivityBridge {
    static var end: ((String) async -> Void)?
}

struct EndJournalConversationIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "End journal conversation"
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "Session") var sessionID: String

    init() {}
    init(sessionID: String) { self.sessionID = sessionID }

    @MainActor
    func perform() async throws -> some IntentResult {
        if let end = JournalVoiceActivityBridge.end {
            await end(sessionID)
        } else {
            // App restarted: there is no surviving microphone session, only a stale card.
            for activity in Activity<JournalVoiceAttributes>.activities where activity.attributes.sessionID == sessionID {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        return .result()
    }
}
