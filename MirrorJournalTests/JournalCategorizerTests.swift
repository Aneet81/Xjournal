import Foundation
import XCTest
@testable import MirrorJournal

private final class CategorizerStub: URLProtocol {
    static var statusCode = 200
    static var body = Data()
    static var observed: URLRequest?
    static var observedBody = Data()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.observed = request
        if let body = request.httpBody { Self.observedBody = body }
        else if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var body = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(contentsOf: buffer.prefix(count))
            }
            Self.observedBody = body
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: Self.statusCode, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class JournalCategorizerTests: XCTestCase {
    private func session(_ body: [String: Any], status: Int = 200) throws -> URLSession {
        CategorizerStub.body = try JSONSerialization.data(withJSONObject: body)
        CategorizerStub.statusCode = status
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CategorizerStub.self]
        return URLSession(configuration: configuration)
    }

    func testStructuredRequestAndEmptyOptionalFields() async throws {
        let encoded = String(data: try JSONEncoder().encode(JournalOrganization.empty), encoding: .utf8)!
        let client = try session(["status": "completed", "output": [["content": [["type": "output_text", "text": encoded]]]]])
        defer { client.invalidateAndCancel() }
        let result = try await withSyntheticAIConsent { try await JournalCategorizer.organize("I went for a walk.", apiKey: "synthetic-test-key", session: client) }
        XCTAssertEqual(result, .empty)
        _ = try XCTUnwrap(CategorizerStub.observed)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: CategorizerStub.observedBody) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "gpt-4o-mini")
        XCTAssertEqual(body["store"] as? Bool, false)
        XCTAssertEqual(body["input"] as? String, "I went for a walk.")
        XCTAssertNil(body["history"])
    }

    func testRefusalAndIncompleteNeverProduceProposal() async throws {
        for body: [String: Any] in [
            ["status": "completed", "output": [["content": [["type": "refusal"]]]]],
            ["status": "incomplete", "output": []]
        ] {
            let client = try session(body)
            do {
                _ = try await withSyntheticAIConsent { try await JournalCategorizer.organize("Some words", apiKey: "synthetic", session: client) }
                XCTFail("Refusal/incomplete must fail")
            } catch { XCTAssertTrue(error.localizedDescription.contains("didn't finish")) }
            client.invalidateAndCancel()
        }
    }

    func testUnauthorizedAndInvalidEvidenceAreRejected() async throws {
        let unauthorized = try session([:], status: 401)
        do {
            _ = try await withSyntheticAIConsent { try await JournalCategorizer.organize("Some words", apiKey: "synthetic", session: unauthorized) }
            XCTFail("401 must fail")
        } catch { XCTAssertTrue(error.localizedDescription.contains("401")) }
        unauthorized.invalidateAndCancel()
        let invented = JournalOrganization(learned: .init(value: "Invented lesson", evidence: "Not in the transcript"))
        let json = String(data: try JSONEncoder().encode(invented), encoding: .utf8)!
        let client = try session(["status": "completed", "output": [["content": [["type": "output_text", "text": json]]]]])
        do {
            _ = try await withSyntheticAIConsent { try await JournalCategorizer.organize("Some words", apiKey: "synthetic", session: client) }
            XCTFail("Invented evidence must fail")
        } catch { XCTAssertTrue(error.localizedDescription.contains("isn't supported")) }
        client.invalidateAndCancel()
    }
}
