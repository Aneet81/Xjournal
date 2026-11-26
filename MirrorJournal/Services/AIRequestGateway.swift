import Foundation

/// Runtime server access is separate from journal backup approval; it never returns a provider key.
@MainActor
final class AIRequestGateway {
    enum Failure: LocalizedError {
        case unavailable, accountChanged, invalidRequest
        var errorDescription: String? { "AI service is unavailable. Saved conversation is kept for retry." }
    }
    struct Lease {
        let request: URLRequest
        let scope: String
    }
    static var shared: AIRequestGateway?
    nonisolated static var configuredURL: String? { Bundle.main.object(forInfoDictionaryKey: "JournalAIGatewayURL") as? String }
    nonisolated static func credential() throws -> String? {
        #if DEBUG && targetEnvironment(simulator)
        if AccountUITestFixture.enabled { throw Failure.unavailable }
        #endif
        if let value = configuredURL, !value.isEmpty { return "server-authenticated" }
        #if DEBUG
        return try KeychainStore.readAPIKey()
        #else
        throw Failure.unavailable
        #endif
    }
    let base: URL
    private let scope: () -> String?
    private let authorize: () async throws -> String
    init(url: String, scope: @escaping () -> String?, authorize: @escaping () async throws -> String) throws {
        guard let base = URL(string: url), base.scheme == "https", base.host != nil,
              base.user == nil, base.password == nil, base.query == nil, base.fragment == nil,
              base.path.isEmpty || base.path == "/" else { throw Failure.unavailable }
        self.base = base; self.scope = scope; self.authorize = authorize
    }
    func prepare(_ original: URLRequest, operation: String) async throws -> Lease {
        guard let before = scope() else { throw Failure.unavailable }
        let jwt = try await authorize()
        try Task.checkCancellation()
        guard before == scope(), !jwt.isEmpty else { throw Failure.accountChanged }
        guard original.url?.host == "api.openai.com", original.url?.query == nil else { throw Failure.invalidRequest }
        var request = original
        if operation == "voice" {
            guard original.url?.path == "/v1/live/sessions" else { throw Failure.invalidRequest }
            var components = URLComponents(url: base.appending(path: "v1/live/sessions"), resolvingAgainstBaseURL: false)!
            components.scheme = "wss"; request.url = components.url
        } else {
            guard original.url?.path == "/v1/responses", ["organization", "reflection", "dayMemoryEvidence", "legacyOrganization"].contains(operation) else { throw Failure.invalidRequest }
            request.url = base.appending(path: "v1/responses/" + operation)
        }
        request.setValue("Bearer " + jwt, forHTTPHeaderField: "Authorization")
        return Lease(request: request, scope: before)
    }
    func prepareTalkOrganization(_ original: URLRequest) async throws -> Lease {
        guard original.url == base.appending(path: "functions/v1/organize-talk") else { throw Failure.invalidRequest }
        guard let before = scope() else { throw Failure.unavailable }
        let jwt = try await authorize()
        try Task.checkCancellation()
        guard before == scope(), !jwt.isEmpty else { throw Failure.accountChanged }
        var request = original
        request.setValue("Bearer " + jwt, forHTTPHeaderField: "Authorization")
        return Lease(request: request, scope: before)
    }

    func renewedAuthorization(for lease: Lease) async throws -> String {
        try validate(lease)
        let token = try await authorize()
        try validate(lease)
        guard !token.isEmpty else { throw Failure.unavailable }
        return "Bearer " + token
    }
    func data(for lease: Lease, session: URLSession, permission: @MainActor () throws -> Void = {}) async throws -> (Data, URLResponse) {
        try validate(lease)
        try permission()
        return try await session.data(for: lease.request)
    }
    func validate(_ lease: Lease) throws {
        guard scope() == lease.scope else { throw Failure.accountChanged }
        try Task.checkCancellation()
    }
    static func prepare(_ request: URLRequest, operation: String) async throws -> (URLRequest, AIRequestGateway?, Lease?) {
        #if DEBUG && targetEnvironment(simulator)
        if AccountUITestFixture.enabled { throw Failure.unavailable }
        #endif
        if let shared {
            let lease = try await shared.prepare(request, operation: operation)
            return (lease.request, shared, lease)
        }
        // A configured but invalid/unavailable gateway must never fall back to device keys.
        if configuredURL?.isEmpty == false { throw Failure.unavailable }
        #if DEBUG
        return (request, nil, nil)
        #else
        throw Failure.unavailable
        #endif
    }
}
