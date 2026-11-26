import Foundation
import SwiftData
import Supabase
import XCTest
@testable import MirrorJournal

@MainActor
final class DayIdentityReconciliationTests: XCTestCase {
    private struct Fixture {
        let db: ModelContainer
        let talk: VoiceConversation
        let journal: DailyEntry
        let records: [SupabaseRecord]
    }
    private func fixture(id: UUID = UUID()) throws -> Fixture {
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let formatter = ISO8601DateFormatter()
        let sourceDate = try XCTUnwrap(formatter.date(from: "2026-11-05T05:00:00Z"))
        let journalDate = try XCTUnwrap(formatter.date(from: "2026-11-05T00:00:00Z"))
        var ny = Calendar(identifier: .gregorian); ny.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let talk = VoiceConversation(date: sourceDate, calendar: ny)
        talk.id = id; talk.journalDayKey = nil; talk.isJournalSession = true
        talk.endedAt = sourceDate.addingTimeInterval(120); talk.closeConfirmed = true; talk.state = "pending"
        talk.recoveredUserWords = "Exact recovered local source."; talk.audioName = "live-synthetic-held.caf"
        db.mainContext.insert(talk)
        try VoiceConversationStore.receive(.init(conversation: talk, eventID: "caption", speaker: "user",
            text: "Exact local caption. Exact local caption.", startMS: 10, endMS: 50,
            receivedAt: sourceDate.addingTimeInterval(1.125)), conversation: talk, context: db.mainContext)
        let journal = DailyEntry(date: journalDate, calendar: utc)
        journal.journal = "Phone journal version."; journal.rating = 0; db.mainContext.insert(journal)
        try db.mainContext.save()
        var remoteJournal = try JournalBackup(journal); remoteJournal.journal = "Conflicting cloud journal version."
        let records = [try SupabaseRecord.make("journal_entries", journal.dayKey, day: journal.dayKey, value: remoteJournal),
                       try .make("conversations", talk.id.uuidString, day: "2026-11-05", value: ConversationBackup(talk))]
        return Fixture(db: db, talk: talk, journal: journal, records: records)
    }
    private func freshTalk(_ fixture: Fixture) throws -> VoiceConversation {
        let context = ModelContext(fixture.db), id = fixture.talk.id
        return try XCTUnwrap(context.fetch(FetchDescriptor<VoiceConversation>(predicate: #Predicate { $0.id == id })).first)
    }
    private func sourcePayloads(_ fixture: Fixture) throws -> [String: [String: AnyJSON]] {
        Dictionary(uniqueKeysWithValues: try SupabaseSnapshots.capture(fixture.db.mainContext, includeLocalOnly: true).map { ($0.identity, $0.payload) })
    }

    func testUnrelatedJournalConflictBlocksFullRestoreButReviewedPinOnlyActionPreservesEverySource() throws {
        let value = try fixture(), originals = value.records, before = try sourcePayloads(value)
        XCTAssertEqual(try SupabaseSnapshots.captureWithDayHolds(value.db.mainContext).heldConversationIDs, [value.talk.id])
        XCTAssertThrowsError(try SupabaseSnapshots.restore(value.records, container: value.db)) { error in
            XCTAssertEqual(error.localizedDescription, SupabaseBackupError.conflict.localizedDescription)
        }
        XCTAssertNil(try freshTalk(value).journalDayKey)
        let review = try SupabaseSnapshots.previewDayIdentities(value.records, container: value.db)
        XCTAssertEqual(review.candidates.map(\.id), [value.talk.id])
        XCTAssertEqual(review.candidates.map(\.dayKey), ["2026-11-05"])
        XCTAssertTrue(review.unresolvedConversationIDs.isEmpty)
        XCTAssertNil(try freshTalk(value).journalDayKey, "Preview is not approval to apply")
        let result = try SupabaseSnapshots.reconcileDayIdentities(value.records, container: value.db, expectedCandidates: review.candidates)
        XCTAssertTrue(result.unresolvedConversationIDs.isEmpty)
        XCTAssertEqual(try freshTalk(value).journalDayKey, "2026-11-05")
        XCTAssertEqual(value.talk.journalDayKey, "2026-11-05", "The same cached instance must see the confirmed pin")
        XCTAssertEqual(try sourcePayloads(value), before, "Local-only pin must not change source payloads or timestamps")
        XCTAssertEqual(value.records, originals, "Cloud evidence is not rewritten")
        XCTAssertEqual(value.journal.journal, "Phone journal version.")
        XCTAssertEqual(value.journal.rating, 0)
        XCTAssertEqual(try value.db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 0)
        XCTAssertEqual(try value.db.mainContext.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 1)
        XCTAssertEqual(value.talk.recoveredUserWords, "Exact recovered local source.")
        XCTAssertEqual(value.talk.audioName, "live-synthetic-held.caf")
        XCTAssertThrowsError(try SupabaseSnapshots.restore(value.records, container: value.db), "General restore must remain strict about the unrelated journal conflict")
    }
    func testSameMainContextCaptureSeesCommittedPinWithoutSavingOrRollingBackUnrelatedDraft() throws {
        let value = try fixture(), main = value.db.mainContext
        let review = try SupabaseSnapshots.previewDayIdentities(value.records, container: value.db)
        value.journal.journal = "Unsaved local editor text."
        XCTAssertTrue(main.hasChanges)
        _ = try SupabaseSnapshots.reconcileDayIdentities(value.records, container: value.db, expectedCandidates: review.candidates)
        XCTAssertEqual(value.talk.journalDayKey, "2026-11-05")
        XCTAssertEqual(value.journal.journal, "Unsaved local editor text.")
        let report = try SupabaseSnapshots.captureWithDayHolds(main)
        XCTAssertTrue(report.heldConversationIDs.isEmpty)
        XCTAssertEqual(report.records.first { $0.table == "conversations" }?.day_key, "2026-11-05")
        XCTAssertTrue(main.hasChanges, "Reconciliation does not save unrelated editor changes")
        let fresh = ModelContext(value.db)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<DailyEntry>()).first?.journal, "Phone journal version.")
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<VoiceConversation>()).first?.journalDayKey, "2026-11-05")
    }
    func testMissingCloudMatchRemainsHeldWhileReviewedMatchingSessionCanResolve() throws {
        let value = try fixture()
        let other = VoiceConversation(date: value.talk.date.addingTimeInterval(86400))
        other.journalDayKey = nil; other.isJournalSession = true; value.db.mainContext.insert(other); try value.db.mainContext.save()
        let missing = try SupabaseSnapshots.previewDayIdentities([], container: value.db)
        XCTAssertTrue(missing.candidates.isEmpty)
        XCTAssertEqual(missing.unresolvedConversationIDs, [value.talk.id, other.id])
        let review = try SupabaseSnapshots.previewDayIdentities(value.records, container: value.db)
        XCTAssertEqual(review.unresolvedConversationIDs, [other.id])
        _ = try SupabaseSnapshots.reconcileDayIdentities(value.records, container: value.db, expectedCandidates: review.candidates)
        XCTAssertEqual(try SupabaseSnapshots.captureWithDayHolds(value.db.mainContext).heldConversationIDs, [other.id])
        XCTAssertNil(other.journalDayKey)
    }
    func testChangedLocalAndCloudPayloadRequiresFreshReviewEvenWhenDayIsSame() throws {
        let value = try fixture()
        let review = try SupabaseSnapshots.previewDayIdentities(value.records, container: value.db)
        value.talk.failure = "New synthetic local metadata."; try value.db.mainContext.save()
        var changed = value.records
        let index = try XCTUnwrap(changed.firstIndex { $0.table == "conversations" })
        changed[index].payload["failure"] = .string("New synthetic local metadata.")
        let updated = try SupabaseSnapshots.previewDayIdentities(changed, container: value.db)
        XCTAssertEqual(updated.candidates.map(\.dayKey), review.candidates.map(\.dayKey))
        XCTAssertNotEqual(updated.candidates, review.candidates, "Evidence fingerprint makes the review stale")
        XCTAssertThrowsError(try SupabaseSnapshots.reconcileDayIdentities(changed, container: value.db, expectedCandidates: review.candidates))
        XCTAssertNil(try freshTalk(value).journalDayKey)
    }
    func testUnsavedMainConversationChangeBlocksApplyWithoutRollingBackOtherEdits() throws {
        let value = try fixture(), review = try SupabaseSnapshots.previewDayIdentities(value.records, container: value.db)
        value.talk.failure = "Unsaved conversation metadata."
        value.journal.journal = "Unsaved unrelated journal edit."
        XCTAssertThrowsError(try SupabaseSnapshots.reconcileDayIdentities(value.records, container: value.db, expectedCandidates: review.candidates))
        XCTAssertEqual(value.talk.failure, "Unsaved conversation metadata.")
        XCTAssertEqual(value.journal.journal, "Unsaved unrelated journal edit.")
        XCTAssertNil(value.talk.journalDayKey); XCTAssertNil(try freshTalk(value).journalDayKey)
        XCTAssertNil(try freshTalk(value).failure)
        XCTAssertTrue(value.db.mainContext.hasChanges)
    }
    func testMalformedDuplicateAndContradictoryReceiptEvidenceCannotPinAnything() throws {
        let value = try fixture()
        let remote = try XCTUnwrap(value.records.first { $0.table == "conversations" })
        XCTAssertThrowsError(try SupabaseSnapshots.previewDayIdentities(value.records + [remote], container: value.db))
        var malformed = remote; malformed.day_key = "not-a-day"
        XCTAssertThrowsError(try SupabaseSnapshots.previewDayIdentities([malformed], container: value.db))
        let receipt = VoiceJournalContribution(conversation: value.talk, sections: Data("{}".utf8), userWords: "Remote synthetic evidence.", dayKey: "2026-11-06")
        let conflicting = try SupabaseRecord.make("journal_contributions", value.talk.id.uuidString, day: receipt.dayKey,
            conversation: value.talk.id.uuidString, value: ContributionBackup(receipt))
        XCTAssertThrowsError(try SupabaseSnapshots.previewDayIdentities(value.records + [conflicting], container: value.db))
        XCTAssertNil(try freshTalk(value).journalDayKey)
        XCTAssertEqual(try value.db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 0)
    }
    func testMultipleCandidateConflictRejectsAtomicallyWithoutPersistingEarlierValidPin() throws {
        let id = try XCTUnwrap(UUID(uuidString: "00000000-0000-4000-8000-000000000001")), value = try fixture(id: id)
        let second = VoiceConversation(date: value.talk.date.addingTimeInterval(86400))
        second.id = try XCTUnwrap(UUID(uuidString: "FFFFFFFF-FFFF-4FFF-8FFF-FFFFFFFFFFFF"))
        second.journalDayKey = nil; second.isJournalSession = true; value.db.mainContext.insert(second); try value.db.mainContext.save()
        var remote = try SupabaseRecord.make("conversations", second.id.uuidString, day: "2026-11-06", value: ConversationBackup(second))
        remote.payload["failure"] = .string("Different cloud metadata.")
        XCTAssertThrowsError(try SupabaseSnapshots.reconcileDayIdentities(value.records + [remote], container: value.db))
        let fresh = ModelContext(value.db)
        XCTAssertTrue(try fresh.fetch(FetchDescriptor<VoiceConversation>()).allSatisfy { $0.journalDayKey == nil })
        XCTAssertNil(value.talk.journalDayKey); XCTAssertNil(second.journalDayKey)
    }
    func testConflictingStrongLocalEvidenceCannotBeOverriddenByCloudDayReview() throws {
        let value = try fixture()
        value.talk.journalDayKey = "2026-11-04"
        value.db.mainContext.insert(VoiceJournalContribution(conversation: value.talk, sections: Data(), userWords: "Local conflicting evidence.", dayKey: "2026-11-06"))
        try value.db.mainContext.save()
        XCTAssertThrowsError(try SupabaseSnapshots.previewDayIdentities(value.records, container: value.db))
        XCTAssertEqual(try freshTalk(value).journalDayKey, "2026-11-04")
        XCTAssertEqual(try value.db.mainContext.fetch(FetchDescriptor<VoiceJournalContribution>()).first?.dayKey, "2026-11-06")
    }
}
