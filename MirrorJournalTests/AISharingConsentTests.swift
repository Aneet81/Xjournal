import XCTest
import SwiftData
@testable import MirrorJournal

@MainActor func withSyntheticAIConsent<T>(_ action: () async throws -> T) async throws -> T {
    let folder = FileManager.default.temporaryDirectory.appending(path: "consent-synthetic-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let consent = AISharingConsent(url: folder.appending(path: "consent.json"))
    consent.bind("device"); try consent.choose(true, journalServices: true)
    return try await AISharingContext.$consent.withValue(consent) { try await action() }
}

private final class ConsentHTTP: URLProtocol {
    static var requests = 0
    static var pending: ConsentHTTP?
    static var entered: XCTestExpectation?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.requests += 1; Self.pending = self; Self.entered?.fulfill() }
    func finish() {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{\"status\":\"completed\",\"usage\":{\"input_tokens\":7,\"output_tokens\":3}}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}

@MainActor final class AISharingConsentTests: XCTestCase {
    private var folder: URL!
    private let owner = "account:77777777-7777-4777-8777-777777777777"
    override func setUp() { folder = FileManager.default.temporaryDirectory.appending(path: "ai-consent-" + UUID().uuidString) }
    override func tearDown() { try? FileManager.default.removeItem(at: folder); ConsentHTTP.pending = nil; ConsentHTTP.entered = nil; ConsentHTTP.requests = 0 }
    private var url: URL { folder.appending(path: "permission.json") }
    private func store() -> AISharingConsent { let s = AISharingConsent(url: url); s.bind(owner); return s }
    func testRegistrationApprovalIsEmailBoundDurableAndDoesNotAuthorizeAI() throws {
        let consent = store()
        try consent.approveRegistration(email: "  Person@Example.invalid ", minute: 1439, threshold: 1200)
        XCTAssertEqual(try consent.requireRegistration(email: "person@example.invalid").minute, 1439)
        XCTAssertThrowsError(try consent.requireRegistration(email: "other@example.invalid"))
        XCTAssertFalse(consent.allowed)
        consent.bind("device"); XCTAssertFalse(consent.allowed)
        let reopened = store()
        XCTAssertEqual(reopened.registrationApproval?.registrationID, consent.registrationApproval?.registrationID)
        try reopened.cancelRegistration()
        XCTAssertNil(store().registrationApproval)
        XCTAssertThrowsError(try store().requireRegistration())
    }
    func testFailedRegistrationWriteCannotEnableAuthenticationAfterReopen() throws {
        let consent = AISharingConsent(url: url, write: { _, _ in throw AISharingConsent.Failure.storage })
        XCTAssertThrowsError(try consent.approveRegistration(email: "synthetic@example.invalid", minute: 1439, threshold: 1200))
        XCTAssertNil(consent.registrationApproval)
        XCTAssertNil(store().registrationApproval)
    }
    func testLegacyDeviceApprovalCannotAuthorizeAIWithoutCombinedConsent() throws {
        let consent = store()
        consent.bind("device")
        try consent.choose(true)
        XCTAssertFalse(consent.allowed)
        let reopened = AISharingConsent(url: url)
        reopened.bind("device")
        XCTAssertFalse(reopened.allowed)
        XCTAssertThrowsError(try reopened.requirePermission())
    }
    func testFreshDeniedAndExplicitChoiceSurvivesReopen() throws {
        let s = store(); XCTAssertFalse(s.allowed); XCTAssertThrowsError(try s.requirePermission())
        try s.choose(false); XCTAssertFalse(store().allowed)
        try s.choose(true, journalServices: true); XCTAssertTrue(store().allowed)
        try s.choose(false); XCTAssertFalse(store().allowed)
        let data = try Data(contentsOf: url); XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("transcript"))
    }
    func testOwnerDeviceAndSignedOutSeparation() throws {
        let s = store(); try s.choose(true, journalServices: true)
        s.bind("account:88888888-8888-4888-8888-888888888888"); XCTAssertFalse(s.allowed)
        s.bind(nil); XCTAssertThrowsError(try s.requirePermission())
        s.bind("device"); XCTAssertFalse(s.allowed); try s.choose(true, journalServices: true)
        s.bind(owner); XCTAssertTrue(s.allowed)
        s.bind("malformed"); XCTAssertFalse(s.allowed)
    }
    func testRevokeReallowAndOwnerChangeInvalidateOldRequests() throws {
        let s = store(); try s.choose(true, journalServices: true); let old = try s.requirePermission()
        try s.choose(false); XCTAssertThrowsError(try s.validate(old))
        try s.choose(true, journalServices: true); XCTAssertThrowsError(try s.validate(old))
        let next = try s.requirePermission(); s.bind(nil); s.bind(owner); XCTAssertThrowsError(try s.validate(next))
    }
    func testSameOwnerNewLoginInvalidatesLeaseWithoutSwiftUIYield() throws {
        let s = store(); s.bind(owner, session: "login-A"); try s.choose(true, journalServices: true); let old = try s.requirePermission()
        s.bind(owner, session: "login-B"); XCTAssertTrue(s.allowed); XCTAssertThrowsError(try s.validate(old))
    }
    func testCorruptAndStaleVersionCannotAuthorize() throws {
        let s = store(); try s.choose(true, journalServices: true)
        try Data("bad JSON".utf8).write(to: url); XCTAssertFalse(store().allowed); XCTAssertThrowsError(try store().choose(true, journalServices: true))
        let record = AISharingConsent.Record(owner: owner, version: 0, allowed: true, at: .now)
        try JSONEncoder().encode([owner: record]).write(to: url); XCTAssertFalse(store().allowed)
    }
    func testPersistenceFailureDoesNotGrantAndRevocationFailsClosed() throws {
        let s = AISharingConsent(url: url, write: { _,_ in throw CocoaError(.fileWriteNoPermission) }); s.bind(owner)
        XCTAssertThrowsError(try s.choose(true, journalServices: true)); XCTAssertFalse(s.allowed)
        let granted = store(); try granted.choose(true, journalServices: true)
        let blocked = AISharingConsent(url: url, write: { _,_ in throw CocoaError(.fileWriteNoPermission) }); blocked.bind(owner)
        XCTAssertTrue(blocked.allowed); XCTAssertThrowsError(try blocked.choose(false)); XCTAssertFalse(blocked.allowed); XCTAssertFalse(store().allowed)
    }
    func testFailedGrantAfterWritingMainRecordStillReopensDenied() throws {
        let s = AISharingConsent(url: url, write: { data,url in try data.write(to: url); throw CocoaError(.fileWriteUnknown) }); s.bind(owner)
        XCTAssertThrowsError(try s.choose(true, journalServices: true)); XCTAssertFalse(s.allowed); XCTAssertFalse(store().allowed)
    }
    func testFailureToWriteEvenWithdrawalMarkerIsExplicitlyUnconfirmed() throws {
        let s = store(); try s.choose(true, journalServices: true)
        let unavailable = AISharingConsent(url: url, writeIntent: { _,_ in throw CocoaError(.fileWriteNoPermission) }); unavailable.bind(owner)
        do { try unavailable.choose(false); XCTFail("Persistence must not be claimed") }
        catch AISharingConsent.Failure.withdrawalUnconfirmed { }
        XCTAssertFalse(unavailable.allowed)
        // When no persistence is possible the old grant remains. UI must warn/retry before restart.
        XCTAssertTrue(store().allowed)
    }
    func testEveryHTTPKindDeniedBeforeDispatchAndUsageAttempt() async throws {
        let s = store(), config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ConsentHTTP.self]
        let client = URLSession(configuration: config); defer { client.invalidateAndCancel() }
        let ledger = AIUsageLedger(directory: folder.appending(path: "usage"))
        try await AISharingContext.$consent.withValue(s) {
            for kind in AIUsageLedger.Operation.allCases where kind != .voice {
                do { _ = try await AIUsageTransport.data(for: URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!), operation: kind, model: .luna, session: client, ledger: ledger); XCTFail("No permission") } catch is AISharingConsent.Failure { }
            }
        }
        XCTAssertEqual(ConsentHTTP.requests, 0); let usage = await ledger.snapshot(); XCTAssertTrue(usage.records.isEmpty)
    }
    func testDirectFinalDispatchRejectsWithdrawnReallowedAndChangedOwnerLeases() async throws {
        let s = store(); try s.choose(true, journalServices: true)
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ConsentHTTP.self]
        let client = URLSession(configuration: config); defer { client.invalidateAndCancel() }
        let request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        for change in ["withdraw", "reallow", "owner"] {
            s.bind(owner); try s.choose(true, journalServices: true)
            let permission = try s.requirePermission()
            try s.validate(permission) // Earlier authorization passed; the final actor entry must recheck.
            if change == "owner" { s.bind(nil) }
            else { try s.choose(false); if change == "reallow" { try s.choose(true, journalServices: true) } }
            do { _ = try await s.data(for: request, permission: permission, session: client); XCTFail("Stale direct request dispatched") }
            catch is AISharingConsent.Failure { }
        }
        XCTAssertEqual(ConsentHTTP.requests, 0)
    }
    func testRevokeWhileHTTPWaitsRejectsLateResult() async throws {
        let s = store(); try s.choose(true, journalServices: true)
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ConsentHTTP.self]
        let client = URLSession(configuration: config); defer { client.invalidateAndCancel() }
        let ledger = AIUsageLedger(directory: folder.appending(path: "usage"))
        let entered = expectation(description: "request dispatched"); ConsentHTTP.entered = entered
        let request = Task { try await AISharingContext.$consent.withValue(s) {
            try await AIUsageTransport.data(for: URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!), operation: .organization, model: .luna, session: client, ledger: ledger)
        } }
        await fulfillment(of: [entered], timeout: 3)
        try s.choose(false); ConsentHTTP.pending?.finish()
        do { _ = try await request.value; XCTFail("Revoked result accepted") } catch is AISharingConsent.Failure { }
        XCTAssertEqual(ConsentHTTP.requests, 1)
        let usage = await ledger.snapshot(); XCTAssertEqual(usage.inputTokens, 7); XCTAssertEqual(usage.outputTokens, 3)
    }
    func testDeniedLiveAndDormantVoiceStopBeforeMicrophoneOrNetwork() async throws {
        let s = store()
        try await AISharingContext.$consent.withValue(s) {
            let live = LiveVoiceSession(); await live.start(key: "synthetic", today: "Synthetic journal")
            XCTAssertEqual(live.state, .failed); XCTAssertTrue(live.message.contains("Allow OpenAI"))
            let oldVoice = OpenAIVoiceInput()
            do { try await oldVoice.start { _ in }; XCTFail("Must not request audio") } catch is AISharingConsent.Failure { }
            XCTAssertFalse(oldVoice.isBusy)
        }
    }
    func testManualJournalSaveNeedsNoAIConsent() throws {
        XCTAssertFalse(store().allowed)
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let entry = DailyEntry(date: .now); entry.journal = "Typed synthetic note."; db.mainContext.insert(entry); try db.mainContext.save()
        XCTAssertEqual(try db.mainContext.fetch(FetchDescriptor<DailyEntry>()).first?.journal, "Typed synthetic note.")
    }
}
