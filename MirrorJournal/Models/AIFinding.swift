import Foundation
import SwiftData

@Model
final class AIFinding {
    @Attribute(.unique) var dayKey: String
    var date: Date
    var createdAt: Date
    var health: String
    var wealth: String
    var mood: String
    var time: String
    var connection: String? = nil
    var pattern: String
    var helped: String
    var hurt: String
    var nextAction: String
    var sourceUpdatedAt: Date? = nil
    // Pending job + completed receipts commit atomically with the displayed pillars.
    var hwmtState: Data? = nil

    init(dayKey: String, date: Date, payload: FindingPayload) {
        self.dayKey = dayKey
        self.date = date
        self.createdAt = .now
        self.health = payload.health
        self.wealth = payload.wealth
        self.mood = payload.mood
        self.time = payload.time
        self.connection = payload.connection
        self.pattern = payload.pattern
        self.helped = payload.helped
        self.hurt = payload.hurt
        self.nextAction = payload.nextAction
    }
}

