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
        let sections = try await VoiceJournalExtractor.extract(
            userWords: words,
            conversation: "assistant: You worked eight hours and learned Spanish.\nuser: \(words)", key: key)
        XCTAssertNil(sections.organization.workHours)
        XCTAssertNil(sections.organization.learned)
        XCTAssertEqual(sections.rating?.value, "4")
        XCTAssertNotNil(sections.organization.studyHours)
        let container = try ModelContainer(
            for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let conversation = VoiceConversation()
        container.mainContext.insert(conversation)
        try VoiceConversationStore.receive(
            .init(conversation: conversation, eventID: "test", speaker: "user", text: words),
            conversation: conversation, context: container.mainContext)
        conversation.endedAt = .now
        let entry = try VoiceConversationStore.apply(
            sections, conversation: conversation, context: container.mainContext)
        _ = try VoiceConversationStore.apply(sections, conversation: conversation, context: container.mainContext)
        XCTAssertNotNil(sections.journal)
        XCTAssertFalse(entry.journal.contains("Spanish"))
        XCTAssertEqual(try VoiceConversationStore.userWords(for: conversation, context: container.mainContext), words)
        XCTAssertEqual(entry.rating, 4)
        XCTAssertEqual(try container.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 1)
    }
}
