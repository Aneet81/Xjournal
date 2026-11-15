import Foundation
import CoreFoundation

/// App-server control frames never enter voice parsing, transcripts, prompts or diagnostics.
@MainActor
final class LiveAuthorizationRenewal {
    private let permission: () throws -> Void
    private let scope: () -> String?
    private let originalScope: String?
    private let authorize: () async throws -> String
    private let send: (Data) async throws -> Void
    private let failure: () -> Void
    private let delay: (Int) async throws -> Void
    private var task: Task<Void, Never>?
    private var revision = UUID()
    private var nonce: String?
    private var stopped = false
    init(scope: @escaping () -> String?, authorize: @escaping () async throws -> String,
         send: @escaping (Data) async throws -> Void, failure: @escaping () -> Void,
         permission: @escaping () throws -> Void = {},
         delay: @escaping (Int) async throws -> Void = { try await Task.sleep(for: .milliseconds($0)) }) {
        self.permission = permission; self.scope = scope; originalScope = scope(); self.authorize = authorize
        self.send = send; self.failure = failure; self.delay = delay
    }
    func stop() { stopped = true; revision = UUID(); task?.cancel(); task = nil }
    func scopeChanged() {
        guard !stopped else { return }
        do { try checkScope() } catch { stop(); failure() }
    }
    private func current(_ id: UUID) -> Bool { !stopped && revision == id && !Task.isCancelled }
    private func checkScope() throws {
        try permission()
        guard originalScope != nil, scope() == originalScope else { throw AIRequestGateway.Failure.accountChanged }
        try Task.checkCancellation()
    }
    @discardableResult func consume(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String, type.hasPrefix("gateway.") else { return false }
        guard !stopped else { return true }
        guard type == "gateway.auth.required", let next = object["nonce"] as? String, UUID(uuidString: next) != nil,
              let number = object["renewAfterMs"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue >= 1, number.doubleValue <= 300_000,
              number.doubleValue.rounded() == number.doubleValue else { stop(); failure(); return true }
        if nonce == next { return true } // Duplicate delivery must not postpone renewal.
        nonce = next; task?.cancel(); let id = UUID(); revision = id
        task = Task { [weak self] in
            guard let self else { return }
            do {
                guard current(id) else { return }
                try await delay(number.intValue)
                guard current(id) else { return }; try checkScope()
                let authorization = try await authorize()
                guard current(id) else { return }; try checkScope()
                guard authorization.hasPrefix("Bearer "), authorization.utf8.count <= 16_384 else { throw AIRequestGateway.Failure.unavailable }
                let frame = try JSONSerialization.data(withJSONObject: ["type": "gateway.auth.renew", "nonce": next, "authorization": authorization])
                try await send(frame)
            } catch {
                guard current(id) else { return }
                stop(); failure()
            }
        }
        return true
    }
}
