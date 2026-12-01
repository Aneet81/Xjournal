import XCTest
@testable import MirrorJournal

private final class WorkHTTP: URLProtocol {
    static var handler: ((WorkHTTP) -> Void)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.handler?(self) }
    override func stopLoading() {}
    func reply(_ value: [String: Any], status: Int = 200) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: value)); client?.urlProtocolDidFinishLoading(self)
    }
    var body: [String: Any] {
        var bytes = request.httpBody ?? Data()
        if let stream = request.httpBodyStream { stream.open(); defer { stream.close() }; var buffer = [UInt8](repeating: 0, count: 2048)
            while stream.hasBytesAvailable { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; bytes.append(contentsOf: buffer.prefix(count)) }
        }
        return try! JSONSerialization.jsonObject(with: bytes) as! [String: Any]
    }
}
@MainActor final class DurableServiceTests: XCTestCase {
    private func fixture(scope: @escaping () -> String? = { "account:synthetic" }) throws -> (AIRequestGateway, URLSession) {
        let gateway = try AIRequestGateway(url: "https://shared-fixture.supabase.co", publishableKey: "sb_publishable_synthetic", scope: scope, authorize: { "synthetic.session.jwt" })
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [WorkHTTP.self]
        return (gateway, URLSession(configuration: config))
    }
    override func tearDown() { WorkHTTP.handler = nil; super.tearDown() }
    func testLongWorkPollsSavedIdentityAndReplayDoesNotSubmitDifferentJob() async throws {
        let (gateway, session) = try fixture(); defer { session.invalidateAndCancel() }
        let original = try FullTranscriptOrganizer.request(transcript: "User: Synthetic original", key: "unused")
        let lease = try await gateway.prepare(original, operation: "organization")
        var submissions: [String] = [], polls = 0
        WorkHTTP.handler = { protocolValue in
            XCTAssertEqual(protocolValue.request.url?.path, "/functions/v1/journal-work")
            XCTAssertEqual(protocolValue.request.value(forHTTPHeaderField: "apikey"), "sb_publishable_synthetic")
            let body = protocolValue.body, id = body["id"] as! String
            if body["action"] as? String == "submit" { submissions.append(id); protocolValue.reply(["id": id, "state": "queued"], status: 202) }
            else { polls += 1; protocolValue.reply(["id": id, "state": polls == 1 ? "dispatching" : "complete", "result": ["status": "completed", "id": "saved-provider-result", "output": []]]) }
        }
        for _ in 0..<2 {
            let result = try await DurableJournalRequest.data(for: lease, gateway: gateway, session: session, permission: {}, pause: {})
            XCTAssertEqual((try JSONSerialization.jsonObject(with: result.0) as? [String: Any])?["id"] as? String, "saved-provider-result")
        }
        XCTAssertEqual(Set(submissions).count, 1); XCTAssertEqual(submissions.count, 2); XCTAssertEqual(polls, 3)
    }
    func testUnknownDispatchIsHeldWithoutAnotherSubmitOrPoll() async throws {
        let (gateway, session) = try fixture(); defer { session.invalidateAndCancel() }
        let lease = try await gateway.prepare(FullTranscriptOrganizer.request(transcript: "User: Synthetic", key: "unused"), operation: "organization")
        var calls = 0
        WorkHTTP.handler = { value in calls += 1; let id = value.body["id"] as! String
            value.reply(["id": id, "state": calls == 1 ? "queued" : "unknown"], status: calls == 1 ? 202 : 200)
        }
        do { _ = try await DurableJournalRequest.data(for: lease, gateway: gateway, session: session, permission: {}, pause: {}); XCTFail("Unknown paid outcome was accepted") } catch {}
        XCTAssertEqual(calls, 2)
    }
    func testAccountChangeAfterSubmitStopsBeforePolling() async throws {
        var scope: String? = "account:first"
        let (gateway, session) = try fixture(scope: { scope }); defer { session.invalidateAndCancel() }
        let lease = try await gateway.prepare(FullTranscriptOrganizer.request(transcript: "User: Synthetic", key: "unused"), operation: "organization")
        var calls = 0
        WorkHTTP.handler = { value in calls += 1; scope = nil; value.reply(["id": value.body["id"]!, "state": "queued"], status: 202) }
        do { _ = try await DurableJournalRequest.data(for: lease, gateway: gateway, session: session, permission: {}, pause: {}); XCTFail("Changed account received result") } catch {}
        XCTAssertEqual(calls, 1)
    }
    func testCanonicalIdentityAndRetainedCallerIdentitySurviveRelaunch() throws {
        let a = Data(#"{"input":"same","model":"synthetic"}"#.utf8), b = Data(#"{"model":"synthetic","input":"same"}"#.utf8)
        XCTAssertEqual(try DurableJournalRequest.identity(operation: "organization", body: a, explicit: nil), try DurableJournalRequest.identity(operation: "organization", body: b, explicit: nil))
        XCTAssertNotEqual(try DurableJournalRequest.identity(operation: "organization", body: a, explicit: nil), try DurableJournalRequest.identity(operation: "reflection", body: a, explicit: nil))
        XCTAssertEqual(try DurableJournalRequest.identity(operation: "organization", body: a, explicit: "ABC"), "abc")
    }
    func testCallHealthRetriesTransientFailureAndExplicitStopDoesNotRecreate() async {
        let failed = expectation(description: "Control unavailable after bounded retries")
        var pulses = 0, closes = 0
        let lease = LiveCallLease(pulse: { closing in if closing { closes += 1; return true }; pulses += 1; throw URLError(.networkConnectionLost) }, validate: {}, pause: {}, retryPause: {}, failed: { failed.fulfill() })
        lease.start(); await fulfillment(of: [failed], timeout: 3)
        XCTAssertEqual(pulses, 3)
        lease.stop(); lease.stop(); lease.start()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(closes, 1); XCTAssertEqual(pulses, 3)
    }
    func testRevokedCallAuthorityNeverRenewsHealth() async {
        let failed = expectation(description: "Authority rejected")
        var pulses = 0
        let lease = LiveCallLease(pulse: { _ in pulses += 1; return true }, validate: { throw AIRequestGateway.Failure.accountChanged }, pause: {}, failed: { failed.fulfill() })
        lease.start(); await fulfillment(of: [failed], timeout: 3); lease.stop()
        XCTAssertEqual(pulses, 0)
    }
}
