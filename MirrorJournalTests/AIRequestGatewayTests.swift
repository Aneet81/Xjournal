import XCTest
@testable import MirrorJournal

private final class GatewayHTTP: URLProtocol {
    static var handler: ((GatewayHTTP) -> Void)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    private(set) var wire: [String: Any] = [:]
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }; var bytes = [UInt8](repeating: 0, count: 2048)
            while stream.hasBytesAvailable { let n = stream.read(&bytes, maxLength: bytes.count); if n <= 0 { break }; body.append(contentsOf: bytes.prefix(n)) }
        }
        wire = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        Self.handler?(self)
    }
    override func stopLoading() {}
    func complete(body: Data = Data(#"{"id":"synthetic-paid-response","status":"completed","usage":{"input_tokens":100,"output_tokens":20,"total_tokens":120},"output":[]}"#.utf8)) {
        let submitting = wire["action"] as? String == "submit"
        let id = wire["id"] as? String ?? "invalid"
        let result = (try? JSONSerialization.jsonObject(with: body)) ?? [:]
        let envelope: [String: Any] = submitting ? ["id": id, "state": "queued"] : ["id": id, "state": "complete", "result": result]
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: submitting ? 202 : 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: envelope))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class AIRequestGatewayTests: XCTestCase {
    #if DEBUG && targetEnvironment(simulator)
    func testSyntheticAccountHostRejectsProviderCredentialsAndDispatch() async throws {
        let keys = ["JOURNAL_SYNTHETIC_AUTH", "JOURNAL_SIGN_IN_PREVIEW", "JOURNAL_UI_TEST_ID"]
        let previous = keys.map { ProcessInfo.processInfo.environment[$0] }
        defer { for (key, value) in zip(keys, previous) { if let value { setenv(key, value, 1) } else { unsetenv(key) } } }
        setenv(keys[0], "1", 1); setenv(keys[1], "1", 1); setenv(keys[2], UUID().uuidString, 1)
        XCTAssertTrue(AccountUITestFixture.enabled)
        XCTAssertThrowsError(try AIRequestGateway.credential())
        let request = try FullTranscriptOrganizer.request(transcript: "User: Synthetic.", key: "synthetic")
        do { _ = try await AIRequestGateway.prepare(request, operation: "organization"); XCTFail("Synthetic host allowed AI dispatch") } catch {}
    }
    #endif
    func testPackagedServiceStillRequiresAuthorizedRuntimeBeforeDispatch() async throws {
        XCTAssertNil(AIRequestGateway.shared)
        let request=try FullTranscriptOrganizer.request(transcript:"User: Synthetic.",key:"synthetic")
        if AIRequestGateway.configuredURL == nil {
            XCTAssertThrowsError(try AIRequestGateway.credential())
        } else {
            XCTAssertEqual(try AIRequestGateway.credential(), "server-authenticated")
            XCTAssertNotNil(LiveWebRTCSetup.hostedEndpoints(
                setup: Bundle.main.object(forInfoDictionaryKey: "JournalWebRTCSetupURL") as? String,
                organization: Bundle.main.object(forInfoDictionaryKey: "JournalTalkOrganizationURL") as? String,
                project: AIRequestGateway.configuredURL))
        }
        do { _ = try await AIRequestGateway.prepare(request,operation:"organization");XCTFail("Build settings bypassed runtime account authorization") } catch {}
    }
    func testHostedTalkOrganizerSendsOnlyAcknowledgedIdentityAndUsesExistingDecoder() async throws {
        let origin = "https://synthetic.supabase.co"
        let gateway = try AIRequestGateway(url: origin, scope: { "test" }, authorize: { "synthetic.session.jwt" })
        let package = SessionTranscript(session: TurnSession(conversationID: UUID().uuidString,
            dayKey: "2026-11-22", timeZone: "UTC", startedAt: .now, endedAt: .now, state: "ended", revision: 7))
        let fields = FullJournalFields(wakeUp: "", studyHours: "", workHours: "", didRight: "", learned: "",
            forTomorrow: "", journal: "Synthetic result.", didWrong: "", bedtime: "", rating: nil)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(fields)) as? [String: Any])
        object["rating"] = NSNull()
        let text = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        let reply = try JSONSerialization.data(withJSONObject: [
            "status": "completed", "output": [["content": [["type": "output_text", "text": text]]]],
        ])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GatewayHTTP.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel(); GatewayHTTP.handler = nil }
        GatewayHTTP.handler = { protocolRequest in
            let request = protocolRequest.request
            XCTAssertEqual(request.url?.absoluteString, origin + "/functions/v1/journal-work")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic.session.jwt")
            XCTAssertEqual(request.value(forHTTPHeaderField: "apikey"), "synthetic-publishable")
            let sent: [String: Any]? = protocolRequest.wire
            if sent?["action"] as? String == "poll" { protocolRequest.complete(body: reply); return }
            XCTAssertEqual(Set(sent?.keys.map { $0 } ?? []), ["action", "id", "operation", "body"])
            XCTAssertEqual(sent?["operation"] as? String, "talkOrganization")
            let source = sent?["body"] as? [String: Any]
            XCTAssertEqual(Set(source?.keys.map { $0 } ?? []), ["sessionID", "revision"])
            XCTAssertEqual(source?["sessionID"] as? String, package.conversationID)
            XCTAssertEqual(source?["revision"] as? Int, package.revision)
            protocolRequest.complete(body: reply)
        }
        let result = try await withSyntheticAIConsent {
            try await FullTranscriptOrganizer.organizeTalk(package, gateway: gateway, publishableKey: "synthetic-publishable", session: session)
        }
        XCTAssertEqual(result, fields)
    }

    func testSharedTransportRejectsStaleResultButRetainsReportedUsage() async throws {
        var scope: String? = "A"
        let gateway = try AIRequestGateway(url: "https://synthetic.example", scope: { scope }, authorize: { "synthetic.session.jwt" })
        AIRequestGateway.shared = gateway
        defer { AIRequestGateway.shared = nil; GatewayHTTP.handler = nil }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let ledger = AIUsageLedger(directory: folder)
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [GatewayHTTP.self]
        let session = URLSession(configuration: configuration); defer { session.invalidateAndCancel() }
        GatewayHTTP.handler = { protocolRequest in
            Task { @MainActor in
                XCTAssertEqual(protocolRequest.request.url?.host, "synthetic.example")
                XCTAssertEqual(protocolRequest.request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic.session.jwt")
                if protocolRequest.wire["action"] as? String == "poll" { scope = nil }
                protocolRequest.complete()
            }
        }
        let request = try FullTranscriptOrganizer.request(transcript: "User: Original.", key: "synthetic-project-key")
        do { _ = try await withSyntheticAIConsent { try await AIUsageTransport.data(for: request, operation: .organization, model: .luna, session: session, ledger: ledger) }; XCTFail("Stale response escaped") } catch {}
        let snapshot = await ledger.snapshot()
        XCTAssertEqual(snapshot.records.count, 1)
        XCTAssertEqual(snapshot.records.first?.outcome, .cancelled)
        XCTAssertEqual(snapshot.records.first?.tokens?.input, 100)
        XCTAssertEqual(snapshot.records.first?.tokens?.output, 20)
        XCTAssertNotNil(snapshot.records.first?.receiptHash)
    }
    func testConsentWithdrawalDuringGatewayAuthorizationPreventsDispatchAndReallowSucceeds() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let consent = AISharingConsent(url: folder.appending(path: "consent.json"))
        consent.bind("device"); try consent.choose(true, journalServices: true)
        var resume: CheckedContinuation<String, Never>?
        var authorizeCount = 0, dispatches = 0
        let gateway = try AIRequestGateway(url: "https://synthetic.example", scope: { "owner-A" }, authorize: {
            authorizeCount += 1
            if authorizeCount == 1 { return await withCheckedContinuation { resume = $0 } }
            return "synthetic.jwt"
        })
        AIRequestGateway.shared = gateway
        defer { AIRequestGateway.shared = nil; GatewayHTTP.handler = nil }
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [GatewayHTTP.self]
        let session = URLSession(configuration: configuration); defer { session.invalidateAndCancel() }
        GatewayHTTP.handler = { request in dispatches += 1; request.complete() }
        let request = try FullTranscriptOrganizer.request(transcript: "User: Synthetic original.", key: "synthetic")
        let ledger = AIUsageLedger(directory: folder.appending(path: "usage"))
        let pending = Task { try await AISharingContext.$consent.withValue(consent) {
            try await AIUsageTransport.data(for: request, operation: .organization, model: .luna, session: session, ledger: ledger)
        } }
        while resume == nil { await Task.yield() }
        try consent.choose(false); resume?.resume(returning: "synthetic.jwt")
        do { _ = try await pending.value; XCTFail("Withdrawn request dispatched") } catch {}
        XCTAssertEqual(dispatches, 0)
        try consent.choose(true, journalServices: true)
        let (_, response) = try await AISharingContext.$consent.withValue(consent) {
            try await AIUsageTransport.data(for: request, operation: .organization, model: .luna, session: session, ledger: ledger)
        }
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(dispatches, 2)
    }
    func testFinalGatewayDispatchChecksOriginatingConsentLease() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder); GatewayHTTP.handler = nil }
        let consent = AISharingConsent(url: folder.appending(path: "consent.json"))
        consent.bind("device"); try consent.choose(true, journalServices: true)
        let permission = try consent.requirePermission()
        let gateway = try AIRequestGateway(url: "https://synthetic.example", scope: { "same-owner" }, authorize: { "synthetic.jwt" })
        let lease = try await gateway.prepare(FullTranscriptOrganizer.request(transcript: "User: Original.", key: "synthetic"), operation: "organization")
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [GatewayHTTP.self]
        let session = URLSession(configuration: configuration); defer { session.invalidateAndCancel() }
        var dispatched = 0; GatewayHTTP.handler = { request in dispatched += 1; request.complete() }
        try consent.choose(false); try consent.choose(true, journalServices: true)
        do { _ = try await gateway.data(for: lease, session: session, permission: { try consent.validate(permission) }); XCTFail("Old permission escaped") } catch {}
        XCTAssertEqual(dispatched, 0)
    }
    func testRenewalReadsFreshTokenAndRejectsScopeChangeDuringRefresh() async throws {
        var scope:String?="A-generation",calls=0,resume:CheckedContinuation<String,Never>?
        let gateway=try AIRequestGateway(url:"https://synthetic.example",scope:{scope},authorize:{
            calls+=1
            if calls==1 {return "initial.synthetic.jwt"}
            if calls==2 {return "fresh.synthetic.jwt"}
            return await withCheckedContinuation{resume=$0}
        })
        let lease=try await gateway.prepare(URLRequest(url:URL(string:"wss://api.openai.com/v1/live/sessions")!),operation:"voice")
        let fresh=try await gateway.renewedAuthorization(for:lease)
        XCTAssertEqual(fresh,"Bearer fresh.synthetic.jwt")
        let pending=Task {try await gateway.renewedAuthorization(for:lease)}
        while resume==nil {await Task.yield()}
        scope=nil;resume?.resume(returning:"old.synthetic.jwt")
        do {_ = try await pending.value;XCTFail("Stale renewal escaped")}catch{}
    }
    func testRoutesExactFullScriptWithoutProviderKey() async throws {
        let script = "User: " + String(repeating: "I tried. 静かな朝 🙂\n", count: 9000) + "Assistant: How was it?"
        let original = try FullTranscriptOrganizer.request(transcript: script, key: "synthetic-provider-key")
        let gateway = try AIRequestGateway(url: "https://synthetic.example", scope: { "owner-A-generation-1" }, authorize: { "synthetic.session.jwt" })
        let lease = try await gateway.prepare(original, operation: "organization")
        XCTAssertEqual(lease.request.url?.absoluteString, "https://synthetic.example/functions/v1/journal-ai")
        XCTAssertEqual(lease.request.value(forHTTPHeaderField: "X-Journal-Operation"), "organization")
        XCTAssertEqual(lease.request.httpBody, original.httpBody)
        XCTAssertEqual(lease.request.timeoutInterval, 300)
        XCTAssertEqual(lease.request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic.session.jwt")
        XCTAssertFalse(String(describing: lease.request.allHTTPHeaderFields).contains("synthetic-provider-key"))
        try gateway.validate(lease)
    }
    func testOwnerChangeDuringSuspendedAuthorizationPreventsDispatch() async throws {
        var scope: String? = "A"
        var resume: CheckedContinuation<String, Never>?
        let gateway = try AIRequestGateway(url: "https://synthetic.example", scope: { scope }, authorize: {
            await withCheckedContinuation { resume = $0 }
        })
        let request = try FullTranscriptOrganizer.request(transcript: "User: Original.", key: "synthetic")
        let task = Task { try await gateway.prepare(request, operation: "organization") }
        while resume == nil { await Task.yield() }
        scope = "B"; resume?.resume(returning: "old.session.jwt")
        do { _ = try await task.value; XCTFail("Stale dispatch") } catch {}
    }
    func testLateResponseAndSignedOutScopeRejected() async throws {
        var scope: String? = "A"
        let gateway = try AIRequestGateway(url: "https://synthetic.example", scope: { scope }, authorize: { "synthetic.jwt" })
        let request = try FullTranscriptOrganizer.request(transcript: "User: Original.", key: "synthetic")
        let lease = try await gateway.prepare(request, operation: "organization")
        scope = nil
        XCTAssertThrowsError(try gateway.validate(lease))
        do { _ = try await gateway.prepare(request, operation: "organization"); XCTFail("Signed-out dispatch") } catch {}
    }
    func testLiveRetainsProtocolAndRejectsOtherProviderEndpoints() async throws {
        let gateway = try AIRequestGateway(url: "https://synthetic.example", scope: { "A" }, authorize: { "synthetic.jwt" })
        let live = URLRequest(url: URL(string: "wss://api.openai.com/v1/live/sessions")!)
        let lease = try await gateway.prepare(live, operation: "voice")
        XCTAssertEqual(lease.request.url?.absoluteString, "wss://synthetic.example/v1/live/sessions")
        let realtime = URLRequest(url: URL(string: "wss://api.openai.com/v1/realtime?intent=transcription")!)
        do { _ = try await gateway.prepare(realtime, operation: "voice"); XCTFail("Unsupported transport") } catch {}
        for url in ["http://example.com", "https://key@example.com", "https://example.com?token=secret", "https://example.com/other"] {
            XCTAssertThrowsError(try AIRequestGateway(url: url, scope: { "A" }, authorize: { "synthetic" }))
        }
    }
    func testCommonSupabaseTransportIncludesPublishableKeyAndAccountAuthorization() async throws {
        let gateway = try AIRequestGateway(url: "https://synthetic.supabase.co", publishableKey: "synthetic-public", scope: { "account-generation" }, authorize: { "synthetic.session.jwt" })
        let original = try FullTranscriptOrganizer.request(transcript: "User: Saved original.", key: "unused-device-key")
        let lease = try await gateway.prepare(original, operation: "organization")
        XCTAssertEqual(lease.request.url?.path, "/functions/v1/journal-ai")
        XCTAssertEqual(lease.request.value(forHTTPHeaderField: "apikey"), "synthetic-public")
        XCTAssertEqual(lease.request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic.session.jwt")
        XCTAssertNil(lease.request.value(forHTTPHeaderField: "X-Xjournal-Talk-Test"))
    }

}
