#if DEBUG && targetEnvironment(simulator)
import Foundation
import Supabase

/// Synthetic UI host only: real SDK/auth/consent views, no live network, email, AI or journal fixtures.
@MainActor enum AccountUITestFixture {
    nonisolated static var enabled: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["JOURNAL_SYNTHETIC_AUTH"] == "1" && env["JOURNAL_SIGN_IN_PREVIEW"] == "1"
            && env["JOURNAL_UI_TEST_ID"].flatMap(UUID.init(uuidString:)) != nil
    }
    static func backup() -> SupabaseBackup? {
        guard enabled, let id = ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"],
              let defaults = UserDefaults(suiteName: "AccountUITest." + id) else { return nil }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [AccountFixtureHTTP.self]
        let client = SupabaseClient(supabaseURL: URL(string: "https://account-fixture.invalid")!, supabaseKey: "synthetic",
            options: .init(auth: .init(storage: AccountFixtureStorage(defaults), autoRefreshToken: false, emitLocalSessionAsInitialSession: true), global: .init(session: URLSession(configuration: config))))
        return SupabaseBackup(defaults: defaults, client: client)
    }
}
private final class AccountFixtureStorage: AuthLocalStorage, @unchecked Sendable {
    private let defaults: UserDefaults
    init(_ defaults: UserDefaults) { self.defaults = defaults }
    func store(key: String, value: Data) throws { defaults.set(value, forKey: "auth." + key) }
    func retrieve(key: String) throws -> Data? { defaults.data(forKey: "auth." + key) }
    func remove(key: String) throws { defaults.removeObject(forKey: "auth." + key) }
}
private final class AccountFixtureHTTP: URLProtocol {
    private static let owner = "11111111-1111-4111-8111-111111111149"
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let path = request.url?.path ?? ""
        let user: [String: Any] = ["id": Self.owner, "aud": "authenticated", "role": "authenticated", "email": "tester@example.invalid", "app_metadata": [:], "user_metadata": [:], "created_at": "2026-01-01T00:00:00Z", "updated_at": "2026-01-01T00:00:00Z"]
        let defaults = UserDefaults(suiteName: "AccountUITest." + (ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"] ?? "invalid"))!
        var value: Any = [:], status = 200
        if path.hasSuffix("/otp") || path.hasSuffix("/logout") { value = [:] }
        else if path.hasSuffix("/user") { value = user }
        else if path.hasSuffix("/verify") || path.hasSuffix("/token") {
            let payload = try! JSONSerialization.data(withJSONObject: ["sub": Self.owner, "exp": Date.now.timeIntervalSince1970 + 3600])
            let jwt = "eyJhbGciOiJub25lIn0." + payload.base64EncodedString().replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_") + ".synthetic"
            value = ["access_token": jwt, "token_type": "bearer", "expires_in": 3600, "expires_at": Date.now.timeIntervalSince1970 + 3600, "refresh_token": "synthetic", "user": user]
        } else if path.hasSuffix("is_journal_owner") { value = true }
        else if path.hasSuffix("/set_hwmt_schedule_consent") {
            let body = request.httpBody ?? request.httpBodyStream.map { stream -> Data in
                stream.open(); defer { stream.close() }; var data = Data(); var bytes = [UInt8](repeating: 0, count: 2048)
                while stream.hasBytesAvailable { let n = stream.read(&bytes, maxLength: bytes.count); if n <= 0 { break }; data.append(contentsOf: bytes.prefix(n)) }; return data
            } ?? Data()
            let enabled = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["p_enabled"] as? Bool ?? false
            var schedule: [String: Any] = ["enabled": enabled, "managed": true, "minute_of_day": 1439, "time_zone": "America/New_York", "word_threshold": 1200, "first_day": "2026-11-26"]
            if enabled { schedule["ai_consent_version"] = 1; schedule["ai_consent_at"] = "2026-11-26T00:00:00Z"; schedule["ai_consent_id"] = "22222222-2222-4222-8222-222222222249" }
            defaults.set(try! JSONSerialization.data(withJSONObject: schedule), forKey: "synthetic.schedule")
            value = schedule
        } else if path.hasSuffix("/hwmt_backend_settings") {
            value = defaults.data(forKey: "synthetic.schedule").flatMap { try? JSONSerialization.jsonObject(with: $0) }.map { [$0] } ?? []
        } else if path.hasSuffix("/daily_findings") || path.hasSuffix("/hwmt_backend_jobs") || path.hasSuffix("/retired_voice_session_ids") { value = [] }
        else { status = 503; value = ["message": "Synthetic UI host rejects unexpected requests"] }
        let data = try! JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
    }
}
#endif
