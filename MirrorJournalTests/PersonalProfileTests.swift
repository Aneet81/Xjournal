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

    func testEmptyFirstTimeAndTodayFutureOldExcluded() throws {
        let (db,s,_) = try fixture(); refresh(s); XCTAssertTrue(s.items.isEmpty)
        for day in ["2026-11-06","2026-11-07","2026-10-29"] { try entry(db,day:day,text:"I prefer quiet mornings.") }
        refresh(s); XCTAssertTrue(s.items.isEmpty); XCTAssertFalse(s.useInTalk); XCTAssertEqual(s.talkContext(now:now),"")
    }
    func testDeterministicExplicitRulesNoInferredTraitsAndClippedSentence() {
        XCTAssertEqual(ProfileSuggestionRules.kind("I prefer quiet mornings."), .preference)
        XCTAssertEqual(ProfileSuggestionRules.kind("I usually walk after lunch."), .routine)
        XCTAssertEqual(ProfileSuggestionRules.kind("My goal is to learn Swift."), .goal)
        for text in ["I feel low today.", "I like my ADHD diagnosis.", "I prefer quiet mornings?", "She said I like noise.", "I am an introvert."] { XCTAssertNil(ProfileSuggestionRules.kind(text)) }
        XCTAssertTrue(ProfileSuggestionRules.sentences("I prefer " + String(repeating:"🙂",count:1000),bytes:40).0.isEmpty)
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

}
