import XCTest
import SwiftData
@testable import MirrorJournal

@MainActor final class TypedJournalOrganizationTests:XCTestCase {
    private func fields() -> FullJournalFields {
        .init(wakeUp:"7 AM",studyHours:"2",workHours:"",didRight:"I watered my plant.",learned:"I learned patience.",forTomorrow:"",journal:"I watered my plant.",didWrong:"",bedtime:"",rating:nil)
    }
    private func fixture() throws -> (ModelContainer,DailyEntry) {
        let db=try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        let entry=DailyEntry(date:Calendar.current.date(byAdding:.day,value:-1,to:.now)!)
        db.mainContext.insert(entry);try db.mainContext.save();return (db,entry)
    }
    func testOriginalTypedWordsSurviveOrganizationAndCloudRoundTrip() async throws {
        let (db, entry) = try fixture()
        let words = "  I watered my plant.\nI watered my plant.  "
        XCTAssertTrue(TypedJournalOrganization.save(words,section:.journal,entry:entry,owner:"owner",persist:{(try? db.mainContext.save()) != nil}))
        XCTAssertTrue(TypedJournalOrganization.save("I felt calm.",section:.learned,entry:entry,owner:"owner",persist:{(try? db.mainContext.save()) != nil}))
        let sources = try TypedJournalSource.load(entry.originalTypedSourcesData)
        XCTAssertEqual(sources.map(\.text),[words])
        XCTAssertEqual(Set(sources.map(\.id)).count,1)
        let runner = TypedJournalOrganization()
        await runner.pump(context:db.mainContext,sharingAllowed:{true},scope:{"owner"},stamp:{"lease"},idle:{true},organize:{_ in self.fields()},backup:{})
        XCTAssertEqual(try TypedJournalSource.load(entry.originalTypedSourcesData),sources)
        let snapshot = try JournalBackup(entry)
        let copy = try JSONDecoder().decode(JournalBackup.self,from:JSONEncoder().encode(snapshot))
        let restored = try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        try copy.restore(restored.mainContext);try restored.mainContext.save()
        let row = try XCTUnwrap(restored.mainContext.fetch(FetchDescriptor<DailyEntry>()).first)
        XCTAssertEqual(try TypedJournalSource.load(row.originalTypedSourcesData),sources)
    }

    func testFailedTypedSaveDoesNotCommitOrDuplicateOriginalSource() throws {
        let (db,entry) = try fixture()
        defer { withExtendedLifetime(db) {} }
        XCTAssertFalse(TypedJournalOrganization.save("I rested.",section:.journal,entry:entry,owner:"owner",persist:{false}))
        XCTAssertNil(entry.originalTypedSourcesData)
        XCTAssertTrue(TypedJournalOrganization.save("I rested.",section:.journal,entry:entry,owner:"owner",persist:{true}))
        XCTAssertEqual(try TypedJournalSource.load(entry.originalTypedSourcesData).map(\.text),["I rested."])
    }

    func testYesterdaySavePreservesOriginalOnceAndRollsBackFailedSave() throws {
        let (db,entry) = try fixture()
        defer { withExtendedLifetime(db) {} }
        entry.journal = "  I rested.\nI rested.  "
        XCTAssertThrowsError(try TypedJournalOrganization.saveYesterdayJournal(entry:entry,owner:"owner",persist:{false}))
        XCTAssertNil(entry.originalTypedSourcesData)
        XCTAssertTrue(try TypedJournalOrganization.saveYesterdayJournal(entry:entry,owner:"owner",persist:{true}))
        let originals = try TypedJournalSource.load(entry.originalTypedSourcesData)
        XCTAssertEqual(originals.map(\.text),[entry.journal])
        XCTAssertFalse(try TypedJournalOrganization.saveYesterdayJournal(entry:entry,owner:"owner",persist:{true}))
        XCTAssertEqual(try TypedJournalSource.load(entry.originalTypedSourcesData),originals)
    }

    func testDeniedSharingPreservesAttemptsAndGrantResumesPendingText() async throws {
        let (db, entry) = try fixture()
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let consent = AISharingConsent(url: directory.appending(path: "consent.json"))
        consent.bind("device")
        XCTAssertTrue(TypedJournalOrganization.save("I watered my plant.", section: .journal, entry: entry, owner: "owner", persist: { (try? db.mainContext.save()) != nil }))
        let runner = TypedJournalOrganization(), now = Date.now
        var requests = 0
        for offset in [0.0, 120, 600, 1200] {
            await runner.pump(context: db.mainContext, sharingAllowed: { consent.allowed }, scope: { "owner" }, stamp: { "lease" }, idle: { true }, now: now.addingTimeInterval(offset), organize: { _ in requests += 1; return self.fields() }, backup: {})
        }
        XCTAssertEqual(requests, 0)
        XCTAssertEqual(try TypedJournalOrganization.state(entry).jobs.first?.attempts, 0)
        XCTAssertEqual(entry.journal, "I watered my plant.")
        try consent.choose(true, journalServices: true)
        await runner.pump(context: db.mainContext, sharingAllowed: { consent.allowed }, scope: { "owner" }, stamp: { "lease" }, idle: { true }, now: now.addingTimeInterval(1800), organize: { _ in requests += 1; return self.fields() }, backup: {})
        XCTAssertEqual(requests, 1)
        XCTAssertNil(entry.typedOrganizationData)
        XCTAssertEqual(entry.learned, "I learned patience.")
    }
    func testTodayFirstAdditionRemainsEligibleAfterAnotherAppend() async throws {
        let (db, entry) = try fixture()
        let today = Date.now
        entry.dayKey = DateKeys.dayKey(for: today)
        let persist = { (try? db.mainContext.save()) != nil }
        XCTAssertTrue(TypedJournalOrganization.save("First.", section: .journal, entry: entry,
                                                    owner: "owner", trackJournalVersion: true, persist: persist))
        let state = try TypedJournalOrganization.state(entry)
        XCTAssertEqual(state.savedJournalVersions?.count, 1)
        XCTAssertNotEqual(state.jobs.first?.journalSnapshot, true)
        XCTAssertTrue(TypedJournalOrganization.save("Second.", section: .journal, entry: entry,
                                                    owner: "owner", trackJournalVersion: true, persist: persist))

        let runner = TypedJournalOrganization()
        var sources: [String] = []
        for _ in 0..<2 {
            await runner.pump(context: db.mainContext, sharingAllowed: { true }, scope: { "owner" },
                              stamp: { "lease" }, idle: { true }, organize: { source in
                sources.append(source)
                var result = self.fields()
                result.learned = source == "User: First." ? "First takeaway." : "Second takeaway."
                return result
            }, backup: {})
        }
        XCTAssertEqual(sources, ["User: First.", "User: Second."])
        XCTAssertEqual(entry.journal, "First.\nSecond.")
        XCTAssertEqual(entry.learned, "First takeaway.\nSecond takeaway.")
        XCTAssertTrue(try TypedJournalOrganization.state(entry).jobs.isEmpty)
    }

    func testYesterdaySaveQueuesExistingTextOnceAcrossRetryAndCompletion() async throws {
        let (db, entry) = try fixture()
        entry.journal = "  Existing exact journal.\nI watered my plant.  "
        let persist = { (try? db.mainContext.save()) != nil }
        let save = { try TypedJournalOrganization.saveYesterdayJournal(entry: entry, owner: "owner", persist: persist) }
        XCTAssertTrue(try save())
        XCTAssertFalse(try save())
        let runner = TypedJournalOrganization()
        let now = Date.now
        var calls = 0
        await runner.pump(context: db.mainContext, sharingAllowed: { true }, scope: { "owner" },
                          stamp: { "lease" }, idle: { true }, now: now, organize: { text in
            calls += 1
            XCTAssertEqual(text, "User: " + entry.journal)
            throw URLError(.notConnectedToInternet)
        }, backup: {})
        XCTAssertFalse(try save())
        await runner.pump(context: db.mainContext, sharingAllowed: { true }, scope: { "owner" },
                          stamp: { "lease" }, idle: { true }, now: now.addingTimeInterval(61), organize: { _ in
            calls += 1
            return self.fields()
        }, backup: {})
        XCTAssertFalse(try save())
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(entry.learned, "I learned patience.")
        XCTAssertEqual(entry.journal, "  Existing exact journal.\nI watered my plant.  ")
        XCTAssertTrue(try TypedJournalOrganization.state(entry).jobs.isEmpty)
    }

    func testChangedYesterdaySnapshotAndManualHighlightAreProtected() async throws {
        let (db, entry) = try fixture()
        entry.journal = "Earlier source."
        let persist = { (try? db.mainContext.save()) != nil }
        XCTAssertTrue(try TypedJournalOrganization.saveYesterdayJournal(entry: entry, owner: "owner", persist: persist))
        let runner = TypedJournalOrganization()
        var idle = true
        await runner.pump(context: db.mainContext, sharingAllowed: { true }, scope: { "owner" },
                          stamp: { "lease" }, idle: { idle }, organize: { _ in
            entry.journal += " New version."
            XCTAssertTrue(try TypedJournalOrganization.saveYesterdayJournal(entry: entry, owner: "owner", persist: persist))
            XCTAssertTrue(ManualJournalEdit.recordEdit("learned", entry: entry))
            entry.learned = "My edit."
            idle = false
            return self.fields()
        }, backup: { XCTFail("Old snapshot must not apply") })
        XCTAssertEqual(entry.journal, "Earlier source. New version.")
        XCTAssertEqual(entry.learned, "My edit.")
        idle = true
        await runner.pump(context: db.mainContext, sharingAllowed: { true }, scope: { "owner" },
                          stamp: { "lease" }, idle: { true }, organize: { text in
            XCTAssertEqual(text, "User: Earlier source. New version.")
            return self.fields()
        }, backup: {})
        XCTAssertEqual(entry.learned, "My edit.")
        XCTAssertEqual(entry.didRight, "I watered my plant.")
        XCTAssertTrue(try TypedJournalOrganization.state(entry).jobs.first?.held == true)
    }

    func testExplicitExistingEntryEnrollmentIsOwnerCheckedAndOnlyOnce() async throws {
        let (db,e)=try fixture();e.dayKey="2026-11-11";e.journal="Existing exact journal.";try db.mainContext.save()
        XCTAssertThrowsError(try TypedJournalOrganization.enqueueExistingJournal(entry:e,expectedOwner:"owner",owner:"other",context:db.mainContext))
        XCTAssertNil(e.typedOrganizationData)
        XCTAssertTrue(try TypedJournalOrganization.enqueueExistingJournal(entry:e,expectedOwner:"owner",owner:"owner",context:db.mainContext))
        XCTAssertFalse(try TypedJournalOrganization.enqueueExistingJournal(entry:e,expectedOwner:"owner",owner:"owner",context:db.mainContext))
        var calls=0
        await TypedJournalOrganization().pump(context:db.mainContext,sharingAllowed:{true},scope:{"owner"},stamp:{"lease"},idle:{true},organize:{text in
            calls += 1;XCTAssertEqual(text,"User: Existing exact journal.");return self.fields()
        },backup:{})
        XCTAssertEqual(calls,1);XCTAssertEqual(e.journal,"Existing exact journal.")
        XCTAssertTrue(try TypedJournalOrganization.state(e).jobs.isEmpty)
        XCTAssertFalse(try TypedJournalOrganization.enqueueExistingJournal(entry:e,expectedOwner:"owner",owner:"owner",context:db.mainContext))
    }
    func testSaveFirstThenApplyOnceWithoutReplacingOriginalOrManualScalars() async throws {
        let (db,e)=try fixture();e.wakeUp="Late, maybe 9 AM";e.rating=4
        XCTAssertTrue(TypedJournalOrganization.save("I watered my plant.",section:.journal,entry:e,owner:"owner",persist:{(try? db.mainContext.save()) != nil}))
        XCTAssertEqual(e.journal,"I watered my plant.");XCTAssertTrue(e.learned.isEmpty)
        let runner=TypedJournalOrganization();var calls=0,backups=0
        for _ in 0..<2 {
            await runner.pump(context:db.mainContext,sharingAllowed:{true},scope:{"owner"},stamp:{"lease"},idle:{true},organize:{text in calls += 1;XCTAssertEqual(text,"User: I watered my plant.");return self.fields()},backup:{backups += 1})
        }
        XCTAssertEqual(calls,1);XCTAssertEqual(backups,1)
        XCTAssertEqual(e.journal,"I watered my plant.");XCTAssertEqual(e.learned,"I learned patience.")
        XCTAssertEqual(e.wakeUp,"Late, maybe 9 AM");XCTAssertEqual(e.rating,4)
        XCTAssertNil(e.typedOrganizationData)
        let payload=try JSONSerialization.jsonObject(with:JSONEncoder().encode(JournalBackup(e))) as! [String:Any]
        XCTAssertNil(payload["typedOrganizationData"],"Pending work stays local; cloud carries the journal fields")
    }
    func testFailedSaveDoesNotLeaveTextOrQueuedOperation() throws {
        let (db,e)=try fixture()
        XCTAssertFalse(TypedJournalOrganization.save("Uncommitted",section:.journal,entry:e,owner:"owner",persist:{_ = db.mainContext;return false}))
        XCTAssertTrue(e.journal.isEmpty);XCTAssertNil(e.typedOrganizationData)
    }
    func testOfflineFailureRetainsOriginalRetriesAfterDelayAndDoesNotCrossOwner() async throws {
        let (db,e)=try fixture();let now=Date.now
        XCTAssertTrue(TypedJournalOrganization.save("Original.",section:.journal,entry:e,owner:"owner",persist:{(try? db.mainContext.save()) != nil}))
        let runner=TypedJournalOrganization();var calls=0
        await runner.pump(context:db.mainContext,sharingAllowed:{true},scope:{"other"},stamp:{"lease"},idle:{true},organize:{_ in XCTFail();return self.fields()},backup:{})
        await runner.pump(context:db.mainContext,sharingAllowed:{true},scope:{"owner"},stamp:{"lease"},idle:{false},organize:{_ in XCTFail();return self.fields()},backup:{})
        await runner.pump(context:db.mainContext,sharingAllowed:{true},scope:{"owner"},stamp:{"lease"},idle:{true},now:now,organize:{_ in calls += 1;throw URLError(.notConnectedToInternet)},backup:{})
        XCTAssertEqual(e.journal,"Original.");XCTAssertEqual(try TypedJournalOrganization.state(e).jobs.count,1)
        await runner.pump(context:db.mainContext,sharingAllowed:{true},scope:{"owner"},stamp:{"lease"},idle:{true},now:now,organize:{_ in XCTFail();return self.fields()},backup:{})
        await runner.pump(context:db.mainContext,sharingAllowed:{true},scope:{"owner"},stamp:{"lease"},idle:{true},now:now.addingTimeInterval(61),organize:{_ in calls += 1;return self.fields()},backup:{})
        XCTAssertEqual(calls,2);XCTAssertNil(e.typedOrganizationData)
    }
    func testEditsDuringRequestArePreservedAndChangedOriginalIsHeld() async throws {
        let (db,e)=try fixture()
        XCTAssertTrue(TypedJournalOrganization.save("Original.",section:.journal,entry:e,owner:"owner",persist:{(try? db.mainContext.save()) != nil}))
        let runner=TypedJournalOrganization()
        await runner.pump(context:db.mainContext,sharingAllowed:{true},scope:{"owner"},stamp:{"lease"},idle:{true},organize:{_ in
            e.journal="Corrected by me.";e.learned="My manual correction.";try db.mainContext.save();return self.fields()
        },backup:{XCTFail("Held result must not be applied")})
        XCTAssertEqual(e.journal,"Corrected by me.");XCTAssertEqual(e.learned,"My manual correction.")
        XCTAssertTrue(try XCTUnwrap(TypedJournalOrganization.state(e).jobs.first).held)
        await runner.pump(context:db.mainContext,sharingAllowed:{true},scope:{"owner"},stamp:{"lease"},idle:{true},organize:{_ in XCTFail();return self.fields()},backup:{})
    }
    func testScopeChangeDuringRequestDoesNotApplyToAnotherAccount() async throws {
        let (db,e)=try fixture();var stamp="first"
        XCTAssertTrue(TypedJournalOrganization.save("Original.",section:.journal,entry:e,owner:"owner",persist:{(try? db.mainContext.save()) != nil}))
        await TypedJournalOrganization().pump(context:db.mainContext,sharingAllowed:{true},scope:{"owner"},stamp:{stamp},idle:{true},organize:{_ in stamp="second";return self.fields()},backup:{XCTFail()})
        XCTAssertTrue(e.learned.isEmpty);XCTAssertEqual(try TypedJournalOrganization.state(e).jobs.count,1)
    }
    func testDurableResultSurvivesFailedApplyAndStoreReopenWithoutSecondModelCall() async throws {
        let directory=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:directory)}
        let url=directory.appending(path:"typed.store")
        do {
            let db=try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(url:url))
            let e=DailyEntry(date:.now);db.mainContext.insert(e);try db.mainContext.save()
            XCTAssertTrue(TypedJournalOrganization.save("Original.",section:.journal,entry:e,owner:"owner",persist:{(try? db.mainContext.save()) != nil}))
            var saves=0
            let runner=TypedJournalOrganization(persist:{context in saves += 1;if saves==3 {throw URLError(.cannotWriteToFile)};try context.save()})
            await runner.pump(context:db.mainContext,sharingAllowed:{true},scope:{"owner"},stamp:{"lease"},idle:{true},organize:{_ in self.fields()},backup:{XCTFail()})
            XCTAssertEqual(e.journal,"Original.");XCTAssertTrue(e.learned.isEmpty)
            XCTAssertNotNil(try TypedJournalOrganization.state(e).jobs.first?.result)
        }
        let reopened=try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(url:url))
        let e=try XCTUnwrap(reopened.mainContext.fetch(FetchDescriptor<DailyEntry>()).first)
        let runner=TypedJournalOrganization()
        await runner.pump(context:reopened.mainContext,sharingAllowed:{true},scope:{"owner"},stamp:{"lease"},idle:{true},organize:{_ in XCTFail("Saved result must be reused");return self.fields()},backup:{})
        XCTAssertNil(e.typedOrganizationData);XCTAssertEqual(e.learned,"I learned patience.")
    }
    func testNewAdditionDuringAnalysisIsRetainedAndAppliedIndependently() async throws {
        let (db,e)=try fixture();var calls=0
        var latestInputUpdate=Date.distantPast
        XCTAssertTrue(TypedJournalOrganization.save("First.",section:.journal,entry:e,owner:"owner",persist:{(try? db.mainContext.save()) != nil}))
        await TypedJournalOrganization().pump(context:db.mainContext,sharingAllowed:{true},scope:{"owner"},stamp:{"lease"},idle:{true},organize:{_ in
            calls += 1
            if calls==1 {
                XCTAssertTrue(TypedJournalOrganization.save("Second.",section:.journal,entry:e,owner:"owner",persist:{(try? db.mainContext.save()) != nil}))
                e.updatedAt=Date.now.addingTimeInterval(10);latestInputUpdate=e.updatedAt;try db.mainContext.save()
            }
            var result=self.fields();result.learned=calls==1 ? "First lesson.":"Second lesson.";return result
        },backup:{})
        XCTAssertEqual(e.journal,"First.\nSecond.");XCTAssertEqual(e.learned,"First lesson.\nSecond lesson.")
        XCTAssertEqual(calls,2);XCTAssertNil(e.typedOrganizationData)
        XCTAssertGreaterThan(e.updatedAt,latestInputUpdate,"Organized backup must not use a stale pre-request revision")
    }
    func testFailedRequestsAreBoundedAndExplicitRetryCanResume() async throws {
        let (db,e)=try fixture();let now=Date.now;var calls=0
        XCTAssertTrue(TypedJournalOrganization.save("Original.",section:.journal,entry:e,owner:"owner",persist:{(try? db.mainContext.save()) != nil}))
        let runner=TypedJournalOrganization()
        for offset in [0.0,61,182,363] {
            await runner.pump(context:db.mainContext,sharingAllowed:{true},scope:{"owner"},stamp:{"lease"},idle:{true},now:now.addingTimeInterval(offset),organize:{_ in calls += 1;throw URLError(.notConnectedToInternet)},backup:{})
        }
        XCTAssertEqual(calls,3);XCTAssertEqual(e.journal,"Original.")
        try TypedJournalOrganization.retry(entry:e,owner:"owner",context:db.mainContext)
        await runner.pump(context:db.mainContext,sharingAllowed:{true},scope:{"owner"},stamp:{"lease"},idle:{true},organize:{_ in self.fields()},backup:{})
        XCTAssertNil(e.typedOrganizationData)
    }
    func testManualHighlightDoesNotBecomeJournalSource() async throws {
        let (db,e)=try fixture();let day=e.dayKey
        XCTAssertTrue(TypedJournalOrganization.save("Original lesson.",section:.learned,entry:e,owner:"owner",persist:{(try? db.mainContext.save()) != nil}))
        await TypedJournalOrganization().pump(context:db.mainContext,sharingAllowed:{true},scope:{"owner"},stamp:{"lease"},idle:{true},now:Date.now.addingTimeInterval(3*86400),organize:{_ in XCTFail("Manual highlights are not journal source"); return self.fields()},backup:{})
        XCTAssertEqual(e.dayKey,day);XCTAssertEqual(e.learned,"Original lesson.");XCTAssertTrue(e.journal.isEmpty)
    }
    func testCorruptPendingStateIsKeptAndNeverSent() async throws {
        let (db,e)=try fixture();e.typedOrganizationData=Data("invalid".utf8);try db.mainContext.save()
        XCTAssertFalse(TypedJournalOrganization.save("New.",section:.journal,entry:e,owner:"owner",persist:{(try? db.mainContext.save()) != nil}))
        XCTAssertEqual(e.typedOrganizationData,Data("invalid".utf8));XCTAssertTrue(e.journal.isEmpty)
        await TypedJournalOrganization().pump(context:db.mainContext,sharingAllowed:{true},scope:{"owner"},stamp:{"lease"},idle:{true},organize:{_ in XCTFail();return self.fields()},backup:{})
    }
    func testCorruptEarlierQueueDoesNotStarveHealthyLaterDay() async throws {
        let (db,old)=try fixture();old.typedOrganizationData=Data("invalid".utf8)
        let e=DailyEntry(date:.now);db.mainContext.insert(e);try db.mainContext.save()
        XCTAssertTrue(TypedJournalOrganization.save("Healthy.",section:.journal,entry:e,owner:"owner",persist:{(try? db.mainContext.save()) != nil}))
        var calls=0
        await TypedJournalOrganization().pump(context:db.mainContext,sharingAllowed:{true},scope:{"owner"},stamp:{"lease"},idle:{true},organize:{_ in calls += 1;return self.fields()},backup:{})
        XCTAssertEqual(calls,1);XCTAssertNil(e.typedOrganizationData);XCTAssertEqual(old.typedOrganizationData,Data("invalid".utf8))
    }
    func testManualClearDuringRequestIsNotRepopulated() async throws {
        let (db,e)=try fixture();e.learned="Old lesson.";e.rating=4
        XCTAssertTrue(TypedJournalOrganization.save("Original.",section:.journal,entry:e,owner:"owner",persist:{(try? db.mainContext.save()) != nil}))
        await TypedJournalOrganization().pump(context:db.mainContext,sharingAllowed:{true},scope:{"owner"},stamp:{"lease"},idle:{true},organize:{_ in
            XCTAssertTrue(ManualJournalEdit.recordEdit("learned",entry:e));e.learned=""
            XCTAssertTrue(ManualJournalEdit.recordEdit("rating",entry:e));e.rating=nil;try db.mainContext.save()
            var result=self.fields();result.rating=3;return result
        },backup:{})
        XCTAssertTrue(e.learned.isEmpty);XCTAssertFalse(e.hasRating);XCTAssertNil(e.typedOrganizationData)
    }
    func testYesterdayRatingVisibilityAcrossMidnightAndExistingFractionalRating() {
        var c=Calendar(identifier:.gregorian);c.timeZone=TimeZone(identifier:"America/New_York")!
        let now=ISO8601DateFormatter().date(from:"2026-11-12T17:00:00Z")!
        XCTAssertTrue(TypedJournalOrganization.showsYesterdayRating(day:"2026-11-11",hasRating:false,now:now,calendar:c))
        for day in ["2026-11-10","2026-11-12","2026-11-13"] {XCTAssertFalse(TypedJournalOrganization.showsYesterdayRating(day:day,hasRating:false,now:now,calendar:c))}
        XCTAssertFalse(TypedJournalOrganization.showsYesterdayRating(day:"2026-11-11",hasRating:true,now:now,calendar:c))
        let afterMidnight=ISO8601DateFormatter().date(from:"2026-11-13T05:01:00Z")!
        XCTAssertFalse(TypedJournalOrganization.showsYesterdayRating(day:"2026-11-11",hasRating:false,now:afterMidnight,calendar:c))
    }
}
