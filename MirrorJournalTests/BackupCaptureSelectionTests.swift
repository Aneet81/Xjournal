import XCTest
import SwiftData
@testable import MirrorJournal

@MainActor enum BackupArchiveFixture {
    static func populate(_ db:ModelContainer,days:Int=391,fragments:Int=5000)throws {
        var calendar=Calendar(identifier:.gregorian);calendar.timeZone=TimeZone(secondsFromGMT:0)!
        let start=DateKeys.date(forDayKey:"2025-01-01",calendar:calendar)!,c=db.mainContext
        var entries:[DailyEntry]=[],talks:[VoiceConversation]=[]
        for i in 0..<days {
            let date=calendar.date(byAdding:.day,value:i,to:start)!,e=DailyEntry(date:date,calendar:calendar)
            e.journal=String(repeating:"Synthetic archive entry records an ordinary day. ",count:i.isMultiple(of:8) ? 60:8)
            e.wakeUp="7:30";e.bedtime="23:30";e.studyHours="0";e.rating=i%5+1
            c.insert(e);entries.append(e)
        }
        for i in 0..<min(21,days) {
            let e=entries[i],t=VoiceConversation(date:e.date,calendar:calendar);t.isJournalSession=true;t.state="saved";t.applied=true
            c.insert(t);talks.append(t)
            if i<18 {c.insert(VoiceJournalContribution(conversation:t,sections:Data("{}".utf8),userWords:"Synthetic receipt words."))}
        }
        for i in 0..<fragments {
            let t=talks[i%talks.count],f=VoiceTranscriptFragment(conversation:t,eventID:"synthetic-\(i)",speaker:i%3==0 ? "assistant":"user",text:i%2==0 ? "Repeated. ":"Synthetic words. ",startMS:Double(i)*100,endMS:Double(i)*100+50)
            c.insert(f);t.nextSequence += 1
        }
        for e in entries.prefix(4) {c.insert(AIFinding(dayKey:e.dayKey,date:e.date,payload:.init(health:"",wealth:"Synthetic finding",mood:"",time:"")))}
        try c.save()
    }
    static func snapshotWork(_ db:ModelContainer,selection:SupabaseSnapshots.CaptureSelection)throws->[SupabaseRecord] {
        let context=ModelContext(db);context.autosaveEnabled=false
        return try SupabaseSnapshots.captureWithDayHolds(context,selection:selection).records.filter{!["conversations","transcript_fragments"].contains($0.table)}
    }
    static func measurements(_ samples:[Double])->[String:Any] {
        let sorted=samples.sorted()
        return ["samplesMS":samples,"medianMS":sorted[sorted.count/2],"maxMS":sorted.last!]
    }
}
@MainActor final class BackupCaptureSelectionTests:XCTestCase {
    func database()throws->ModelContainer {try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(isStoredInMemoryOnly:true))}
    func identities(_ rows:[SupabaseRecord])->[String:SupabaseRecord] {Dictionary(uniqueKeysWithValues:rows.map{($0.identity,$0)})}
    func testActiveAndReceiptOnlyPayloadsMatchFilteredFullAndLosslessRestore()throws {
        let db=try database();try BackupArchiveFixture.populate(db,days:3,fragments:12)
        let c=db.mainContext,dev=VoiceConversation();c.insert(dev)
        c.insert(VoiceTranscriptFragment(conversation:dev,eventID:"local-dev",speaker:"assistant",text:"Retain local development source."));try c.save()
        let full=try SupabaseSnapshots.capture(c),filtered=full.filter{!["conversations","transcript_fragments"].contains($0.table)}
        let active=try SupabaseSnapshots.captureWithDayHolds(c,selection:.activeBackup)
        let receipts=try SupabaseSnapshots.captureWithDayHolds(c,selection:.contributionReceipts)
        XCTAssertEqual(identities(active.records),identities(filtered));XCTAssertEqual(identities(receipts.records),identities(full.filter{$0.table=="journal_contributions"}))
        for row in active.records {XCTAssertEqual(try SupabaseBackup.digest(row),try SupabaseBackup.digest(XCTUnwrap(filtered.first{$0.identity==row.identity})))}
        let allBefore=try SupabaseSnapshots.capture(c,includeLocalOnly:true)
        _ = try SupabaseSnapshots.captureWithDayHolds(c,selection:.activeBackup)
        XCTAssertEqual(identities(try SupabaseSnapshots.capture(c,includeLocalOnly:true)),identities(allBefore))
        let target=try database();try SupabaseSnapshots.restore(full,container:target)
        XCTAssertEqual(identities(try SupabaseSnapshots.capture(target.mainContext)),identities(full))
        XCTAssertEqual(try c.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()),13)
    }
    func testNarrowCapturePreservesStrongDayPinAndHeldReceiptRules()throws {
        let db=try database(),c=db.mainContext
        let entry=DailyEntry(date:.now),weak=VoiceConversation(date:.now),held=VoiceConversation(date:.now)
        weak.isJournalSession=true;weak.journalDayKey=nil;held.isJournalSession=true
        c.insert(entry);c.insert(weak);c.insert(held)
        c.insert(VoiceJournalContribution(conversation:weak,sections:Data(),userWords:"Synthetic weak source",dayKey:entry.dayKey))
        c.insert(VoiceJournalContribution(conversation:held,sections:Data(),userWords:"Synthetic conflicting source",dayKey:"2000-01-01"));try c.save()
        let active=try SupabaseSnapshots.captureWithDayHolds(c,selection:.activeBackup)
        XCTAssertEqual(weak.journalDayKey,entry.dayKey);XCTAssertEqual(active.heldConversationIDs,[held.id])
        XCTAssertTrue(active.records.contains{$0.table=="journal_contributions" && $0.conversation_key==weak.id.uuidString})
        XCTAssertFalse(active.records.contains{$0.conversation_key==held.id.uuidString})
        for selection in [SupabaseSnapshots.CaptureSelection.full,.contributionReceipts] {
            let report=try SupabaseSnapshots.captureWithDayHolds(c,selection:selection)
            XCTAssertEqual(report.heldConversationIDs,active.heldConversationIDs)
            XCTAssertEqual(identities(report.records.filter{$0.table=="journal_contributions"}),identities(active.records.filter{$0.table=="journal_contributions"}))
        }
        let reopened=ModelContext(db);XCTAssertEqual(try reopened.fetch(FetchDescriptor<VoiceConversation>()).first{$0.id==weak.id}?.journalDayKey,entry.dayKey)
        XCTAssertEqual(try c.fetchCount(FetchDescriptor<VoiceJournalContribution>()),2)
    }
    func testNarrowCaptureDoesNotEncodeExcludedInvalidRawFields()throws {
        let db=try database();try BackupArchiveFixture.populate(db,days:1,fragments:1)
        let fragment=try XCTUnwrap(db.mainContext.fetch(FetchDescriptor<VoiceTranscriptFragment>()).first)
        fragment.startMS = .infinity;try db.mainContext.save()
        XCTAssertThrowsError(try SupabaseSnapshots.capture(db.mainContext))
        XCTAssertNoThrow(try SupabaseSnapshots.captureWithDayHolds(db.mainContext,selection:.activeBackup))
        XCTAssertNoThrow(try SupabaseSnapshots.captureWithDayHolds(db.mainContext,selection:.contributionReceipts))
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()),1)
    }
    func testRepresentativePersistentArchiveSnapshotAndDigestBenchmark()throws {
        let folder=FileManager.default.temporaryDirectory.appending(path:"hang-benchmark-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true);defer{try? FileManager.default.removeItem(at:folder)}
        let db=try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(url:folder.appending(path:"synthetic.store")))
        try BackupArchiveFixture.populate(db)
        var before:[Double]=[],after:[Double]=[],bootstrap:[Double]=[]
        var expected:[String:SupabaseRecord]=[:]
        for i in 0..<5 {
            for selection in [SupabaseSnapshots.CaptureSelection.full,.activeBackup,.contributionReceipts] {
                let start=ProcessInfo.processInfo.systemUptime
                let rows=try BackupArchiveFixture.snapshotWork(db,selection:selection)
                for row in rows {_ = try SupabaseBackup.digest(row)}
                let elapsed=(ProcessInfo.processInfo.systemUptime-start)*1000
                switch selection {
                case .full:before.append(elapsed);expected=identities(rows)
                case .activeBackup:after.append(elapsed);XCTAssertEqual(identities(rows),expected)
                case .contributionReceipts:bootstrap.append(elapsed);XCTAssertTrue(rows.allSatisfy{$0.table=="journal_contributions"})
                }
            }
            XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()),5000,"iteration \(i)")
        }
        let summary:[String:Any]=["fixture":"synthetic persistent SQLite; 391 days, 21 sessions, 5000 fragments, 18 receipts, 4 findings","measurement":"fresh ModelContext per sample, capture + selected payload digests on MainActor; not cold filesystem/device/network timing","beforeFullThenFilter":BackupArchiveFixture.measurements(before),"activeBackup":BackupArchiveFixture.measurements(after),"receiptOnly":BackupArchiveFixture.measurements(bootstrap),"retainedRawFragments":5000,"activeRecords":expected.count]
        let data=try JSONSerialization.data(withJSONObject:summary,options:[.sortedKeys]);print("HANG_BENCHMARK "+String(decoding:data,as:UTF8.self))
        let artifact=XCTAttachment(data:data,uniformTypeIdentifier:"public.json");artifact.name="Synthetic archive snapshot benchmark";artifact.lifetime = .keepAlways;add(artifact)
    }
}
