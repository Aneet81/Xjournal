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
    nonisolated static var configuredURL: String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "SUPABASE_URL") as? String,
              let url = URL(string: value), url.scheme == "https", url.host?.hasSuffix(".supabase.co") == true,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.port == nil, url.path.isEmpty || url.path == "/" else { return nil }
        return value
    }
    nonisolated static func credential() throws -> String? {
        #if DEBUG && targetEnvironment(simulator)
        if AccountUITestFixture.enabled { throw Failure.unavailable }
        #endif
        if let value = configuredURL, !value.isEmpty { return "server-authenticated" }
        throw Failure.unavailable
    }
    let base: URL
    private let publishableKey: String?
    private let scope: () -> String?
    private let authorize: () async throws -> String
    init(url: String, publishableKey: String? = nil, scope: @escaping () -> String?, authorize: @escaping () async throws -> String) throws {
        guard let base = URL(string: url), base.scheme == "https", base.host != nil,
              base.user == nil, base.password == nil, base.query == nil, base.fragment == nil,
              base.path.isEmpty || base.path == "/" else { throw Failure.unavailable }
        self.publishableKey = publishableKey ?? Bundle.main.object(forInfoDictionaryKey: "SUPABASE_PUBLISHABLE_KEY") as? String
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
            // Retained full-audio transport compatibility; no account-specific implementation.
            let value = Bundle.main.object(forInfoDictionaryKey: "JournalAIGatewayURL") as? String
            let origin = value.flatMap(URL.init(string:)) ?? base
            guard origin.scheme == "https", origin.host != nil, origin.user == nil, origin.password == nil,
                  origin.query == nil, origin.fragment == nil, origin.path.isEmpty || origin.path == "/",
                  !origin.host!.hasSuffix(".supabase.co") else { throw Failure.unavailable }
            var components = URLComponents(url: origin.appending(path: "v1/live/sessions"), resolvingAgainstBaseURL: false)!
            components.scheme = "wss"; request.url = components.url
        } else {
            guard original.url?.path == "/v1/responses", ["organization", "reflection", "dayMemoryEvidence"].contains(operation) else { throw Failure.invalidRequest }
            request.url = base.appending(path: "functions/v1/journal-ai")
            request.setValue(operation, forHTTPHeaderField: "X-Journal-Operation")
            if base.host?.hasSuffix(".supabase.co") == true {
                guard let publishableKey, !publishableKey.isEmpty else { throw Failure.unavailable }
                request.setValue(publishableKey, forHTTPHeaderField: "apikey")
            }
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
        if let path = lease.request.url?.path, path.hasSuffix("/journal-ai") || path.hasSuffix("/organize-talk") {
            return try await DurableJournalRequest.data(for: lease, gateway: self, session: session, permission: permission)
        }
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
        throw Failure.unavailable
    }
}
