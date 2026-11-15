import Foundation
import SwiftData
import Supabase
import XCTest
@testable import MirrorJournal

@MainActor
final class DailyConversationBridgeTests: XCTestCase {
    private var folders: [URL] = []
    override func tearDown() { folders.forEach { try? FileManager.default.removeItem(at: $0) }; folders = [] }
    private func database() throws -> ModelContainer {
        try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }
    private func fixture() throws -> (ModelContainer, [SupabaseRecord], String, UUID) {
        let db = try database(), c = db.mainContext
        let date = ISO8601DateFormatter().date(from: "2026-04-12T16:00:00Z")!
        let talk = VoiceConversation(date: date); talk.isJournalSession = true; c.insert(talk)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        folders.append(folder)
        let store = ConversationTurnCapture(enabled: true, directory: folder)
        let day = DateKeys.dayKey(for: date)
        store.begin(id: talk.id, startedAt: date, dayKey: day)
        for (id, speaker, text, start, end) in [
            ("u1", "user", "I tried. ", 0, 1500),
            ("u2", "user", "I tried. ", 3000, 4000),
            ("a", "assistant", "Mhm.", 500, 600)
        ] {
            let data = try JSONSerialization.data(withJSONObject: ["type": speaker == "user" ? "session.input_transcript.delta" : "session.output_transcript.delta", "event_id":id,"delta":text,"start_ms":start,"end_ms":end])
            let event = try LiveVoiceEvent(data: data, receivedAt: date.addingTimeInterval(Double(talk.nextSequence) + 0.25))
            store.receive(event, sessionID: talk.id)
            try VoiceConversationStore.receive(.init(conversation: talk, eventID: id, speaker: speaker, text: text, startMS: event.startMS, endMS: event.endMS, receivedAt: event.receivedAt), conversation: talk, context: c)
        }
        talk.endedAt = date.addingTimeInterval(10); talk.closeConfirmed = true; talk.applied = true; talk.state = "saved"
        try c.save(); store.finish(id: talk.id, confirmed: true, at: talk.endedAt!)
        struct Document: Encodable { var dayKey: String; var sessions: [TurnSession] }
        var rows = try SupabaseSnapshots.capture(c)
        rows.append(try .make("daily_conversations", day, day: day, value: Document(dayKey: day, sessions: store.snapshots)))
        return (db, rows, day, talk.id)
    }
    func testDailyOnlyCaptionsRestoreExactFieldsAndReplayWithoutDuplicates() throws {
        let (_, rows, _, _) = try fixture(); let target = try database()
        let remote = rows.filter { $0.table != "transcript_fragments" }
        try SupabaseSnapshots.restore(remote, container: target)
        let restored = try SupabaseSnapshots.capture(target.mainContext)
        let expected = Dictionary(uniqueKeysWithValues: rows.filter { $0.table != "daily_conversations" }.map { ($0.identity, $0.payload) })
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: restored.map { ($0.identity, $0.payload) }), expected)
        try SupabaseSnapshots.restore(remote, container: target)
        XCTAssertEqual(try target.mainContext.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 3)
        XCTAssertEqual(try target.mainContext.fetchCount(FetchDescriptor<VoiceConversation>()), 1)
    }
    func testMixedSameSourcesProduceDialogueOnceWithLateOverlapAndRepetitions() throws {
        let (_, rows, day, _) = try fixture()
        let memory = DayMemory(day: day, records: rows, issues: [])
        let sources = memory.sources().0.filter { $0.kind.hasPrefix("dialogue ") }
        XCTAssertEqual(sources.map(\.kind), ["dialogue user", "dialogue assistant", "dialogue user"])
        XCTAssertEqual(sources.map(\.text), ["I tried. ", "Mhm.", "I tried. "])
        XCTAssertEqual(try DailyConversationBridge.normalize(rows).records.filter { $0.table == "transcript_fragments" }.count, 3)
    }
    func testCloudReaderDoesNotFetchRetiredDailyOrFragmentSources() async throws {
        let (_, rows, day, _) = try fixture(); var calls: [String] = []
        let memory = try await DayMemoryReader.read(day: day) { table, field, value, _ in
            calls.append(table)
            return rows.filter { $0.table == table && table != "transcript_fragments" && (field == "day_key" ? $0.day_key == value : $0.conversation_key == value) }
        }
        XCTAssertFalse(calls.contains("daily_conversations"))
        XCTAssertFalse(calls.contains("transcript_fragments"))
        XCTAssertTrue(memory.sources().0.filter { $0.kind.hasPrefix("dialogue ") }.isEmpty)
        XCTAssertFalse(memory.sources().1.contains { $0.contains("No transcript fragments") })
    }
    func testDifferentOrExtraLegacyEvidenceBlocksInsteadOfBeingHidden() throws {
        let (_, original, _, _) = try fixture()
        var differing = original
        let index = try XCTUnwrap(differing.firstIndex { $0.table == "transcript_fragments" })
        differing[index].payload["text"] = .string("Different legacy words")
        XCTAssertThrowsError(try DailyConversationBridge.normalize(differing))
        let target = try database()
        XCTAssertThrowsError(try SupabaseSnapshots.restore(differing, container: target))
        XCTAssertEqual(try target.mainContext.fetchCount(FetchDescriptor<VoiceConversation>()), 0)
        var extra = original[index]; extra.record_key += "-extra"; extra.payload["id"] = .string(extra.record_key)
        XCTAssertThrowsError(try DailyConversationBridge.normalize(original + [extra]))
    }
    func testMissingMetadataIsVisibleAndCannotClaimSuccessfulRestore() throws {
        let (_, rows, _, _) = try fixture()
        let daily = rows.filter { $0.table == "daily_conversations" }
        XCTAssertFalse(try DailyConversationBridge.normalize(daily).issues.isEmpty)
        XCTAssertThrowsError(try SupabaseSnapshots.restore(daily, container: database()))
    }
    func testLocalDevelopmentIdentityCannotBeImplicitlyUpsertedByRestore() throws {
        let (_, rows, _, id) = try fixture(); let target = try database()
        let local = VoiceConversation(); local.id = id; local.failure = "Local-only diagnostic"
        target.mainContext.insert(local); try target.mainContext.save()
        XCTAssertThrowsError(try SupabaseSnapshots.restore(rows, container: target))
        XCTAssertFalse(local.isJournalSession)
        XCTAssertEqual(local.failure, "Local-only diagnostic")
        XCTAssertEqual(try target.mainContext.fetchCount(FetchDescriptor<VoiceConversation>()), 1)
        XCTAssertEqual(try target.mainContext.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 0)
    }
    func testUnknownAndDuplicateInputRecordsAreRejectedBeforeLocalWrites() throws {
        let (_, rows, _, _) = try fixture(); let target = try database()
        var unknown = rows[0]; unknown.table = "unsupported_future_table"
        XCTAssertThrowsError(try SupabaseSnapshots.restore(rows + [unknown], container: target))
        XCTAssertThrowsError(try SupabaseSnapshots.restore(rows + [rows[0]], container: target))
        XCTAssertEqual(try target.mainContext.fetchCount(FetchDescriptor<VoiceConversation>()), 0)
    }
    func testOpenCheckpointCannotClaimCompletedRestoreAndHearingIsNeverVerified() throws {
        let (_, original, day, _) = try fixture()
        struct Document: Codable { var dayKey: String; var sessions: [TurnSession] }
        var rows = original
        let index = try XCTUnwrap(rows.firstIndex { $0.table == "daily_conversations" })
        var document = try rows[index].decode(Document.self)
        document.sessions[0].state = "capturing"
        rows[index] = try .make("daily_conversations", day, day: day, value: document)
        XCTAssertTrue(try DailyConversationBridge.normalize(rows).issues.contains { $0.contains("still open") })
        XCTAssertThrowsError(try SupabaseSnapshots.restore(rows, container: database()))
        document.sessions[0].state = "ended"; document.sessions[0].turns[0].heard = "verified"
        rows[index] = try .make("daily_conversations", day, day: day, value: document)
        XCTAssertThrowsError(try DailyConversationBridge.normalize(rows))
    }

}
