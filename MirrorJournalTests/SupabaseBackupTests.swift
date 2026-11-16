import XCTest
import SwiftData
@testable import MirrorJournal

@MainActor final class SupabaseBackupTests: XCTestCase {
    func testSnapshotInvalidationClearsTransientHoldsWithoutClearingReceipts() throws {
        let name = "snapshot-reset-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let account = SupabaseAccountSession(client: nil, defaults: defaults, diagnostics: .shared)
        let checkpoints = CloudCheckpointSync(account: account, diagnostics: .shared)
        let store = CloudSnapshotStore(account: account, defaults: defaults, checkpoints: checkpoints)
        let db = try database()
        let talk = VoiceConversation(date: .now)
        talk.isJournalSession = true; talk.endedAt = .now; talk.applied = true
        db.mainContext.insert(talk)
        _ = try VoiceConversationStore.resolveDayKey(for: talk, context: db.mainContext)
        db.mainContext.insert(VoiceJournalContribution(conversation: talk, sections: Data("{}".utf8), userWords: "Synthetic words"))
        try db.mainContext.save()
        _ = try store.captureAvailable(db.mainContext)
        XCTAssertEqual(store.legacyReceiptHoldCount, 1)
        let malformed = Data("invalid receipt".utf8)
        defaults.set(malformed, forKey: "supabase.receipts.none")
        store.invalidate()
        XCTAssertThrowsError(try store.captureAvailable(db.mainContext))
        XCTAssertEqual(store.legacyReceiptHoldCount, 0)
        XCTAssertEqual(store.deferredReceiptCount, 0)
        XCTAssertEqual(defaults.data(forKey: "supabase.receipts.none"), malformed)
    }

    func testUnratedPayloadIncludesNullWithoutInvalidatingLegacyReceipt() throws {
        let entry = DailyEntry(date: .now)
        entry.journal = "Keep these exact words."
        let current = try SupabaseRecord.make("journal_entries", entry.dayKey, day: entry.dayKey, value: JournalBackup(entry))
        XCTAssertEqual(current.payload["rating"], .null)
        var legacy = current
        legacy.payload.removeValue(forKey: "rating")
        XCTAssertEqual(try SupabaseBackup.digest(current), try SupabaseBackup.digest(legacy))
        XCTAssertEqual(current.comparablePayload, legacy.comparablePayload)
        XCTAssertNil(try legacy.decode(JournalBackup.self).rating)
        entry.rating = 4
        let rated = try SupabaseRecord.make("journal_entries", entry.dayKey, day: entry.dayKey, value: JournalBackup(entry))
        XCTAssertEqual(try rated.decode(JournalBackup.self).rating, 4)
        XCTAssertNotEqual(try SupabaseBackup.digest(rated), try SupabaseBackup.digest(current))
        XCTAssertEqual(rated.payload["journal"], current.payload["journal"])
    }

    func testLegacyMissingRatingRestoresRepeatedlyWithoutConflict() throws {
        let db = try database()
        let entry = DailyEntry(date: .now)
        var record = try SupabaseRecord.make("journal_entries", entry.dayKey, day: entry.dayKey, value: JournalBackup(entry))
        record.payload.removeValue(forKey: "rating")
        try SupabaseSnapshots.restore([record], container: db)
        try SupabaseSnapshots.restore([record], container: db)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 1)
    }

    private func database() throws -> ModelContainer {
        try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
    }
    func testRoundTripPreservesDatesLiteralTimesZeroRepeatsAndBothSpeakers() throws {
        let source=try database(), target=try database()
        let date=Calendar.current.date(from:DateComponents(year:2026,month:1,day:5))!
        let e=DailyEntry(date:date); e.wakeUp="12:50"; e.bedtime="1150."; e.studyHours="1-2"; e.workHours="0"
        e.journal="Repeated words\nRepeated words"; e.didRight="Right"; e.didWrong="Wrong"; e.rating=0
        source.mainContext.insert(e)
        let s=VoiceConversation(date:date); s.isJournalSession=true; s.endedAt=date; s.applied=true; s.audioName="private.caf"
        source.mainContext.insert(s)
        for (id,speaker,text) in [("u","user","Original words"),("a","assistant","Reply exactly") ] {
            let f=VoiceTranscriptFragment(conversation:s,eventID:id,speaker:speaker,text:text)
            source.mainContext.insert(f); s.nextSequence += 1
        }
        let f=AIFinding(dayKey:e.dayKey,date:e.date,payload:FindingPayload(health:"h",wealth:"w",mood:"m",time:"t",pattern:"Legacy private field"))
        source.mainContext.insert(f)
        source.mainContext.insert(VoiceJournalContribution(conversation:s,sections:Data("{}".utf8),userWords:"Original words"))
        try source.mainContext.save()
        let records=try SupabaseSnapshots.capture(source.mainContext)
        XCTAssertFalse(String(data:try JSONEncoder().encode(records),encoding:.utf8)!.contains("private.caf"))
        let finding=try XCTUnwrap(records.first {$0.table=="daily_findings"})
        XCTAssertNil(finding.payload["pattern"])
        XCTAssertNil(finding.payload["helped"])
        XCTAssertNil(finding.payload["nextAction"])
        try SupabaseSnapshots.restore(records,container:target)
        XCTAssertEqual(try SupabaseSnapshots.capture(target.mainContext), records)
        try SupabaseSnapshots.restore(records,container:target)
        XCTAssertEqual(try target.mainContext.fetchCount(FetchDescriptor<DailyEntry>()),1)
        XCTAssertEqual(try target.mainContext.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()),2)
        let restored=try XCTUnwrap(target.mainContext.fetch(FetchDescriptor<VoiceConversation>()).first)
        XCTAssertEqual(restored.audioName,"")
    }
    func testConflictPreventsAllRestorationAndKeepsLocalWords() throws {
        let source=try database(),target=try database()
        let one=DailyEntry(date:.now); one.journal="Cloud"
        source.mainContext.insert(one)
        source.mainContext.insert(DailyEntry(date:Calendar.current.date(byAdding:.day,value:-1,to:.now)!))
        let local=DailyEntry(date:.now); local.journal="Local"
        target.mainContext.insert(local); try target.mainContext.save()
        let records=try SupabaseSnapshots.capture(source.mainContext)
        XCTAssertThrowsError(try SupabaseSnapshots.restore(records,container:target))
        XCTAssertEqual(try target.mainContext.fetchCount(FetchDescriptor<DailyEntry>()),1)
        XCTAssertEqual(local.journal,"Local")
    }
    func testDevelopmentTalksStayLocalAndScalarChangeChangesDigest() throws {
        let db=try database()
        let s=VoiceConversation(); db.mainContext.insert(s)
        db.mainContext.insert(VoiceTranscriptFragment(conversation:s,eventID:"x",speaker:"user",text:"Development test"))
        let e=DailyEntry(date:.now); e.rating=nil; db.mainContext.insert(e)
        let first=try SupabaseSnapshots.capture(db.mainContext)
        XCTAssertEqual(first.count,1)
        e.rating=0
        let second=try SupabaseSnapshots.capture(db.mainContext)
        XCTAssertNotEqual(try SupabaseBackup.digest(first[0]),try SupabaseBackup.digest(second[0]))
        XCTAssertEqual(try SupabaseBackup.digest(second[0]),try SupabaseBackup.digest(second[0]))
    }
    func testFourPillarResponseDecodesWithoutInventedSections() throws {
        let p=try JSONDecoder().decode(FindingPayload.self,from:Data(#"{"health":"h","wealth":"w","mood":"m","time":"t"}"#.utf8))
        XCTAssertEqual(p.health,"h"); XCTAssertEqual(p.pattern,"")
        let keys=try JSONSerialization.jsonObject(with:JSONEncoder().encode(p)) as! [String:Any]
        XCTAssertEqual(Set(keys.keys),Set(["health","wealth","mood","time"]))
    }
}
