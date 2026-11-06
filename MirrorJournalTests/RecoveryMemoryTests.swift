import Foundation
import SwiftData
import XCTest
@testable import MirrorJournal

@MainActor final class RecoveryMemoryTests:XCTestCase {
    let day="2026-04-12"
    let candidate="Unconfirmed candidateonly microphone text."
    private var date:Date { DateKeys.date(forDayKey:day)! }
    func fixture(held:Bool=true,applied:Bool=false,words:String?=nil) throws -> [SupabaseRecord] {
        let talk=VoiceConversation(date:date); talk.isJournalSession=true; talk.closeConfirmed=true; talk.applied=applied; talk.nextSequence=2
        talk.recoveredUserWords=words ?? candidate; talk.failure=held ? AudioRecoveryLedger.choiceHoldMessage : nil
        let user=VoiceTranscriptFragment(conversation:talk,eventID:"u",speaker:"user",text:"Original caption."); user.sequence=0
        let agent=VoiceTranscriptFragment(conversation:talk,eventID:"a",speaker:"assistant",text:"Original agent reply."); agent.sequence=1
        return [try .make("conversations",talk.id.uuidString,day:day,value:ConversationBackup(talk)),
                try .make("transcript_fragments",user.id,conversation:talk.id.uuidString,value:FragmentBackup(user)),
                try .make("transcript_fragments",agent.id,conversation:talk.id.uuidString,value:FragmentBackup(agent))]
    }
    func testLocalAndRestoredHoldCannotBecomeHistoricalRecoveredEvidence() throws {
        let rows=try fixture()
        let target=try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        try SupabaseSnapshots.restore(rows,container:target)
        let restored=try SupabaseSnapshots.capture(target.mainContext)
        for records in [rows,restored] {
            let (sources,issues)=DayMemory(day:day,records:records,issues:[]).sources()
            XCTAssertFalse(sources.contains { $0.id.hasSuffix(":recovered") },"Unconfirmed selection must not be offered for quotation")
            XCTAssertTrue(issues.contains { $0.localizedCaseInsensitiveContains("recovery") })
            XCTAssertTrue(sources.contains { $0.text == "Original caption." })
            XCTAssertTrue(sources.contains { $0.text == "Original agent reply." })
        }
    }
    func contribution(_ rows:[SupabaseRecord], words:String) throws -> SupabaseRecord {
        let parent=try rows[0].decode(ConversationBackup.self)
        let talk=VoiceConversation(date:date); talk.id=parent.id
        let sections=VoiceJournalSections(organization:JournalOrganization(learned:.init(value:words,evidence:words)))
        let receipt=VoiceJournalContribution(conversation:talk,sections:try JSONEncoder().encode(sections),userWords:words)
        return try .make("journal_contributions",talk.id.uuidString,day:day,conversation:talk.id.uuidString,value:ContributionBackup(receipt))
    }
    func testPriorCompletedReceiptSurvivesNewHeldCandidate() throws {
        var rows=try fixture(applied:true)
        rows.append(try contribution(rows,words:"Previously confirmed source."))
        let (sources,issues)=DayMemory(day:day,records:rows,issues:[]).sources()
        XCTAssertTrue(sources.contains { $0.text == "Previously confirmed source." })
        XCTAssertFalse(sources.contains { $0.text.contains(candidate) })
        XCTAssertFalse(issues.isEmpty)
    }
    func testHeldCandidateCannotReenterThroughReceiptAndMissingMarkerIsNotProof() throws {
        for held in [true,false] {
            var rows=try fixture(held:held,applied:held)
            rows.append(try contribution(rows,words:candidate))
            let (sources,_)=DayMemory(day:day,records:rows,issues:[]).sources()
            XCTAssertFalse(sources.contains { $0.text.contains(candidate) })
        }
    }
    func testCompletedResolvedContributionRemainsAvailable() throws {
        var rows=try fixture(held:false,applied:true)
        rows.append(try contribution(rows,words:candidate))
        let (sources,_)=DayMemory(day:day,records:rows,issues:[]).sources()
        XCTAssertTrue(sources.contains { $0.kind == "user contribution transcript" && $0.text == candidate })
        XCTAssertFalse(sources.contains { $0.id.hasSuffix(":recovered") })
    }
    func testTopicExcerptsRejectRecoverySources() {
        let result=TopicMemory.excerpts(query:.init(terms:["candidateonly"],refresh:false),fields:[.init(id:"conversations:x:recovered",kind:"recovered user transcript",text:candidate)],day:day)
        XCTAssertTrue(result.sources.isEmpty)
        XCTAssertTrue(result.citations.isEmpty)
    }

    func testAppliedFlagAloneDoesNotConfirmProjection() throws {
        let rows=try fixture(held:false,applied:true)
        let (sources,issues)=DayMemory(day:day,records:rows,issues:[]).sources()
        XCTAssertFalse(sources.contains { $0.text.contains(candidate) })
        XCTAssertTrue(issues.contains { $0.contains("Recovery") })
    }
    func testRestoredResolvedReceiptAndPriorHeldReceiptKeepTheirProvenance() throws {
        for held in [false,true] {
            var rows=try fixture(held:held,applied:true)
            let words=held ? "Prior confirmed sentence." : candidate
            rows.append(try contribution(rows,words:words))
            let target=try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
            try SupabaseSnapshots.restore(rows,container:target)
            let restored=try SupabaseSnapshots.capture(target.mainContext)
            let (sources,_)=DayMemory(day:day,records:restored,issues:[]).sources()
            XCTAssertTrue(sources.contains { $0.text == words && $0.id.hasSuffix(":userWords") })
            XCTAssertFalse(sources.contains { $0.id.hasSuffix(":recovered") })
            if held { XCTAssertFalse(sources.contains { $0.text == candidate }) }
        }
    }

}
