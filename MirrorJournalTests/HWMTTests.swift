import XCTest
import SwiftData
@testable import MirrorJournal

@MainActor final class HWMTTests: XCTestCase {
    let now = ISO8601DateFormatter().date(from: "2026-11-07T02:00:00Z")!
    let day = "2026-11-06"
    let owner = "account:55555555-5555-4555-8555-555555555555"
    var folders: [URL] = []; var names: [String] = []
    override func tearDown() { for f in folders { try? FileManager.default.removeItem(at: f) }; for n in names { UserDefaults.standard.removePersistentDomain(forName: n) }; super.tearDown() }
    func session(_ texts: [(String,String)], state: String = "ended", minute: Int = 0) -> TurnSession {
        let id=UUID().uuidString, start=now.addingTimeInterval(Double(minute*60-600))
        return .init(conversationID: id, dayKey: day, timeZone: "America/New_York", startedAt: start,
            endedAt: state == "capturing" ? nil : now, state: state, revision: 2,
            turns: texts.enumerated().map { i,p in
                .init(id: id+":\(i)",sessionID:id,speaker:p.0,startMS:Double(i*10),endMS:Double(i*10+20),receivedAt:start,
                      text:p.1,sourceEventIDs:[],interrupted:state == "interrupted",completion:state == "capturing" ? "provisional" : "session_closed",changedAtRevision:2)
            })
    }
    func words(_ n: Int) -> String { Array(repeating: "work",count:n).joined(separator:" ") + "." }
    func state() -> HWMT.State { .init(owner:owner,legacy:HWMT.empty) }
    func answer(_ job: HWMT.Job, text: String = "The user reported sustained work.") throws -> HWMT.Answer {
        let user=try XCTUnwrap(job.excerpts.first { $0.source.isNew && $0.source.speaker == "user" })
        return .init(findings:[.init(pillar:.wealth,text:text,evidence:[.init(sourceID:user.source.id,quote:user.text)],replaces:[])])
    }
    func database(_ durable: Bool = false) throws -> ModelContainer {
        let config: ModelConfiguration
        if durable {
            let path=FileManager.default.temporaryDirectory.appending(path:"hwmt-"+UUID().uuidString);folders.append(path)
            try FileManager.default.createDirectory(at:path,withIntermediateDirectories:true)
            config=ModelConfiguration(url:path.appending(path:"test.store"))
        } else { config=ModelConfiguration(isStoredInMemoryOnly:true) }
        return try ModelContainer(for:VoiceDatabase.schema,configurations:config)
    }
    func defaults() -> UserDefaults {
        let n="hwmt-tests-"+UUID().uuidString;names.append(n);let d=UserDefaults(suiteName:n)!
        d.set(now.addingTimeInterval(-86400),forKey:"hwmt-start."+owner);return d
    }
    func load(_ db: ModelContainer) throws -> (AIFinding,HWMT.State) {
        let c=ModelContext(db),f=try XCTUnwrap(c.fetch(FetchDescriptor<AIFinding>()).first)
        return (f,try JSONDecoder().decode(HWMT.State.self,from:XCTUnwrap(f.hwmtState)))
    }
    func testShortSessionsAggregateOnlyNewUserWordsAndKeepBothSpeakersContext() throws {
        let one=session([("user",words(450)),("assistant",words(300))])
        let two=session([("user",words(350))],minute:1)
        XCTAssertNil(try HWMT.next(sessions:[one,two],state:state(),threshold:1200,now:now))
        let three=session([("user",words(425)),("assistant","Was working late enjoyable or exhausting?"),("user","I felt tired rather than fulfilled.")],minute:2)
        let job=try XCTUnwrap(HWMT.next(sessions:[one,two,three],state:state(),threshold:1200,now:now))
        XCTAssertGreaterThanOrEqual(job.userWords,1205);XCTAssertLessThan(job.userWords,1300)
        XCTAssertTrue(job.excerpts.contains { $0.source.speaker == "assistant" && $0.text.contains("exhausting") })
        let data=try HWMTRequest.body(job),s=String(decoding:data,as:UTF8.self)
        XCTAssertTrue(s.contains("ASSISTANT"));XCTAssertTrue(s.contains("never proof"));XCTAssertTrue(s.contains("NEW USER EVIDENCE"))
        var st=state();st.batches=[try HWMT.commit(answer(job),job:job,now:now)]
        XCTAssertNil(try HWMT.next(sessions:[one,two,three],state:st,threshold:1200,now:now))
        XCTAssertEqual(Set(job.excerpts.filter { $0.source.isNew }.map(\.source.sessionID)).count,3)
    }
    func testLongActiveStoryNeverAnalyzesUntilActualEndThenIncludesFullDialogue() throws {
        var s=session([("assistant","Tell me the complete story."),("user",words(1500)),("assistant","Was working late satisfying?"),("user","No, I was tired and wanted to rest.")],state:"capturing")
        XCTAssertNil(try HWMT.next(sessions:[s],state:state(),threshold:1200,now:now))
        XCTAssertNil(try HWMT.next(sessions:[s],state:state(),threshold:1200,now:now.addingTimeInterval(3*86400)))
        s.state="ended";s.endedAt=now
        let job=try XCTUnwrap(HWMT.next(sessions:[s],state:state(),threshold:1200,now:now))
        XCTAssertGreaterThan(job.userWords,1500);XCTAssertTrue(job.contextComplete);XCTAssertFalse(job.continues)
        XCTAssertEqual(job.excerpts.map(\.text),s.turns.map(\.text))
        XCTAssertEqual(job.excerpts.map{$0.source.speaker},s.turns.map(\.speaker))
    }
    func testDayEndBelowThresholdUsesPinnedZoneNotReceivingCalendarAndSurvivesDelay() throws {
        let s=session([("user","I worked late and felt tired")])
        XCTAssertNil(try HWMT.next(sessions:[s],state:state(),threshold:1200,now:now))
        let midnight=ISO8601DateFormatter().date(from:"2026-11-07T05:01:00Z")!
        let job=try XCTUnwrap(HWMT.next(sessions:[s],state:state(),threshold:1200,now:midnight.addingTimeInterval(86400)))
        XCTAssertEqual(job.reason,"local_day_remainder");XCTAssertEqual(job.day,day)
        XCTAssertEqual(job.id,try HWMT.next(sessions:[s],state:state(),threshold:1200,now:midnight)?.id)
    }
    func testLongUnicodeInputsRemainBoundedAndCoverageDoesNotSkipOmittedWords() throws {
        let s=session([("user",String(repeating:"我 worked late. 🙂 ",count:1200))]);var st=state();var used=0
        for _ in 0..<50 {
            guard let job=try HWMT.next(sessions:[s],state:st,threshold:1,now:now,inputBudget:3000) else { break }
            XCTAssertLessThanOrEqual(job.excerpts.filter { $0.source.isNew }.reduce(0){$0+$1.text.utf8.count},3000)
            XCTAssertTrue(HWMT.valid(job.excerpts.map(\.source),sessions:[s]))
            used += job.excerpts.filter { $0.source.isNew }.reduce(0){$0+$1.text.utf8.count}
            st.batches.append(try HWMT.commit(.init(findings:[]),job:job,now:now))
        }
        XCTAssertEqual(used,s.turns[0].text.utf8.count)
    }
    func testEvidenceCannotUseAssistantOrInventQuotesAndLaterContextCanExplicitlyRefine() throws {
        let s=session([("user",words(1210)),("assistant","You must be happy.")])
        let job=try XCTUnwrap(HWMT.next(sessions:[s],state:state(),threshold:1200,now:now))
        let agent=try XCTUnwrap(job.excerpts.first { $0.source.speaker == "assistant" })
        XCTAssertThrowsError(try HWMT.commit(.init(findings:[.init(pillar:.mood,text:"Happy",evidence:[.init(sourceID:agent.source.id,quote:agent.text)],replaces:[])]),job:job,now:now))
        var invalid=try answer(job);invalid.findings[0].evidence[0].quote="invented";XCTAssertThrowsError(try HWMT.commit(invalid,job:job,now:now))
        let first=try HWMT.commit(answer(job),job:job,now:now);var st=state();st.batches=[first]
        let second=session([("assistant","Was it fulfilling?"),("user",words(1210)+" I was only tired.")],minute:2)
        let next=try XCTUnwrap(HWMT.next(sessions:[s,second],state:st,threshold:1200,now:now));var refinement=try answer(next,text:"Work was later clarified as tiring.");refinement.findings[0].replaces=[first.findings[0].id]
        st.batches.append(try HWMT.commit(refinement,job:next,now:now))
        XCTAssertEqual(st.batches.count,2);XCTAssertEqual(st.claims.count,1);XCTAssertEqual(st.payload.wealth,"Work was later clarified as tiring.")
        refinement.findings[0].pillar = .mood;XCTAssertThrowsError(try HWMT.commit(refinement,job:next,now:now))
        XCTAssertTrue(try HWMT.commit(.init(findings:[]),job:next,now:now).findings.isEmpty)
    }
    func testPendingNetworkFailureReopenRetryAndNoDuplicateEarlierFinding() async throws {
        let db=try database(true),d=defaults();let s=session([("user",words(1210))]);var attempts:[String]=[]
        let logFolder=FileManager.default.temporaryDirectory.appending(path:"hwmt-diagnostics-"+UUID().uuidString);folders.append(logFolder)
        let diagnostics=AppDiagnostics(directory:logFolder,defaults:d,now:{self.now});diagnostics.bindOwner(owner)
        let failed=HWMTAnalysis(defaults:d,analyze:{ job in attempts.append(job.id);throw URLError(.notConnectedToInternet) },diagnostics:diagnostics)
        failed.configure(container:db,scope:{self.owner},permit:{"generation1"},sources:{[s]});await failed.pump(now:now)
        let before=try load(db);XCTAssertNotNil(before.1.pending);XCTAssertTrue(before.1.batches.isEmpty)
        let reopened=try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(url:try XCTUnwrap(db.configurations.first).url))
        let retry=HWMTAnalysis(defaults:d,analyze:{ job in attempts.append(job.id);return try self.answer(job) },diagnostics:diagnostics)
        retry.configure(container:reopened,scope:{self.owner},permit:{"generation1"},sources:{[s]});await retry.pump(now:now.addingTimeInterval(200))
        let after=try load(reopened);XCTAssertNil(after.1.pending);XCTAssertEqual(after.1.batches.count,1);XCTAssertEqual(Set(attempts).count,1)
        await retry.pump(now:now.addingTimeInterval(400));XCTAssertEqual(attempts.count,2)
        XCTAssertEqual(try load(db).1.batches.count,1)
        let events=await diagnostics.snapshot(owner:owner)
        XCTAssertEqual(events.records.map(\.event),[.hwmtStarted,.hwmtFailed,.hwmtStarted,.hwmtSaved])
        XCTAssertEqual(events.records[1].failure,.network)
        XCTAssertTrue(events.records.allSatisfy{$0.sessionID?.uuidString==s.conversationID})
    }
    func testDurableSaveMustPrecedeNetworkAndResultSaveFailureKeepsReceiptPending() async throws {
        let db=try database(),d=defaults();let s=session([("user",words(1210))]);var calls=0
        let blocked=HWMTAnalysis(defaults:d,analyze:{ job in calls += 1;return try self.answer(job) },save:{_ in throw CocoaError(.fileWriteOutOfSpace)})
        blocked.configure(container:db,scope:{self.owner},permit:{"g1"},sources:{[s]});await blocked.pump(now:now);XCTAssertEqual(calls,0)
        var saves=0
        let runner=HWMTAnalysis(defaults:d,analyze:{ job in calls += 1;return try self.answer(job) },save:{ c in saves += 1;if saves==2 { throw CocoaError(.fileWriteOutOfSpace) };try c.save() })
        runner.configure(container:db,scope:{self.owner},permit:{"g1"},sources:{[s]});await runner.pump(now:now)
        XCTAssertTrue(try load(db).1.batches.isEmpty);XCTAssertNotNil(try load(db).1.pending)
        await runner.pump(now:now.addingTimeInterval(200));XCTAssertEqual(try load(db).1.batches.count,1)
    }
    func testLateAppendIsNewButCorrectionHoldsAndReviewedReplacementPreservesAudit() async throws {
        let db=try database(),d=defaults();var sessions=[session([("user",words(1210))])]
        let runner=HWMTAnalysis(defaults:d,analyze:{ try self.answer($0) });runner.configure(container:db,scope:{self.owner},permit:{"g1"},sources:{sessions})
        await runner.pump(now:now);let old=try load(db).0.wealth
        sessions[0].turns[0].text += " I felt tired.";sessions[0].revision += 1
        await runner.pump(now:now.addingTimeInterval(1));XCTAssertEqual(try load(db).1.batches.count,1) // Tail remains under threshold.
        sessions[0].turns[0].text="Actually I rested. "+words(1210);sessions[0].revision += 1
        await runner.pump(now:now.addingTimeInterval(2));XCTAssertTrue(try load(db).1.reviewRequired);XCTAssertEqual(try load(db).0.wealth,old)
        try runner.reviewChangedSource(day:day,now:now);await runner.pump(now:now.addingTimeInterval(3))
        let fixed=try load(db);XCTAssertEqual(fixed.1.batches.count,2);XCTAssertEqual(fixed.1.displayEpoch,1);XCTAssertFalse(fixed.1.reviewRequired)
        XCTAssertEqual(fixed.1.claims.count,1)
    }
    func testAccountOrSourceChangesDuringAwaitCannotCommitOrConsumeWords() async throws {
        for changeOwner in [false,true] {
            let db=try database(),d=defaults();var sessions=[session([("user",words(1210))])];var scope:String?=owner
            let runner=HWMTAnalysis(defaults:d,analyze:{ job in
                if changeOwner { scope=nil } else { sessions[0].turns[0].text="changed";sessions[0].revision += 1 }
                return try self.answer(job)
            });runner.configure(container:db,scope:{scope},permit:{scope},sources:{sessions});await runner.pump(now:now)
            let kept=try load(db).1;XCTAssertTrue(kept.batches.isEmpty);XCTAssertNotNil(kept.pending)
            if !changeOwner { XCTAssertTrue(kept.reviewRequired) }
        }
    }
    func testShortEnrollmentAndCompletedBatchBackupRestoreHaveNoPendingPrompt() async throws {
        let db=try database(),d=defaults();var s=session([("user","I was tired.")]);var calls=0
        let runner=HWMTAnalysis(defaults:d,analyze:{ job in calls += 1;return try self.answer(job) });runner.configure(container:db,scope:{self.owner},permit:{"g1"},sources:{[s]})
        await runner.pump(now:now);XCTAssertEqual(calls,0);XCTAssertEqual(try load(db).1.enrolledSessions,[s.conversationID])
        s.turns[0].text=words(1210);s.revision += 1;await runner.pump(now:now)
        let finding=try load(db).0,b=try FindingBackup(finding);XCTAssertEqual(b.hwmt?.batches.count,1);XCTAssertNil(b.hwmt?.pending)
        let row=try SupabaseRecord.make("daily_findings",day,day:day,value:b);let restored=try database();try SupabaseSnapshots.restore([row],container:restored)
        XCTAssertEqual(try load(restored).1.batches,b.hwmt?.batches);XCTAssertEqual(try load(restored).0.wealth,finding.wealth)
        var pending=try load(db).1;pending.pending=try HWMT.next(sessions:[session([("user",words(120))],minute:2)],state:pending,threshold:1200,now:now)
        finding.hwmtState=try JSONEncoder().encode(pending)
        let sanitized=try FindingBackup(finding);XCTAssertNil(sanitized.hwmt?.pending);XCTAssertTrue(sanitized.hwmt?.heldJobs.isEmpty == true)
    }
    func testProspectiveEnrollmentDoesNotChargeForOldDevelopmentHistory() async throws {
        let db=try database(),d=defaults();d.set(now,forKey:"hwmt-start."+owner);var calls=0
        let runner=HWMTAnalysis(defaults:d,analyze:{ job in calls += 1;return try self.answer(job) });let old=session([("user",words(120))]);runner.configure(container:db,scope:{self.owner},permit:{"g1"},sources:{[old]});await runner.pump(now:now)
        XCTAssertEqual(calls,0);XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<AIFinding>()),0)
    }
    func testManyTinySessionsAndContinuationContextAreBoundedWithoutDroppingPendingSpeech() throws {
        let tiny=(0..<110).map { session([("user","Work.")],minute:$0) }
        let first=try XCTUnwrap(HWMT.next(sessions:tiny,state:state(),threshold:1200,now:now.addingTimeInterval(3*86400)))
        XCTAssertEqual(first.excerpts.filter { $0.source.isNew }.count,110)
        XCTAssertEqual(first.userWords,110)
        XCTAssertTrue(first.contextComplete)
        var st=state();st.batches=[try HWMT.commit(.init(findings:[]),job:first,now:now)]
        XCTAssertEqual(try HWMT.coverage(st).count,110)
        let long=session([("user",words(2000))]);let a=try XCTUnwrap(HWMT.next(sessions:[long],state:state(),threshold:1200,now:now,inputBudget:8000))
        var nextState=state();nextState.batches=[try HWMT.commit(.init(findings:[]),job:a,now:now)];nextState.continuationTarget=a.goal
        let b=try XCTUnwrap(HWMT.next(sessions:[long],state:nextState,threshold:1200,now:now,inputBudget:8000))
        XCTAssertTrue(b.excerpts.contains { !$0.source.isNew && $0.source.turnID == b.excerpts.first(where: { $0.source.isNew })?.source.turnID })
        XCTAssertTrue(HWMT.valid(b.excerpts.map(\.source),sessions:[long]))
    }
    func testReplacementKeepsEarlierDisplayUntilEveryReviewedRangeHasCompleted() throws {
        let s=session([("user",words(3000))]);var st=state()
        let first=try XCTUnwrap(HWMT.next(sessions:[s],state:st,threshold:1200,now:now))
        st.batches=[try HWMT.commit(answer(first,text:"Earlier finding"),job:first,now:now)]
        st.epoch=1;st.replacementTarget=HWMT.target(sessions:[s])
        let replacement=try XCTUnwrap(HWMT.next(sessions:[s],state:st,threshold:1200,now:now,inputBudget:8000))
        st.batches.append(try HWMT.commit(answer(replacement,text:"Revised finding"),job:replacement,now:now))
        XCTAssertFalse(try HWMT.replacementFinished(st));XCTAssertEqual(st.payload.wealth,"Earlier finding")
        for _ in 0..<40 {
            guard let job=try HWMT.next(sessions:[s],state:st,threshold:1200,now:now,inputBudget:8000) else { break }
            st.batches.append(try HWMT.commit(.init(findings:[]),job:job,now:now))
        }
        XCTAssertTrue(try HWMT.replacementFinished(st));st.displayEpoch=st.epoch;st.replacementTarget=nil
        XCTAssertEqual(st.payload.wealth,"Revised finding");XCTAssertGreaterThan(st.batches.count,2)
    }
    func testRecoveryHoldAndDisabledAnalysisDoNotSendOrConsume() async throws {
        let db=try database(),d=defaults();var s=session([("user",words(1210))],state:"interrupted");s.integrityWarning="Unconfirmed recovery";var calls=0
        let runner=HWMTAnalysis(defaults:d,analyze:{ job in calls += 1;return try self.answer(job) })
        runner.configure(container:db,scope:{self.owner},permit:{"g1"},sources:{[s]});await runner.pump(now:now)
        XCTAssertEqual(calls,0);XCTAssertTrue(runner.status.contains("review"))
        s.integrityWarning=nil;d.set(false,forKey:HWMTAnalysis.enabledKey);await runner.pump(now:now);XCTAssertEqual(calls,0)
        d.set(true,forKey:HWMTAnalysis.enabledKey);await runner.pump(now:now);XCTAssertEqual(calls,1)
    }
    func testBlankJournalParentAndBackupValidationPreserveSourceLinks() async throws {
        let db=try database(),d=defaults(),s=session([("user",words(1210))]);let runner=HWMTAnalysis(defaults:d,analyze:{try self.answer($0)})
        runner.configure(container:db,scope:{self.owner},permit:{"g1"},sources:{[s]});await runner.pump(now:now)
        let c=ModelContext(db),journal=try XCTUnwrap(c.fetch(FetchDescriptor<DailyEntry>()).first)
        XCTAssertEqual(journal.dayKey,day);XCTAssertTrue(journal.userText.isEmpty);XCTAssertNil(journal.rating);XCTAssertFalse(journal.needsCloudSync)
        let finding=try load(db).0;let row=try SupabaseRecord.make("daily_findings",day,day:day,value:try FindingBackup(finding))
        try SupabaseSnapshots.restore([row],container:database())
        var invalid=try FindingBackup(finding);invalid.hwmt?.batches[0].sourceRanges[0].startUTF8 = -1
        let bad=try SupabaseRecord.make("daily_findings",day,day:day,value:invalid)
        XCTAssertThrowsError(try SupabaseSnapshots.restore([bad],container:database()))
    }
    func testSourceChangedWhileLegacyRefreshInFlightCannotOverwriteBatchLedger() throws {
        let db=try database(),entry=DailyEntry(date:now);db.mainContext.insert(entry)
        let finding=AIFinding(dayKey:entry.dayKey,date:entry.date,payload:HWMT.empty);finding.hwmtState=try JSONEncoder().encode(state());db.mainContext.insert(finding);try db.mainContext.save()
        XCTAssertThrowsError(try VoiceReflectionPolicy.save(.init(health:"overwritten",wealth:"",mood:"",time:""),entry:entry,sourceUpdatedAt:entry.updatedAt,context:db.mainContext))
        XCTAssertEqual(finding.health,"")
    }

    func testNoOpPumpDoesNotChangeBackupOrFindingTimestamp() async throws {
        let db=try database(),d=defaults(),s=session([("user",words(1210))]);let runner=HWMTAnalysis(defaults:d,analyze:{try self.answer($0)})
        runner.configure(container:db,scope:{self.owner},permit:{"g1"},sources:{[s]});await runner.pump(now:now)
        let before=try load(db).0;let stamp=before.createdAt;let body=try JSONEncoder().encode(FindingBackup(before))
        await runner.pump(now:now.addingTimeInterval(86400));let after=try load(db).0
        XCTAssertEqual(after.createdAt,stamp)
        let old=try JSONDecoder().decode(FindingBackup.self,from:body);let new=try FindingBackup(after)
        XCTAssertEqual(old.hwmt,new.hwmt);XCTAssertEqual(old.createdAt,new.createdAt)
    }

    func testExact1199And1200ThresholdAndAllEmptyResultAreValid() async throws {
        var s=session([("user",words(1199))]);XCTAssertNil(try HWMT.next(sessions:[s],state:state(),threshold:1200,now:now))
        s.turns[0].text=words(1200)
        XCTAssertEqual(try HWMT.next(sessions:[s],state:state(),threshold:1200,now:now)?.userWords,1200)
        let db=try database(),d=defaults();let runner=HWMTAnalysis(defaults:d,analyze:{_ in .init(findings:[])})
        runner.configure(container:db,scope:{self.owner},permit:{"g1"},sources:{[s]});await runner.pump(now:now)
        let result=try load(db);XCTAssertEqual(result.1.batches.count,1);XCTAssertEqual(result.1.payload,HWMT.empty)
        XCTAssertNil(result.1.pending)
    }
    func testCapacitySplitsAreLinkedAndRetainEverySpeakerByteWithoutClaimingFullContext() throws {
        let s=session([("user",words(60000)),("assistant",words(20000))]);var st=state();var totals:[String:Int]=[:];var chains=Set<String>();var count=0
        while let job=try HWMT.next(sessions:[s],state:st,threshold:1200,now:now) {
            count += 1;XCTAssertLessThan(count,10)
            XCTAssertLessThanOrEqual(try HWMTRequest.body(job).count,HWMT.maxRequestBytes)
            if count>1 { XCTAssertFalse(job.previousBatchIDs.isEmpty);XCTAssertFalse(job.contextComplete) }
            if job.continues { st.continuationTarget=job.goal;XCTAssertFalse(job.contextComplete) }
            chains.insert(try XCTUnwrap(job.chainID))
            for e in job.excerpts where e.source.advances { totals[e.source.turnID,default:0] += e.text.utf8.count }
            st.batches.append(try HWMT.commit(.init(findings:[]),job:job,now:now))
            if let goal=st.continuationTarget { let cursor=try HWMT.coverage(st);if goal.allSatisfy({cursor[$0.slot,default:0] >= $0.endUTF8}) { st.continuationTarget=nil } }
        }
        XCTAssertGreaterThan(count,1);XCTAssertEqual(chains.count,1)
        for turn in s.turns { XCTAssertEqual(totals[turn.id],turn.text.utf8.count) }
    }
    func testActiveSessionPauseAndNewSpeechDuringAnalysisDoNotConsumeNewerStory() async throws {
        let db=try database(),d=defaults();var sources=[session([("user",words(1500))])];var active=true;var calls=0
        let runner=HWMTAnalysis(defaults:d,analyze:{ job in
            calls += 1;sources.append(self.session([("user",self.words(1800))],state:"capturing",minute:2));active=true
            return try self.answer(job)
        })
        runner.configure(container:db,scope:{self.owner},permit:{"g1"},sources:{sources},activity:{active})
        await runner.pump(now:now);XCTAssertEqual(calls,0)
        active=false;await runner.pump(now:now);XCTAssertEqual(calls,1)
        let kept=try load(db).1;XCTAssertEqual(kept.batches.count,1)
        XCTAssertTrue(kept.batches[0].sourceRanges.allSatisfy{$0.sessionID == sources[0].conversationID})
        await runner.pump(now:now.addingTimeInterval(86400));XCTAssertEqual(calls,1)
    }

    func testNoUserDataAndAgentOnlyConversationDoNotTriggerAnalysis() async throws {
        let db=try database(),d=defaults();var sources:[TurnSession]=[];var count=0
        let runner=HWMTAnalysis(defaults:d,analyze:{_ in count += 1;return .init(findings:[])})
        runner.configure(container:db,scope:{self.owner},permit:{"g1"},sources:{sources});await runner.pump(now:now)
        sources=[session([("assistant",words(2000))])];await runner.pump(now:now.addingTimeInterval(3*86400))
        XCTAssertEqual(count,0);XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<AIFinding>()),0)
    }
    func testConfirmedRecoveryRetainsAlternativeCaptionsButCountsSelectedSpeechOnce() throws {
        let db=try database(),folder=FileManager.default.temporaryDirectory.appending(path:"hwmt-recovery-"+UUID().uuidString);folders.append(folder)
        let capture=ConversationTurnCapture(enabled:true,directory:folder.appending(path:"capture"))
        let talk=VoiceConversation(date:now);talk.isJournalSession=true;talk.journalDayKey=day;talk.state="saved";talk.applied=true;talk.closeConfirmed=false;talk.endedAt=now
        db.mainContext.insert(talk);capture.begin(id:talk.id,startedAt:talk.startedAt,dayKey:day)
        let event=try LiveVoiceEvent(data:JSONSerialization.data(withJSONObject:["type":"session.input_transcript.delta","event_id":"u1","delta":"Original live captions."]))
        capture.receive(event,sessionID:talk.id);capture.finish(id:talk.id,confirmed:false)
        let recovered=words(1200);var sections=VoiceJournalSections(organization:.empty,journal:.init(value:recovered,evidence:recovered));sections.sourceKind="recoveredAudio"
        let receipt=VoiceJournalContribution(conversation:talk,sections:try JSONEncoder().encode(sections),userWords:recovered,dayKey:day);db.mainContext.insert(receipt);try db.mainContext.save()
        let voice=VoiceJournalCoordinator(recoveryDirectory:folder.appending(path:"recovery"),turnCapture:capture)
        voice.configure(context:db.mainContext,cloud:CloudSyncCoordinator(),persistence:JournalPersistence())
        let snapshots=try voice.hwmtSources(owner:owner)
        XCTAssertEqual(snapshots.first?.state,"interrupted")
        let job=try XCTUnwrap(HWMT.next(sessions:snapshots,state:state(),threshold:1200,now:now))
        XCTAssertEqual(job.userWords,1200)
        XCTAssertTrue(job.excerpts.contains{$0.source.origin == "alternative_live_caption" && !$0.source.isNew})
        XCTAssertTrue(job.excerpts.contains{$0.source.origin == "confirmed_recovered_audio" && $0.source.isNew && $0.uncertainty.contains("incomplete")})
        let context=try XCTUnwrap(job.excerpts.first{$0.source.origin == "alternative_live_caption"})
        XCTAssertThrowsError(try HWMT.commit(.init(findings:[.init(pillar:.mood,text:"unsupported",evidence:[.init(sourceID:context.source.id,quote:context.text)],replaces:[])]),job:job,now:now))
        try voice.audioRecovery.stopped(id:talk.id,audioName:"synthetic.caf",at:now,interrupted:true)
        XCTAssertNotNil(try voice.hwmtSources(owner:owner).first?.integrityWarning)
        XCTAssertEqual(receipt.userWords,recovered);XCTAssertEqual(capture.snapshots.first?.turns.first?.text,"Original live captions.")
    }
    func testDayEndRequestIsCalendarBasedAndDoesNotPromiseClosedPhoneDelivery() throws {
        var calendar=Calendar(identifier:.gregorian);calendar.timeZone=TimeZone(identifier:"America/New_York")!
        let next=try XCTUnwrap(NightlyBackup.nextHWMTDate(after:now,calendar:calendar));let parts=calendar.dateComponents([.hour,.minute],from:next)
        XCTAssertEqual(parts.hour,0);XCTAssertEqual(parts.minute,1);XCTAssertGreaterThan(next,now)
    }

    func testEndDuringSuspendedAnalysisCoalescesAndDrainsTheNextEndedStory() async throws {
        let db=try database(),d=defaults();var snapshots=[session([("user",words(1210))])]
        var first:CheckedContinuation<Void,Never>?;var calls=0
        let runner=HWMTAnalysis(defaults:d,analyze:{job in
            calls += 1
            if calls==1 { await withCheckedContinuation { first=$0 } }
            return try self.answer(job)
        })
        runner.configure(container:db,scope:{self.owner},permit:{"g1"},sources:{snapshots})
        let task=Task { await runner.pump(now:now) }
        while first == nil { await Task.yield() }
        let second=session([("user",words(1300))],minute:2);snapshots.append(second)
        await runner.pump(now:now.addingTimeInterval(1)) // End arrived while the first immutable request was suspended.
        first?.resume();await task.value
        let end=ContinuousClock.now.advanced(by:.seconds(3))
        while (calls<2 || runner.isRunning) && ContinuousClock.now<end { try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertEqual(calls,2);let saved=try load(db).1;XCTAssertEqual(saved.batches.count,2)
        XCTAssertTrue(saved.batches[1].sourceRanges.contains{$0.sessionID == second.conversationID && $0.isNew})
    }

    func testUnboundDeviceCannotSendOrCreateOwnerlessFindings() async throws {
        let db=try database(),d=defaults(),s=session([("user",words(1500))]);var calls=0
        let runner=HWMTAnalysis(defaults:d,analyze:{job in calls += 1;return try self.answer(job)})
        runner.configure(container:db,scope:{"device"},permit:{"device"},sources:{[s]});await runner.pump(now:now)
        XCTAssertEqual(calls,0);XCTAssertTrue(runner.status.contains("verified journal account"))
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<AIFinding>()),0)
    }

}
