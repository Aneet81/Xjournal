import Foundation
import SwiftData
import XCTest
@testable import MirrorJournal

@MainActor final class VoiceOrganizationRecoveryTests: XCTestCase {
    private func database(_ url: URL? = nil) throws -> ModelContainer {
        try ModelContainer(for:VoiceDatabase.schema,configurations:url.map { ModelConfiguration(url:$0) } ?? ModelConfiguration(isStoredInMemoryOnly:true))
    }
    private func talk(_ text:String,_ context:ModelContext,offset:Double=60) throws -> VoiceConversation {
        let t=VoiceConversation(date:DateKeys.startOfDay(for:.now).addingTimeInterval(offset))
        t.isJournalSession=true;t.endedAt = .now;context.insert(t)
        try VoiceConversationStore.receive(.init(conversation:t,eventID:"source",speaker:"user",text:text),conversation:t,context:context)
        return t
    }
    private func report(_ values:[String:[String:String]],source:String,full:String?=nil,index:Int=0,requested:Set<String>?=nil) throws -> OrganizationChunkReport {
        var body=Dictionary(uniqueKeysWithValues:VoiceOrganizationRecovery.names.map { ($0,NSNull() as Any) })
        for (key,value) in values { body[key]=value }
        return try OrganizationChunkReport.inspect(JSONSerialization.data(withJSONObject:body),source:source,fullSource:full ?? source,chunk:index,requested:requested ?? VoiceOrganizationRecovery.names)
    }
    private func entry(_ context:ModelContext) throws -> DailyEntry { try XCTUnwrap(context.fetch(FetchDescriptor<DailyEntry>()).first) }

    func testExactQuoteCommitsAndReapplyingFinishedConversationDoesNotDuplicate() async throws {
        let db=try database(), context=db.mainContext, source="I walked."
        let t=try talk(source,context)
        let result=try await VoiceOrganizationRecovery.resume(t,context:context) { text,index,names in
            try self.report(["journal":["value":source,"evidence":source]],source:text,index:index,requested:names)
        }
        XCTAssertTrue(result.complete);XCTAssertTrue(t.applied)
        XCTAssertEqual(try entry(context).journal,source)
        _=try await VoiceOrganizationRecovery.resume(t,context:context) { _,_,_ in XCTFail("Do not re-extract a completed session");return .init() }
        XCTAssertEqual(try entry(context).journal,source)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VoiceJournalContribution>()),1)
    }

    func testOneFailedSectionSavesValidInformationAndRetainsPrivateDiagnostic() async throws {
        let db=try database(),context=db.mainContext,source="I walked. I learned patience."
        let t=try talk(source,context)
        let result=try await VoiceOrganizationRecovery.resume(t,context:context) { text,index,names in
            try self.report(["journal":["value":"I walked.","evidence":"I walked."],"learned":["value":"Private proposed lesson","evidence":"Private unsupported quote"]],source:text,index:index,requested:names)
        }
        XCTAssertFalse(result.complete);XCTAssertFalse(t.applied)
        XCTAssertEqual(t.state,"partiallySaved")
        XCTAssertEqual(try entry(context).journal,"I walked.")
        XCTAssertEqual(try entry(context).learned,"")
        let p=try XCTUnwrap(VoiceOrganizationRecovery.progress(for:t,context:context))
        XCTAssertEqual(p.issues.first?.section,"learned")
        XCTAssertEqual(p.issues.first?.rule,.quoteNotInSource)
        XCTAssertNotNil(p.issues.first?.quoteHash)
        XCTAssertNotNil(p.chunks[0].attempts[0].privateProposal)
        XCTAssertTrue(t.failure?.contains("Learned: AI quote did not match") == true)
        XCTAssertFalse(t.failure?.contains("Private unsupported quote") == true)
        XCTAssertFalse(t.failure?.contains("Private proposed lesson") == true)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VoiceJournalContribution>()),0)
        XCTAssertEqual(try VoiceConversationStore.userWords(for:t,context:context),source)
    }

    func testRetryRequestsOnlyFailedSectionAndKeepsAcceptedWordsAndEarlierFailure() async throws {
        let db=try database(),context=db.mainContext,source="I walked. I learned patience."
        let t=try talk(source,context)
        _=try await VoiceOrganizationRecovery.resume(t,context:context) { text,index,names in
            try self.report(["journal":["value":"I walked.","evidence":"I walked."],"learned":["value":"Patience","evidence":"not in source"]],source:text,index:index,requested:names)
        }
        let result=try await VoiceOrganizationRecovery.resume(t,context:context) { text,index,names in
            XCTAssertEqual(names,["learned"])
            return try self.report(["journal":["value":"Must never overwrite previous journal","evidence":"invalid"],"learned":["value":"I learned patience.","evidence":"I learned patience."]],source:text,index:index,requested:names)
        }
        XCTAssertTrue(result.complete)
        XCTAssertEqual(try entry(context).journal,"I walked.")
        XCTAssertEqual(try entry(context).learned,"I learned patience.")
        let p=try XCTUnwrap(VoiceOrganizationRecovery.progress(for:t,context:context))
        XCTAssertEqual(p.chunks[0].attempts.count,2)
        XCTAssertEqual(p.chunks[0].attempts[0].issues.first?.rule,.quoteNotInSource)
        XCTAssertTrue(p.issues.isEmpty)
        let receipt=try XCTUnwrap(context.fetch(FetchDescriptor<VoiceJournalContribution>()).first)
        let sections=try JSONDecoder().decode(VoiceJournalSections.self,from:receipt.sections)
        XCTAssertEqual(sections.organizationOperations?.count,2)
        _=try await VoiceOrganizationRecovery.resume(t,context:context) { _,_,_ in XCTFail("Already applied");return .init() }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VoiceJournalContribution>()),1)
    }

    func testMissingEmptyNonmatchingAndDifferentChunkQuotesAreRejectedExactly() throws {
        for evidence in [nil,"","   ","I walked!"] as [String?] {
            var item=["value":"I walked."]
            if let evidence {item["evidence"]=evidence}
            let result=try report(["journal":item],source:"I walked.")
            XCTAssertNil(result.accepted["journal"])
            XCTAssertEqual(result.issues.first?.rule,evidence=="I walked!" ? .quoteNotInSource : .missingQuote)
        }
        let other=try report(["learned":["value":"Other lesson","evidence":"I learned patience."]],source:"I walked.",full:"I walked. I learned patience.")
        XCTAssertEqual(other.issues.first?.rule,.quoteFromAnotherChunk)
        let assistant=try report(["learned":["value":"Invented lesson","evidence":"You learned planning."]],source:"I walked.")
        XCTAssertNil(assistant.accepted["learned"])
        let rating=try report(["rating":["value":"9","evidence":"9"]],source:"9")
        XCTAssertEqual(rating.issues.first?.rule,.invalidRating)
    }

    func testOnlyInvalidSectionDoesNotCreateOrEraseJournalAndCanRetry() async throws {
        let db=try database(),context=db.mainContext,t=try talk("I walked.",context)
        _=try await VoiceOrganizationRecovery.resume(t,context:context) { text,index,names in
            try self.report(["journal":["value":"I walked."]],source:text,index:index,requested:names)
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DailyEntry>()),0)
        XCTAssertFalse(t.applied)
        _=try await VoiceOrganizationRecovery.resume(t,context:context) { text,index,names in
            XCTAssertEqual(names,["journal"])
            return try self.report(["journal":["value":text,"evidence":text]],source:text,index:index,requested:names)
        }
        XCTAssertEqual(try entry(context).journal,"I walked.")
    }

    func testRetryEarlierSessionAfterAnotherSessionKeepsChronologyAndAllEntries() async throws {
        let db=try database(),context=db.mainContext
        let a=try talk("Earlier report. I did right.",context,offset:60)
        _=try await VoiceOrganizationRecovery.resume(a,context:context) { text,index,names in
            try self.report(["journal":["value":"Earlier report.","evidence":"wrong quote"],"didRight":["value":"I did right.","evidence":"I did right."]],source:text,index:index,requested:names)
        }
        let b=try talk("Later report.",context,offset:120)
        _=try await VoiceOrganizationRecovery.resume(b,context:context) { text,index,names in
            try self.report(["journal":["value":text,"evidence":text]],source:text,index:index,requested:names)
        }
        _=try await VoiceOrganizationRecovery.resume(a,context:context) { text,index,names in
            XCTAssertEqual(names,["journal"])
            return try self.report(["journal":["value":"Earlier report.","evidence":"Earlier report."]],source:text,index:index,requested:names)
        }
        XCTAssertEqual(try entry(context).journal,"Earlier report.\nLater report.")
        XCTAssertEqual(try entry(context).didRight,"I did right.")
        let c=try talk("Third report.",context,offset:180)
        _=try await VoiceOrganizationRecovery.resume(c,context:context) { text,index,names in
            try self.report(["journal":["value":text,"evidence":text]],source:text,index:index,requested:names)
        }
        XCTAssertEqual(try entry(context).journal,"Earlier report.\nLater report.\nThird report.")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DailyEntry>()),1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VoiceJournalContribution>()),3)
    }

    func testLaterChunkFailureRetainsFirstChunkAndRetryDoesNotDuplicateIt() async throws {
        let db=try database(),context=db.mainContext,t=try talk(String(repeating:"I walked. ",count:310),context)
        _=try await VoiceOrganizationRecovery.resume(t,context:context) { text,index,names in
            if index==1 { throw URLError(.networkConnectionLost) }
            return try self.report(["journal":["value":"I walked.","evidence":"I walked."]],source:text,index:index,requested:names)
        }
        XCTAssertEqual(try entry(context).journal,"I walked.")
        let p=try XCTUnwrap(VoiceOrganizationRecovery.progress(for:t,context:context))
        XCTAssertEqual(p.issues.first?.rule,.requestFailed)
        _=try await VoiceOrganizationRecovery.resume(t,context:context) { text,index,names in
            XCTAssertEqual(index,1)
            return try self.report(["journal":["value":"I walked.","evidence":"I walked."]],source:text,index:index,requested:names)
        }
        XCTAssertEqual(try entry(context).journal,"I walked.\nI walked.")
        XCTAssertTrue(t.applied)
    }

    func testPrivateProgressSurvivesDiskReopenAndRetryAddsOnlyRemainingField() async throws {
        let folder=FileManager.default.temporaryDirectory.appending(path:"OrganizationTests-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        let url=folder.appending(path:"test.store"),id:UUID
        do {
            let db=try database(url),context=db.mainContext,t=try talk("I walked. I learned patience.",context)
            id=t.id
            _=try await VoiceOrganizationRecovery.resume(t,context:context) { text,index,names in
                try self.report(["journal":["value":"I walked.","evidence":"I walked."],"learned":["value":"Patience","evidence":"wrong"]],source:text,index:index,requested:names)
            }
        }
        let db=try database(url),context=db.mainContext
        let t=try XCTUnwrap(context.fetch(FetchDescriptor<VoiceConversation>(predicate:#Predicate { $0.id == id })).first)
        _=try await VoiceOrganizationRecovery.resume(t,context:context) { text,index,names in
            XCTAssertEqual(names,["learned"])
            return try self.report(["learned":["value":"I learned patience.","evidence":"I learned patience."]],source:text,index:index,requested:names)
        }
        XCTAssertEqual(try entry(context).journal,"I walked.")
        XCTAssertEqual(try entry(context).learned,"I learned patience.")
    }

    func testSourceChangeOrMissingPartialLedgerNeverBlindlyAppendsAgain() async throws {
        let db=try database(),context=db.mainContext,t=try talk("I walked. I learned patience.",context)
        _=try await VoiceOrganizationRecovery.resume(t,context:context) { text,index,names in
            try self.report(["journal":["value":"I walked.","evidence":"I walked."],"learned":["value":"Patience","evidence":"wrong"]],source:text,index:index,requested:names)
        }
        t.recoveredUserWords="Changed source."
        do {
            _=try await VoiceOrganizationRecovery.resume(t,context:context) { _,_,_ in XCTFail("Source changed");return .init() }
            XCTFail("Expected review")
        } catch { }
        XCTAssertEqual(try entry(context).journal,"I walked.")
        t.recoveredUserWords=nil
        let draft=try XCTUnwrap(context.fetch(FetchDescriptor<JournalRecordingDraft>()).first)
        context.delete(draft);try context.save() // Synthetic restored-device case; never delete real data.
        do {
            _=try await VoiceOrganizationRecovery.resume(t,context:context) { _,_,_ in XCTFail("Ledger missing");return .init() }
            XCTFail("Expected review")
        } catch { }
        XCTAssertEqual(try entry(context).journal,"I walked.")
    }

    func testPreviouslySavedNotesAndManualEditsSurvivePartialFailureAndRetry() async throws {
        let db=try database(),context=db.mainContext
        let old=DailyEntry(date:.now);old.journal="Earlier saved notes.";old.learned="Earlier lesson."
        context.insert(old);try context.save()
        let t=try talk("I walked. I learned patience.",context)
        _=try await VoiceOrganizationRecovery.resume(t,context:context) { text,index,names in
            try self.report(["journal":["value":"I walked.","evidence":"I walked."],"learned":["value":"Patience","evidence":"wrong"]],source:text,index:index,requested:names)
        }
        XCTAssertEqual(old.journal,"Earlier saved notes.\nI walked.")
        XCTAssertEqual(old.learned,"Earlier lesson.")
        old.journal += "\nMy manual addition.";old.updatedAt = .now;try context.save()
        _=try await VoiceOrganizationRecovery.resume(t,context:context) { text,index,names in
            try self.report(["learned":["value":"I learned patience.","evidence":"I learned patience."]],source:text,index:index,requested:names)
        }
        XCTAssertEqual(old.journal,"Earlier saved notes.\nI walked.\nMy manual addition.")
        XCTAssertEqual(old.learned,"Earlier lesson.\nI learned patience.")
    }

    func testEarlierFailedScalarCannotReplaceLaterSessionCorrection() async throws {
        let db=try database(),context=db.mainContext,a=try talk("I woke up at 8.",context,offset:60)
        _=try await VoiceOrganizationRecovery.resume(a,context:context) { text,index,names in
            try self.report(["wakeUp":["value":"8","evidence":"wrong"]],source:text,index:index,requested:names)
        }
        let b=try talk("I woke up at 10.",context,offset:120)
        _=try await VoiceOrganizationRecovery.resume(b,context:context) { text,index,names in
            try self.report(["wakeUp":["value":"10","evidence":text]],source:text,index:index,requested:names)
        }
        _=try await VoiceOrganizationRecovery.resume(a,context:context) { text,index,names in
            try self.report(["wakeUp":["value":"8","evidence":text]],source:text,index:index,requested:names)
        }
        XCTAssertEqual(try entry(context).wakeUp,"10")
    }

    func testRestartShowsKnownFailureWithoutAutomaticPaidRetry() async throws {
        let db=try database(),context=db.mainContext,t=try talk("I walked.",context)
        _=try await VoiceOrganizationRecovery.resume(t,context:context) { text,index,names in
            try self.report(["learned":["value":"unsupported","evidence":"wrong"]],source:text,index:index,requested:names)
        }
        let coordinator=VoiceJournalCoordinator()
        coordinator.configure(context:context,cloud:CloudSyncCoordinator(configuration:{nil}),persistence:JournalPersistence())
        await coordinator.recoverPending()
        XCTAssertTrue(coordinator.organizationNeedsRetry)
        XCTAssertTrue(coordinator.error?.contains("Learned: AI quote did not match") == true)
        XCTAssertEqual(try VoiceOrganizationRecovery.progress(for:t,context:context)?.chunks[0].attempts.count,1)
    }

    func testEarlyChunkFailureDoesNotBlockLaterValidChunkAndRetryRestoresOrder() async throws {
        let db=try database(),context=db.mainContext
        let t=try talk("Early report. "+String(repeating:"filler ",count:500)+"Later report.",context)
        _=try await VoiceOrganizationRecovery.resume(t,context:context) { text,index,names in
            if index==0 {throw URLError(.notConnectedToInternet)}
            return try self.report(["journal":["value":"Later report.","evidence":"Later report."]],source:text,index:index,requested:names)
        }
        XCTAssertEqual(try entry(context).journal,"Later report.")
        _=try await VoiceOrganizationRecovery.resume(t,context:context) { text,index,names in
            XCTAssertEqual(index,0)
            return try self.report(["journal":["value":"Early report.","evidence":"Early report."]],source:text,index:index,requested:names)
        }
        XCTAssertEqual(try entry(context).journal,"Early report.\nLater report.")
    }
}
