import Foundation
import SwiftData
import XCTest
@testable import MirrorJournal

@MainActor final class VoiceSentencePlacementTests: XCTestCase {
    private func report(_ body: [String:Any], source: String, requested: Set<String> = VoiceOrganizationRecovery.names) throws -> OrganizationChunkReport {
        var output = Dictionary(uniqueKeysWithValues: VoiceOrganizationRecovery.names.map { ($0, NSNull() as Any) })
        output.merge(body) { _, new in new }
        return try JournalSentencePlacement.inspect(JSONSerialization.data(withJSONObject: output), source: source, chunk: 0, requested: requested)
    }

    func testCopiesOriginalSentencesInOrderWithoutQuoteOrRewriting() throws {
        let source = "I walked, uh, slowly. I learned patience. I learned patience."
        let r = try report(["journal":[0], "learned":[2,1,1]], source: source)
        XCTAssertTrue(r.issues.isEmpty)
        XCTAssertEqual(r.accepted["journal"]?.value, "I walked, uh, slowly.")
        XCTAssertEqual(r.accepted["learned"]?.value, "I learned patience. I learned patience.")
        XCTAssertEqual(r.sentenceIDsBySection["learned"], [1,2])
        XCTAssertEqual(r.settled, VoiceOrganizationRecovery.names)
    }

    func testUnclearSentenceCanRemainInJournalAndEmptySectionsAreValid() throws {
        let text = "I tried something different today."
        let r = try report(["journal":[0],"didRight":[],"didWrong":[],"learned":[]], source: text)
        XCTAssertEqual(r.accepted["journal"]?.value, text)
        XCTAssertTrue(r.issues.isEmpty)
        XCTAssertNil(r.accepted["learned"])
        XCTAssertNil(r.accepted["didWrong"])
    }

    func testUnknownOrMalformedIDCannotIntroduceNewTextOrBlockValidSection() throws {
        let r = try report(["journal":[0], "learned":[99], "didWrong":[true]], source: "I walked.")
        XCTAssertEqual(r.accepted["journal"]?.value, "I walked.")
        XCTAssertNil(r.accepted["learned"])
        XCTAssertNil(r.accepted["didWrong"])
        XCTAssertEqual(Set(r.issues.map(\.section)), ["learned","didWrong"])
        XCTAssertTrue(r.issues.allSatisfy { $0.rule == .invalidSentenceSelection })
    }

    func testScalarFormattingUsesSentenceSelectionWithoutSupportingQuote() throws {
        let r = try report(["wakeUp":["value":"8 AM","sentence_ids":[0]],"studyHours":["value":"2","sentence_ids":[1]],"rating":["value":"4","sentence_ids":[2]]], source: "I woke up at eight AM. I studied two hours. I rate my day four.")
        XCTAssertTrue(r.issues.isEmpty)
        XCTAssertEqual(r.accepted["wakeUp"]?.value, "8 AM")
        XCTAssertEqual(r.accepted["studyHours"]?.value, "2")
        XCTAssertEqual(r.accepted["rating"]?.value, "4")
        let invalid = try report(["rating":["value":"9","sentence_ids":[0]]], source:"My day was nine.")
        XCTAssertEqual(invalid.issues.first?.rule, .invalidRating)
    }

    func testOriginalUnicodeGrammarAndInternalSpacingRemainUnchanged() throws {
        let source = "I’m tired—really  tired! Tomorrow, I’ll try again."
        let sentences = JournalSentencePlacement.sentences(source)
        let r = try report(["journal":Array(sentences.indices)], source:source)
        XCTAssertEqual(r.accepted["journal"]?.value, source)
        XCTAssertFalse(JournalSentencePlacement.instructions.contains("evidence must"))
    }

    func testOldQuoteFailureCanRetryUsingSentenceIDsWithoutDuplicateOrErasure() async throws {
        let db = try ModelContainer(for:VoiceDatabase.schema, configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        let context = db.mainContext
        let talk = VoiceConversation(date:.now); talk.isJournalSession = true; talk.endedAt = .now
        context.insert(talk)
        let source = "I walked. I learned patience."
        try VoiceConversationStore.receive(.init(conversation:talk,eventID:"source",speaker:"user",text:source),conversation:talk,context:context)
        _ = try await VoiceOrganizationRecovery.resume(talk, context:context) { text,index,requested in
            var old = Dictionary(uniqueKeysWithValues:VoiceOrganizationRecovery.names.map { ($0,NSNull() as Any) })
            old["learned"] = ["value":"I learned patience.","evidence":"I learned patience."]
            old["journal"] = ["value":"I walked.","evidence":"A rewritten quote!"]
            return try OrganizationChunkReport.inspect(JSONSerialization.data(withJSONObject:old),source:text,fullSource:text,chunk:index,requested:requested)
        }
        let done = try await VoiceOrganizationRecovery.resume(talk, context:context) { text,index,requested in
            XCTAssertEqual(requested,["journal"])
            return try self.report(["journal":[0]],source:text,requested:requested)
        }
        XCTAssertTrue(done.complete)
        XCTAssertEqual(done.entry?.journal,"I walked.")
        XCTAssertEqual(done.entry?.learned,"I learned patience.")
        _ = try await VoiceOrganizationRecovery.resume(talk,context:context) { _,_,_ in XCTFail("Must not reapply");return .init() }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VoiceJournalContribution>()),1)
        let state = try XCTUnwrap(VoiceOrganizationRecovery.progress(for:talk,context:context))
        XCTAssertEqual(state.operations.first(where:{$0.section=="journal"})?.sourceSentenceIDs,[0])
    }

    func testMultipleSessionsAppendOriginalTextToOneDay() async throws {
        let db = try ModelContainer(for:VoiceDatabase.schema, configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        let context = db.mainContext
        for (index,text) in ["I walked. I walked.","I spoke with my sister."].enumerated() {
            let talk = VoiceConversation(date:DateKeys.startOfDay(for:.now).addingTimeInterval(Double(index+1)*60))
            talk.isJournalSession=true;talk.endedAt = .now;context.insert(talk)
            try VoiceConversationStore.receive(.init(conversation:talk,eventID:"source",speaker:"user",text:text),conversation:talk,context:context)
            _ = try await VoiceOrganizationRecovery.resume(talk,context:context) { source,_,requested in
                try self.report(["journal":Array(JournalSentencePlacement.sentences(source).indices)],source:source,requested:requested)
            }
        }
        let entries = try context.fetch(FetchDescriptor<DailyEntry>())
        XCTAssertEqual(entries.count,1)
        XCTAssertEqual(entries.first?.journal,"I walked. I walked.\nI spoke with my sister.")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VoiceJournalContribution>()),2)
    }
}
