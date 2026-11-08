import Foundation
import SwiftData
import XCTest

@testable import MirrorJournal

@MainActor
final class VoiceLiveIntegrationTests: XCTestCase {
    func testLiveExtractionKeepsUserFactsAndCommitsOnce() async throws {
        guard let key = ProcessInfo.processInfo.environment["JOURNAL_LIVE_KEY"], !key.isEmpty else {
            throw XCTSkip("Only run explicitly with the developer's live-test key supplied privately.")
        }
        let words =
            "I woke up at 8 AM. I studied two hours. I studied two hours. Tomorrow I will call a customer. I rate my day 4 out of 5."
        let fields = try await FullTranscriptOrganizer.organize("Assistant: You worked eight hours and learned Spanish.\nUser: " + words, key: key)
        XCTAssertTrue(fields.workHours.isEmpty)
        XCTAssertTrue(fields.learned.isEmpty)
        XCTAssertEqual(fields.rating, 4)
        XCTAssertFalse(fields.journal.contains("Spanish"))
        XCTAssertTrue(fields.journal.contains("I studied two hours. I studied two hours."))
        let container = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let talk = VoiceConversation(); talk.isJournalSession = true; talk.endedAt = .now; container.mainContext.insert(talk)
        let day = try VoiceConversationStore.resolveDayKey(for: talk, context: container.mainContext)
        let source = TurnSession(conversationID: talk.id.uuidString, dayKey: day, timeZone: "UTC", startedAt: talk.startedAt, endedAt: talk.endedAt, state: "ended", revision: 1)
        let package = SessionTranscript(session: source)
        _ = try VoiceOrganizationRecovery.applyFull(fields, package: package, talk: talk, context: container.mainContext)
        _ = try VoiceOrganizationRecovery.applyFull(fields, package: package, talk: talk, context: container.mainContext)
        XCTAssertEqual(try container.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 1)

    }
}
