import Foundation
import SwiftData
import XCTest

@testable import MirrorJournal

private final class VoiceExtractionStub: URLProtocol {
    static var replies: [[String: Any]] = []
    static var requests: [[String: Any]] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        let wire = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let submitting = wire["action"] as? String == "submit"
        let id = wire["id"] as? String ?? "invalid"
        if submitting {
            Self.requests.append(wire["body"] as? [String: Any] ?? [:])
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 202, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: ["id": id, "state": "queued"]))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let reply = Self.replies.isEmpty ? ["status": "incomplete"] : Self.replies.removeFirst()
        let bytes = try! JSONSerialization.data(withJSONObject: ["id": id, "state": "complete", "result": reply])
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: bytes)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
final class VoiceAuditRepairTests: XCTestCase {
    private func container() throws -> ModelContainer {
        try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    func testCloseBlocksNewStartUntilItsBoundFinalizationCompletes() async throws {
        let db = try container()
        let coordinator = VoiceJournalCoordinator(savesTalks: false)
        coordinator.configure(context: db.mainContext, persistence: JournalPersistence())
        coordinator.live.onClosing?()
        coordinator.live.onClosed?(true)
        XCTAssertTrue(coordinator.isFinalizing)
        XCTAssertTrue(coordinator.isActive)
        await coordinator.start()
        XCTAssertEqual(coordinator.live.state, .idle)
        await Task.yield()
        XCTAssertFalse(coordinator.isFinalizing)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceConversation>()), 0)
    }

    func testOldAndFutureTalksCannotMutateHistoryButYesterdayCanApply() throws {
        let db = try container()
        let now = Date.now
        for offset in [-2, 1, -1] {
            let day = Calendar.current.date(byAdding: .day, value: offset, to: now)!
            let talk = VoiceConversation(date: day)
            talk.endedAt = now
            let entry = DailyEntry(date: day)
            entry.journal = "Existing"
            db.mainContext.insert(entry)
            db.mainContext.insert(talk)
            try VoiceConversationStore.receive(.init(conversation: talk, eventID: "input", speaker: "user", text: "I walked."), conversation: talk, context: db.mainContext)
            let sections = VoiceJournalSections(organization: .empty, journal: .init(value: "I walked.", evidence: "I walked."))
            if offset == -1 {
                _ = try VoiceConversationStore.apply(sections, conversation: talk, context: db.mainContext, now: now)
                XCTAssertEqual(entry.journal, "Existing\nI walked.")
                // A retry of an already applied receipt is harmless even after its date locks.
                _ = try VoiceConversationStore.apply(sections, conversation: talk, context: db.mainContext, now: now.addingTimeInterval(3 * 86400))
            } else {
                XCTAssertThrowsError(try VoiceConversationStore.apply(sections, conversation: talk, context: db.mainContext, now: now))
                XCTAssertEqual(entry.journal, "Existing")
                XCTAssertFalse(talk.applied)
            }
        }
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 1)
    }

    func testExpiredRecoveryIsHeldWithoutStarvingNewerSessionsOrDiscardingWords() async throws {
        let db = try container()
        let old = VoiceConversation(date: Calendar.current.date(byAdding: .day, value: -3, to: .now)!)
        old.isJournalSession = true
        let recentEmpty = VoiceConversation()
        recentEmpty.isJournalSession = true
        for item in [old, recentEmpty] { db.mainContext.insert(item) }
        try VoiceConversationStore.receive(.init(conversation: old, eventID: "old", speaker: "user", text: "Preserved old words"), conversation: old, context: db.mainContext)
        let coordinator = VoiceJournalCoordinator()
        coordinator.configure(context: db.mainContext, persistence: JournalPersistence())
        await coordinator.recoverPending()
        XCTAssertEqual(old.state, "readOnly")
        XCTAssertEqual(recentEmpty.state, "empty")
        XCTAssertFalse(old.applied)
        XCTAssertEqual(try VoiceConversationStore.userWords(for: old, context: db.mainContext), "Preserved old words")
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 0)
        await coordinator.recoverPending()
        XCTAssertEqual(old.state, "readOnly")
    }

    func testFullOrganizationReceivesLabelledDialogueWithoutDateMetadata() async throws {
        let client=session([try response(journal: "I walked today.")]); defer { client.invalidateAndCancel() }
        let text="User: What did I learn on April 12? I walked today.\nAssistant: On April 12 you learned planning."
        let result=try await withSyntheticAIConsent { try await FullTranscriptOrganizer.organize(text,key:"fixture",session:client) }
        XCTAssertEqual(result.journal,"I walked today.")
        let request=try XCTUnwrap(VoiceExtractionStub.requests.first)
        XCTAssertEqual(request["input"] as? String,text)
        XCTAssertFalse((request["input"] as? String ?? "").contains("JOURNAL_DATE:"))
        XCTAssertTrue((request["instructions"] as? String ?? "").contains("must not become facts about the user"))
    }

    func testRecentHistoryIsNotAddedToTheOrganizationPayload() async throws {
        let db=try container(), now=Date.now
        let previous=DailyEntry(date:Calendar.current.date(byAdding:.day,value:-1,to:now)!)
        previous.journal="I learned patience.";db.mainContext.insert(previous);try db.mainContext.save()
        let coordinator=VoiceJournalCoordinator(savesTalks:false)
        coordinator.configure(context:db.mainContext,persistence:JournalPersistence())
        XCTAssertTrue(try coordinator.recentJournalContext(today:DateKeys.dayKey(for:now),calendar:.current).contains("I learned patience."))
        let transcript="User: What did I learn yesterday? I walked today.\nAssistant: Yesterday you learned patience."
        let client=session([try response(journal:"I walked today.")]);defer{client.invalidateAndCancel()}
        let result=try await withSyntheticAIConsent { try await FullTranscriptOrganizer.organize(transcript,key:"fixture",session:client) }
        XCTAssertEqual(result.journal,"I walked today.")
        XCTAssertEqual(VoiceExtractionStub.requests.first?["input"] as? String,transcript)
        XCTAssertEqual(previous.journal,"I learned patience.")
        // Controlled output verifies routing, not the real model's historical-fact judgment.
    }

    private func event(_ speaker: String, _ text: String, id: String, start: Double = 0, end: Double = 1) throws -> LiveVoiceEvent {
        try LiveVoiceEvent(data: JSONSerialization.data(withJSONObject: [
            "type": speaker == "user" ? "session.input_transcript.delta" : "session.output_transcript.delta",
            "event_id": id, "delta": text, "start_ms": start, "end_ms": end,
        ]))
    }

    func testGuideChecksExchangesNotFragmentsAndWaitsForAudioToFinish() throws {
        var guide = ConversationGuideController()
        guide.receive(try event("assistant", "Hello", id: "hello"), now: 0)
        for turn in 0..<3 {
            let base = Double(turn * 10)
            for chunk in 0..<8 {
                guide.receive(try event("user", "fragment", id: "u-\(turn)-\(chunk)", start: base + 1, end: base + 2), now: base + 1)
            }
            guide.receive(try event("assistant", "Response", id: "a-\(turn)", start: base + 3, end: base + 4), now: base + 3)
            if turn < 2 { XCTAssertNil(guide.guidance(now: base + 8, microphoneActivity: base + 1, outputActive: false)) }
        }
        XCTAssertNil(guide.guidance(now: 30, microphoneActivity: 21, outputActive: true))
        XCTAssertNil(guide.guidance(now: 30, microphoneActivity: 29.5, outputActive: false))
        XCTAssertNotNil(guide.guidance(now: 212, microphoneActivity: 29.5, outputActive: false))
        XCTAssertNil(guide.guidance(now: 300, microphoneActivity: 29.5, outputActive: false))
    }

    func testLateAndDuplicateCaptionsCannotCreateExtraGuideChecks() throws {
        var guide = ConversationGuideController()
        let user = try event("user", "Words", id: "user", start: 10, end: 11)
        guide.receive(user, now: 10)
        guide.receive(try event("assistant", "Reply", id: "assistant", start: 12, end: 13), now: 12)
        for n in 0..<20 {
            guide.receive(user, now: 20)
            guide.receive(try event("user", "Late", id: "late-\(n)", start: 10, end: 11), now: 20)
            guide.receive(try event("assistant", "More", id: "more-\(n)", start: 12, end: 13), now: 20)
        }
        XCTAssertNil(guide.guidance(now: 40, microphoneActivity: 10, outputActive: false))
    }

    func testChunkingPreservesUnicodeWhitespaceAndEveryCharacter() {
        let words = String(repeating: "I walked 👨‍👩‍👧‍👦.\n", count: 900)
        let chunks = VoiceJournalExtractor.chunks(words)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertTrue(chunks.allSatisfy { $0.count <= 3000 })
        XCTAssertEqual(chunks.joined(), words)
        let noSpaces = String(repeating: "👨‍👩‍👧‍👦", count: 6001)
        XCTAssertEqual(VoiceJournalExtractor.chunks(noSpaces).joined(), noSpaces)
    }

    func testMergePreservesRepetitionsMissingFieldsAndLatestExplicitScalar() throws {
        let first = VoiceJournalSections(organization: .init(studyHours: .init(value: "2", evidence: "two hours")), journal: .init(value: "I walked.", evidence: "I walked."))
        let second = VoiceJournalSections(organization: .init(studyHours: .init(value: "3", evidence: "three hours")), journal: .init(value: "I walked.", evidence: "I walked."))
        let result = VoiceJournalExtractor.merge(VoiceJournalExtractor.merge(first, .init(organization: .empty)), second)
        XCTAssertEqual(result.organization.studyHours?.value, "3")
        XCTAssertEqual(result.journal?.value, "I walked.\nI walked.")
        XCTAssertEqual(result.evidenceBySection?["journal"], ["I walked.", "I walked."])
        try result.validate(userWords: "two hours. I walked. three hours. I walked.")
        XCTAssertThrowsError(try result.validate(userWords: "I walked."))
    }

    private func session(_ replies: [[String: Any]]) -> URLSession {
        VoiceExtractionStub.replies = replies
        VoiceExtractionStub.requests = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [VoiceExtractionStub.self]
        return URLSession(configuration: config)
    }

    private func response(journal: String = "I walked.") throws -> [String: Any] {
        var fields=Dictionary(uniqueKeysWithValues:FullJournalFields.textNames.map { ($0,"" as Any) })
        fields["journal"]=journal;fields["rating"]=NSNull()
        let json=String(decoding:try JSONSerialization.data(withJSONObject:fields),as:UTF8.self)
        return ["status":"completed","output":[["content":[["type":"output_text","text":json]]]]]
    }

    func testLongTalkUsesOneUncutRequestAndOneDirectResult() async throws {
        let text="User: "+String(repeating:"I walked. 静かな朝 🙂 ",count:8000)+"\nAssistant: How was it?"
        XCTAssertGreaterThan(text.count,100_000)
        let client=session([try response(journal:text)]);defer{client.invalidateAndCancel()}
        let result=try await withSyntheticAIConsent { try await FullTranscriptOrganizer.organize(text,key:"synthetic",session:client) }
        XCTAssertEqual(VoiceExtractionStub.requests.count,1)
        XCTAssertEqual(VoiceExtractionStub.requests.first?["input"] as? String,text)
        XCTAssertEqual(result.journal,text)
    }

    func testOrganizerAcceptsTypedFieldsWithoutQuoteOrSentenceValidation() async throws {
        let client=session([try response(journal:"Returned original wording.")]);defer{client.invalidateAndCancel()}
        let result=try await withSyntheticAIConsent { try await FullTranscriptOrganizer.organize("User: Source text.",key:"synthetic",session:client) }
        XCTAssertEqual(result.journal,"Returned original wording.")
        let request=try XCTUnwrap(VoiceExtractionStub.requests.first)
        XCTAssertEqual(request["model"] as? String,"gpt-6-luna")
        XCTAssertEqual(request["store"] as? Bool,false)
        XCTAssertFalse(String(decoding:try JSONSerialization.data(withJSONObject:request),as:UTF8.self).contains("sentence_ids"))
    }

    func testProfileIsNotAttachedAsASecondOrganizationSource() async throws {
        let client=session([try response(journal:"I walked today.")]);defer{client.invalidateAndCancel()}
        let text="User: I walked today. Yes, that was an old preference.\nAssistant: Do you still prefer quiet mornings?"
        _=try await withSyntheticAIConsent { try await FullTranscriptOrganizer.organize(text,key:"synthetic",session:client) }
        XCTAssertEqual(VoiceExtractionStub.requests.first?["input"] as? String,text)
    }

    func testIncompleteOrRefusedResponseNeverReturnsPartialJournal() async throws {
        for failure:[String:Any] in [["status":"incomplete","output":[]],
            ["status":"completed","output":[["content":[["type":"refusal"],["type":"output_text","text":"{}"]]]]]] {
            let client=session([failure]);defer{client.invalidateAndCancel()}
            do { _=try await withSyntheticAIConsent { try await FullTranscriptOrganizer.organize("User: I walked.",key:"synthetic",session:client) };XCTFail("Incomplete response accepted") }
            catch { XCTAssertTrue(error is FullTranscriptOrganizer.Failure) }
            XCTAssertEqual(VoiceExtractionStub.requests.count,1)
        }
    }

    func testReceiptLinksSplitEvidenceOnlyToUserFragmentsAndDecodesOldReceipts() throws {
        let db = try container()
        let talk = VoiceConversation()
        talk.endedAt = .now
        db.mainContext.insert(talk)
        for (id, speaker, text) in [("a", "assistant", "I walked 👟 today."), ("b", "user", "I walked 👟 "), ("c", "user", "today.")] {
            try VoiceConversationStore.receive(.init(conversation: talk, eventID: id, speaker: speaker, text: text), conversation: talk, context: db.mainContext)
        }
        let oldJSON = Data(#"{"organization":{},"journal":{"value":"I walked 👟 today.","evidence":"I walked 👟 today."}}"#.utf8)
        let sections = try JSONDecoder().decode(VoiceJournalSections.self, from: oldJSON)
        _ = try VoiceConversationStore.apply(sections, conversation: talk, context: db.mainContext)
        let receipt = try XCTUnwrap(db.mainContext.fetch(FetchDescriptor<VoiceJournalContribution>()).first)
        let sourced = try JSONDecoder().decode(VoiceJournalSections.self, from: receipt.sections)
        XCTAssertEqual(sourced.sourceKind, "transcriptFragments")
        XCTAssertEqual(sourced.fragmentIDsBySection?["journal"], [talk.id.uuidString + ":b", talk.id.uuidString + ":c"])
    }

    func testReflectionRefreshRejectsInFlightEditsAndDoesNotChangeJournal() throws {
        let db = try container()
        let entry = DailyEntry(date: Calendar.current.date(byAdding: .day, value: -1, to: .now)!)
        entry.journal = String(repeating: "A real day with enough words to reflect on. ", count: 8)
        db.mainContext.insert(entry)
        let old = FindingPayload(health: "", wealth: "", mood: "", time: "", pattern: "Old", helped: "", hurt: "", nextAction: "")
        let updated = FindingPayload(health: "", wealth: "", mood: "", time: "", pattern: "Updated", helped: "", hurt: "", nextAction: "")
        let revision = entry.updatedAt
        try VoiceReflectionPolicy.save(old, entry: entry, sourceUpdatedAt: revision, context: db.mainContext)
        let finding = try XCTUnwrap(db.mainContext.fetch(FetchDescriptor<AIFinding>()).first)
        XCTAssertFalse(VoiceReflectionPolicy.canRefresh(entry, finding: finding, conversations: []))
        entry.updatedAt = revision.addingTimeInterval(1)
        XCTAssertTrue(VoiceReflectionPolicy.canRefresh(entry, finding: finding, conversations: []))
        XCTAssertThrowsError(try VoiceReflectionPolicy.save(updated, entry: entry, sourceUpdatedAt: revision, context: db.mainContext))
        XCTAssertEqual(finding.pattern, "Old")
        let words = entry.journal
        try VoiceReflectionPolicy.save(updated, entry: entry, sourceUpdatedAt: entry.updatedAt, context: db.mainContext)
        XCTAssertEqual(finding.pattern, "Updated")
        XCTAssertEqual(entry.journal, words)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<AIFinding>()), 1)
    }
}
