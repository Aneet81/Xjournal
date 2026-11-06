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
        if let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { Self.requests.append(body) }
        let reply = Self.replies.isEmpty ? ["status": "incomplete"] : Self.replies.removeFirst()
        let bytes = try! JSONSerialization.data(withJSONObject: reply)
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
        coordinator.configure(context: db.mainContext, cloud: CloudSyncCoordinator(configuration: { nil }), persistence: JournalPersistence())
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
        coordinator.configure(context: db.mainContext, cloud: CloudSyncCoordinator(configuration: { nil }), persistence: JournalPersistence())
        await coordinator.recoverPending()
        XCTAssertEqual(old.state, "readOnly")
        XCTAssertEqual(recentEmpty.state, "empty")
        XCTAssertFalse(old.applied)
        XCTAssertEqual(try VoiceConversationStore.userWords(for: old, context: db.mainContext), "Preserved old words")
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 0)
        await coordinator.recoverPending()
        XCTAssertEqual(old.state, "readOnly")
    }

    func testExtractionKeepsPinnedDateAndTreatsHistoricalRecallAsContextOnly() async throws {
        let session=session([try response(sentenceIDs:[1])])
        let result=try await VoiceJournalExtractor.extract(userWords:"What did I learn on April 12? I walked today.",conversation:"assistant: On April 12 you learned planning.",key:"fixture",session:session,journalDay:"2026-11-03")
        XCTAssertEqual(result.journal?.value,"I walked today.")
        let request=try XCTUnwrap(VoiceExtractionStub.requests.first)
        XCTAssertTrue((request["input"] as? String ?? "").contains("JOURNAL_DATE: 2026-11-03"))
        XCTAssertTrue((request["instructions"] as? String ?? "").contains("questions about past entries"))
    }

    func testRecentHistoryAndHistoricalFollowupStaySeparateFromTodaysSavedFactWithControlledExtraction() async throws {
        let db = try container()
        let now = Date.now
        let today = DateKeys.dayKey(for: now)
        let previous = DailyEntry(date: Calendar.current.date(byAdding: .day, value: -1, to: now)!)
        previous.journal = "I learned patience."
        db.mainContext.insert(previous); try db.mainContext.save()
        let coordinator = VoiceJournalCoordinator(savesTalks: false)
        coordinator.configure(context: db.mainContext, cloud: CloudSyncCoordinator(configuration: { nil }), persistence: JournalPersistence())
        let recent = try coordinator.recentJournalContext(today: today, calendar: .current)
        XCTAssertTrue(recent.contains("I learned patience."))
        var contextEvents: [[String: Any]] = []
        try await coordinator.live.sendRecentContext(recent) { contextEvents.append($0) }
        XCTAssertEqual(contextEvents.first?["type"] as? String, "session.thinking.append")
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 0)
        let talk = VoiceConversation(date: now); talk.isJournalSession = true
        db.mainContext.insert(talk)
        let words = "What did I learn yesterday? Was that when I learned patience? I walked today."
        try VoiceConversationStore.receive(.init(conversation: talk, eventID: "user", speaker: "user", text: words), conversation: talk, context: db.mainContext)
        try VoiceConversationStore.receive(.init(conversation: talk, eventID: "agent", speaker: "assistant", text: "Yesterday you learned patience."), conversation: talk, context: db.mainContext)
        let client = session([try response(sentenceIDs: [2])])
        defer { client.invalidateAndCancel() }
        let result = try await VoiceJournalExtractor.extract(userWords: VoiceConversationStore.userWords(for: talk, context: db.mainContext), conversation: "assistant: Yesterday you learned patience.", key: "fixture", session: client, journalDay: today)
        talk.endedAt = now
        let saved = try VoiceConversationStore.apply(result, conversation: talk, context: db.mainContext, now: now)
        XCTAssertEqual(saved.dayKey, today)
        XCTAssertEqual(saved.journal, "I walked today.")
        XCTAssertEqual(previous.journal, "I learned patience.")
        XCTAssertTrue(saved.learned.isEmpty)
        let request = try XCTUnwrap(VoiceExtractionStub.requests.first)
        let input = request["input"] as? String ?? ""
        XCTAssertFalse(input.contains("Partial recent journal excerpts"))
        XCTAssertFalse(input.contains("local DailyEntry/"))
        XCTAssertTrue((request["instructions"] as? String ?? "").contains("questions about past entries"))
        // This proves storage/request separation with a controlled selector, not real-model temporal judgment.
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
        XCTAssertNotNil(guide.guidance(now: 32, microphoneActivity: 29.5, outputActive: false))
        XCTAssertNil(guide.guidance(now: 100, microphoneActivity: 29.5, outputActive: false))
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

    private func response(sentenceIDs: [Int] = [0]) throws -> [String: Any] {
        var sections = Dictionary(uniqueKeysWithValues:VoiceOrganizationRecovery.names.map { ($0,NSNull() as Any) })
        sections["journal"] = sentenceIDs
        let json = String(decoding:try JSONSerialization.data(withJSONObject:sections),as:UTF8.self)
        return ["status":"completed","output":[["content":[["type":"output_text","text":json]]]]]
    }

    func testLongTalkSendsBoundedRequestsAndCommitsOnlyCombinedResult() async throws {
        let text = String(repeating: "I walked. ", count: 310)
        let count = VoiceJournalExtractor.chunks(text).count
        let client = session(try (0..<count).map { _ in try response() })
        defer { client.invalidateAndCancel() }
        let result = try await VoiceJournalExtractor.extract(userWords: text, conversation: String(repeating: "Context", count: 2000), key: "synthetic", session: client)
        XCTAssertEqual(VoiceExtractionStub.requests.count, count)
        XCTAssertEqual(result.journal?.value, Array(repeating: "I walked.", count: count).joined(separator: "\n"))
        for body in VoiceExtractionStub.requests {
            XCTAssertLessThanOrEqual((body["input"] as? String)?.count ?? Int.max, 17000)
            XCTAssertEqual(body["store"] as? Bool, false)
        }
    }

    func testRecoverableProviderUsesSentencePlacementWithoutGeneratedQuotesOrProse() async throws {
        let body = #"{"journal":[0],"learned":[1]}"#
        let client = session([["status":"completed","output":[["content":[["type":"output_text","text":body]]]]]])
        defer { client.invalidateAndCancel() }
        let source = "I walked. I learned patience."
        let result = try await VoiceJournalExtractor.reportChunk(userWords:source,fullSource:source,
            conversation:"assistant: private context is not user evidence",key:"synthetic",session:client,
            journalDay:DateKeys.dayKey(for:.now),chunk:0,requested:["journal","learned"])
        XCTAssertEqual(result.accepted["journal"]?.value,"I walked.")
        XCTAssertEqual(result.accepted["learned"]?.value,"I learned patience.")
        XCTAssertTrue(result.issues.isEmpty)
        let request = try XCTUnwrap(VoiceExtractionStub.requests.first)
        XCTAssertTrue((request["input"] as? String ?? "").contains("Requested sections: journal, learned"))
        XCTAssertTrue((request["input"] as? String ?? "").contains("USER_SENTENCES:"))
        let format = try XCTUnwrap((request["text"] as? [String:Any])?["format"] as? [String:Any])
        let schema = try XCTUnwrap(format["schema"] as? [String:Any])
        let properties = try XCTUnwrap(schema["properties"] as? [String:Any])
        XCTAssertEqual((properties["journal"] as? [String:Any])?["type"] as? String,"array")
        XCTAssertFalse(String(decoding:try JSONSerialization.data(withJSONObject:schema),as:UTF8.self).contains("evidence"))
        XCTAssertEqual(request["model"] as? String,"gpt-4o-mini")
        XCTAssertEqual(request["store"] as? Bool,false)
    }

    func testProfileAndHistoricalFollowupAreNotInsertedAsTodaySentenceEvidence() async throws {
        let client=session([["status":"completed","output":[["content":[["type":"output_text","text":#"{"journal":[0]}"#]]]]]])
        defer { client.invalidateAndCancel() }
        let source="I walked today. Yes, that was an old preference."
        let context="Optional accepted profile: source 2026-11-01: I prefer quiet mornings. assistant: Do you still prefer quiet mornings?"
        let result=try await VoiceJournalExtractor.reportChunk(userWords:source,fullSource:source,conversation:context,key:"synthetic",session:client,journalDay:"2026-11-06",chunk:0,requested:["journal"])
        XCTAssertEqual(result.accepted["journal"]?.value,"I walked today.")
        let input=try XCTUnwrap(VoiceExtractionStub.requests.first?["input"] as? String)
        let sentences=try XCTUnwrap(input.components(separatedBy:"USER_SENTENCES:\n").last?.components(separatedBy:"CONVERSATION_FOR_CONTEXT_ONLY:").first)
        XCTAssertTrue(sentences.contains("old preference")); XCTAssertFalse(sentences.contains("quiet mornings"))
        XCTAssertTrue(input.contains(context)) // Selector receives separate context; this controlled stub cannot establish model judgment.
    }

    func testIncompleteOrRefusedChunkNeverReturnsPartialJournal() async throws {
        for failure: [String: Any] in [
            ["status": "incomplete", "output": []],
            ["status": "completed", "output": [["content": [["type": "refusal"], ["type": "output_text", "text": "{}"]]]]],
        ] {
            let client = session([try response(), failure])
            defer { client.invalidateAndCancel() }
            do {
                _ = try await VoiceJournalExtractor.extract(userWords: String(repeating: "I walked. ", count: 310), conversation: "", key: "synthetic", session: client)
                XCTFail("A failed later chunk must fail the whole extraction")
            } catch { XCTAssertTrue(error.localizedDescription.contains("incomplete")) }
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
