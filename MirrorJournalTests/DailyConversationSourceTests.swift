import CryptoKit
import Foundation
import Supabase
import XCTest
import SwiftData
@testable import MirrorJournal

@MainActor
final class DailyConversationSourceTests: XCTestCase {
    private var folders: [URL] = []
    private let day = "2026-11-04"
    private let date = Date(timeIntervalSince1970: 1793797200)
    override func tearDown() { folders.forEach { try? FileManager.default.removeItem(at: $0) }; folders = [] }
    private struct Document: Encodable { var dayKey: String; var sessions: [TurnSession] }
    private func fixture(closed: Bool = true) throws -> [SupabaseRecord] {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString); folders.append(folder)
        let capture = ConversationTurnCapture(enabled: true, directory: folder), talk = VoiceConversation(date: date)
        talk.isJournalSession = true; talk.nextSequence = 3; talk.closeConfirmed = closed
        talk.recoveredUserWords = "Separate, previously recovered user words."
        capture.begin(id: talk.id, startedAt: date, dayKey: day, timeZone: TimeZone(secondsFromGMT: 0)!)
        // Arrival order differs from audio order: a late assistant piece splits a provisional user run.
        let events: [(String, String, String, Double, Double)] = [
            ("first", "user", "I tried. ", 0, 100),
            ("repeat", "user", "I tried. 🪞", 200, 300),
            ("late-agent", "assistant", "Okay.", 100, 150)
        ]
        for (index, item) in events.enumerated() {
            let event = try LiveVoiceEvent(data: JSONSerialization.data(withJSONObject: [
                "type": item.1 == "user" ? "session.input_transcript.delta" : "session.output_transcript.delta",
                "event_id": item.0, "delta": item.2, "start_ms": item.3, "end_ms": item.4
            ]), receivedAt: date.addingTimeInterval(Double(index) + 0.125))
            capture.receive(event, sessionID: talk.id)
        }
        if closed { capture.finish(id: talk.id, confirmed: true, at: date.addingTimeInterval(3)); talk.endedAt = date.addingTimeInterval(3) }
        return [try .make("conversations", talk.id.uuidString, day: day, value: ConversationBackup(talk)),
                try .make("daily_conversations", day, day: day, value: Document(dayKey: day, sessions: capture.snapshots))]
    }
    private func object(_ r: SupabaseRecord) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(r.payload)) as? [String: Any])
    }
    private func changed(_ r: SupabaseRecord, _ body: (inout [String: Any]) throws -> Void) throws -> SupabaseRecord {
        var row = r, raw = try object(r); try body(&raw)
        row.payload = try JSONDecoder().decode([String: AnyJSON].self, from: JSONSerialization.data(withJSONObject: raw))
        return row
    }
    private func changedSession(_ r: SupabaseRecord, _ body: (inout [String: Any]) throws -> Void) throws -> SupabaseRecord {
        try changed(r) { raw in
            var sessions = try XCTUnwrap(raw["sessions"] as? [[String: Any]])
            try body(&sessions[0]); raw["sessions"] = sessions
        }
    }
    private func changedPiece(_ r: SupabaseRecord, id: String = "first", rehash: Bool = true,
                              _ body: (inout [String: Any]) throws -> Void) throws -> SupabaseRecord {
        try changedSession(r) { session in
            var pieces = try XCTUnwrap(session["sourcePieces"] as? [String: String])
            var hashes = try XCTUnwrap(session["sourceHashes"] as? [String: String])
            var piece = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(pieces[id]!.utf8)) as? [String: Any])
            try body(&piece)
            let data = try JSONSerialization.data(withJSONObject: piece, options: [.sortedKeys])
            pieces[id] = String(decoding: data, as: UTF8.self)
            if rehash { hashes[id] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
            session["sourcePieces"] = pieces; session["sourceHashes"] = hashes
        }
    }

    private func sessionRow(_ rows: [SupabaseRecord]) throws -> SupabaseRecord {
        struct Document: Decodable { var sessions: [TurnSession] }
        let session = try rows[1].decode(Document.self).sessions[0]
        var row = try SupabaseRecord.make("session_conversations", session.conversationID.lowercased(),
            day: session.dayKey, conversation: session.conversationID, value: StoredConversation(session))
        row.expected_revision = session.revision
        return row
    }
    func testSessionRowAloneRestoresExactCaptionSourcesWithoutMetadataUpload() throws {
        let rows = try fixture(), row = try sessionRow(rows)
        let normalized = try DailyConversationBridge.normalize([row], requireComplete: true)
        XCTAssertEqual(normalized.records.filter { $0.table == "conversations" }.count, 1)
        let pieces = try normalized.records.filter { $0.table == "transcript_fragments" }.map { try $0.decode(FragmentBackup.self) }
        XCTAssertEqual(pieces.map(\.text), ["I tried. ", "Okay.", "I tried. 🪞"])
        XCTAssertEqual(pieces.map(\.speaker), ["user", "assistant", "user"])
        let db = try ModelContainer(for: DailyEntry.self, AIFinding.self, VoiceConversation.self, VoiceTranscriptFragment.self, VoiceJournalContribution.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        try SupabaseSnapshots.restore([row], container: db)
        try SupabaseSnapshots.restore([row], container: db)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceConversation>()), 1)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 3)
    }
    func testCompactRestoreKeepsOriginalLocalEventIDsAndRecoveryProjection() throws {
        let rows = try fixture(), row = try sessionRow(rows)
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        try SupabaseSnapshots.restore(rows, container: db)
        let before = try db.mainContext.fetch(FetchDescriptor<VoiceTranscriptFragment>()).map(\.id).sorted()
        try SupabaseSnapshots.restore([row], container: db)
        XCTAssertEqual(try db.mainContext.fetch(FetchDescriptor<VoiceTranscriptFragment>()).map(\.id).sorted(), before)
        XCTAssertEqual(try db.mainContext.fetch(FetchDescriptor<VoiceConversation>()).first?.recoveredUserWords, "Separate, previously recovered user words.")
    }

    func testSessionAndIdenticalDailyReadOnceAndPreserveRecoveryMetadata() throws {
        let rows = try fixture(), row = try sessionRow(rows)
        let normalized = try DailyConversationBridge.normalize(rows + [row], requireComplete: true)
        XCTAssertEqual(normalized.records.filter { $0.table == "transcript_fragments" }.count, 3)
        XCTAssertEqual(try normalized.records.first { $0.table == "conversations" }?.decode(ConversationBackup.self).recoveredUserWords, "Separate, previously recovered user words.")
    }
    func testMalformedReceiptCannotMarkCompactSessionOrganizedOnRestore() throws {
        let rows = try fixture(), row = try sessionRow(rows)
        let talk = VoiceConversation(date: date); talk.id = try XCTUnwrap(UUID(uuidString: row.conversation_key!))
        let receipt = VoiceJournalContribution(conversation: talk, sections: Data("invalid".utf8), userWords: "I tried.", dayKey: day)
        let record = try SupabaseRecord.make("journal_contributions", talk.id.uuidString, day: day, conversation: talk.id.uuidString, value: ContributionBackup(receipt))
        XCTAssertThrowsError(try DailyConversationBridge.normalize([row, record], requireComplete: true))
    }

    func testSessionLinkedReceiptReadsAndRestoresWithoutLegacyReceiptTable() throws {
        let rows = try fixture(), row = try sessionRow(rows)
        let talk = VoiceConversation(date: date); talk.id = try XCTUnwrap(UUID(uuidString: row.conversation_key!))
        let words = "I tried. I tried. 🪞"
        let sections = VoiceJournalSections(organization: .empty, journal: .init(value: words, evidence: words))
        let receipt = VoiceJournalContribution(conversation: talk, sections: try JSONEncoder().encode(sections), userWords: words, dayKey: day)
        let record = try SupabaseRecord.make("session_contributions", talk.id.uuidString, day: day, conversation: talk.id.uuidString, value: ContributionBackup(receipt))
        let normalized = try DailyConversationBridge.normalize([row, record], requireComplete: true)
        XCTAssertEqual(normalized.records.filter { $0.table == "journal_contributions" }.count, 1)
        XCTAssertTrue(try XCTUnwrap(normalized.records.first { $0.table == "conversations" }).decode(ConversationBackup.self).applied)
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        try SupabaseSnapshots.restore([row, record], container: db); try SupabaseSnapshots.restore([row, record], container: db)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 1)
        var orphan = record; orphan.conversation_key = UUID().uuidString
        XCTAssertThrowsError(try DailyConversationBridge.normalize([row, orphan]))
        var conflict = record; conflict.table = "journal_contributions"; conflict.payload["userWords"] = .string("Different.")
        XCTAssertThrowsError(try DailyConversationBridge.normalize([row, record, conflict]))
        var identicalLegacy = record; identicalLegacy.table = "journal_contributions"
        XCTAssertEqual(try DailyConversationBridge.normalize([row, record, identicalLegacy]).records.filter { $0.table == "journal_contributions" }.count, 1)
    }

    func testCaseAliasedReceiptsCannotChooseFirstEvidenceOrPartiallyRestore() throws {
        let row = try sessionRow(fixture())
        let talk = VoiceConversation(date: date); talk.id = try XCTUnwrap(UUID(uuidString: row.conversation_key!))
        let words = "I tried. I tried. 🪞"
        let sections = VoiceJournalSections(organization: .empty, journal: .init(value: words, evidence: words))
        let receipt = VoiceJournalContribution(conversation: talk, sections: try JSONEncoder().encode(sections), userWords: words, dayKey: day)
        let record = try SupabaseRecord.make("session_contributions", talk.id.uuidString, day: day, conversation: talk.id.uuidString, value: ContributionBackup(receipt))
        var alias = record
        alias.record_key = record.record_key.lowercased(); alias.conversation_key = alias.record_key
        alias.payload["conversationID"] = .string(alias.record_key)
        let target = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let local = DailyEntry(date: date); local.journal = "Keep existing journal."
        target.mainContext.insert(local); try target.mainContext.save()
        for changed in [false, true] {
            if changed { alias.payload["userWords"] = .string("Different evidence.") }
            for receipts in [[record, alias], [alias, record]] {
                XCTAssertThrowsError(try DailyConversationBridge.normalize([row] + receipts)) { error in
                    XCTAssertEqual(error.localizedDescription, SupabaseBackupError.conflict.localizedDescription)
                }
                XCTAssertThrowsError(try SupabaseSnapshots.restore([row] + receipts, container: target))
                XCTAssertEqual(try target.mainContext.fetchCount(FetchDescriptor<VoiceConversation>()), 0)
                XCTAssertEqual(try target.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 0)
                XCTAssertEqual(local.journal, "Keep existing journal.")
            }
        }
    }

    func testCompactRestoreWithoutReceiptHoldsUnknownOrganizationInsteadOfReextracting() async throws {
        let row = try sessionRow(fixture())
        let entry = DailyEntry(date: date); entry.dayKey = day; entry.journal = "Previously applied part."
        let journal = try SupabaseRecord.make("journal_entries", day, day: day, value: JournalBackup(entry))
        let target = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        try SupabaseSnapshots.restore([row, journal], container: target)
        let c = ModelContext(target)
        let talk = try XCTUnwrap(c.fetch(FetchDescriptor<VoiceConversation>()).first)
        XCTAssertEqual(talk.state, "restoredNeedsReview")
        XCTAssertFalse(talk.applied)
        var requested = false
        let now = try XCTUnwrap(DateKeys.date(forDayKey: day)).addingTimeInterval(3600)
        do {
            _ = try await VoiceOrganizationRecovery.resume(talk, context: c, now: now) { _, _, _ in
                requested = true; throw URLError(.notConnectedToInternet)
            }
            XCTFail("Unknown prior organization must remain held")
        } catch {}
        XCTAssertFalse(requested, "Do not send or reapply an unconfirmed restored source")
        XCTAssertNotNil(try VoiceOrganizationRecovery.pendingMessage(context: c, now: now))
        XCTAssertEqual(try c.fetch(FetchDescriptor<DailyEntry>()).first?.journal, "Previously applied part.")
        XCTAssertEqual(try c.fetchCount(FetchDescriptor<JournalRecordingDraft>()), 0)
        XCTAssertThrowsError(try VoiceConversationStore.apply(.init(organization: .empty), conversation: talk, context: c, now: now))
        try SupabaseSnapshots.restore([row, journal], container: target)
        XCTAssertEqual(try c.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 3)
    }

    func testRestoredOpenAndEndedHoldsSurviveCoordinatorRecoveryAndExplicitRetry() async throws {
        for closed in [false, true] {
            let row = try sessionRow(fixture(closed: closed))
            let target = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            try SupabaseSnapshots.restore([row], container: target)
            let c = ModelContext(target), talk = try XCTUnwrap(c.fetch(FetchDescriptor<VoiceConversation>()).first)
            let originalEnd = talk.endedAt
            let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString); folders.append(folder)
            var organized = false
            let coordinator = VoiceJournalCoordinator(recoveryDirectory: folder, organizeOverride: { _ in organized = true })
            coordinator.configure(context: c, cloud: CloudSyncCoordinator(), persistence: JournalPersistence())
            let now = try XCTUnwrap(DateKeys.date(forDayKey: day)).addingTimeInterval(3600)
            await coordinator.recoverPending(now: now)
            await coordinator.recoverPending(now: now, explicitRetry: true)
            XCTAssertFalse(organized)
            XCTAssertEqual(talk.state, VoiceOrganizationRecovery.restoredHoldState)
            XCTAssertEqual(talk.endedAt, originalEnd)
            XCTAssertEqual(coordinator.error, VoiceOrganizationRecovery.restoredHoldMessage)
            XCTAssertTrue(coordinator.organizationNeedsRetry)
            XCTAssertFalse(talk.applied)
            XCTAssertEqual(try c.fetchCount(FetchDescriptor<JournalRecordingDraft>()), 0)
        }
    }

    func testSessionEnvelopeMismatchIsRejected() throws {
        let rows = try fixture(); var row = try sessionRow(rows)
        row.expected_revision += 1
        XCTAssertThrowsError(try DailyConversationBridge.normalize([row]))
        row = try sessionRow(rows); row.day_key = "2000-01-02"
        XCTAssertThrowsError(try DailyConversationBridge.normalize([row]))
    }

    func testNativeCaptureProofsExpandExactIdentitiesWordsSpeakersAndReceiptDates() throws {
        let rows = try fixture(), original = rows
        let expanded = try DailyConversationSource.expand(rows)
        XCTAssertEqual(expanded.coveredSessionIDs, [rows[0].record_key]); XCTAssertTrue(expanded.issues.isEmpty)
        let fragments = try expanded.fragmentRecords.map { try $0.decode(FragmentBackup.self) }
        XCTAssertEqual(fragments.map(\.sequence), [0, 1, 2])
        XCTAssertEqual(fragments.map(\.speaker), ["user", "user", "assistant"])
        XCTAssertEqual(fragments.map(\.text), ["I tried. ", "I tried. 🪞", "Okay."])
        XCTAssertEqual(fragments.map(\.receivedAt), (0..<3).map { date.addingTimeInterval(Double($0) + 0.125) })
        XCTAssertEqual(fragments.map(\.id), ["first", "repeat", "late-agent"].map { rows[0].record_key + ":" + $0 })
        XCTAssertEqual(fragments.map(\.startMS), [0, 200, 100])
        XCTAssertEqual(rows, original, "Decoding cannot rewrite metadata, recovered words or original rows")
        XCTAssertEqual(try rows[0].decode(ConversationBackup.self).recoveredUserWords, "Separate, previously recovered user words.")
        XCTAssertFalse(try rows[0].decode(ConversationBackup.self).applied)
    }
    func testMissingMetadataIsExplicitAndDoesNotInventSessionState() throws {
        let rows = try fixture()
        let result = try DailyConversationSource.expand([rows[1]])
        XCTAssertTrue(result.fragmentRecords.isEmpty); XCTAssertTrue(result.coveredSessionIDs.isEmpty)
        XCTAssertEqual(result.issues.count, 1)
        let corrupt = try changedPiece(rows[1], rehash: false) { $0["text"] = "Replacement" }
        XCTAssertThrowsError(try DailyConversationSource.expand([corrupt]), "Even uncovered sessions must validate their proofs")
    }
    func testLaggingOrAheadCoverageFallsBackWithoutDroppingNewerSpeech() throws {
        for closed in [false, true] {
            let rows = try fixture(closed: closed)
            for count in [2, 4] {
                let metadata = try changed(rows[0]) { $0["nextSequence"] = count }
                let result = try DailyConversationSource.expand([metadata, rows[1]])
                XCTAssertTrue(result.fragmentRecords.isEmpty); XCTAssertTrue(result.coveredSessionIDs.isEmpty)
                XCTAssertEqual(result.issues.count, 1)
                XCTAssertEqual(result.issues[0].contains("Closed"), closed)
            }
        }
    }
    func testMetadataIdentityDayAndStartDisagreementsRejectTheBridge() throws {
        let rows = try fixture()
        let wrongID = try changed(rows[0]) { $0["id"] = UUID().uuidString }
        XCTAssertThrowsError(try DailyConversationSource.expand([wrongID, rows[1]]))
        var wrongDay = rows[0]; wrongDay.day_key = "2026-11-03"
        XCTAssertThrowsError(try DailyConversationSource.expand([wrongDay, rows[1]]))
        let wrongStart = try changed(rows[0]) { $0["startedAt"] = date.timeIntervalSinceReferenceDate + 1 }
        XCTAssertThrowsError(try DailyConversationSource.expand([wrongStart, rows[1]]))
    }
    func testRawProofWhitespaceCannotBypassHashValidation() throws {
        var rows = try fixture()
        rows[1] = try changedSession(rows[1]) { session in
            var pieces = try XCTUnwrap(session["sourcePieces"] as? [String: String])
            pieces["first"]! += " "
            session["sourcePieces"] = pieces
        }
        XCTAssertThrowsError(try DailyConversationSource.expand(rows))
    }
    func testRehashedWordsOrSpeakerStillMustReconstructOriginalTurn() throws {
        let rows = try fixture()
        for field in ["text", "speaker", "id"] {
            let changed = try changedPiece(rows[1]) { $0[field] = field == "speaker" ? "assistant" : "Replacement" }
            XCTAssertThrowsError(try DailyConversationSource.expand([rows[0], changed]))
        }
    }
    func testSequenceCoverageMustBeNonnegativeContiguousIntegers() throws {
        let rows = try fixture()
        for sequence: Any in [-1, 1, 4, 0.5] {
            let changed = try changedPiece(rows[1]) { $0["sequence"] = sequence }
            XCTAssertThrowsError(try DailyConversationSource.expand([rows[0], changed]))
        }
    }
    func testInvalidPieceTimingAndTurnTimingAreRejected() throws {
        let rows = try fixture()
        for start in [-1, 101] {
            let changed = try changedPiece(rows[1]) { $0["startMS"] = start }
            XCTAssertThrowsError(try DailyConversationSource.expand([rows[0], changed]))
        }
        let turn = try changedSession(rows[1]) { session in
            var turns = try XCTUnwrap(session["turns"] as? [[String: Any]])
            turns[0]["endMS"] = 99; session["turns"] = turns
        }
        XCTAssertThrowsError(try DailyConversationSource.expand([rows[0], turn]))
    }
    func testTurnOrderSpeakerAndRepeatedEventsCannotBeForged() throws {
        let rows = try fixture()
        for mode in 0..<4 {
            let changed = try changedSession(rows[1]) { session in
                var turns = try XCTUnwrap(session["turns"] as? [[String: Any]])
                switch mode {
                case 0: turns.reverse()
                case 1: turns[0]["speaker"] = "assistant"
                case 2: turns[0]["sourceEventIDs"] = ["first", "first"]
                default: turns[1]["id"] = turns[0]["id"]
                }
                session["turns"] = turns
            }
            XCTAssertThrowsError(try DailyConversationSource.expand([rows[0], changed]))
        }
    }
    func testISODailyProofDatesExpandWithIntegrationValidNumericMetadataUnchanged() throws {
        var rows = try fixture()
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        rows[1] = try changedSession(rows[1]) { session in
            for field in ["startedAt", "endedAt"] {
                if let number = session[field] as? Double { session[field] = formatter.string(from: Date(timeIntervalSinceReferenceDate: number)) }
            }
            var pieces = try XCTUnwrap(session["sourcePieces"] as? [String: String])
            var hashes = try XCTUnwrap(session["sourceHashes"] as? [String: String])
            for id in Array(pieces.keys) {
                var piece = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(pieces[id]!.utf8)) as? [String: Any])
                let number = try XCTUnwrap(piece["receivedAt"] as? Double)
                piece["receivedAt"] = formatter.string(from: Date(timeIntervalSinceReferenceDate: number))
                let data = try JSONSerialization.data(withJSONObject: piece, options: [.sortedKeys])
                pieces[id] = String(decoding: data, as: UTF8.self)
                hashes[id] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            }
            session["sourcePieces"] = pieces; session["sourceHashes"] = hashes
        }
        let original = rows
        let result = try DailyConversationSource.expand(rows)
        XCTAssertEqual(result.fragmentRecords.count, 3); XCTAssertEqual(rows, original)
        XCTAssertNoThrow(try rows[0].decode(ConversationBackup.self), "Original metadata must remain readable by active restore/memory consumers")
        XCTAssertEqual(try result.fragmentRecords[0].decode(FragmentBackup.self).receivedAt, date.addingTimeInterval(0.125))
    }
    func testISOOriginalMetadataIsRejectedRatherThanPromisingAnUnreadableRestore() throws {
        var rows = try fixture()
        rows[0] = try changed(rows[0]) { $0["startedAt"] = ISO8601DateFormatter().string(from: date) }
        XCTAssertThrowsError(try DailyConversationSource.expand(rows))
    }
    func testDuplicateSessionsCaseInsensitiveAndDuplicateDailyRowsReject() throws {
        let rows = try fixture()
        let duplicate = try changedSession(rows[1]) { $0["conversationID"] = rows[0].record_key.lowercased() }
        XCTAssertThrowsError(try DailyConversationSource.expand(rows + [duplicate]))
        let sameRow = try changed(rows[1]) { raw in
            var sessions = try XCTUnwrap(raw["sessions"] as? [[String: Any]])
            var second = sessions[0]; second["conversationID"] = rows[0].record_key.lowercased()
            sessions.append(second); raw["sessions"] = sessions
        }
        XCTAssertThrowsError(try DailyConversationSource.expand([rows[0], sameRow]))
        XCTAssertThrowsError(try DailyConversationSource.expand(rows + [rows[0]]))
    }
    func testStoredUUIDSpellingIsPreservedForRestoredFragmentKeys() throws {
        var rows = try fixture(); rows[0].record_key = rows[0].record_key.lowercased()
        let result = try DailyConversationSource.expand(rows)
        XCTAssertEqual(result.coveredSessionIDs, [rows[0].record_key])
        XCTAssertTrue(result.fragmentRecords.allSatisfy { $0.record_key.hasPrefix(rows[0].record_key + ":") && $0.conversation_key == rows[0].record_key })
    }
    func testLegacyProjectionIsNotMistakenForAuthoritativeV2() throws {
        let rows = try fixture()
        let legacy = try changedSession(rows[1]) { $0.removeValue(forKey: "schemaVersion"); $0.removeValue(forKey: "sourcePieces") }
        let result = try DailyConversationSource.expand([rows[0], legacy])
        XCTAssertTrue(result.fragmentRecords.isEmpty); XCTAssertTrue(result.coveredSessionIDs.isEmpty)
    }
    func testUnknownSchemaAndInvalidDayAreRejected() throws {
        let rows = try fixture()
        let unknown = try changedSession(rows[1]) { $0["schemaVersion"] = 3 }
        XCTAssertThrowsError(try DailyConversationSource.expand([rows[0], unknown]))
        var invalid = rows[1]; invalid.record_key = "2026-02-31"; invalid.day_key = invalid.record_key
        invalid = try changed(invalid) { $0["dayKey"] = "2026-02-31" }
        XCTAssertThrowsError(try DailyConversationSource.expand([rows[0], invalid]))
    }
}
