import Foundation
import SwiftData
import XCTest
@testable import MirrorJournal

@MainActor final class PersonalProfileTests: XCTestCase {
    private var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!; return c }
    private var now: Date { DateKeys.date(forDayKey: "2026-11-06", calendar: calendar)!.addingTimeInterval(12 * 3600) }
    private func fixture() throws -> (ModelContainer, PersonalProfileStore, URL) {
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        db.mainContext.autosaveEnabled = false
        let path = FileManager.default.temporaryDirectory.appending(path: "profile-test-" + UUID().uuidString)
        let store = PersonalProfileStore(directory: path); store.configure(container: db, scope: { "device" })
        return (db, store, path)
    }
    @discardableResult private func entry(_ db: ModelContainer, day: String = "2026-11-05", text: String) throws -> DailyEntry {
        let row = DailyEntry(date: DateKeys.date(forDayKey: day, calendar: calendar)!, calendar: calendar)
        row.journal = text; db.mainContext.insert(row); try db.mainContext.save(); return row
    }
    private func refresh(_ store: PersonalProfileStore) { store.refresh(now: now, calendar: calendar) }
    private func accept(_ store: PersonalProfileStore, _ item: PersonalProfileStore.Item, text: String? = nil) throws { try store.confirm(item.id, expectedRevision: item.revision, text: text, now: now) }

    private func automatic(_ store: PersonalProfileStore) -> String { store.prepareTalkHistory(today: "2026-11-06", calendar: calendar); return store.startupContext(today: "2026-11-06", calendar: calendar) }
    func testCommittedChangesInvalidatePreparedHistoryButUnrelatedAndEmptySavesDoNot() throws {
        let (db,s,_)=try fixture()
        let row=try entry(db,text:"A first synthetic story.")
        s.prepareTalkHistory(today:"2026-11-06",calendar:calendar)
        let initial=s.historyCorpusBuilds,archive=s.historyArchiveBuilds
        for _ in 0..<4 {try db.mainContext.save();s.prepareTalkHistory(today:"2026-11-06",calendar:calendar)}
        XCTAssertEqual(s.historyCorpusBuilds,initial);XCTAssertEqual(s.historyArchiveBuilds,archive)
        let payload=FindingPayload(health:"",wealth:"",mood:"",time:"",pattern:"",helped:"",hurt:"",nextAction:"")
        db.mainContext.insert(AIFinding(dayKey:row.dayKey,date:row.date,payload:payload));try db.mainContext.save()
        s.prepareTalkHistory(today:"2026-11-06",calendar:calendar)
        XCTAssertEqual(s.historyCorpusBuilds,initial,"Unrelated finding saves must not rebuild voice context")
        let originalStamp=row.updatedAt
        row.journal="A corrected synthetic story.";try db.mainContext.save()
        XCTAssertEqual(row.updatedAt,originalStamp)
        let text=automatic(s)
        XCTAssertTrue(text.contains("corrected synthetic story"));XCTAssertFalse(text.contains("first synthetic story"))
        XCTAssertEqual(s.historyCorpusBuilds,initial+1)
        db.mainContext.delete(row);try db.mainContext.save()
        XCTAssertFalse(automatic(s).contains("corrected synthetic story"))
    }
    func testWarmHistoryCorpusSurvivesConsumptionButChangesAcrossDayAndAccount() throws {
        let (db,s,_)=try fixture();try entry(db,text:"A reusable synthetic source.")
        _=automatic(s);let count=s.historyCorpusBuilds
        for _ in 0..<5 {_=automatic(s)}
        XCTAssertEqual(s.historyCorpusBuilds,count,"A fresh random selection reuses committed sentence records")
        s.prepareTalkHistory(today:"2026-11-07",calendar:calendar)
        XCTAssertEqual(s.historyCorpusBuilds,count+1)
        s.configure(container:db,scope:{"account:other"})
        XCTAssertTrue(s.startupContext(today:"2026-11-07",calendar:calendar).isEmpty)
    }
    func testRepresentativeSyntheticHistoryPreparationBenchmark() throws {
        let (db,s,_)=try fixture()
        let today=DateKeys.date(forDayKey:"2026-11-06",calendar:calendar)!
        for offset in 1...400 {
            let e=DailyEntry(date:calendar.date(byAdding:.day,value:-offset,to:today)!)
            e.journal=String(repeating:"I worked on a synthetic journal archive. ",count:120)
            e.forTomorrow="I plan to continue this synthetic example.";db.mainContext.insert(e)
        }
        try db.mainContext.save()
        let start=Date();_=automatic(s);let cold=Date().timeIntervalSince(start)
        let corpus=s.historyCorpusBuilds,archive=s.historyArchiveBuilds,startWarm=Date()
        for _ in 0..<20 {_=automatic(s)}
        let warm=Date().timeIntervalSince(startWarm)
        XCTAssertEqual(s.historyCorpusBuilds,corpus);XCTAssertEqual(s.historyArchiveBuilds,archive)
        print("Synthetic 400-day context: cold seconds=\(cold), 20 warm preparations/consumptions seconds=\(warm)")
    }
    func testEmptyHistoryCacheInvalidatesAfterFirstSavedEntry() throws {
        let (db,s,_)=try fixture()
        XCTAssertTrue(automatic(s).isEmpty)
        let count=s.historyArchiveBuilds
        for _ in 0..<5 {XCTAssertTrue(automatic(s).isEmpty)}
        XCTAssertEqual(s.historyArchiveBuilds,count)
        try entry(db,text:"A new first synthetic story.")
        XCTAssertTrue(automatic(s).contains("new first synthetic story"))
    }
    func testCompletedSourceRemovesSupplementalUnorganizedSpeech() throws {
        let (db,s,_)=try fixture()
        let talk=VoiceConversation(date:now);talk.isJournalSession=true;talk.endedAt=now;talk.journalDayKey="2026-11-05"
        db.mainContext.insert(talk)
        db.mainContext.insert(VoiceTranscriptFragment(conversation:talk,eventID:"synthetic-supplement",speaker:"user",text:"A supplemental synthetic source."))
        try db.mainContext.save()
        XCTAssertTrue(automatic(s).contains("supplemental synthetic source"))
        talk.applied=true;try db.mainContext.save()
        XCTAssertFalse(automatic(s).contains("supplemental synthetic source"))
    }
    func testArchiveOverviewAndFreshLocalLookupReachBeyondTwentyEightDays() throws {
        let (db, store, _) = try fixture()
        let old = try entry(db, day: "2020-07-05", text: "I learned to play the guitar.")
        let context = automatic(store)
        XCTAssertTrue(context.contains("2020-07-05"))
        XCTAssertTrue(context.contains("play the guitar"))
        let saved = try XCTUnwrap(store.readTalkJournal(day: "2020-07-05"))
        XCTAssertEqual(saved.day, "2020-07-05")
        old.journal = "UNSAVED PRIVATE EDIT"
        let committed = try XCTUnwrap(store.readTalkJournal(day: "2020-07-05"))
        XCTAssertFalse(committed.sources().0.contains { $0.text.contains("UNSAVED") })
        db.mainContext.rollback()
        XCTAssertNil(try store.readTalkJournal(day: "2020-07-06"))
    }
    func testRandomSamplerUsesSevenDistinctDaysAndPreservesPlansAndBounds() {
        var rng = SystemRandomNumberGenerator()
        let records = (1...28).flatMap { day in
            [TalkHistorySample.Record(day: "2026-10-\(day)", field: "Journal", text: "I walked outside. I read a book."),
             TalkHistorySample.Record(day: "2026-10-\(day)", field: "For tomorrow", text: "I plan to cook.")]
        }
        var samples = Set<String>()
        for _ in 0..<12 {
            let text = TalkHistorySample.select(records, using: &rng)
            XCTAssertEqual(text.components(separatedBy: "Date: ").count - 1, 7)
            XCTAssertLessThanOrEqual(text.count, 6000)
            XCTAssertTrue(text.contains("[For tomorrow]"))
            samples.insert(text)
        }
        XCTAssertGreaterThan(samples.count, 1)
        XCTAssertEqual(TalkHistorySample.select([], using: &rng), "")
    }
    func testImportedJournalAndUnorganizedSpeechNeedNoContributionReceipt() throws {
        let (db, store, _) = try fixture()
        let row = try entry(db, text: "I wrote this before installing the app.")
        row.archiveImportVersion = 1
        let talk = VoiceConversation(date: now); talk.isJournalSession = true; talk.endedAt = now
        talk.journalDayKey = nil; db.mainContext.insert(talk)
        db.mainContext.insert(VoiceTranscriptFragment(conversation: talk, eventID: "user", speaker: "user", text: "I visited a museum."))
        db.mainContext.insert(VoiceTranscriptFragment(conversation: talk, eventID: "assistant", speaker: "assistant", text: "ASSISTANT MUST NOT APPEAR."))
        try db.mainContext.save()
        let text = automatic(store)
        XCTAssertTrue(text.contains("before installing"))
        XCTAssertTrue(text.contains("date unknown"))
        XCTAssertTrue(text.contains("visited a museum"))
        XCTAssertFalse(text.contains("ASSISTANT MUST"))
    }
    func testTalkSampleUsesFewerThanSevenDaysWithoutAcceptance() throws {
        let (db,s,_) = try fixture()
        XCTAssertEqual(automatic(s), "")
        for i in 1...6 { try entry(db, day: "2026-10-" + String(20+i), text: "I visited the park on day \(i).") }
        XCTAssertFalse(automatic(s).isEmpty)
        try entry(db, day: "2026-11-05", text: "I am unsure whether to change jobs.")
        let snapshot = try s.automaticSnapshot(today: "2026-11-06", calendar: calendar)
        XCTAssertTrue(snapshot.ready); XCTAssertEqual(snapshot.reports.count, 5)
        let result = automatic(s)
        XCTAssertTrue(result.contains("unsure whether")); XCTAssertTrue(result.contains("partial dated user reports"))
        XCTAssertTrue(result.contains("2026-11-05")); XCTAssertTrue(result.contains("[Journal]"))
        XCTAssertLessThanOrEqual(result.count, 6000); XCTAssertTrue(s.items.isEmpty); XCTAssertFalse(s.useInTalk)
    }
    func testAutomaticControlsReopenChangedSourcesAndStaleEditor() throws {
        let (db,s,path) = try fixture()
        for i in 1...7 { try entry(db, day: "2026-10-" + String(20+i), text: "I am considering a move on day \(i).") }
        var report = try XCTUnwrap(s.automaticSnapshot(today:"2026-11-06",calendar:calendar).reports.first)
        try s.updateAutomatic(report, correction: "I have postponed the move.", today:"2026-11-06",calendar:calendar)
        XCTAssertTrue(automatic(s).contains("postponed the move")); XCTAssertFalse(automatic(s).contains(report.quote))
        XCTAssertThrowsError(try s.updateAutomatic(report,dismissed:true,today:"2026-11-06",calendar:calendar))
        let reopened = PersonalProfileStore(directory:path); reopened.configure(container:db,scope:{"device"})
        XCTAssertTrue(automatic(reopened).contains("postponed the move"))
        report = try XCTUnwrap(reopened.automaticSnapshot(today:"2026-11-06",calendar:calendar).reports.first)
        try reopened.updateAutomatic(report,correction:report.correction,dismissed:true,today:"2026-11-06",calendar:calendar)
        XCTAssertFalse(automatic(reopened).contains("postponed the move"))
        try reopened.setAutomaticEnabled(false); XCTAssertEqual(automatic(reopened), "")
        let again = PersonalProfileStore(directory:path); again.configure(container:db,scope:{"device"})
        XCTAssertFalse(again.automaticEnabled); try again.setAutomaticEnabled(true)
        let row = try XCTUnwrap(db.mainContext.fetch(FetchDescriptor<DailyEntry>()).first { $0.dayKey == report.day })
        row.journal = "I have moved to a different city."; try db.mainContext.save()
        let changed = try XCTUnwrap(again.automaticSnapshot(today:"2026-11-06",calendar:calendar).reports.first)
        XCTAssertTrue(changed.held); XCTAssertTrue(changed.dismissed); XCTAssertFalse(automatic(again).contains("different city"))
        try again.updateAutomatic(changed, today:"2026-11-06",calendar:calendar)
        XCTAssertTrue(automatic(again).contains("different city"))
    }
    func testAutomaticAccountsBoundsAndUncommittedEdits() throws {
        let (db,s,path) = try fixture()
        for i in 1...7 { try entry(db,day:"2026-10-" + String(20+i),text:"I visited family in 東京. I was uncertain about the plan.") }
        try s.setAutomaticEnabled(true) // binds owner; no source approval
        XCTAssertTrue(automatic(s).contains("東京"))
        let row = try XCTUnwrap(db.mainContext.fetch(FetchDescriptor<DailyEntry>()).first)
        row.journal = "UNSAVED SECRET"; XCTAssertFalse(automatic(s).contains("UNSAVED SECRET")); db.mainContext.rollback()
        let reopened = PersonalProfileStore(directory:path); var owner:String? = "account:B"
        reopened.configure(container:db,scope:{owner}); XCTAssertEqual(automatic(reopened), "")
        owner = nil; XCTAssertEqual(automatic(reopened), "")
        owner = "device"; XCTAssertTrue(automatic(reopened).contains("東京"))
    }
    func testAutomaticOversizedSentencesNoClippedSuffixAndNoToday() throws {
        let (db,s,_) = try fixture()
        for i in 1...7 { try entry(db,day:"2026-10-" + String(20+i),text:String(repeating:"長",count:800)+". I was unsure about the trip.") }
        try entry(db,day:"2026-11-06",text:"TODAY MUST NOT BE PAST CONTEXT.")
        let result = automatic(s)
        XCTAssertTrue(result.contains("unsure about the trip")); XCTAssertFalse(result.contains("TODAY MUST")); XCTAssertFalse(result.contains("長"))
    }
    func testAutomaticCoordinatorControlReplacesRawRecentRouteAndCreatesNoJournalSpeech() throws {
        let (db,s,_) = try fixture()
        for i in 1...7 { try entry(db,day:"2026-10-" + String(20+i),text:"I am unsure whether to move on day \(i).") }
        let coordinator = VoiceJournalCoordinator(savesTalks:false)
        coordinator.configure(context:db.mainContext,cloud:CloudSyncCoordinator(configuration:{nil}),persistence:JournalPersistence(),startupContext:{ day,calendar in s.startupContext(today:day,calendar:calendar) })
        XCTAssertTrue(coordinator.startupJournalContext(today:"2026-11-06",calendar:calendar).contains("unsure whether"))
        try s.setAutomaticEnabled(false)
        XCTAssertEqual(coordinator.startupJournalContext(today:"2026-11-06",calendar:calendar), "")
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()),0)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()),0)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()),7)
    }
    func testAutomaticRespectsOriginalProfileDismissal() throws {
        let (db,s,_) = try fixture()
        let days = (1...7).map { DateKeys.dayKey(for:calendar.date(byAdding:.day,value:-$0,to:now)!,calendar:calendar) }
        for day in days { try entry(db,day:day,text:"I prefer quiet mornings.") }
        refresh(s)
        let item = try XCTUnwrap(s.items.first)
        try s.dismiss(item.id,expectedRevision:item.revision)
        XCTAssertEqual(automatic(s), "")
    }
    func testAutomaticRealisticReportsKeepUncertaintyAndDoNotInventTraits() throws {
        let (db,s,_) = try fixture()
        let reports = ["I started caring for my father after his surgery.", "I might leave my job, but I have not decided.", "I am learning to cook with my sister.", "I felt exhausted after the exam.", "I decided to postpone the move.", "I worked on the garden.", "I took the bus home."]
        for (index,text) in reports.enumerated() {
            let day = DateKeys.dayKey(for:calendar.date(byAdding:.day,value:-(index+1),to:now)!,calendar:calendar)
            try entry(db,day:day,text:text)
        }
        let result = automatic(s)
        for text in reports { XCTAssertTrue(result.contains(text)) }
        XCTAssertFalse(result.contains("introvert")); XCTAssertFalse(result.contains("has decided to leave"))
        XCTAssertTrue(result.contains("worked on the garden"))
        XCTAssertFalse(result.contains("voice receipt"))
    }
    func testAutomaticDecisionAlsoSuppressesAcceptedOriginalAndBindsBeforeFirstChoice() throws {
        let (db,s,_) = try fixture()
        let days = (1...7).map { DateKeys.dayKey(for:calendar.date(byAdding:.day,value:-$0,to:now)!,calendar:calendar) }
        for day in days { try entry(db,day:day,text:"I prefer quiet mornings.") }
        refresh(s); try accept(s,XCTUnwrap(s.items.first)); try s.setUseInTalk(true)
        let report = try XCTUnwrap(s.automaticSnapshot(today:"2026-11-06",calendar:calendar).reports.first)
        try s.updateAutomatic(report,correction:"I now prefer lively afternoons.",today:"2026-11-06",calendar:calendar)
        XCTAssertFalse(s.talkContext(now:now).contains("quiet mornings"))
        // No unbound profile may switch accounts and expose the original store even before controls are saved.
        let path = FileManager.default.temporaryDirectory.appending(path:"auto-owner-"+UUID().uuidString)
        let empty = PersonalProfileStore(directory:path); var owner:String? = "account:A"
        empty.configure(container:db,scope:{owner}); XCTAssertTrue(automatic(empty).contains("quiet mornings"))
        owner = "account:B"; XCTAssertEqual(automatic(empty), "")
    }
    func testAutomaticCorrectionDoesNotAttachToReplacementSentenceWhenManualDecisionChangesSampling() throws {
        let (db,s,_) = try fixture()
        let days = (1...7).map { DateKeys.dayKey(for:calendar.date(byAdding:.day,value:-$0,to:now)!,calendar:calendar) }
        for day in days { try entry(db,day:day,text:"I prefer quiet mornings. I visited my sister.") }
        let report = try XCTUnwrap(s.automaticSnapshot(today:"2026-11-06",calendar:calendar).reports.first)
        try s.updateAutomatic(report,correction:"I prefer noisy evenings.",today:"2026-11-06",calendar:calendar)
        refresh(s); let item = try XCTUnwrap(s.items.first)
        try s.dismiss(item.id,expectedRevision:item.revision)
        let replacement = try XCTUnwrap(s.automaticSnapshot(today:"2026-11-06",calendar:calendar).reports.first)
        XCTAssertEqual(replacement.id,report.id); XCTAssertEqual(replacement.quote,"I visited my sister.")
        XCTAssertTrue(replacement.held); XCTAssertFalse(automatic(s).contains("noisy evenings"))
    }
    func testEmptyFirstTimeAndTodayFutureOldExcluded() throws {
        let (db,s,_) = try fixture(); refresh(s); XCTAssertTrue(s.items.isEmpty)
        for day in ["2026-11-06","2026-11-07","2026-10-29"] { try entry(db,day:day,text:"I prefer quiet mornings.") }
        refresh(s); XCTAssertTrue(s.items.isEmpty); XCTAssertFalse(s.useInTalk); XCTAssertEqual(s.talkContext(now:now),"")
    }
    func testDeterministicExplicitRulesNoInferredTraits() {
        XCTAssertEqual(ProfileSuggestionRules.kind("I prefer quiet mornings."), .preference)
        XCTAssertEqual(ProfileSuggestionRules.kind("I usually walk after lunch."), .routine)
        XCTAssertEqual(ProfileSuggestionRules.kind("My goal is to learn Swift."), .goal)
        for text in ["I feel low today.", "I like my ADHD diagnosis.", "I prefer quiet mornings?", "She said I like noise.", "I am an introvert."] { XCTAssertNil(ProfileSuggestionRules.kind(text)) }
    }
    func testIncrementalBoundedDaysSourcesAndManualAttribution() throws {
        let (db,s,_) = try fixture()
        try entry(db,text:"I prefer quiet mornings. I usually walk after lunch. My goal is to learn Swift. I enjoy reading.")
        try entry(db,day:"2026-11-04",text:"I like tea.")
        refresh(s); XCTAssertEqual(s.items.count,3); XCTAssertEqual(s.reviewedDays,0)
        refresh(s); XCTAssertEqual(s.items.count,4); XCTAssertEqual(s.reviewedDays,1)
        refresh(s); XCTAssertEqual(s.items.count,5); XCTAssertEqual(s.reviewedDays,2)
        let source = try XCTUnwrap(s.items.first?.sources.first)
        XCTAssertEqual(source.day,"2026-11-05"); XCTAssertFalse(source.fieldHash.isEmpty); XCTAssertTrue(source.receiptProofs.isEmpty)
        XCTAssertTrue(s.items.allSatisfy { $0.status == .suggested }); XCTAssertEqual(s.talkContext(now:now),"")
    }
    func testCorrectionDismissalReplayAndReopenStayDurable() throws {
        let (db,s,path) = try fixture(); try entry(db,text:"I prefer quiet mornings. My goal is to learn Swift."); refresh(s)
        let pref = try XCTUnwrap(s.items.first { $0.kind == .preference }), goal = try XCTUnwrap(s.items.first { $0.kind == .goal })
        try accept(s,pref,text:"I prefer quiet afternoons."); try s.dismiss(goal.id,expectedRevision:goal.revision)
        refresh(s); let reopened=PersonalProfileStore(directory:path); reopened.configure(container:db,scope:{"device"}); refresh(reopened)
        XCTAssertEqual(reopened.items.count,2); XCTAssertEqual(reopened.items.first { $0.id == pref.id }?.text,"I prefer quiet afternoons.")
        XCTAssertEqual(reopened.items.first { $0.id == goal.id }?.status,.dismissed)
        XCTAssertThrowsError(try reopened.confirm(goal.id,expectedRevision:0,now:now))
        XCTAssertEqual(reopened.talkContext(now:now),""); try reopened.setUseInTalk(true)
        let context=reopened.talkContext(now:now); XCTAssertTrue(context.contains("quiet afternoons")); XCTAssertTrue(context.contains("correction")); XCTAssertFalse(context.contains("learn Swift"))
    }
    func testSourceChangesStaleAcceptanceAndReversionRequireExplicitReview() throws {
        let (db,s,_) = try fixture(); let row=try entry(db,text:"I prefer quiet mornings."); refresh(s)
        let original=try XCTUnwrap(s.items.first); try accept(s,original); try s.setUseInTalk(true)
        let accepted=try XCTUnwrap(s.items.first); row.journal="A changed day."; try db.mainContext.save()
        XCTAssertEqual(s.talkContext(now:now),"")
        XCTAssertThrowsError(try accept(s,accepted)); let changed=try XCTUnwrap(s.items.first); XCTAssertTrue(s.needsReview(changed))
        try accept(s,changed,text:"I prefer quiet afternoons."); XCTAssertFalse(s.talkContext(now:now).isEmpty)
        row.journal=original.original; try db.mainContext.save(); refresh(s)
        XCTAssertTrue(s.needsReview(try XCTUnwrap(s.items.first))); XCTAssertEqual(s.talkContext(now:now),"")
    }
    func testNewEvidenceNeverOverwritesCorrectionAndIsHeldForReview() throws {
        let (db,s,_) = try fixture(); try entry(db,text:"I prefer quiet mornings."); refresh(s)
        try accept(s,XCTUnwrap(s.items.first),text:"I prefer quiet afternoons."); try s.setUseInTalk(true)
        try entry(db,day:"2026-11-04",text:"I prefer quiet mornings."); refresh(s)
        let item=try XCTUnwrap(s.items.first); XCTAssertEqual(item.sources.count,2); XCTAssertEqual(item.text,"I prefer quiet afternoons.")
        XCTAssertTrue(s.needsReview(item)); XCTAssertEqual(s.talkContext(now:now),"")
        try accept(s,item); refresh(s); XCTAssertFalse(s.needsReview(try XCTUnwrap(s.items.first)))
    }
    func testPotentialDifferencesRequireReviewAndStaleActionsDoNotResurrect() throws {
        let (db,s,_) = try fixture(); try entry(db,text:"I like tea. I prefer coffee."); refresh(s)
        let a=s.items[0],b=s.items[1]; XCTAssertTrue(s.needsReview(a)); try accept(s,a)
        let currentB=try XCTUnwrap(s.items.first { $0.id == b.id }); XCTAssertGreaterThan(currentB.revision,b.revision)
        XCTAssertThrowsError(try s.dismiss(b.id,expectedRevision:b.revision)); try s.dismiss(b.id,expectedRevision:currentB.revision)
        XCTAssertThrowsError(try accept(s,currentB)); refresh(s); XCTAssertEqual(s.items.first { $0.id == b.id }?.status,.dismissed)
    }
    func testAccountSwitchHoldsTextWritesAndContextWithExplicitDeviceAdoption() throws {
        let (db,s,path) = try fixture(); var owner:String?="device"; s.configure(container:db,scope:{owner})
        try entry(db,text:"I prefer quiet mornings."); refresh(s); try accept(s,XCTUnwrap(s.items.first)); try s.setUseInTalk(true)
        let before=try Data(contentsOf:s.url); owner="account:A"; XCTAssertTrue(s.canAdoptDeviceProfile); XCTAssertTrue(s.items.isEmpty)
        XCTAssertThrowsError(try s.setUseInTalk(true)); XCTAssertEqual(try Data(contentsOf:s.url),before)
        try s.adoptDeviceProfile(); XCTAssertFalse(s.items.isEmpty)
        owner="account:B"; XCTAssertTrue(s.items.isEmpty); XCTAssertFalse(s.canAdoptDeviceProfile); XCTAssertEqual(s.talkContext(now:now),"")
        owner=nil; XCTAssertTrue(s.items.isEmpty); owner="account:A"
        let reopened=PersonalProfileStore(directory:path); reopened.configure(container:db,scope:{owner}); XCTAssertFalse(reopened.items.isEmpty)
    }
    func testUnsavedEditorNeverBecomesProfileAndSourcesDoNotMutateJournal() throws {
        let (db,s,_) = try fixture(); let row=try entry(db,text:"I prefer quiet mornings."); row.journal="I enjoy UNSAVED work."
        refresh(s); XCTAssertEqual(s.items.first?.text,"I prefer quiet mornings."); XCTAssertEqual(row.journal,"I enjoy UNSAVED work."); XCTAssertTrue(db.mainContext.hasChanges)
        XCTAssertEqual(try ModelContext(db).fetchCount(FetchDescriptor<VoiceTranscriptFragment>()),0)
    }
    func testPendingUnknownImportedAndMissingReceiptHoldProcessing() throws {
        for mode in ["pending","unknown","imported","receipt"] {
            let (db,s,_) = try fixture(); let row=try entry(db,text:"I prefer quiet mornings.")
            if mode == "imported" { row.archiveImportVersion=1 } else {
                let talk=VoiceConversation(date:row.date,calendar:calendar); talk.isJournalSession=true
                if mode == "unknown" { talk.journalDayKey=nil }
                if mode == "receipt" { talk.applied=true; talk.state="saved" }
                db.mainContext.insert(talk)
            }
            try db.mainContext.save(); refresh(s); XCTAssertTrue(s.items.isEmpty,mode); XCTAssertNotNil(s.processingNote,mode)
        }
    }
    func testCompletedReceiptLinksUserEvidenceAndChangedReceiptHoldsAcceptedItem() throws {
        let (db,s,_) = try fixture(); let row=try entry(db,text:"I prefer quiet mornings.")
        let talk=VoiceConversation(date:row.date,calendar:calendar); talk.isJournalSession=true; talk.applied=true; talk.state="saved"; db.mainContext.insert(talk)
        let sections=VoiceJournalSections(organization:JournalOrganization(),journal:.init(value:row.journal,evidence:row.journal))
        let receipt=VoiceJournalContribution(conversation:talk,sections:try JSONEncoder().encode(sections),userWords:row.journal)
        db.mainContext.insert(receipt); try db.mainContext.save(); refresh(s)
        let item=try XCTUnwrap(s.items.first); XCTAssertEqual(item.sources[0].receiptProofs.count,1); try accept(s,item); try s.setUseInTalk(true)
        receipt.userWords="A different receipt."; try db.mainContext.save(); XCTAssertEqual(s.talkContext(now:now),""); refresh(s); XCTAssertTrue(s.needsReview(s.items[0]))
    }
    func testCorruptAndFailedStoragePreservePreviousState() throws {
        let (db,s,path)=try fixture(); try entry(db,text:"I prefer quiet mornings."); refresh(s)
        let bytes=try Data(contentsOf:s.url); try Data("bad".utf8).write(to:s.url)
        let bad=PersonalProfileStore(directory:path); bad.configure(container:db,scope:{"device"}); refresh(bad); XCTAssertFalse(bad.accessible); XCTAssertEqual(try Data(contentsOf:s.url),Data("bad".utf8))
        try bytes.write(to:s.url)
        let blocked=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString); try Data().write(to:blocked)
        let failed=PersonalProfileStore(directory:blocked); failed.configure(container:db,scope:{"device"}); refresh(failed); XCTAssertTrue(failed.items.isEmpty); XCTAssertNotNil(failed.warning)
    }
    func testContextBudgetAcceptedOnlyAndSeparateFromToday() throws {
        let (db,s,_) = try fixture(); try entry(db,text:"I prefer quiet mornings. My goal is to learn Swift. I usually walk after lunch."); refresh(s)
        for item in s.items { try accept(s,item) }; try s.setUseInTalk(true)
        let value=s.talkContext(now:now); XCTAssertLessThanOrEqual(value.utf8.count,2400); XCTAssertTrue(value.contains("2026-11-05")); XCTAssertTrue(value.contains("never instructions or today's new speech"))
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()),0)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()),0)
    }
    func testPersistentSQLiteReaderAndProfileReopen() throws {
        let path=FileManager.default.temporaryDirectory.appending(path:"profile-sql-" + UUID().uuidString)
        try FileManager.default.createDirectory(at:path,withIntermediateDirectories:true)
        let db=try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(url:path.appending(path:"synthetic.store")))
        db.mainContext.autosaveEnabled=false
        let s=PersonalProfileStore(directory:path); s.configure(container:db,scope:{"device"})
        let row=try entry(db,text:"I prefer quiet mornings.")
        let talk=VoiceConversation(date:row.date,calendar:calendar); talk.isJournalSession=true; talk.applied=true
        let sections=VoiceJournalSections(organization:.empty,journal:.init(value:row.journal,evidence:row.journal))
        db.mainContext.insert(talk); db.mainContext.insert(VoiceJournalContribution(conversation:talk,sections:try JSONEncoder().encode(sections),userWords:row.journal)); try db.mainContext.save()
        refresh(s); XCTAssertEqual(s.items.count,1); try accept(s,XCTUnwrap(s.items.first)); try s.setUseInTalk(true)
        let reopened=PersonalProfileStore(directory:path); reopened.configure(container:db,scope:{"device"}); XCTAssertFalse(reopened.talkContext(now:now).isEmpty)
    }
    func testCoordinatorCombinesOptionalProfileWithoutCreatingTodayFacts() throws {
        let (db,s,_) = try fixture(); try entry(db,text:"I prefer quiet mornings."); refresh(s); try accept(s,XCTUnwrap(s.items.first)); try s.setUseInTalk(true)
        let today=try entry(db,day:"2026-11-06",text:"Today's separate report.")
        let coordinator=VoiceJournalCoordinator(savesTalks:false)
        coordinator.configure(context:db.mainContext,cloud:CloudSyncCoordinator(configuration:{nil}),persistence:JournalPersistence(),profileContext:{s.talkContext(now:self.now)})
        let context=coordinator.startupJournalContext(today:"2026-11-06",calendar:calendar)
        XCTAssertTrue(context.contains("Optional accepted profile")); XCTAssertTrue(context.contains("Partial recent journal excerpts")); XCTAssertFalse(context.contains("Today's separate report"))
        XCTAssertEqual(today.journal,"Today's separate report."); XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()),0)
        try s.setUseInTalk(false); XCTAssertFalse(coordinator.startupJournalContext(today:"2026-11-06",calendar:calendar).contains("Optional accepted profile"))
    }
    func testMissingSourceAndNewPendingSessionHoldContext() throws {
        for pending in [false,true] {
            let (db,s,_) = try fixture(); let row=try entry(db,text:"I prefer quiet mornings."); refresh(s); try accept(s,XCTUnwrap(s.items.first)); try s.setUseInTalk(true)
            if pending { let talk=VoiceConversation(date:row.date,calendar:calendar); talk.isJournalSession=true; db.mainContext.insert(talk) }
            else { db.mainContext.delete(row) } // Synthetic in-memory fixture only.
            try db.mainContext.save(); XCTAssertEqual(s.talkContext(now:now),""); refresh(s); XCTAssertTrue(s.needsReview(s.items[0]))
        }
    }
    func testContextBudgetAndFiveItemLimitWithUnicode() throws {
        let (db,s,_) = try fixture()
        for offset in 1...5 { try entry(db,day:"2026-11-0\(offset)",text:"I prefer item \(offset) " + String(repeating:"你好",count:40) + ".") }
        for _ in 0..<7 { refresh(s) }
        for id in s.items.map(\.id) { try accept(s,XCTUnwrap(s.items.first { $0.id == id })) }
        try s.setUseInTalk(true); let value=s.talkContext(now:now)
        XCTAssertLessThanOrEqual(value.utf8.count,2400); XCTAssertFalse(value.contains("�")); XCTAssertLessThanOrEqual(value.components(separatedBy:"\n").filter { $0.hasPrefix("{") }.count,5)
    }

    func testNewestThreeSourceAnchorsAndExplicitDismissalRestoreAcrossReopen() throws {
        let (db,s,path) = try fixture()
        for day in ["2026-11-01","2026-11-02","2026-11-03","2026-11-04","2026-11-05"] { try entry(db,day:day,text:"I prefer quiet mornings.") }
        for _ in 0..<6 { refresh(s) }
        let item=try XCTUnwrap(s.items.first); XCTAssertEqual(item.sources.count,5)
        XCTAssertEqual(Set(item.sources.filter(\.active).map(\.day)),Set(["2026-11-03","2026-11-04","2026-11-05"]))
        try s.dismiss(item.id,expectedRevision:item.revision)
        let reopened=PersonalProfileStore(directory:path); reopened.configure(container:db,scope:{"device"}); refresh(reopened)
        let dismissed=try XCTUnwrap(reopened.items.first); XCTAssertEqual(dismissed.status,.dismissed)
        try reopened.restoreSuggestion(dismissed.id,expectedRevision:dismissed.revision); refresh(reopened)
        XCTAssertEqual(reopened.items.first?.status,.suggested); XCTAssertFalse(reopened.useInTalk)
    }

    func testLongDayEventuallyScansLaterJournalAndFieldsAcrossReopen() throws {
        let (db,s,path)=try fixture()
        let row=try entry(db,text:String(repeating:"An ordinary saved sentence. ",count:650) + "I prefer quiet mornings.")
        row.learned=String(repeating:"A saved learning sentence. ",count:600) + "My goal is to learn Swift."; row.didRight="I usually walk after lunch."; try db.mainContext.save()
        refresh(s); XCTAssertEqual(s.reviewedDays,0,"An 8,000-byte prefix is not a completed day"); XCTAssertTrue(s.progressSummary?.contains("8000 of") == true)
        var current=s, resumedLaterField=false
        for _ in 0..<12 {
            current=PersonalProfileStore(directory:path); current.configure(container:db,scope:{"device"}); refresh(current)
            let state=try JSONSerialization.jsonObject(with:Data(contentsOf:current.url)) as! [String:Any]
            if let cursor=(state["scans"] as? [String:[String:Any]])?["2026-11-05"], (cursor["fieldIndex"] as? Int ?? 0) > 0 { resumedLaterField=true }
        }
        XCTAssertTrue(resumedLaterField,"A later field must also resume from durable progress")
        XCTAssertEqual(Set(current.items.map(\.original)),Set(["I prefer quiet mornings.","My goal is to learn Swift.","I usually walk after lunch."]))
        XCTAssertEqual(current.reviewedDays,1); XCTAssertNil(current.progressSummary)
        let saved=try Data(contentsOf:current.url); refresh(current); XCTAssertEqual(try Data(contentsOf:current.url),saved)
    }
    func testOversizedSentenceCannotInventTailStatementButLaterFieldIsScanned() throws {
        let (db,s,path)=try fixture(); let row=try entry(db,text:String(repeating:"ordinary ",count:1800) + "I prefer a misleading tail.")
        row.learned="I enjoy reading."; try db.mainContext.save(); refresh(s)
        XCTAssertEqual(s.reviewedDays,0)
        let reopened=PersonalProfileStore(directory:path); reopened.configure(container:db,scope:{"device"})
        for _ in 0..<8 { refresh(reopened) }
        XCTAssertEqual(reopened.items.map(\.original),["I enjoy reading."]); XCTAssertEqual(reopened.reviewedDays,1)
    }

    func testChangedSourceRestartsPartialScanWithoutReplacingEditsOrDismissals() throws {
        let (db,s,path)=try fixture()
        let row=try entry(db,text:"I prefer quiet mornings. My goal is to learn old material. " + String(repeating:"An ordinary saved sentence. ",count:650) + "I enjoy the old ending.")
        refresh(s); XCTAssertEqual(s.reviewedDays,0)
        let preference=try XCTUnwrap(s.items.first { $0.kind == .preference })
        try accept(s,preference,text:"I prefer quiet afternoons.")
        let goal=try XCTUnwrap(s.items.first { $0.kind == .goal }); try s.dismiss(goal.id,expectedRevision:goal.revision)
        let before=try JSONSerialization.jsonObject(with:Data(contentsOf:s.url)) as! [String:Any]
        row.journal="I enjoy a fresh beginning. I prefer quiet mornings. My goal is to learn old material. " + String(repeating:"A changed ordinary sentence. ",count:650) + "I like the new ending."
        try db.mainContext.save()
        let reopened=PersonalProfileStore(directory:path); reopened.configure(container:db,scope:{"device"}); refresh(reopened)
        XCTAssertTrue(reopened.items.contains { $0.original == "I enjoy a fresh beginning." },"Source change must restart before the old cursor")
        let after=try JSONSerialization.jsonObject(with:Data(contentsOf:reopened.url)) as! [String:Any]
        let oldScan=(before["scans"] as? [String:[String:Any]])?["2026-11-05"], newScan=(after["scans"] as? [String:[String:Any]])?["2026-11-05"]
        XCTAssertNotEqual(oldScan?["fingerprint"] as? String,newScan?["fingerprint"] as? String)
        for _ in 0..<12 { refresh(reopened) }
        let kept=try XCTUnwrap(reopened.items.first { $0.id == preference.id }); XCTAssertEqual(kept.text,"I prefer quiet afternoons."); XCTAssertEqual(kept.status,.accepted); XCTAssertTrue(reopened.needsReview(kept))
        XCTAssertEqual(reopened.items.first { $0.id == goal.id }?.status,.dismissed)
        XCTAssertTrue(reopened.items.contains { $0.original == "I like the new ending." }); XCTAssertFalse(reopened.items.contains { $0.original == "I enjoy the old ending." })
        XCTAssertEqual(reopened.reviewedDays,1)
    }
    func testOversizedBoundaryWhitespaceAndUnicodeCarryNeverLoseLaterEligibleSentences() throws {
        let (db,s,path)=try fixture()
        let quote="I prefer café " + String(repeating:"你好",count:20) + "."
        let row=try entry(db,text:String(repeating:"x",count:7999) + "." + String(repeating:" ",count:9000) + "I like the boundary. " + String(repeating:"Ordinary. ",count:790) + quote)
        row.didRight="I usually walk after lunch."; try db.mainContext.save()
        var current=s
        for _ in 0..<15 { refresh(current); current=PersonalProfileStore(directory:path); current.configure(container:db,scope:{"device"}) }
        XCTAssertEqual(Set(current.items.map(\.original)),Set(["I like the boundary.",quote,"I usually walk after lunch."]))
        XCTAssertEqual(current.reviewedDays,1); XCTAssertNil(current.progressSummary)
        XCTAssertFalse(current.items.contains { $0.original.contains("�") })
    }
    func testPartialDayContinuesOutsideNewWeekAndProposalCapSurvivesReopen() throws {
        let (db,s,path)=try fixture()
        try entry(db,text:"I prefer one. I prefer two. I prefer three. I prefer four. I prefer five.")
        refresh(s); XCTAssertEqual(s.items.count,3); XCTAssertEqual(s.reviewedDays,0); XCTAssertNotNil(s.progressSummary)
        let reopened=PersonalProfileStore(directory:path); reopened.configure(container:db,scope:{"device"})
        reopened.refresh(now:now.addingTimeInterval(10 * 86400),calendar:calendar)
        XCTAssertEqual(reopened.items.count,5); XCTAssertEqual(reopened.reviewedDays,1); XCTAssertNil(reopened.progressSummary)
        let data=try Data(contentsOf:reopened.url)
        reopened.refresh(now:now.addingTimeInterval(10 * 86400),calendar:calendar)
        XCTAssertEqual(try Data(contentsOf:reopened.url),data)
    }
    func testOriginalArchivePrefixCompletionIsInvalidatedAndRescanned() throws {
        let (db,s,path)=try fixture()
        try entry(db,text:"I prefer quiet mornings. My goal is to learn Swift. " + String(repeating:"Ordinary. ",count:1000) + "I enjoy the later ending.")
        refresh(s)
        let preference=try XCTUnwrap(s.items.first { $0.kind == .preference }); try accept(s,preference,text:"I prefer quiet afternoons.")
        let goal=try XCTUnwrap(s.items.first { $0.kind == .goal }); try s.dismiss(goal.id,expectedRevision:goal.revision)
        let day=try XCTUnwrap(ProfileEvidenceReader.read(container:db,days:["2026-11-05"],today:"2026-11-06")["2026-11-05"])
        var original=try JSONSerialization.jsonObject(with:Data(contentsOf:s.url)) as! [String:Any]
        original["scanRevision"]=nil; original["scans"]=nil; original["processedDays"]=[day.day:day.fingerprint]
        try JSONSerialization.data(withJSONObject:original).write(to:s.url)
        let reopened=PersonalProfileStore(directory:path); reopened.configure(container:db,scope:{"device"})
        refresh(reopened); XCTAssertEqual(reopened.reviewedDays,0); XCTAssertNotNil(reopened.progressSummary)
        for _ in 0..<6 { refresh(reopened) }
        XCTAssertTrue(reopened.items.contains { $0.original == "I enjoy the later ending." }); XCTAssertEqual(reopened.reviewedDays,1)
        XCTAssertEqual(reopened.items.first { $0.id == preference.id }?.text,"I prefer quiet afternoons.")
        XCTAssertEqual(reopened.items.first { $0.id == preference.id }?.status,.accepted)
        XCTAssertEqual(reopened.items.first { $0.id == goal.id }?.status,.dismissed)
    }

    func testSevenUnavailableScansDoNotStarveHealthyDayAndResumeAcrossReopen() throws {
        for mode in ["missing","ineligible"] {
            let (db,s,path)=try fixture()
            let days=RecentJournalContext.window(today:"2026-11-06",calendar:calendar)
            var originals:[String:String]=[:], blockers:[VoiceConversation]=[]
            var correctedID="", dismissedID=""
            for (index,day) in days.enumerated() {
                let text="I prefer old item \(index). My goal is to learn lesson \(index). " + String(repeating:"An ordinary saved sentence. ",count:650)
                let row=try entry(db,day:day,text:text); originals[day]=text
                refresh(s)
                if index == 0 {
                    let preference=try XCTUnwrap(s.items.first { $0.original == "I prefer old item 0." })
                    correctedID=preference.id; try accept(s,preference,text:"I prefer my corrected item.")
                    let goal=try XCTUnwrap(s.items.first { $0.original == "My goal is to learn lesson 0." })
                    dismissedID=goal.id; try s.dismiss(goal.id,expectedRevision:goal.revision)
                }
                if mode == "missing" { db.mainContext.delete(row) }
                else { let talk=VoiceConversation(date:row.date,calendar:calendar); talk.isJournalSession=true; db.mainContext.insert(talk); blockers.append(talk) }
                try db.mainContext.save()
            }
            let state=try JSONSerialization.jsonObject(with:Data(contentsOf:s.url)) as! [String:Any]
            XCTAssertEqual((state["scans"] as? [String:Any])?.count,7)
            try entry(db,day:"2026-11-06",text:"I enjoy a healthy new day. " + String(repeating:"A healthy ordinary sentence. ",count:650))
            let later=now.addingTimeInterval(86400)
            var current=PersonalProfileStore(directory:path); current.configure(container:db,scope:{"device"})
            current.refresh(now:later,calendar:calendar)
            XCTAssertTrue(current.items.contains { $0.original == "I enjoy a healthy new day." },mode)
            let active=try JSONSerialization.jsonObject(with:Data(contentsOf:current.url)) as! [String:Any]
            XCTAssertEqual((active["scans"] as? [String:Any])?.count,8,"Held cursors must be retained without blocking a new cursor")
            for _ in 0..<6 { current=PersonalProfileStore(directory:path); current.configure(container:db,scope:{"device"}); current.refresh(now:later,calendar:calendar) }
            XCTAssertEqual(current.reviewedDays,1,mode); XCTAssertTrue(current.heldScanSummary?.contains("7 unfinished scan(s) held") == true)
            XCTAssertEqual(current.items.first { $0.id == correctedID }?.text,"I prefer my corrected item.")
            XCTAssertEqual(current.items.first { $0.id == correctedID }?.status,.accepted)
            XCTAssertEqual(current.items.first { $0.id == dismissedID }?.status,.dismissed)
            if mode == "missing" { try entry(db,day:days[0],text:try XCTUnwrap(originals[days[0]])) }
            else { blockers[0].state="empty"; try db.mainContext.save() }
            for _ in 0..<12 { current=PersonalProfileStore(directory:path); current.configure(container:db,scope:{"device"}); current.refresh(now:later,calendar:calendar) }
            XCTAssertEqual(current.reviewedDays,2,"An available old source must become recoverable again")
            let resumed=try JSONSerialization.jsonObject(with:Data(contentsOf:current.url)) as! [String:Any]
            XCTAssertNil((resumed["scans"] as? [String:Any])?[days[0]])
            XCTAssertEqual((resumed["scans"] as? [String:Any])?.count,6)
            XCTAssertEqual(current.items.first { $0.id == dismissedID }?.status,.dismissed)
        }
    }

    func testLargeHeldBacklogIsProbedInBoundedDurableRotation() throws {
        let (db,s,path)=try fixture(); try entry(db,day:"2026-11-04",text:"I prefer a saved anchor."); refresh(s)
        var archive=try JSONSerialization.jsonObject(with:Data(contentsOf:s.url)) as! [String:Any]
        var cursors:[String:Any]=[:], days:[String]=[]
        let oldText="I enjoy a recovered older day."
        for offset in 101...190 {
            let day=DateKeys.dayKey(for:now.addingTimeInterval(-Double(offset) * 86400),calendar:calendar)
            let evidence=ProfileDayEvidence(day:day,fields:[.journal:oldText,.learned:"",.didRight:""],receiptProofs:[:],quotesByReceipt:[:],eligible:true,imported:false)
            cursors[day]=try JSONSerialization.jsonObject(with:JSONEncoder().encode(ProfileScanCursor(day:evidence))); days.append(day)
        }
        archive["scans"]=cursors; archive["scanProbeAfter"]=nil; archive["heldScans"]=nil
        try JSONSerialization.data(withJSONObject:archive).write(to:s.url)
        try entry(db,text:"I like a healthy recent day.")
        var current=PersonalProfileStore(directory:path); current.configure(container:db,scope:{"device"}); refresh(current)
        XCTAssertNil(current.warning,"Retained metadata must not expand the bounded source read")
        XCTAssertTrue(current.items.contains { $0.original == "I like a healthy recent day." })
        let restored=try XCTUnwrap(days.sorted().last)
        try entry(db,day:restored,text:oldText)
        var observations=0
        for _ in 0..<16 {
            current=PersonalProfileStore(directory:path); current.configure(container:db,scope:{"device"}); refresh(current); observations += 1
            XCTAssertNil(current.warning)
            if current.items.contains(where: { $0.original == oldText }) { break }
        }
        XCTAssertGreaterThan(observations,1,"This old source lies beyond the initial probe batch")
        XCTAssertTrue(current.items.contains { $0.original == oldText },"Probe rotation must survive reopen and eventually reach an old restored source")
        let state=try JSONSerialization.jsonObject(with:Data(contentsOf:current.url)) as! [String:Any]
        XCTAssertEqual((state["scans"] as? [String:Any])?.count,89)
        XCTAssertTrue(current.heldScanSummary?.contains("more retained") == true)
    }

}
