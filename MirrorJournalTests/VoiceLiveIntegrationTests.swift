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
        let transcript = "Assistant: How was your day?\nUser: " + words + "\nAssistant: You worked eight hours and learned Spanish.\nUser: No, I did not say that."
        let fields = try await withSyntheticAIConsent { try await FullTranscriptOrganizer.organize(transcript, key: key) }
        if let path = ProcessInfo.processInfo.environment["JOURNAL_SYNTHETIC_RESULT_PATH"] {
            struct Result: Encodable { let transcript: String; let fields: FullJournalFields }
            try JSONEncoder().encode(Result(transcript: transcript, fields: fields)).write(to: URL(fileURLWithPath: path), options: .atomic)
        }
        for sentence in words.components(separatedBy: ". ") {
            XCTAssertTrue(fields.journal.contains(sentence), "Original synthetic wording omitted or rewritten: " + sentence)
        }
        XCTAssertTrue(fields.journal.contains("No, I did not say that."))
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
    func testSavedSyntheticModelResultUsesRealBackupRecords() throws {
        guard let input = ProcessInfo.processInfo.environment["JOURNAL_SYNTHETIC_RESULT_PATH"],
              let output = ProcessInfo.processInfo.environment["JOURNAL_SYNTHETIC_BACKUP_PATH"] else {
            throw XCTSkip("Requires an explicitly recorded synthetic model result.")
        }
        struct Result: Decodable { let transcript: String; let fields: FullJournalFields }
        let result = try JSONDecoder().decode(Result.self, from: Data(contentsOf: URL(fileURLWithPath: input)))
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let talk = VoiceConversation(); talk.isJournalSession = true; talk.endedAt = .now; talk.closeConfirmed = true
        db.mainContext.insert(talk)
        let day = try VoiceConversationStore.resolveDayKey(for: talk, context: db.mainContext)
        let data = try JSONSerialization.data(withJSONObject: ["schemaVersion":4,"conversationID":talk.id.uuidString,
            "dayKey":day,"revision":1,"startedAt":talk.startedAt.timeIntervalSinceReferenceDate,
            "endedAt":talk.endedAt!.timeIntervalSinceReferenceDate,"state":"ended","transcript":result.transcript])
        let package = try JSONDecoder().decode(SessionTranscript.self, from: data)
        let applied = try VoiceOrganizationRecovery.applyFull(result.fields, package: package, talk: talk, context: db.mainContext)
        _ = try VoiceOrganizationRecovery.applyFull(result.fields, package: package, talk: talk, context: db.mainContext)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 1)
        let entry = try XCTUnwrap(applied.entry)
        XCTAssertEqual(entry.journal, result.fields.journal)
        let receipt = try XCTUnwrap(db.mainContext.fetch(FetchDescriptor<VoiceJournalContribution>()).first)
        let records = [try SupabaseRecord.make("session_conversations",talk.id.uuidString.lowercased(),day:day,conversation:talk.id.uuidString,value:package),
            try SupabaseRecord.make("journal_entries",day,day:day,value:JournalBackup(entry)),
            try SupabaseRecord.make("session_contributions",talk.id.uuidString,day:day,conversation:talk.id.uuidString,value:ContributionBackup(receipt))]
        try JSONEncoder().encode(records).write(to: URL(fileURLWithPath: output), options: .atomic)
    }

}
