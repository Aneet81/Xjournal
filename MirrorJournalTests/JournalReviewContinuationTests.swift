import Foundation
import SwiftData
import XCTest
@testable import MirrorJournal

@MainActor final class JournalReviewContinuationTests: XCTestCase {
    private let day="2026-11-05"
    private var calendar:Calendar { var c=Calendar(identifier:.gregorian);c.timeZone=TimeZone(secondsFromGMT:0)!;return c }
    private func database() throws -> ModelContainer {
        try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
    }
    private func profile(_ db:ModelContainer,owner:String="account:AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA") -> (PersonalProfileStore,URL) {
        let directory=FileManager.default.temporaryDirectory.appending(path:"decision-test-"+UUID().uuidString)
        let store=PersonalProfileStore(directory:directory);store.configure(container:db,scope:{owner});return(store,directory)
    }
    func testDecisionsRestoreReopenReplayCorrectionAndDismissal() throws {
        let db=try database();db.mainContext.autosaveEnabled=false
        let date=DateKeys.date(forDayKey:day,calendar:calendar)!,now=date.addingTimeInterval(86400 + 12 * 3600)
        let entry=DailyEntry(date:date,calendar:calendar);entry.journal="I prefer quiet mornings. I want to learn French."
        db.mainContext.insert(entry);try db.mainContext.save()
        let (source,_)=profile(db);source.refresh(now:now,calendar:calendar)
        let items=source.items;XCTAssertEqual(items.count,2)
        try source.confirm(items[0].id,expectedRevision:items[0].revision,text:"I prefer a quiet start.",now:now)
        let other=try XCTUnwrap(source.items.first{$0.id==items[1].id})
        try source.dismiss(other.id,expectedRevision:other.revision)
        try source.setUseInTalk(true)
        let saved=try XCTUnwrap(source.decisionBackup())
        let encoded=try JSONEncoder().encode(saved)
        let json=try XCTUnwrap(JSONSerialization.jsonObject(with:encoded) as? [String:Any])
        XCTAssertNil(json["timing"]);XCTAssertNil(json["scans"]);XCTAssertNil(json["processedDays"])
        let (target,path)=profile(db)
        try target.restoreDecisions(saved);try target.restoreDecisions(saved)
        XCTAssertEqual(try target.decisionBackup(),saved)
        let reopened=PersonalProfileStore(directory:path);reopened.configure(container:db,scope:{saved.owner})
        XCTAssertEqual(try reopened.decisionBackup(),saved)
        try reopened.revalidate(now:now)
        XCTAssertEqual(try reopened.decisionBackup(),saved) // Derived status/editor revision is rebuilt, not cloud state.
        let dismissed=try XCTUnwrap(reopened.items.first{$0.status == .dismissed})
        try reopened.restoreSuggestion(dismissed.id,expectedRevision:dismissed.revision)
        XCTAssertTrue(try XCTUnwrap(reopened.decisionBackup()).items.contains{$0.id==dismissed.id && $0.status == .suggested})
        XCTAssertThrowsError(try reopened.restoreDecisions(saved))
        XCTAssertNotEqual(try reopened.decisionBackup(),saved)
    }
    func testDecisionOwnerInvalidAndConflictingChoicesRemainIntact() throws {
        let db=try database(), (source,_)=profile(db)
        try source.setAutomaticEnabled(false)
        let saved=try XCTUnwrap(source.decisionBackup())
        let (other,_)=profile(db,owner:"account:BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB")
        XCTAssertThrowsError(try other.restoreDecisions(saved));XCTAssertNil(try other.decisionBackup())
        let (target,_)=profile(db);try target.setUseInTalk(true)
        let original=try target.decisionBackup()
        XCTAssertThrowsError(try target.restoreDecisions(saved));XCTAssertEqual(try target.decisionBackup(),original)
        var invalid=saved;invalid.version=2
        XCTAssertThrowsError(try target.restoreDecisions(invalid))
    }
    func testDecisionFileFailureRetainsPriorStateAndCanRetry() throws {
        let db=try database(),(source,_)=profile(db)
        try source.setAutomaticEnabled(false)
        let value=try XCTUnwrap(source.decisionBackup())
        let path=FileManager.default.temporaryDirectory.appending(path:"profile-write-failure-"+UUID().uuidString)
        let target=PersonalProfileStore(directory:path)
        var owner:String?=nil
        target.configure(container:db,scope:{owner})
        try Data("synthetic obstruction".utf8).write(to:path)
        owner=value.owner
        XCTAssertThrowsError(try target.restoreDecisions(value))
        XCTAssertNil(try target.decisionBackup())
        XCTAssertEqual(try String(contentsOf:path,encoding:.utf8),"synthetic obstruction")
        try FileManager.default.removeItem(at:path)
        try target.restoreDecisions(value)
        XCTAssertEqual(try target.decisionBackup(),value)
    }
    func testBoundedRepresentativeDecisionSnapshotPerformanceAndCache() throws {
        let db=try database(),(store,_)=profile(db)
        let text=String(repeating:"Synthetic preference. ",count:10)
        let source=PersonalProfileStore.Source(id:"source",day:day,field:.journal,quote:text,fieldHash:ProfileDigest.make([text]),receiptProofs:[:])
        let items=(0..<200).map { PersonalProfileStore.Item(id:"item-\($0)",kind:.preference,original:text,text:text,status:.dismissed,sources:[source]) }
        let value=PersonalProfileStore.DecisionBackup(owner:"account:AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA",useInTalk:false,automaticEnabled:false,items:items.sorted{$0.id<$1.id},reviewedPairs:[],automaticOverrides:[:])
        try store.restoreDecisions(value)
        var samples:[Double]=[];var digest:String?
        for _ in 0..<5 {
            let start=CFAbsoluteTimeGetCurrent()
            let record=try XCTUnwrap(store.decisionBackupRecord())
            let next=try SupabaseBackup.digest(record)
            samples.append((CFAbsoluteTimeGetCurrent()-start)*1000)
            if let digest { XCTAssertEqual(next,digest) };digest=next
        }
        let bytes=try JSONEncoder().encode(value).count
        XCTAssertLessThan(bytes,1_048_576)
        print("PROFILE_DECISION_BENCHMARK items=200 bytes=\(bytes) median_ms=\(samples.sorted()[2])")
    }
    private func session(_ id:UUID, offset:TimeInterval = 0) throws -> SupabaseRecord {
        let date=DateKeys.date(forDayKey:day,calendar:calendar)!.addingTimeInterval(offset)
        let capture=ConversationTurnCapture(enabled:true,directory:FileManager.default.temporaryDirectory.appending(path:"read-test-"+UUID().uuidString))
        capture.begin(id:id,startedAt:date,dayKey:day,timeZone:calendar.timeZone)
        for (event,speaker,text,start) in [("a","user","I tried. ",0),("b","user","I tried.",200),("c","assistant","Okay.",100)] {
            capture.receive(try LiveVoiceEvent(data:JSONSerialization.data(withJSONObject:["type":speaker == "user" ? "session.input_transcript.delta":"session.output_transcript.delta","event_id":event,"delta":text,"start_ms":start,"end_ms":start+50]),receivedAt:date),sessionID:id)
        }
        capture.finish(id:id,confirmed:true,at:date.addingTimeInterval(5))
        let raw=try StoredConversation(XCTUnwrap(capture.snapshots.first))
        var row=try SupabaseRecord.make("session_conversations",id.uuidString.lowercased(),day:day,conversation:id.uuidString,value:raw);row.expected_revision=raw.revision;return row
    }
    func testOneReadingContractPreservesTurnsScopesAndUncertainty() throws {
        let id=UUID(uuidString:"FFFFFFFF-FFFF-4FFF-8FFF-FFFFFFFFFFFF")!,second=UUID(uuidString:"AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA")!
        let rows=try [session(second,offset:30),session(id)]
        let daily=try JournalReadResult(memory:DayMemory(day:day,records:rows,issues:[]))
        XCTAssertEqual(daily.sessions.map(\.id),[id.uuidString,second.uuidString])
        let result=try JournalReadResult(memory:DayMemory(day:day,records:rows,issues:[]),sessionID:id)
        XCTAssertEqual(result.sessions.count,1);XCTAssertEqual(result.sessions[0].id,id.uuidString)
        XCTAssertEqual(result.sessions[0].turns.map(\.speaker),["user","assistant","user"])
        XCTAssertEqual(result.sessions[0].turns.map(\.text),["I tried. ","Okay.","I tried."])
        XCTAssertFalse(result.sessions[0].organizationConfirmed)
        XCTAssertTrue(result.issues.contains{ $0.contains("no confirmed organization receipt") })
        XCTAssertTrue(result.localPendingState.contains("unknown"))
        XCTAssertFalse(result.sources.contains{$0.id.contains(second.uuidString)})
        let roundtrip=try JSONDecoder().decode(JournalReadResult.self,from:JSONEncoder().encode(result))
        XCTAssertEqual(roundtrip.sessions[0].turns,result.sessions[0].turns)
        XCTAssertThrowsError(try JournalReadResult(memory:DayMemory(day:day,records:rows,issues:[]),sessionID:UUID()))
    }
    func testReadBudgetFailsWithoutReturningPartialArchive() async throws {
        var calls=0
        do {
            _ = try await DayMemoryReader.read(day:day) { table,_,_,_ in
                calls += 1
                return (0..<501).map { SupabaseRecord(table:table,record_key:String($0),day_key:self.day,payload:[:]) }
            }
            XCTFail("Oversized page accepted")
        } catch { XCTAssertTrue(error.localizedDescription.contains("safe reading limit")) }
        XCTAssertEqual(calls,1)
    }
}
