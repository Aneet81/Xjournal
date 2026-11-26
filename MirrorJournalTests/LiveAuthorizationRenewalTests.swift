import XCTest
@testable import MirrorJournal

@MainActor final class LiveAuthorizationRenewalTests: XCTestCase {
    private func frame(_ nonce: String = UUID().uuidString, delay: Any = 1) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["type":"gateway.auth.required","nonce":nonce,"renewAfterMs":delay])
    }
    private func wait(_ ready: () -> Bool) async throws {
        let until=ContinuousClock.now.advanced(by:.seconds(2))
        while !ready(), ContinuousClock.now < until { await Task.yield() }
        XCTAssertTrue(ready())
    }
    func testControlFramesAreConsumedAndFreshAuthorizationSentOnce() async throws {
        var requests=0,frames=[Data](),failures=0
        let renewal=LiveAuthorizationRenewal(scope:{"owner-generation"},authorize:{requests+=1;return "Bearer refreshed.synthetic.jwt"},send:{frames.append($0)},failure:{failures+=1},delay:{_ in})
        defer { renewal.stop() }
        XCTAssertFalse(renewal.consume(Data(#"{"type":"session.output_transcript.delta","delta":"Original words."}"#.utf8)))
        let nonce=UUID().uuidString,payload=try frame(nonce)
        XCTAssertTrue(renewal.consume(payload));try await wait { frames.count==1 }
        XCTAssertTrue(renewal.consume(payload));await Task.yield()
        XCTAssertEqual(requests,1);XCTAssertEqual(failures,0)
        let object=try XCTUnwrap(JSONSerialization.jsonObject(with:frames[0]) as? [String:String])
        XCTAssertEqual(object,["type":"gateway.auth.renew","nonce":nonce,"authorization":"Bearer refreshed.synthetic.jwt"])
    }
    func testImmediateReplacementDoesNotStartStaleAuthorization() async throws {
        var requests=0,frames=[Data]()
        let renewal=LiveAuthorizationRenewal(scope:{"A"},authorize:{requests+=1;return "Bearer synthetic.jwt"},send:{frames.append($0)},failure:{XCTFail()},delay:{_ in})
        defer { renewal.stop() };let a=UUID().uuidString,b=UUID().uuidString
        renewal.consume(try frame(a));renewal.consume(try frame(b))
        try await wait {frames.count==1};XCTAssertEqual(requests,1)
        let object=try JSONSerialization.jsonObject(with:frames[0]) as? [String:String];XCTAssertEqual(object?["nonce"],b)
    }
    func testSuspendedOldTokenCannotSendOverReplacement() async throws {
        var resume:CheckedContinuation<String,Never>?,calls=0,frames=[Data]()
        let renewal=LiveAuthorizationRenewal(scope:{"A"},authorize:{calls+=1;if calls==1{return await withCheckedContinuation{resume=$0}};return "Bearer fresh.synthetic.jwt"},send:{frames.append($0)},failure:{XCTFail()},delay:{_ in})
        defer {renewal.stop()};renewal.consume(try frame());try await wait {resume != nil}
        let b=UUID().uuidString;renewal.consume(try frame(b));try await wait {frames.count==1}
        resume?.resume(returning:"Bearer old.synthetic.jwt");await Task.yield();XCTAssertEqual(frames.count,1)
        XCTAssertEqual((try JSONSerialization.jsonObject(with:frames[0]) as? [String:String])?["nonce"],b)
    }
    func testSignOutWhileTokenRefreshSuspendedStopsWithoutLateSend() async throws {
        var scope:String?="A",resume:CheckedContinuation<String,Never>?,sent=0,failures=0
        let renewal=LiveAuthorizationRenewal(scope:{scope},authorize:{await withCheckedContinuation{resume=$0}},send:{_ in sent+=1},failure:{failures+=1},delay:{_ in})
        renewal.consume(try frame());try await wait {resume != nil};scope=nil;renewal.scopeChanged()
        resume?.resume(returning:"Bearer old.synthetic.jwt");await Task.yield();XCTAssertEqual(sent,0);XCTAssertEqual(failures,1)
    }
    func testStoppedOldConnectionCannotSendAfterReconnect() async throws {
        var resume:CheckedContinuation<String,Never>?,oldSent=0,newSent=0
        let old=LiveAuthorizationRenewal(scope:{"A"},authorize:{await withCheckedContinuation{resume=$0}},send:{_ in oldSent+=1},failure:{XCTFail()},delay:{_ in})
        old.consume(try frame());try await wait {resume != nil};old.stop()
        let next=LiveAuthorizationRenewal(scope:{"A"},authorize:{"Bearer new.synthetic.jwt"},send:{_ in newSent+=1},failure:{XCTFail()},delay:{_ in})
        defer {next.stop()};next.consume(try frame());try await wait {newSent==1};resume?.resume(returning:"Bearer old.synthetic.jwt");await Task.yield();XCTAssertEqual(oldSent,0)
    }
    func testMalformedAndFailedAuthorizationFailClosedWithoutRawError() async throws {
        for delay:Any in [true,0,-1,1.5,300001] {
            var failures=0
            let r=LiveAuthorizationRenewal(scope:{"A"},authorize:{XCTFail();return ""},send:{_ in XCTFail()},failure:{failures+=1},delay:{_ in})
            XCTAssertTrue(r.consume(try frame(delay:delay)));XCTAssertEqual(failures,1)
        }
        var failed=0
        let r=LiveAuthorizationRenewal(scope:{"A"},authorize:{throw URLError(.userAuthenticationRequired)},send:{_ in XCTFail()},failure:{failed+=1},delay:{_ in})
        r.consume(try frame());try await wait {failed==1}
    }
    func testConsentWithdrawalDuringRenewalStopsWithoutUIObserver() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let consent = AISharingConsent(url: folder.appending(path: "consent.json"))
        consent.bind("device"); try consent.choose(true, journalServices: true)
        let permission = try consent.requirePermission()
        var resume: CheckedContinuation<String, Never>?, sent = 0, failed = 0
        let renewal = LiveAuthorizationRenewal(scope: { "same-owner" },
            authorize: { await withCheckedContinuation { resume = $0 } },
            send: { _ in sent += 1 }, failure: { failed += 1 },
            permission: { try consent.validate(permission) }, delay: { _ in })
        renewal.consume(try frame()); try await wait { resume != nil }
        try consent.choose(false); resume?.resume(returning: "Bearer synthetic.jwt")
        try await wait { failed == 1 }; XCTAssertEqual(sent, 0)
    }
    func testClosingDrainCanRenewUntilFinalCleanupAndDoesNotBlockEvents() async throws {
        var resume:CheckedContinuation<String,Never>?,sent=0,events=0
        let r=LiveAuthorizationRenewal(scope:{"A"},authorize:{await withCheckedContinuation{resume=$0}},send:{_ in sent+=1},failure:{XCTFail()},delay:{_ in})
        r.consume(try frame());try await wait {resume != nil}
        for _ in 0..<100 {events+=1};XCTAssertEqual(events,100);XCTAssertEqual(sent,0)
        resume?.resume(returning:"Bearer synthetic.jwt");try await wait {sent==1}
        r.stop();r.consume(try frame());await Task.yield();XCTAssertEqual(sent,1)
    }
}
