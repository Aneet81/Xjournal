import CryptoKit
import Foundation
import SwiftData
import Supabase
import XCTest
@testable import MirrorJournal

/// These are exact synthetic documents accepted and read back by the isolated PostgreSQL harness.
/// A missing fixture fails the gate; it never silently skips the SQL/native compatibility check.
@MainActor
final class DailyConversationSQLContractTests: XCTestCase {
    private struct Fixture: Decodable { var cases: [Case] }
    private struct Case: Decodable { var name: String; var records: [SupabaseRecord]; var expectedPieces: [Piece] }
    private struct Piece: Decodable, Equatable {
        var id: String; var speaker: String; var text: String; var sequence: Int
        var startMS: Double?; var endMS: Double?; var receivedAt: Date
    }
    private func fixture() throws -> Fixture {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "DailyConversationSQLContract", withExtension: "json"),
            "The SQL-verified synthetic fixture must be copied into the test bundle")
        let value = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        XCTAssertGreaterThanOrEqual(value.cases.count, 6)
        XCTAssertEqual(Set(value.cases.map(\.name)).count, value.cases.count)
        return value
    }
    private func raw(_ record: SupabaseRecord) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(record.payload)) as? [String: Any])
    }
    private func pieces(_ rows: [SupabaseRecord]) throws -> [Piece] {
        var result: [Piece] = []
        for row in rows where row.table == "daily_conversations" {
            let sessions = try XCTUnwrap(try raw(row)["sessions"] as? [[String: Any]])
            for session in sessions {
                let sources = try XCTUnwrap(session["sourcePieces"] as? [String: String])
                result += try sources.values.map { try JSONDecoder().decode(Piece.self, from: Data($0.utf8)) }
            }
        }
        return result.sorted { $0.sequence < $1.sequence }
    }
    private func mutateSession(_ rows: [SupabaseRecord], _ body: (inout [String: Any]) throws -> Void) throws -> [SupabaseRecord] {
        var changed = rows
        let index = try XCTUnwrap(changed.firstIndex { $0.table == "daily_conversations" })
        var document = try raw(changed[index]), sessions = try XCTUnwrap(document["sessions"] as? [[String: Any]])
        XCTAssertEqual(sessions.count, 1, "Mutation fixtures target one synthetic session")
        try body(&sessions[0]); document["sessions"] = sessions
        changed[index].payload = try JSONDecoder().decode([String: AnyJSON].self, from: JSONSerialization.data(withJSONObject: document))
        return changed
    }
    private func memory(_ rows: [SupabaseRecord]) async throws -> DayMemory {
        let day = try XCTUnwrap(rows.first { $0.table == "daily_conversations" }?.day_key)
        return try await DayMemoryReader.read(day: day) { table, field, value, offset in
            XCTAssertEqual(offset, 0)
            return rows.filter { $0.table == table && (field == "day_key" ? $0.day_key == value : $0.conversation_key == value) }
        }
    }
    private func payloads(_ rows: [SupabaseRecord]) -> [String: [String: AnyJSON]] {
        Dictionary(uniqueKeysWithValues: rows.map { ($0.identity, $0.payload) })
    }

    func testEverySQLAcceptedDocumentExpandsReadsAndRestoresWithoutLegacyFragmentRows() async throws {
        for item in try fixture().cases {
            XCTAssertFalse(item.records.contains { $0.table == "transcript_fragments" }, item.name)
            let expansion = try DailyConversationSource.expand(item.records)
            XCTAssertTrue(expansion.issues.isEmpty, item.name)
            let expected = item.expectedPieces.sorted { $0.sequence < $1.sequence }
            XCTAssertEqual(try pieces(item.records), expected, "SQL readback must retain all originally submitted synthetic proof fields: " + item.name)
            let fragments = try expansion.fragmentRecords.map { try $0.decode(FragmentBackup.self) }.sorted { $0.sequence < $1.sequence }
            XCTAssertEqual(fragments.map(\.speaker), expected.map(\.speaker), item.name)
            XCTAssertEqual(fragments.map(\.text), expected.map(\.text), item.name)
            XCTAssertEqual(fragments.map(\.receivedAt), expected.map(\.receivedAt), item.name)
            XCTAssertEqual(fragments.map(\.startMS), expected.map(\.startMS), item.name)
            XCTAssertEqual(fragments.map(\.endMS), expected.map(\.endMS), item.name)
            let normalized = try DailyConversationBridge.normalize(item.records, requireComplete: true)
            let read = try await memory(item.records)
            XCTAssertEqual(payloads(read.records), payloads(normalized.records), item.name)
            let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            try SupabaseSnapshots.restore(item.records, container: db)
            XCTAssertEqual(payloads(try SupabaseSnapshots.capture(db.mainContext, includeLocalOnly: true)), payloads(normalized.records), item.name)
            try SupabaseSnapshots.restore(item.records, container: db)
            XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), expected.count, item.name)
        }
    }
    func testSQLAcceptedMissingTimesStayMissingAndOrderingIsExplicitlyInferred() async throws {
        var missingCases = 0
        for item in try fixture().cases {
            let expected = try pieces(item.records)
            guard !expected.isEmpty, expected.contains(where: { $0.startMS == nil }) else { continue }
            missingCases += 1
            let expansion = try DailyConversationSource.expand(item.records)
            XCTAssertTrue(expansion.issues.isEmpty, "Timing uncertainty must not block a lossless restore")
            XCTAssertTrue(expansion.orderingWarnings.contains { $0.lowercased().contains("inferred") }, item.name)
            let read = try await memory(item.records)
            XCTAssertTrue(read.issues.contains { $0.lowercased().contains("inferred") }, item.name)
            let fragments = try expansion.fragmentRecords.map { try $0.decode(FragmentBackup.self) }
            for original in expected where original.startMS == nil {
                let restored = try XCTUnwrap(fragments.first { $0.sequence == original.sequence })
                XCTAssertNil(restored.startMS, "No fabricated audio start time: " + item.name)
            }
            for daily in item.records where daily.table == "daily_conversations" {
                let sessions = try XCTUnwrap(try raw(daily)["sessions"] as? [[String: Any]])
                for session in sessions {
                    for turn in try XCTUnwrap(session["turns"] as? [[String: Any]]) {
                        XCTAssertEqual(turn["heard"] as? String, "unverified", item.name)
                    }
                }
            }
            XCTAssertNoThrow(try DailyConversationBridge.normalize(item.records, requireComplete: true), item.name)
        }
        XCTAssertGreaterThanOrEqual(missingCases, 2, "SQL fixture must cover mixed and entirely absent timestamps")
    }
    func testMalformedCheckpointFailsRetrievalVisiblyInsteadOfReturningAnEmptyDay() async throws {
        let item = try XCTUnwrap(try fixture().cases.first { $0.records.contains { $0.table == "conversations" && ($0.payload["nextSequence"]?.intValue ?? 0) > 0 } })
        let malformed = try mutateSession(item.records) { $0["playback"] = [:] }
        var returnedMemory = false
        do {
            _ = try await memory(malformed); returnedMemory = true
            XCTFail("Unreadable checkpoint must be a retrieval error, not an empty historical day")
        } catch { }
        XCTAssertFalse(returnedMemory)
        let originalMetadata = try XCTUnwrap(item.records.first { $0.table == "conversations" }).decode(ConversationBackup.self)
        let journal = DailyEntry(date: originalMetadata.date); journal.journal = "Synthetic journal survives malformed dialogue."
        let journalRow = try SupabaseRecord.make("journal_entries", journal.dayKey, day: journal.dayKey, value: JournalBackup(journal))
        let day = try XCTUnwrap(malformed.first { $0.table == "daily_conversations" }?.day_key)
        let fallback = DayMemory(day: day, records: malformed + [journalRow], issues: []).sources()
        XCTAssertTrue(fallback.0.contains { $0.text == journal.journal })
        XCTAssertTrue(fallback.1.contains { $0.contains("failed source validation") })
    }
    func testNegativeTimeWithMatchingHashStillCannotBecomeHistoricalSpeech() throws {
        let item = try XCTUnwrap(try fixture().cases.first { $0.records.contains { $0.table == "conversations" && ($0.payload["nextSequence"]?.intValue ?? 0) > 0 } })
        let malformed = try mutateSession(item.records) { session in
            var sources = try XCTUnwrap(session["sourcePieces"] as? [String: String])
            var hashes = try XCTUnwrap(session["sourceHashes"] as? [String: String])
            let id = try XCTUnwrap(sources.keys.sorted().first)
            var piece = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(sources[id]!.utf8)) as? [String: Any])
            piece["startMS"] = -1
            let bytes = try JSONSerialization.data(withJSONObject: piece, options: [.sortedKeys])
            sources[id] = String(decoding: bytes, as: UTF8.self)
            hashes[id] = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            session["sourcePieces"] = sources; session["sourceHashes"] = hashes
        }
        XCTAssertThrowsError(try DailyConversationSource.expand(malformed))
    }
    func testRestoredAbsoluteDateStaysExactWhileUploadUsesPinnedCivilDay() throws {
        var newYork = Calendar(identifier: .gregorian), losAngeles = Calendar(identifier: .gregorian)
        newYork.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        losAngeles.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let pinnedMidnight = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-05T05:00:00Z"))
        let originalDay = DateKeys.dayKey(for: pinnedMidnight, calendar: newYork)
        let talk = VoiceConversation(date: pinnedMidnight)
        talk.date = pinnedMidnight; talk.isJournalSession = true; talk.applied = true; talk.closeConfirmed = true; talk.state = "saved"
        let metadata = try SupabaseRecord.make("conversations", talk.id.uuidString, day: originalDay, value: ConversationBackup(talk))
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        try SupabaseSnapshots.restore([metadata], container: db)
        let restored = try XCTUnwrap(db.mainContext.fetch(FetchDescriptor<VoiceConversation>()).first)
        XCTAssertEqual(restored.date, pinnedMidnight, "Never silently normalize original absolute metadata dates")
        XCTAssertEqual(originalDay, "2026-11-05")
        XCTAssertEqual(DateKeys.dayKey(for: restored.date, calendar: newYork), originalDay)
        XCTAssertEqual(DateKeys.dayKey(for: restored.date, calendar: losAngeles), "2026-11-04")
        XCTAssertNotEqual(DateKeys.dayKey(for: restored.date, calendar: losAngeles), originalDay,
            "Absolute source dates must not be normalized to fake a civil day")
        let upload = try XCTUnwrap(SupabaseSnapshots.capture(db.mainContext, calendar: losAngeles).first { $0.table == "conversations" })
        XCTAssertEqual(upload.day_key, originalDay)
        XCTAssertEqual(restored.journalDayKey, originalDay)
        XCTAssertEqual(try upload.decode(ConversationBackup.self).date, pinnedMidnight)
    }
    func testAdjacentSameSpeakerSplitCannotDisagreeWithCanonicalNativeRuns() throws {
        var chosen: Case?
        for item in try fixture().cases {
            for row in item.records where row.table == "daily_conversations" {
                let sessions = try XCTUnwrap(try raw(row)["sessions"] as? [[String: Any]])
                if sessions.contains(where: { session in
                    (session["turns"] as? [[String: Any]] ?? []).contains { ($0["sourceEventIDs"] as? [String] ?? []).count >= 2 }
                }) { chosen = item }
            }
        }
        let item = try XCTUnwrap(chosen, "SQL fixture must include a merged multi-piece speaker run")
        let malformed = try mutateSession(item.records) { session in
            let sources = try XCTUnwrap(session["sourcePieces"] as? [String: String])
            var turns = try XCTUnwrap(session["turns"] as? [[String: Any]])
            let index = try XCTUnwrap(turns.firstIndex { ($0["sourceEventIDs"] as? [String] ?? []).count >= 2 })
            let original = turns[index], ids = try XCTUnwrap(original["sourceEventIDs"] as? [String])
            let split = try ids.map { id -> [String: Any] in
                let piece = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(sources[id]!.utf8)) as? [String: Any])
                var turn = original
                turn["id"] = (session["conversationID"] as! String) + ":" + id
                turn["sourceEventIDs"] = [id]; turn["text"] = piece["text"]
                turn["startMS"] = piece["startMS"]; turn["endMS"] = piece["endMS"]
                return turn
            }
            turns.replaceSubrange(index...index, with: split); session["turns"] = turns
        }
        XCTAssertThrowsError(try DailyConversationSource.expand(malformed))
        XCTAssertThrowsError(try DailyConversationBridge.normalize(malformed))
    }
}
