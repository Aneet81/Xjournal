import Foundation
import SwiftData
import XCTest
@testable import MirrorJournal

@MainActor
final class DayIdentityTests: XCTestCase {
    private func calendar(_ zone: String) throws -> Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = try XCTUnwrap(TimeZone(identifier: zone)); return value
    }
    private func date() throws -> Date { try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-05T05:00:00Z")) }
    private func database() throws -> ModelContainer {
        try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }
    func testRepeatRestoreAndRecaptureKeepsOriginalConversationDayInEveryCalendar() throws {
        let pinned = try date(), ny = try calendar("America/New_York")
        let talk = VoiceConversation(date: pinned); talk.date = pinned; talk.isJournalSession = true
        talk.applied = true; talk.closeConfirmed = true; talk.state = "saved"
        let source = try SupabaseRecord.make("conversations", talk.id.uuidString,
            day: DateKeys.dayKey(for: pinned, calendar: ny), value: ConversationBackup(talk))
        for zone in ["America/New_York", "America/Los_Angeles", "UTC"] {
            let local = try calendar(zone), db = try database()
            try SupabaseSnapshots.restore([source], container: db, calendar: local)
            for _ in 0..<2 {
                let rows = try SupabaseSnapshots.capture(db.mainContext, calendar: local)
                let restored = try XCTUnwrap(rows.first { $0.table == "conversations" })
                XCTAssertEqual(restored.day_key, source.day_key, zone)
                XCTAssertEqual(restored.payload, source.payload, zone)
                XCTAssertEqual(try restored.decode(ConversationBackup.self).date, pinned, zone)
                try SupabaseSnapshots.restore([source], container: db, calendar: local)
            }
        }
    }
    func testJournalRestoreKeepsExplicitDayKeyAndAbsoluteDateAcrossCalendars() throws {
        let pinned = try date(), ny = try calendar("America/New_York")
        let original = DailyEntry(date: pinned, calendar: ny); original.journal = "Synthetic date identity evidence."
        let source = try SupabaseRecord.make("journal_entries", original.dayKey, day: original.dayKey, value: JournalBackup(original))
        for zone in ["America/New_York", "America/Los_Angeles", "UTC"] {
            let local = try calendar(zone), db = try database()
            XCTAssertNoThrow(try SupabaseSnapshots.restore([source], container: db, calendar: local), zone)
            guard let restored = try db.mainContext.fetch(FetchDescriptor<DailyEntry>()).first else {
                XCTFail("Explicit original day could not be restored: " + zone); continue
            }
            XCTAssertEqual(restored.dayKey, original.dayKey, zone)
            XCTAssertEqual(restored.date, pinned, zone)
            let row = try XCTUnwrap(SupabaseSnapshots.capture(db.mainContext, calendar: local).first)
            XCTAssertEqual(row.payload, source.payload, zone)
            XCTAssertNoThrow(try SupabaseSnapshots.restore([source], container: db, calendar: local), zone)
        }
    }
    func testNewConversationPinsCaptureCalendarAndWirePayloadDoesNotGainLocalField() throws {
        let ny = try calendar("America/New_York"), la = try calendar("America/Los_Angeles"), instant = try date()
        let db = try database(), talk = VoiceConversation(date: instant, calendar: ny)
        talk.isJournalSession = true; db.mainContext.insert(talk); try db.mainContext.save()
        XCTAssertEqual(talk.journalDayKey, "2026-11-05")
        let payload = ConversationBackup(talk)
        let original = try SupabaseRecord.make("conversations", talk.id.uuidString, day: "2026-11-05", value: payload)
        let captured = try XCTUnwrap(SupabaseSnapshots.capture(db.mainContext, calendar: la).first)
        XCTAssertEqual(captured.day_key, "2026-11-05")
        XCTAssertEqual(captured.payload, original.payload)
        XCTAssertNil(captured.payload["journalDayKey"])
        XCTAssertEqual(try SupabaseBackup.digest(captured), try SupabaseBackup.digest(original))
    }
    func testUnknownLegacyDayIsHeldWithoutStarvingPinnedSessionsOrHidingLocalIdentities() throws {
        let db = try database(), c = db.mainContext
        let unknown = VoiceConversation(date: try date()); unknown.isJournalSession = true; unknown.journalDayKey = nil
        let pinned = VoiceConversation(); pinned.isJournalSession = true
        c.insert(unknown); c.insert(pinned)
        try VoiceConversationStore.receive(.init(conversation: unknown, eventID: "held", speaker: "user", text: "Unresolved original words."), conversation: unknown, context: c)
        let report = try SupabaseSnapshots.captureWithDayHolds(c)
        XCTAssertEqual(report.heldConversationIDs, [unknown.id])
        XCTAssertTrue(report.records.contains { $0.table == "conversations" && $0.record_key == pinned.id.uuidString })
        XCTAssertFalse(report.records.contains { $0.record_key == unknown.id.uuidString || $0.conversation_key == unknown.id.uuidString })
        XCTAssertThrowsError(try SupabaseSnapshots.capture(c))
        let protected = try SupabaseSnapshots.capture(c, includeLocalOnly: true)
        XCTAssertNil(try XCTUnwrap(protected.first { $0.table == "conversations" && $0.record_key == unknown.id.uuidString }).day_key)
        XCTAssertTrue(protected.contains { $0.table == "transcript_fragments" && $0.conversation_key == unknown.id.uuidString })
        XCTAssertNil(unknown.journalDayKey)
        XCTAssertEqual(try c.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 1)
    }
    func testLegacyDayResolvesOnlyFromExactEntryOrSameSessionReceipt() throws {
        let db = try database(), c = db.mainContext, instant = try date(), ny = try calendar("America/New_York")
        let exact = VoiceConversation(date: instant, calendar: ny); exact.journalDayKey = nil; c.insert(exact)
        let entry = DailyEntry(date: instant, calendar: ny); c.insert(entry)
        XCTAssertEqual(try VoiceConversationStore.resolveDayKey(for: exact, context: c), "2026-11-05")
        let fromReceipt = VoiceConversation(date: instant.addingTimeInterval(86400), calendar: ny)
        fromReceipt.journalDayKey = nil; c.insert(fromReceipt)
        c.insert(VoiceJournalContribution(conversation: fromReceipt, sections: Data(), userWords: "Synthetic source.", dayKey: "2026-11-06"))
        XCTAssertEqual(try VoiceConversationStore.resolveDayKey(for: fromReceipt, context: c), "2026-11-06")
        let unrelated = VoiceConversation(date: instant.addingTimeInterval(172800), calendar: ny)
        unrelated.journalDayKey = nil; c.insert(unrelated)
        XCTAssertThrowsError(try VoiceConversationStore.resolveDayKey(for: unrelated, context: c))
        XCTAssertNil(unrelated.journalDayKey)
    }
    func testStrongPinWinsSharedAbsoluteMidnightWhileLegacyNilAmbiguityIsHeld() throws {
        let east = try calendar("Pacific/Kiritimati"), west = try calendar("Pacific/Honolulu")
        let instant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-05T10:00:00Z"))
        let db = try database(), c = db.mainContext
        let eastEntry = DailyEntry(date: instant, calendar: east), westEntry = DailyEntry(date: instant, calendar: west)
        XCTAssertEqual(eastEntry.date, westEntry.date)
        XCTAssertEqual(eastEntry.dayKey, "2026-11-06"); XCTAssertEqual(westEntry.dayKey, "2026-11-05")
        c.insert(eastEntry); c.insert(westEntry)
        let talk = VoiceConversation(date: instant, calendar: west); c.insert(talk)
        XCTAssertEqual(try VoiceConversationStore.resolveDayKey(for: talk, context: c), "2026-11-05")
        talk.journalDayKey = nil
        XCTAssertThrowsError(try VoiceConversationStore.resolveDayKey(for: talk, context: c))
        XCTAssertNil(talk.journalDayKey)
    }
    func testContradictoryStrongReceiptHoldsInsteadOfChangingOriginalPin() throws {
        let db = try database(), c = db.mainContext
        let talk = VoiceConversation(date: try date(), calendar: try calendar("America/New_York")); talk.isJournalSession = true; c.insert(talk)
        c.insert(VoiceJournalContribution(conversation: talk, sections: Data(), userWords: "Conflicting synthetic evidence.", dayKey: "2026-11-06"))
        XCTAssertThrowsError(try VoiceConversationStore.resolveDayKey(for: talk, context: c))
        XCTAssertEqual(talk.journalDayKey, "2026-11-05")
        XCTAssertEqual(try SupabaseSnapshots.captureWithDayHolds(c).heldConversationIDs, [talk.id])
    }
    func testIdenticalPayloadRestoreCanPinLegacyNilFromStrongEnvelopeWithoutWeakPromotion() throws {
        let db = try database(), c = db.mainContext
        let instant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-05T10:00:00Z"))
        let west = try calendar("Pacific/Honolulu"), east = try calendar("Pacific/Kiritimati")
        let talk = VoiceConversation(date: instant, calendar: west); talk.journalDayKey = nil; talk.isJournalSession = true
        c.insert(talk); c.insert(DailyEntry(date: instant, calendar: east)); try c.save()
        let source = try SupabaseRecord.make("conversations", talk.id.uuidString, day: "2026-11-05", value: ConversationBackup(talk))
        let conflictView = try SupabaseSnapshots.capture(c, includeLocalOnly: true)
        XCTAssertNil(talk.journalDayKey, "Conflict checks must not promote the weak exact-date candidate")
        XCTAssertTrue(conflictView.contains { $0.record_key == talk.id.uuidString })
        try SupabaseSnapshots.restore([source], container: db, calendar: east)
        let fresh = ModelContext(db)
        let restored = try XCTUnwrap(fresh.fetch(FetchDescriptor<VoiceConversation>()).first)
        XCTAssertEqual(restored.journalDayKey, "2026-11-05"); XCTAssertEqual(restored.date, instant)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<VoiceConversation>()), 1)
        XCTAssertEqual(try SupabaseSnapshots.capture(fresh).first { $0.table == "conversations" }?.payload, source.payload)
    }
    func testReviewedCloudRestoreResolvesHeldDayWithoutReplacingCaptionsOrSourceTimestamp() throws {
        let db = try database(), c = db.mainContext
        let talk = VoiceConversation(date: try date(), calendar: try calendar("America/New_York"))
        talk.journalDayKey = nil; talk.isJournalSession = true; c.insert(talk)
        try VoiceConversationStore.receive(.init(conversation: talk, eventID: "original-user", speaker: "user", text: "Again. Again."), conversation: talk, context: c)
        try VoiceConversationStore.receive(.init(conversation: talk, eventID: "original-agent", speaker: "assistant", text: "I hear you."), conversation: talk, context: c)
        let originalDate = talk.date
        XCTAssertEqual(try SupabaseSnapshots.captureWithDayHolds(c).heldConversationIDs, [talk.id])
        let cloud = try SupabaseRecord.make("conversations", talk.id.uuidString, day: "2026-11-05", value: ConversationBackup(talk))
        // Settings' explicit missing-only Restore uses this path; no cloud write or manual date guess.
        for _ in 0..<2 {
            try SupabaseSnapshots.restore([cloud], container: db, calendar: try calendar("America/Los_Angeles"))
            let fresh = ModelContext(db)
            let report = try SupabaseSnapshots.captureWithDayHolds(fresh)
            XCTAssertTrue(report.heldConversationIDs.isEmpty)
            XCTAssertEqual(report.records.first { $0.table == "conversations" }?.payload, cloud.payload)
            let restored = try XCTUnwrap(fresh.fetch(FetchDescriptor<VoiceConversation>()).first)
            XCTAssertEqual(restored.date, originalDate)
            XCTAssertEqual(restored.journalDayKey, "2026-11-05")
            let fragments = try VoiceConversationStore.fragments(for: restored, context: fresh)
            XCTAssertEqual(fragments.map(\.text), ["Again. Again.", "I hear you."])
            XCTAssertEqual(fragments.map(\.speaker), ["user", "assistant"])
            XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<VoiceConversation>()), 1)
        }
    }
    func testRestoreCannotOverwriteContradictoryPinOrPartiallyInsertOtherRows() throws {
        let db = try database(), c = db.mainContext, ny = try calendar("America/New_York")
        let talk = VoiceConversation(date: try date(), calendar: ny); talk.isJournalSession = true; c.insert(talk); try c.save()
        let conflicting = try SupabaseRecord.make("conversations", talk.id.uuidString, day: "2026-11-06", value: ConversationBackup(talk))
        let entry = DailyEntry(date: try date().addingTimeInterval(86400), calendar: ny)
        let row = try SupabaseRecord.make("journal_entries", entry.dayKey, day: entry.dayKey, value: JournalBackup(entry))
        XCTAssertThrowsError(try SupabaseSnapshots.restore([row, conflicting], container: db))
        let fresh = ModelContext(db)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<DailyEntry>()), 0)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<VoiceConversation>()).first?.journalDayKey, "2026-11-05")
    }
    func testDisplayAnchorAndStrictDayValidationNeverRedateOriginalEntry() throws {
        let ny = try calendar("America/New_York"), la = try calendar("America/Los_Angeles"), instant = try date()
        let entry = DailyEntry(date: instant, calendar: ny)
        XCTAssertEqual(DateKeys.dayKey(for: entry.displayDate(calendar: la), calendar: la), entry.dayKey)
        XCTAssertEqual(entry.date, instant)
        for invalid in ["2026-02-30", "2026-13-01", "2026-1-05", "0000-01-01", "2026-11-05junk"] {
            XCTAssertFalse(DateKeys.isValidDayKey(invalid)); XCTAssertNil(DateKeys.date(forDayKey: invalid, calendar: la))
        }
        XCTAssertTrue(DateKeys.isValidDayKey("2024-02-29"))
        let apia = try calendar("Pacific/Apia")
        XCTAssertNil(DateKeys.date(forDayKey: "2011-12-30", calendar: apia), "A locally skipped civil day must not silently normalize to another day")
    }

    private func existingReplayFixture() throws -> (ModelContainer, [SupabaseRecord]) {
        let db = try database(), context = db.mainContext, instant = try date(), ny = try calendar("America/New_York")
        let entry = DailyEntry(date: instant, calendar: ny); entry.journal = "Original synthetic journal."; context.insert(entry)
        let finding = AIFinding(dayKey: entry.dayKey, date: instant,
            payload: FindingPayload(health: "h", wealth: "w", mood: "m", time: "t")); context.insert(finding)
        let talk = VoiceConversation(date: instant, calendar: ny)
        talk.isJournalSession = true; talk.applied = true; talk.closeConfirmed = true; context.insert(talk)
        try VoiceConversationStore.receive(.init(conversation: talk, eventID: "original", speaker: "user", text: "Original synthetic words."), conversation: talk, context: context)
        context.insert(VoiceJournalContribution(conversation: talk, sections: Data("{}".utf8), userWords: "Original synthetic words.", dayKey: entry.dayKey))
        try context.save()
        return (db, try SupabaseSnapshots.capture(context))
    }
    func testWrongDayIdenticalPayloadReplaysAreRejectedBeforeAnyOtherLocalInsert() throws {
        let (db, original) = try existingReplayFixture()
        let before = Dictionary(uniqueKeysWithValues: original.map { ($0.identity, $0.payload) })
        let extra = DailyEntry(date: try date().addingTimeInterval(172800), calendar: try calendar("America/New_York"))
        let extraRow = try SupabaseRecord.make("journal_entries", extra.dayKey, day: extra.dayKey, value: JournalBackup(extra))
        for table in ["journal_entries", "daily_findings", "journal_contributions"] {
            var replay = try XCTUnwrap(original.first { $0.table == table })
            replay.day_key = "2026-11-06"
            XCTAssertThrowsError(try SupabaseSnapshots.restore([extraRow, replay], container: db), table)
            let fresh = ModelContext(db)
            let after = try SupabaseSnapshots.capture(fresh, includeLocalOnly: true)
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: after.map { ($0.identity, $0.payload) }), before, table)
            XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<DailyEntry>()), 1, table)
            XCTAssertEqual(try fresh.fetch(FetchDescriptor<DailyEntry>()).first?.date, try date(), table)
        }
    }
    func testMalformedReplayKeysAndParentsCannotBeAcknowledgedAsExistingRecords() throws {
        let (db, original) = try existingReplayFixture()
        var malformed: [SupabaseRecord] = []
        var journal = try XCTUnwrap(original.first { $0.table == "journal_entries" })
        journal.record_key = "2026-11-06"; malformed.append(journal)
        var finding = try XCTUnwrap(original.first { $0.table == "daily_findings" })
        finding.record_key = "invalid-day"; finding.day_key = finding.record_key; malformed.append(finding)
        var receipt = try XCTUnwrap(original.first { $0.table == "journal_contributions" })
        receipt.conversation_key = UUID().uuidString; malformed.append(receipt)
        var fragment = try XCTUnwrap(original.first { $0.table == "transcript_fragments" })
        fragment.conversation_key = UUID().uuidString; malformed.append(fragment)
        for replay in malformed { XCTAssertThrowsError(try SupabaseSnapshots.restore([replay], container: db), replay.table) }
        let fresh = ModelContext(db)
        let after = try SupabaseSnapshots.capture(fresh, includeLocalOnly: true)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: after.map { ($0.identity, $0.payload) }),
                       Dictionary(uniqueKeysWithValues: original.map { ($0.identity, $0.payload) }))
    }

}
