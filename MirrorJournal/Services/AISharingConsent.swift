import Foundation
import Observation

/// A local permission is neither backup approval nor microphone permission. Never migrate it across owners.
@MainActor @Observable final class AISharingConsent {
    nonisolated static let version = 1
    private static var sharedURL: URL {
        #if DEBUG && targetEnvironment(simulator)
        if let id = ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"], UUID(uuidString: id) != nil {
            return URL.applicationSupportDirectory.appending(path: "UITestAIConsent/" + id + "/consent.json")
        }
        #endif
        return URL.applicationSupportDirectory.appending(path: "AISharing/consent.json")
    }
    static let shared = AISharingConsent(url: sharedURL)
    static func current() -> AISharingConsent { AISharingContext.consent ?? shared }
    struct Record: Codable { let owner: String; let version: Int; let allowed: Bool; let at: Date; var journalServicesVersion: Int? = nil }
    struct Lease: Equatable, Sendable { let owner: String; let generation: UUID }
    enum Failure: LocalizedError {
        case permission, storage, withdrawalUnconfirmed
        var errorDescription: String? {
            switch self {
            case .permission: "Allow OpenAI sharing in Settings to use AI. Your saved journal is kept."
            case .withdrawalUnconfirmed: "Sharing stopped for now, but withdrawal could not be saved. Retry before restarting; the previous permission may return after restart."
            case .storage: "AI permission could not be saved. Nothing will be sent; your journal is kept."
            }
        }
    }
    private let url: URL
    private let write: (Data, URL) throws -> Void
    private let writeIntent: (Data, URL) throws -> Void
    private var withdrawals = Set<String>()
    private var session: String?
    private var intentURL: URL { url.appendingPathExtension("withdrawals") }
    private var records: [String: Record] = [:]
    private var storageReadable = true
    private(set) var owner: String?
    private(set) var generation = UUID()
    init(url: URL = URL.applicationSupportDirectory.appending(path: "AISharing/consent.json"),
         write: @escaping (Data, URL) throws -> Void = { try $0.write(to: $1, options: [.atomic, .completeFileProtectionUnlessOpen]) },
         writeIntent: @escaping (Data, URL) throws -> Void = { try $0.write(to: $1, options: [.atomic, .completeFileProtectionUnlessOpen]) }) {
        self.url = url; self.write = write; self.writeIntent = writeIntent
        let intent = url.appendingPathExtension("withdrawals")
        if FileManager.default.fileExists(atPath: intent.path) {
            do { withdrawals = try JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: intent)) }
            catch { storageReadable = false }
        }
        if FileManager.default.fileExists(atPath: url.path) {
            do { records = try JSONDecoder().decode([String: Record].self, from: Data(contentsOf: url)) }
            catch { storageReadable = false }
        }
    }
    func bind(_ scope: String?, session: String? = nil) {
        let next = scope.flatMap { value -> String? in
            if value == "device" { return value }
            guard value.hasPrefix("account:"), let id = UUID(uuidString: String(value.dropFirst(8))) else { return nil }
            return "account:" + id.uuidString
        }
        guard owner != next || self.session != session else { return }
        owner = next; self.session = session; generation = UUID()
    }
    var allowed: Bool {
        guard storageReadable, let owner, !withdrawals.contains(owner), let record = records[owner] else { return false }
        return record.owner == owner && record.version == Self.version && record.allowed && record.journalServicesVersion == 1
    }
    var journalServicesAccepted: Bool {
        guard storageReadable, let owner, let record = records[owner] else { return false }
        return record.version == Self.version && record.journalServicesVersion == 1
    }
    /// Read the remembered account decision without granting dispatch authority on an offline launch.
    func needsJournalServiceChoice(for scope: String) -> Bool {
        guard storageReadable, let record = records[scope], record.owner == scope,
              record.version == Self.version else { return true }
        if record.journalServicesVersion == 1 {
            return !record.allowed || withdrawals.contains(scope)
        }
        // An explicit denial remains local-only. Legacy AI-only grants need the combined disclosure.
        return record.allowed
    }

    /// A cached, bound account can always save a denial offline; this can never enable sharing.
    func chooseLocalOnly(for scope: String) throws {
        guard scope.hasPrefix("account:"), UUID(uuidString: String(scope.dropFirst(8))) != nil,
              owner == nil || owner == scope else { throw Failure.permission }
        let previous = owner, previousSession = session
        bind(scope, session: session)
        defer { if previous == nil { bind(nil, session: previousSession) } }
        try choose(false)
    }

    var journalServicesApproved: Bool { allowed && journalServicesAccepted }
    func choose(_ allowed: Bool, at: Date = .now, journalServices: Bool = false) throws {
        guard storageReadable, let owner else { throw Failure.storage }
        generation = UUID() // Even revoke/re-allow must invalidate older in-flight work.
        var next = records
        next[owner] = Record(owner: owner, version: Self.version, allowed: allowed, at: at,
            journalServicesVersion: journalServices ? 1 : nil)
        if !allowed { records = next }
        // Save a deny marker before touching an old approval. A failed final write stays denied on reopen.
        withdrawals.insert(owner)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700, .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            try writeIntent(JSONEncoder().encode(withdrawals), intentURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: intentURL.path)
        } catch { throw allowed ? Failure.storage : Failure.withdrawalUnconfirmed }
        do {
            try write(JSONEncoder().encode(next), url)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            if allowed {
                var cleared = withdrawals; cleared.remove(owner)
                try writeIntent(JSONEncoder().encode(cleared), intentURL)
                withdrawals = cleared
            }
            records = next
        } catch { throw Failure.storage }
    }

    func requirePermission() throws -> Lease {
        guard allowed, let owner else { throw Failure.permission }
        return Lease(owner: owner, generation: generation)
    }
    /// Keep final permission validation and HTTP dispatch in one actor entry, including Debug direct mode.
    func data(for request: URLRequest, permission: Lease, session: URLSession) async throws -> (Data, URLResponse) {
        try validate(permission)
        try Task.checkCancellation()
        return try await session.data(for: request)
    }
    func validate(_ lease: Lease) throws {
        guard allowed, owner == lease.owner, generation == lease.generation else { throw Failure.permission }
    }
}

/// Explicit per-task injection for isolated tests; production always resolves the shared owner-bound store.
enum AISharingContext { @TaskLocal static var consent: AISharingConsent? }
