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
        d.set(now.addingTimeInterval(-86400),forKey:"hwmt-start."+owner);d.set(true,forKey:"hwmt.backendKnown."+owner);return d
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


    func testSourceChangedWhileLegacyRefreshInFlightCannotOverwriteBatchLedger() throws {
        let db=try database(),entry=DailyEntry(date:now);db.mainContext.insert(entry)
        let finding=AIFinding(dayKey:entry.dayKey,date:entry.date,payload:HWMT.empty);finding.hwmtState=try JSONEncoder().encode(state());db.mainContext.insert(finding);try db.mainContext.save()
        XCTAssertThrowsError(try VoiceReflectionPolicy.save(.init(health:"overwritten",wealth:"",mood:"",time:""),entry:entry,sourceUpdatedAt:entry.updatedAt,context:db.mainContext))
        XCTAssertEqual(finding.health,"")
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
        voice.configure(context:db.mainContext,persistence:JournalPersistence())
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





    private func retainJob(_ source: TurnSession, in db: ModelContainer) throws -> HWMT.Job {
        var saved = state()
        let job = try XCTUnwrap(HWMT.next(sessions: [source], state: saved, threshold: 1200, now: now))
        saved.pending = job; saved.enrolledSessions = [source.conversationID]
        let entry = DailyEntry(date: now); entry.dayKey = day
        let finding = AIFinding(dayKey: day, date: now, payload: HWMT.empty)
        finding.hwmtState = try JSONEncoder().encode(saved)
        db.mainContext.insert(entry); db.mainContext.insert(finding); try db.mainContext.save()
        return job
    }
    func testNewPhoneEvidenceNeverCreatesAnotherLocalAnalysisWriter() async throws {
        let db = try database(), d = defaults(), source = session([("user", words(1210))])
        var calls = 0
        let runner = HWMTAnalysis(defaults: d, analyze: { _ in calls += 1; return .init(findings: []) })
        runner.configure(container: db, scope: { self.owner }, permit: { "grant" }, sources: { [source] })
        await runner.pump(now: now)
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<AIFinding>()), 0)
    }
    func testRetainedLocalJobRetriesWithSameIdentityAndDoesNotCreateNewWork() async throws {
        let db = try database(true), d = defaults(), source = session([("user", words(1210))])
        let job = try retainJob(source, in: db)
        var identities: [String] = []
        let failure = HWMTAnalysis(defaults: d, analyze: { job in identities.append(job.id); throw URLError(.notConnectedToInternet) })
        failure.configure(container: db, scope: { self.owner }, permit: { "grant" }, sources: { [source] })
        await failure.pump(now: now)
        XCTAssertEqual(try load(db).1.pending?.id, job.id)
        let recovery = HWMTAnalysis(defaults: d, analyze: { job in identities.append(job.id); return try self.answer(job) })
        recovery.configure(container: db, scope: { self.owner }, permit: { "grant" }, sources: { [source] })
        await recovery.pump(now: now.addingTimeInterval(3600), explicitRetry: true)
        await recovery.pump(now: now.addingTimeInterval(7200))
        XCTAssertEqual(identities, [job.id, job.id])
        XCTAssertEqual(try load(db).1.batches.count, 1)
        XCTAssertNil(try load(db).1.pending)
    }
    func testServerOwnershipHoldsRetainedLocalJobsWithoutLosingThem() async throws {
        let db = try database(), d = defaults(), source = session([("user", words(1210))])
        let job = try retainJob(source, in: db)
        d.set(true, forKey: "hwmt.backendManaged." + owner)
        var calls = 0
        let runner = HWMTAnalysis(defaults: d, analyze: { _ in calls += 1; return .init(findings: []) })
        runner.configure(container: db, scope: { self.owner }, permit: { "grant" }, sources: { [source] })
        await runner.pump(now: now)
        XCTAssertEqual(calls, 0); XCTAssertEqual(try load(db).1.pending?.id, job.id)
    }
    func testLateOwnerChangeCannotApplyARetainedJobResult() async throws {
        let db = try database(), d = defaults(), source = session([("user", words(1210))])
        let job = try retainJob(source, in: db)
        var scope: String? = owner
        let runner = HWMTAnalysis(defaults: d, analyze: { job in scope = nil; return try self.answer(job) })
        runner.configure(container: db, scope: { scope }, permit: { scope }, sources: { [source] })
        await runner.pump(now: now)
        let kept = try load(db).1
        XCTAssertTrue(kept.batches.isEmpty); XCTAssertEqual(kept.pending?.id, job.id)
    }

    func testRetainedShortEnrollmentDrainsAfterDayEndWithoutEnrollingNewSessions() async throws {
        let db = try database(true), d = defaults()
        let retained = session([("user", "I rested.")]), fresh = session([("user", words(1210))], minute: 1)
        var saved = state(); saved.enrolledSessions = [retained.conversationID]
        let finding = AIFinding(dayKey: day, date: now, payload: HWMT.empty)
        finding.hwmtState = try JSONEncoder().encode(saved)
        let entry = DailyEntry(date: now); entry.dayKey = day
        db.mainContext.insert(entry); db.mainContext.insert(finding); try db.mainContext.save()
        var calls = 0
        let runner = HWMTAnalysis(defaults: d, analyze: { job in
            calls += 1
            XCTAssertEqual(Set(job.excerpts.map { $0.source.sessionID }), [retained.conversationID])
            return try self.answer(job)
        })
        runner.configure(container: db, scope: { self.owner }, permit: { "grant" }, sources: { [retained, fresh] })
        XCTAssertTrue(try runner.hasRetainedWork(now: now))
        await runner.pump(now: now.addingTimeInterval(86400))
        await runner.pump(now: now.addingTimeInterval(86400 + 60))
        XCTAssertFalse(try runner.hasRetainedWork(now: now.addingTimeInterval(86400 + 60)))
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(try load(db).1.enrolledSessions, [retained.conversationID])
    }

    func testRetainedJobSaveMustPrecedeNetworkAndFailedResultSaveKeepsItRetryable() async throws {
        let db = try database(), d = defaults(), source = session([("user", words(1210))])
        _ = try retainJob(source, in: db)
        var calls = 0
        let blocked = HWMTAnalysis(defaults: d, analyze: { job in calls += 1; return try self.answer(job) }, save: { _ in throw CocoaError(.fileWriteOutOfSpace) })
        blocked.configure(container: db, scope: { self.owner }, permit: { "grant" }, sources: { [source] })
        await blocked.pump(now: now); XCTAssertEqual(calls, 0)
        var saves = 0
        let runner = HWMTAnalysis(defaults: d, analyze: { job in calls += 1; return try self.answer(job) }, save: { context in
            saves += 1; if saves == 2 { throw CocoaError(.fileWriteOutOfSpace) }; try context.save()
        })
        runner.configure(container: db, scope: { self.owner }, permit: { "grant" }, sources: { [source] })
        await runner.pump(now: now)
        XCTAssertTrue(try load(db).1.batches.isEmpty); XCTAssertNotNil(try load(db).1.pending)
        await runner.pump(now: now.addingTimeInterval(3600), explicitRetry: true)
        XCTAssertEqual(try load(db).1.batches.count, 1)
    }
    func testRetainedJobSourceChangedDuringAwaitCannotConsumeOriginalEvidence() async throws {
        let db = try database(), d = defaults(); var sources = [session([("user", words(1210))])]
        let job = try retainJob(sources[0], in: db)
        let runner = HWMTAnalysis(defaults: d, analyze: { job in
            sources[0].turns[0].text = "Changed source."; sources[0].revision += 1
            return try self.answer(job)
        })
        runner.configure(container: db, scope: { self.owner }, permit: { "grant" }, sources: { sources })
        await runner.pump(now: now)
        let saved = try load(db).1
        XCTAssertTrue(saved.batches.isEmpty); XCTAssertEqual(saved.pending?.id, job.id); XCTAssertTrue(saved.reviewRequired)
    }

    func testHandoverFreezeBlocksLocalDispatchAndSourceReview() async throws {
        let db = try database(), d = defaults(), source = session([("user", words(1210))])
        var calls = 0
        let runner = HWMTAnalysis(defaults: d, analyze: { _ in calls += 1; return .init(findings: []) })
        runner.configure(container: db, scope: { self.owner }, permit: { "grant" }, sources: { [source] })
        try runner.beginHandover()
        _ = try retainJob(source, in: db)
        await runner.pump(now: now)
        XCTAssertEqual(calls, 0)
        XCTAssertThrowsError(try runner.reviewChangedSource(day: day, now: now))
        runner.endHandover()
        d.set(false, forKey: "hwmt.backendKnown." + owner)
        await runner.pump(now: now)
        XCTAssertEqual(calls, 0)
        XCTAssertThrowsError(try runner.reviewChangedSource(day: day, now: now))
    }

    func testCompletedReplacementDoesNotBlockHandoverOrLoseItsPrivateAuditOnRefresh() async throws {
        let db = try database(), d = defaults(), source = session([("user", words(1210))])
        var saved = state(); saved.enrolledSessions = [source.conversationID]
        let old = try XCTUnwrap(HWMT.next(sessions: [source], state: saved, threshold: 1200, now: now))
        saved.heldJobs = [old]; saved.epoch = 1; saved.displayEpoch = 1
        let replacement = try XCTUnwrap(HWMT.next(sessions: [source], state: saved, threshold: 1200, now: now))
        saved.batches = [try HWMT.commit(.init(findings: []), job: replacement, now: now)]
        let finding = AIFinding(dayKey: day, date: now, payload: HWMT.empty)
        finding.hwmtState = try JSONEncoder().encode(saved); db.mainContext.insert(finding); try db.mainContext.save()
        let runner = HWMTAnalysis(defaults: d, analyze: { _ in XCTFail("Completed recovery dispatched AI"); return .init(findings: []) })
        runner.configure(container: db, scope: { self.owner }, permit: { "grant" }, sources: { [source] })
        XCTAssertFalse(try runner.hasRetainedWork(now: now))
        var remote = saved; remote.heldJobs = []
        let restored = try HWMT.retainingLocalRecovery(remote, local: saved, day: day)
        let replayed = try HWMT.retainingLocalRecovery(remote, local: restored, day: day)
        XCTAssertEqual(replayed.heldJobs, [old]); XCTAssertEqual(replayed.batches, remote.batches)
        finding.hwmtState = try JSONEncoder().encode(replayed)
        XCTAssertTrue(try FindingBackup(finding).hwmt?.heldJobs.isEmpty == true)
        XCTAssertEqual(try JSONDecoder().decode(HWMT.State.self, from: XCTUnwrap(finding.hwmtState)).heldJobs, [old])
    }

    func testSameLengthCorrectionCannotBeAdoptedAsAlreadyAnalyzed() async throws {
        let db = try database(), d = defaults(); var source = session([("user", words(1210))])
        var saved = state(); saved.enrolledSessions = [source.conversationID]
        let job = try XCTUnwrap(HWMT.next(sessions: [source], state: saved, threshold: 1200, now: now))
        saved.batches = [try HWMT.commit(.init(findings: []), job: job, now: now)]
        let finding = AIFinding(dayKey: day, date: now, payload: HWMT.empty)
        finding.hwmtState = try JSONEncoder().encode(saved); db.mainContext.insert(finding); try db.mainContext.save()
        let runner = HWMTAnalysis(defaults: d, analyze: { _ in XCTFail("Handover must not issue AI"); return .init(findings: []) })
        runner.configure(container: db, scope: { self.owner }, permit: { "grant" }, sources: { [source] })
        XCTAssertFalse(try runner.hasRetainedWork(now: now))
        let count = source.turns[0].text.utf8.count
        source.turns[0].text = source.turns[0].text.replacingOccurrences(of: "work", with: "rest"); source.revision += 1
        XCTAssertEqual(source.turns[0].text.utf8.count, count)
        XCTAssertTrue(try runner.hasRetainedWork(now: now)); XCTAssertThrowsError(try runner.handoverSources())
    }

}
