import Foundation
import CryptoKit

/// A reconnect checks the same durable identity; polling never starts inference.
@MainActor enum DurableJournalRequest {
    static func identity(operation: String, body: Data, explicit: String?) throws -> String {
        if let explicit { return explicit.lowercased() }
        let value = try JSONSerialization.jsonObject(with: body)
        let canonical = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        return SHA256.hash(data: Data((operation + ":").utf8) + canonical).map { String(format: "%02x", $0) }.joined()
    }
    static func data(for lease: AIRequestGateway.Lease, gateway: AIRequestGateway, session: URLSession,
                     permission: @MainActor () throws -> Void,
                     pause: @MainActor () async throws -> Void = { try await Task.sleep(for: .seconds(2)) },
                     polls: Int = 300) async throws -> (Data, URLResponse) {
        guard let bytes = lease.request.httpBody,
              let body = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { throw AIRequestGateway.Failure.invalidRequest }
        let operation = lease.request.url?.path.hasSuffix("/organize-talk") == true ? "talkOrganization" : lease.request.value(forHTTPHeaderField: "X-Journal-Operation")
        guard let operation else { throw AIRequestGateway.Failure.invalidRequest }
        let id = try identity(operation: operation, body: bytes, explicit: lease.request.value(forHTTPHeaderField: "X-Client-Request-Id") ?? AIUsageContext.requestID)
        func exchange(_ payload: [String: Any]) async throws -> (Data, URLResponse) {
            try gateway.validate(lease); try permission()
            var request = URLRequest(url: gateway.base.appending(path: "functions/v1/journal-work"), timeoutInterval: 25)
            request.httpMethod = "POST"
            request.setValue(try await gateway.renewedAuthorization(for: lease), forHTTPHeaderField: "Authorization")
            request.setValue(lease.request.value(forHTTPHeaderField: "apikey"), forHTTPHeaderField: "apikey")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            try permission(); try gateway.validate(lease)
            let result = try await session.data(for: request)
            // Consumer-side AIUsageTransport records reported usage before withholding stale results.
            // Any next poll still revalidates before dispatch.
            return result
        }
        let submitted = try await exchange(["action": "submit", "id": id, "operation": operation, "body": body])
        let status = (submitted.1 as? HTTPURLResponse)?.statusCode
        if status == 200 { throw AIRequestGateway.Failure.invalidRequest }
        guard status == 202 else { return submitted }
        guard let accepted = try JSONSerialization.jsonObject(with: submitted.0) as? [String: Any],
              let acceptedID = accepted["id"] as? String else { throw AIRequestGateway.Failure.invalidRequest }
        for _ in 0..<polls {
            try Task.checkCancellation()
            let (data, response) = try await exchange(["action": "poll", "id": acceptedID])
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return (data, response) }
            guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any], value["id"] as? String == acceptedID,
                  let state = value["state"] as? String else { throw AIRequestGateway.Failure.invalidRequest }
            if state == "complete", let result = value["result"] as? [String: Any] {
                return (try JSONSerialization.data(withJSONObject: result), response)
            }
            if ["unknown", "denied", "rejected"].contains(state) {
                throw JournalRecordingError.message(state == "unknown" ? "The earlier AI request needs review. Saved work is kept; no duplicate request was sent." : "The AI request is held. Saved work is kept for retry.")
            }
            guard ["queued", "leased", "dispatching"].contains(state) else { throw AIRequestGateway.Failure.invalidRequest }
            try await pause()
        }
        throw JournalRecordingError.message("AI is still working. Saved work is kept; reopening checks the same request.")
    }
}
