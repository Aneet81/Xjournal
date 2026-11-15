import Foundation
import SwiftData
import XCTest
@testable import MirrorJournal

private final class UsageHTTP: URLProtocol {
    static var bodies: [Data] = []
    static var statuses: [Int] = []
    static var failure: Error?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if let failure = Self.failure { client?.urlProtocol(self, didFailWithError: failure); return }
        let status = Self.statuses.isEmpty ? 200 : Self.statuses.removeFirst()
        let data = Self.bodies.isEmpty ? Data() : Self.bodies.removeFirst()
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}

private final class UsageWriteGate: @unchecked Sendable {
    let entered: XCTestExpectation
    private let lock = NSLock()
    private let releaseSignal = DispatchSemaphore(value: 0)
    private var armed = false
    private var didTimeOut = false
    init(entered: XCTestExpectation) { self.entered = entered }
    func arm() { lock.lock(); armed = true; lock.unlock() }
    func waitOnce() {
        lock.lock(); let shouldWait = armed; armed = false; lock.unlock()
        guard shouldWait else { return }
        entered.fulfill()
        if releaseSignal.wait(timeout: .now() + 5) == .timedOut { lock.lock(); didTimeOut = true; lock.unlock() }
    }
    func release() { releaseSignal.signal() }
    var timedOut: Bool { lock.lock(); defer { lock.unlock() }; return didTimeOut }
}

@MainActor final class AIUsageLedgerTests: XCTestCase {
    private var folders: [URL] = []
    override func tearDown() { for url in folders { try? FileManager.default.removeItem(at: url) }; UsageHTTP.failure = nil }
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "usage-fixture-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true); folders.append(url); return url
    }
    private func session(_ bodies: [Data], statuses: [Int] = []) -> URLSession {
        UsageHTTP.bodies = bodies; UsageHTTP.statuses = statuses; UsageHTTP.failure = nil
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [UsageHTTP.self]
        return URLSession(configuration: configuration)
    }
    private func body(id: String = "resp_synthetic", status: String = "completed", input: Int = 100, output: Int = 20, text: String = "SYNTHETIC_PRIVATE_OUTPUT") throws -> Data {
        try JSONSerialization.data(withJSONObject: ["id": id, "status": status, "model": "SYNTHETIC_PRIVATE_MODEL", "usage": ["input_tokens": input, "output_tokens": output, "total_tokens": input + output, "input_tokens_details": ["cached_tokens": 70], "output_tokens_details": ["reasoning_tokens": 5]], "output": [["content": [["type": "output_text", "text": text]]]]])
    }
    private var request: URLRequest {
        var value = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        value.httpMethod = "POST"; value.httpBody = Data("SYNTHETIC_PRIVATE_PROMPT".utf8)
        value.setValue("Bearer SYNTHETIC_PRIVATE_KEY", forHTTPHeaderField: "Authorization"); return value
    }
    func testTokenSubsetsMissingInvalidAndReportedZeroAreDistinct() async throws {
        let ledger = AIUsageLedger(directory: try folder())
        let valid = try XCTUnwrap(AIUsageLedger.Tokens.read(["input_tokens": 100, "output_tokens": 20, "total_tokens": 120, "input_tokens_details": ["cached_tokens": 70], "output_tokens_details": ["reasoning_tokens": 5]]))
        XCTAssertNil(AIUsageLedger.Tokens.read(["input_tokens": true, "output_tokens": -2, "total_tokens": Double.nan]))
        let invalid = AIUsageLedger.Tokens.read(["input_tokens": 1, "output_tokens": 2, "total_tokens": 99, "input_tokens_details": ["cached_tokens": 20]])
        XCTAssertNil(invalid?.total); XCTAssertNil(invalid?.cachedInput)
        for tokens in [valid, nil, AIUsageLedger.Tokens.read(["input_tokens": 0, "output_tokens": 0, "total_tokens": 0])] {
            let id = await ledger.begin(.organization, model: .mini)
            await ledger.finish(id, outcome: .completed, elapsed: 1, tokens: tokens)
        }
        let result = await ledger.snapshot()
        XCTAssertEqual(result.inputTokens, 100); XCTAssertEqual(result.outputTokens, 20)
        XCTAssertEqual(result.cachedInputTokens, 70); XCTAssertEqual(result.reasoningOutputTokens, 5)
        XCTAssertEqual(result.incompleteCount, 1)
    }
    func testVoiceDuplicateOutOfOrderMissingAndTerminalEventsAreIdempotent() async throws {
        let path = try folder(), ledger = AIUsageLedger(directory: path)
        let id = await ledger.begin(.voice, model: .live)
        await ledger.observeVoice(id, seconds: nil, elapsed: 2)
        await ledger.observeVoice(id, seconds: -1, elapsed: 3)
        await ledger.observeVoice(id, seconds: 12, elapsed: 12)
        await ledger.observeVoice(id, seconds: 12, elapsed: 13)
        await ledger.observeVoice(id, seconds: 10, elapsed: 14)
        await ledger.observeVoice(id, seconds: 15, elapsed: 15)
        await ledger.observeVoice(id, seconds: 15, elapsed: 16, final: true)
        await ledger.finish(id, outcome: .completed, elapsed: 17)
        await ledger.observeVoice(id, seconds: 100, elapsed: 100, final: true)
        await ledger.finish(id, outcome: .failed, elapsed: 100)
        let reopened = AIUsageLedger(directory: path), result = await reopened.snapshot()
        XCTAssertEqual(result.records.count, 1); XCTAssertEqual(result.reportedVoiceSeconds, 15)
        XCTAssertEqual(result.records[0].outcome, .completed); XCTAssertEqual(result.records[0].observedDuration, 17)
        XCTAssertTrue(result.records[0].voiceUsageIsFinal); XCTAssertEqual(result.incompleteCount, 0)
    }
    func testRelaunchMarksUnfinishedAttemptsAndDoesNotInventDowntimeOrFinalUsage() async throws {
        let path = try folder(), ledger = AIUsageLedger(directory: path)
        let id = await ledger.begin(.voice, model: .live, at: Date(timeIntervalSince1970: 100))
        await ledger.observeVoice(id, seconds: 5, elapsed: 5, at: Date(timeIntervalSince1970: 105))
        await ledger.observeVoice(id, seconds: 7, elapsed: 7, at: Date(timeIntervalSince1970: 107)) // In-memory only until checkpoint/finish.
        let reopened = AIUsageLedger(directory: path), result = await reopened.snapshot()
        XCTAssertEqual(result.records[0].id, id); XCTAssertEqual(result.records[0].outcome, .interrupted)
        XCTAssertNil(result.records[0].endedAt); XCTAssertEqual(result.records[0].observedDuration, 5)
        XCTAssertEqual(result.records[0].reportedVoiceSeconds, 5); XCTAssertFalse(result.records[0].voiceUsageIsFinal)
        XCTAssertEqual(result.incompleteCount, 1)
        let again = AIUsageLedger(directory: path), same = await again.snapshot()
        XCTAssertEqual(same.records, result.records)
    }
    func testDuplicateResponseReceiptsAcrossRetriesAndRelaunchCountOnce() async throws {
        let path = try folder(), ledger = AIUsageLedger(directory: path)
        let response = try body(), client = session([response, response, try body(id: "resp_new_attempt")]); defer { client.invalidateAndCancel() }
        for _ in 0..<2 { _ = try await withSyntheticAIConsent { try await AIUsageTransport.data(for: request, operation: .organization, model: .mini, session: client, ledger: ledger) } }
        let two = await ledger.snapshot()
        XCTAssertEqual(two.records.count, 2); XCTAssertEqual(Set(two.records.map(\.id)).count, 2)
        XCTAssertEqual(two.inputTokens, 100); XCTAssertEqual(two.outputTokens, 20)
        XCTAssertNotNil(two.records[0].receiptHash); XCTAssertEqual(two.records[0].receiptHash, two.records[1].receiptHash)
        _ = try await withSyntheticAIConsent { try await AIUsageTransport.data(for: request, operation: .organization, model: .mini, session: client, ledger: ledger) }
        let reopened = AIUsageLedger(directory: path), result = await reopened.snapshot()
        XCTAssertEqual(result.records.count, 3); XCTAssertEqual(result.inputTokens, 200); XCTAssertEqual(result.outputTokens, 40)
        XCTAssertEqual(result.conflictingReceipts, 0)
    }
    func testConflictingReceiptCountsAreKeptButExcludedFromTotals() async throws {
        let ledger = AIUsageLedger(directory: try folder()), client = session([try body(), try body(input: 110)]); defer { client.invalidateAndCancel() }
        for _ in 0..<2 { _ = try await withSyntheticAIConsent { try await AIUsageTransport.data(for: request, operation: .organization, model: .mini, session: client, ledger: ledger) } }
        let result = await ledger.snapshot()
        XCTAssertEqual(result.records.count, 2); XCTAssertEqual(result.conflictingReceipts, 1)
        XCTAssertEqual(result.inputTokens, 0); XCTAssertEqual(result.outputTokens, 0)
        XCTAssertEqual(result.records.map { $0.tokens?.input }, [100, 110])
    }
    func testFailuresCancellationAndRetryHaveSeparateOutcomesWithoutInventedUsage() async throws {
        let ledger = AIUsageLedger(directory: try folder()), client = session([]); defer { client.invalidateAndCancel() }
        UsageHTTP.failure = URLError(.networkConnectionLost)
        do { _ = try await withSyntheticAIConsent { try await AIUsageTransport.data(for: request, operation: .organization, model: .mini, session: client, ledger: ledger) }; XCTFail() } catch { }
        UsageHTTP.failure = URLError(.cancelled)
        do { _ = try await withSyntheticAIConsent { try await AIUsageTransport.data(for: request, operation: .organization, model: .mini, session: client, ledger: ledger) }; XCTFail() } catch { }
        UsageHTTP.failure = nil; UsageHTTP.bodies = [Data(#"{"error":{"message":"SYNTHETIC_PRIVATE_ERROR"}}"#.utf8)]; UsageHTTP.statuses = [429]
        _ = try await withSyntheticAIConsent { try await AIUsageTransport.data(for: request, operation: .organization, model: .mini, session: client, ledger: ledger) }
        UsageHTTP.bodies = [try JSONSerialization.data(withJSONObject: ["status": "incomplete", "output": []])]
        _ = try await withSyntheticAIConsent { try await AIUsageTransport.data(for: request, operation: .organization, model: .mini, session: client, ledger: ledger) }
        let result = await ledger.snapshot()
        XCTAssertEqual(result.records.map(\.outcome), [.transportError, .cancelled, .httpError, .incomplete])
        XCTAssertEqual(result.incompleteCount, 4); XCTAssertEqual(Set(result.records.map(\.id)).count, 4)
    }
    func testPrivateContentHeadersErrorsAndRawProviderIDsNeverEnterArchive() async throws {
        let path = try folder(), ledger = AIUsageLedger(directory: path), client = session([try body(id: "resp_SYNTHETIC_PRIVATE_ID")]); defer { client.invalidateAndCancel() }
        _ = try await withSyntheticAIConsent { try await AIUsageTransport.data(for: request, operation: .dayMemoryEvidence, model: .mini, session: client, ledger: ledger) }
        let text = try String(contentsOf: path.appending(path: "usage.json"), encoding: .utf8)
        for privateText in ["SYNTHETIC_PRIVATE", "Authorization", "input_text", "output_text", "Bearer", "api.openai.com"] { XCTAssertFalse(text.contains(privateText)) }
        let result = await ledger.snapshot()
        XCTAssertEqual(result.records[0].model, .mini); XCTAssertEqual(result.records[0].operation, .dayMemoryEvidence)
    }
    func testCorruptArchiveIsPreservedAndNeverReset() async throws {
        let path = try folder(), bytes = Data("SYNTHETIC_CORRUPT_ARCHIVE".utf8)
        try bytes.write(to: path.appending(path: "usage.json"))
        let ledger = AIUsageLedger(directory: path)
        let id = await ledger.begin(.organization, model: .mini); await ledger.finish(id, outcome: .completed, elapsed: 1)
        let result = await ledger.snapshot()
        XCTAssertNotNil(result.warning); XCTAssertEqual(try Data(contentsOf: path.appending(path: "usage.json")), bytes)
    }
    func testOptionalStorageFailureDoesNotFailRequestAndLaterSaveRecovers() async throws {
        let path = try folder(), blocked = path.appending(path: "blocked")
        try Data("synthetic blocker".utf8).write(to: blocked)
        let ledger = AIUsageLedger(directory: blocked), client = session([try body()]); defer { client.invalidateAndCancel() }
        let (data, _) = try await withSyntheticAIConsent { try await AIUsageTransport.data(for: request, operation: .organization, model: .mini, session: client, ledger: ledger) }
        XCTAssertFalse(data.isEmpty)
        let failed = await ledger.snapshot(); XCTAssertNotNil(failed.warning)
        try FileManager.default.removeItem(at: blocked) // Test-owned blocker only.
        let id = await ledger.begin(.reflection, model: .reflection); await ledger.finish(id, outcome: .failed, elapsed: 1)
        let result = await ledger.snapshot(); XCTAssertNil(result.warning)
        let reopened = AIUsageLedger(directory: blocked), persisted = await reopened.snapshot()
        XCTAssertEqual(persisted.records.count, 2); XCTAssertEqual(persisted.inputTokens, 100)
    }
    func testConcurrentAttemptsAreNotLost() async throws {
        let ledger = AIUsageLedger(directory: try folder())
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<30 { group.addTask {
                let id = await ledger.begin(.organization, model: .mini)
                await ledger.finish(id, outcome: .completed, elapsed: 1, tokens: .init(input: 1, output: 2, total: 3, cachedInput: nil, reasoningOutput: nil))
            } }
        }
        let result = await ledger.snapshot()
        XCTAssertEqual(result.records.count, 30); XCTAssertEqual(result.inputTokens, 30); XCTAssertEqual(result.outputTokens, 60)
    }
    func testActualOrganizationReflectionAndEvidenceBoundariesRecordExpectedOperations() async throws {
        let ledger = AIUsageLedger(directory: try folder())
        var sections = Dictionary(uniqueKeysWithValues: FullJournalFields.textNames.map { ($0, "" as Any) }); sections["journal"] = "I walked today."; sections["rating"] = NSNull()
        let sectionText = String(decoding: try JSONSerialization.data(withJSONObject: sections), as: UTF8.self)
        let reflectionText = #"{"health":"h","wealth":"w","mood":"m","time":"t"}"#
        let citationText = #"{"citations":[{"sourceID":"fixture","quote":"I walked today."}]}"#
        let client = session([try body(id: "resp_org", text: sectionText), try body(id: "resp_reflect", text: reflectionText), try body(id: "resp_evidence", text: citationText)]); defer { client.invalidateAndCancel() }
        try await AIUsageContext.$ledger.withValue(ledger) {
            _ = try await withSyntheticAIConsent { try await FullTranscriptOrganizer.organize("User: I walked today.", key: "synthetic", session: client) }
            let entry = DailyEntry(date: .now); entry.journal = "Synthetic notes."
            _ = try await withSyntheticAIConsent { try await OpenAIClient.analyze(today: entry, history: [], apiKey: "synthetic", session: client) }
            _ = try await withSyntheticAIConsent { try await DayMemoryAnswerer.answer(question: "What happened?", sources: [.init(id: "fixture", kind: "user journal field", text: "I walked today.")], issues: [], previous: "", key: "synthetic", session: client) }
        }
        let result = await ledger.snapshot()
        XCTAssertEqual(result.records.map(\.operation), [.organization, .reflection, .dayMemoryEvidence])
        XCTAssertEqual(result.records.map(\.model), [.luna, .luna, .mini])
        XCTAssertEqual(result.inputTokens, 300); XCTAssertEqual(result.outputTokens, 60)
        XCTAssertTrue(result.records.allSatisfy { $0.outcome == .completed })
    }
    func testCompletedAPICanFailEvidenceValidationWithoutErasingUsage() async throws {
        let ledger = AIUsageLedger(directory: try folder()), client = session([try body(text: #"{"citations":[{"sourceID":"not-a-source","quote":"invented"}]}"#)]); defer { client.invalidateAndCancel() }
        do {
            _ = try await AIUsageContext.$ledger.withValue(ledger) {
                try await withSyntheticAIConsent { try await DayMemoryAnswerer.answer(question: "What happened?", sources: [.init(id: "fixture", kind: "user", text: "I walked.")], issues: [], previous: "", key: "synthetic", session: client) }
            }
            XCTFail("Evidence validation must still fail")
        } catch { }
        let result = await ledger.snapshot()
        XCTAssertEqual(result.records[0].outcome, .completed); XCTAssertEqual(result.inputTokens, 100)
    }
    func testProviderTerminalNonterminalRefusalAndMalformedOutcomesRetainUnknownUsage() async throws {
        let ledger = AIUsageLedger(directory: try folder())
        let statuses = ["cancelled", "queued", "in_progress", "failed"]
        var responses = try statuses.map { try JSONSerialization.data(withJSONObject: ["status": $0, "output": []]) }
        responses.append(try JSONSerialization.data(withJSONObject: ["status": "completed", "output": [["content": [["type": "refusal", "refusal": "SYNTHETIC_PRIVATE_REFUSAL"]]]]]))
        responses.append(Data("SYNTHETIC_PRIVATE_NON_JSON".utf8))
        let client = session(responses); defer { client.invalidateAndCancel() }
        for _ in responses { _ = try await withSyntheticAIConsent { try await AIUsageTransport.data(for: request, operation: .organization, model: .mini, session: client, ledger: ledger) } }
        let result = await ledger.snapshot()
        XCTAssertEqual(result.records.map(\.outcome), [.cancelled, .incomplete, .incomplete, .failed, .refused, .invalidResponse])
        XCTAssertEqual(result.incompleteCount, 6)
    }

    func testPartialThenFullReceiptAcrossReopenMergesKnownFieldsOnceWithoutRewritingAttempts() async throws {
        let path = try folder(), first = AIUsageLedger(directory: path), hash = String(repeating: "a", count: 64)
        let one = await first.begin(.organization, model: .mini)
        await first.finish(one, outcome: .completed, elapsed: 1,
            tokens: .init(input: 100, output: nil, total: nil, cachedInput: nil, reasoningOutput: nil), receiptHash: hash)
        let second = AIUsageLedger(directory: path)
        let two = await second.begin(.organization, model: .mini)
        await second.finish(two, outcome: .completed, elapsed: 2,
            tokens: .init(input: 100, output: 20, total: 120, cachedInput: 70, reasoningOutput: 5), receiptHash: hash)
        let final = AIUsageLedger(directory: path), result = await final.snapshot()
        XCTAssertEqual(result.conflictingReceipts, 0)
        XCTAssertEqual(result.inputTokens, 100); XCTAssertEqual(result.outputTokens, 20)
        XCTAssertEqual(result.cachedInputTokens, 70); XCTAssertEqual(result.reasoningOutputTokens, 5)
        XCTAssertEqual(result.records.count, 2); XCTAssertNil(result.records[0].tokens?.output)
        XCTAssertEqual(result.records[1].tokens?.output, 20)
    }
    func testComplementaryPartialReceiptsMergeAcrossReopenWithoutInventingMissingFields() async throws {
        let path = try folder(), first = AIUsageLedger(directory: path), hash = String(repeating: "b", count: 64)
        let reports: [AIUsageLedger.Tokens] = [
            .init(input: 100, output: nil, total: nil, cachedInput: 70, reasoningOutput: nil),
            .init(input: nil, output: 20, total: nil, cachedInput: nil, reasoningOutput: 5),
            .init(input: nil, output: nil, total: 120, cachedInput: nil, reasoningOutput: nil)]
        for report in reports {
            let id = await first.begin(.organization, model: .mini)
            await first.finish(id, outcome: .completed, elapsed: 1, tokens: report, receiptHash: hash)
        }
        let reopened = AIUsageLedger(directory: path), result = await reopened.snapshot()
        XCTAssertEqual(result.conflictingReceipts, 0)
        XCTAssertEqual(result.inputTokens, 100); XCTAssertEqual(result.outputTokens, 20)
        XCTAssertEqual(result.cachedInputTokens, 70); XCTAssertEqual(result.reasoningOutputTokens, 5)
        XCTAssertEqual(result.records.count, 3)
        XCTAssertNil(result.records[0].tokens?.output); XCTAssertNil(result.records[1].tokens?.input)
    }

    func testMergedFieldsStillFlagRealValueAndCrossFieldContradictionsWithoutErasingReports() async throws {
        let path = try folder(), ledger = AIUsageLedger(directory: path), hash = String(repeating: "c", count: 64)
        let reports: [AIUsageLedger.Tokens] = [
            .init(input: 50, output: nil, total: nil, cachedInput: nil, reasoningOutput: nil),
            .init(input: nil, output: nil, total: nil, cachedInput: 70, reasoningOutput: nil)]
        for report in reports {
            let id = await ledger.begin(.organization, model: .mini)
            await ledger.finish(id, outcome: .completed, elapsed: 1, tokens: report, receiptHash: hash)
        }
        let reopened = AIUsageLedger(directory: path), result = await reopened.snapshot()
        XCTAssertEqual(result.conflictingReceipts, 1); XCTAssertEqual(result.inputTokens, 0)
        XCTAssertEqual(result.records.map(\.tokens), reports.map(Optional.some))
        let conflicting = AIUsageLedger.Tokens.merge([
            .init(input: 0, output: nil, total: nil, cachedInput: nil, reasoningOutput: nil),
            .init(input: 10, output: nil, total: nil, cachedInput: nil, reasoningOutput: nil)])
        XCTAssertTrue(conflicting.conflict) // Explicit zero is reported information, not an absent field.
        let compatible = AIUsageLedger.Tokens.merge([
            .init(input: 0, output: nil, total: nil, cachedInput: nil, reasoningOutput: nil),
            .init(input: nil, output: 0, total: nil, cachedInput: nil, reasoningOutput: nil)])
        XCTAssertFalse(compatible.conflict); XCTAssertNil(compatible.tokens?.total)
        XCTAssertEqual(compatible.tokens?.input, 0); XCTAssertEqual(compatible.tokens?.output, 0)
    }
    func testSlowUsageWriteDoesNotBlockEventProducerAndCoalescesBeforeTerminalSave() async throws {
        let entered = expectation(description: "Usage actor is blocked immediately before disk write")
        let gate = UsageWriteGate(entered: entered); defer { gate.release() }
        let path = try folder(), ledger = AIUsageLedger(directory: path, beforeWrite: { gate.waitOnce() })
        let id = await ledger.begin(.voice, model: .live)
        gate.arm()
        var originalAwaitReturned = false
        // Reproduce the old receive-loop await: this cannot return while the writer is held.
        let oldAwait = Task {
            await ledger.observeVoice(id, seconds: 1, elapsed: 1)
            originalAwaitReturned = true
        }
        await fulfillment(of: [entered], timeout: 2)
        XCTAssertFalse(originalAwaitReturned)
        let recorder = VoiceUsageRecorder(ledger: ledger, id: id)
        var processedOtherEvents = 0
        for seconds in 2...1000 {
            recorder.observe(seconds: Double(seconds), elapsed: Double(seconds), final: seconds == 1000)
            processedOtherEvents += 1 // Other event handling remains possible before the held write returns.
        }
        recorder.finish(outcome: .completed, elapsed: 1001)
        recorder.observe(seconds: 2000, elapsed: 2000, final: true) // Late event after End is ignored.
        recorder.finish(outcome: .failed, elapsed: 3000) // Duplicate terminal callback is ignored.
        XCTAssertEqual(processedOtherEvents, 999)
        XCTAssertEqual(recorder.pendingObservationCount, 1); XCTAssertTrue(recorder.hasPendingFinish)
        XCTAssertFalse(originalAwaitReturned)
        gate.release()
        await oldAwait.value; await recorder.flush()
        XCTAssertFalse(gate.timedOut)
        let reopened = AIUsageLedger(directory: path), result = await reopened.snapshot()
        XCTAssertEqual(result.records.count, 1); XCTAssertEqual(result.records[0].id, id)
        XCTAssertEqual(result.reportedVoiceSeconds, 1000); XCTAssertTrue(result.records[0].voiceUsageIsFinal)
        XCTAssertEqual(result.records[0].outcome, .completed); XCTAssertEqual(result.records[0].observedDuration, 1001)
        XCTAssertEqual(recorder.pendingObservationCount, 0); XCTAssertFalse(recorder.hasPendingFinish)
    }

    func testSyntheticAppHostNamespacesPreserveReopenWithoutSharingUsage() async throws {
        let a="usage-"+UUID().uuidString,b="usage-"+UUID().uuidString
        let first=AIUsageLedger(testID:a),other=AIUsageLedger(testID:b)
        let firstURL=await first.url,otherURL=await other.url
        folders += [firstURL.deletingLastPathComponent(),otherURL.deletingLastPathComponent()]
        XCTAssertNotEqual(firstURL,otherURL)
        XCTAssertTrue(firstURL.path.contains("/AIUsage/UITests/"+a+"/usage.json"))
        _ = await first.begin(.voice,model:.live)
        let own=await first.snapshot(),unrelated=await other.snapshot()
        XCTAssertEqual(own.records.count,1);XCTAssertTrue(unrelated.records.isEmpty)
        let reopened=AIUsageLedger(testID:a);let restored=await reopened.snapshot()
        XCTAssertEqual(restored.records.count,1);XCTAssertEqual(restored.records[0].outcome,.interrupted)
    }
    func testExplicitUsageFixtureDirectoryIsNotRewrittenByAppHostNamespace() async throws {
        let directory=try folder(),ledger=AIUsageLedger(directory:directory,testID:UUID().uuidString)
        let ledgerURL=await ledger.url
        XCTAssertEqual(ledgerURL,directory.appending(path:"usage.json"))
        _ = await ledger.begin(.organization,model:.mini)
        let reopened=AIUsageLedger(directory:directory,testID:UUID().uuidString)
        let restored=await reopened.snapshot();XCTAssertEqual(restored.records.count,1)
    }

    func testUnitSchemeActuallyIsolatesTheDefaultUsageLedger() async throws {
        let id=try XCTUnwrap(ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"],"Unit app-host launches must be explicitly synthetic")
        let ledger=AIUsageLedger();let url=await ledger.url
        XCTAssertTrue(url.path.contains("/AIUsage/UITests/"+id+"/usage.json"))
    }

}
