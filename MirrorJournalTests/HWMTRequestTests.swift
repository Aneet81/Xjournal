import XCTest
@testable import MirrorJournal

private final class HWMTHTTP: URLProtocol {
    static var response: [String: Any] = [:]
    static var status = 200
    static var observed: URLRequest?
    static var submitted: [String: Any] = [:]
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }; var buffer = [UInt8](repeating: 0, count: 2048)
            while stream.hasBytesAvailable { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; data.append(contentsOf: buffer.prefix(count)) }
        }
        let wire = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let submitting = wire["action"] as? String == "submit"
        let id = wire["id"] as? String ?? "invalid"
        if submitting { Self.observed = request; Self.submitted = wire }
        let status = Self.status == 200 && submitting ? 202 : Self.status
        let body: [String: Any] = Self.status != 200 ? Self.response : submitting ? ["id": id, "state": "queued"] : ["id": id, "state": "complete", "result": Self.response]
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:nil,headerFields:["Content-Type":"application/json"])!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:try! JSONSerialization.data(withJSONObject:body))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
@MainActor final class HWMTRequestTests: XCTestCase {
    func fixture() throws -> (HWMT.Job,URLSession) {
        let ref=HWMT.Source(sessionID:UUID().uuidString,revision:3,turnID:"user-turn",speaker:"user",startUTF8:0,endUTF8:16,sha256:HWMT.hash("I was exhausted."),isNew:true)
        let job=HWMT.Job(id:String(repeating:"a",count:64),day:"2026-11-06",owner:"device",epoch:0,createdAt:.now,reason:"word_checkpoint",userWords:101,
            excerpts:[.init(source:ref,text:"I was exhausted.",uncertainty:"Captions may be incomplete.")],prior:[])
        let config=URLSessionConfiguration.ephemeral;config.protocolClasses=[HWMTHTTP.self];return (job,URLSession(configuration:config))
    }
    func testCompletedResponseUsesStructuredEvidenceAndBoundedMeteredRequest() async throws {
        let (job,session)=try fixture();defer {session.invalidateAndCancel()}
        let answer=HWMT.Answer(findings:[.init(pillar:.health,text:"The user reported exhaustion.",evidence:[.init(sourceID:job.excerpts[0].source.id,quote:"I was exhausted.")],replaces:[])])
        let text=String(decoding:try JSONEncoder().encode(answer),as:UTF8.self)
        HWMTHTTP.status=200;HWMTHTTP.response=["id":"hwmt-synthetic-response","status":"completed","usage":["input_tokens":123,"output_tokens":45,"total_tokens":168],"output":[["type":"message","content":[["type":"output_text","text":text]]]]]
        let actual=try await withSyntheticAIConsent { try await HWMTRequest.analyze(job,apiKey:"synthetic-test-key",session:session) }
        XCTAssertEqual(actual,answer)
        let request=try XCTUnwrap(HWMTHTTP.observed);XCTAssertEqual(request.timeoutInterval,25);XCTAssertEqual(HWMTHTTP.submitted["id"] as? String,job.id)
        let body=try HWMTRequest.body(job);let json=try XCTUnwrap(JSONSerialization.jsonObject(with:body) as? [String:Any])
        XCTAssertEqual(json["model"] as? String,"gpt-6-luna");XCTAssertEqual(json["store"] as? Bool,false);XCTAssertEqual(json["max_output_tokens"] as? Int,3000)
    }
    func testIncompleteRefusalMalformedAndHTTPFailureNeverBecomeAnEmptySuccess() async throws {
        let (job,session)=try fixture();defer {session.invalidateAndCancel()}
        let cases:[(Int,[String:Any])]=[
            (200,["status":"incomplete","output":[]]),
            (200,["status":"completed","output":[["content":[["type":"refusal","refusal":"Synthetic refusal"]]]]]),
            (200,["status":"completed","output":[["content":[["type":"output_text","text":"{}"]]]]]),
            (429,["error":["message":"Synthetic rate limit"]])]
        for (status,body) in cases {
            HWMTHTTP.status=status;HWMTHTTP.response=body
            do { _ = try await withSyntheticAIConsent { try await HWMTRequest.analyze(job,apiKey:"synthetic-test-key",session:session) };XCTFail("Must retain pending work on failed/incomplete response") } catch {}
        }
    }
}
