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
    struct Record: Codable { let owner: String; let version: Int; let allowed: Bool; let at: Date; var journalServicesVersion: Int? = nil; var registrationID: UUID? = nil; var minute: Int? = nil; var threshold: Int? = nil }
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
    var journalServicesApproved: Bool { allowed && journalServicesAccepted }
    // A pre-account approval permits authentication only. Email scopes can never authorize AI.
    private static let registrationKey = "registration"
    var registrationApproval: Record? {
        guard storageReadable, !withdrawals.contains(Self.registrationKey), let record = records[Self.registrationKey],
              record.allowed, record.version == Self.version, record.journalServicesVersion == 1,
              record.registrationID != nil else { return nil }
        return record
    }
    static func normalizedEmail(_ email: String) -> String { email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    func approveRegistration(email: String, minute: Int, threshold: Int) throws {
        let address = Self.normalizedEmail(email)
        guard address.split(separator: "@").count == 2, (0..<1440).contains(minute), threshold > 0 else { throw Failure.storage }
        try save(Record(owner: address, version: Self.version, allowed: true, at: .now,
                        journalServicesVersion: 1, registrationID: UUID(), minute: minute, threshold: threshold), key: Self.registrationKey)
    }
    func cancelRegistration() throws {
        guard let record = records[Self.registrationKey] else { return }
        try save(Record(owner: record.owner, version: Self.version, allowed: false, at: .now), key: Self.registrationKey)
    }
    func requireRegistration(email: String? = nil) throws -> Record {
        guard let record = registrationApproval,
              email.map({ Self.normalizedEmail($0) == record.owner }) ?? true else { throw Failure.permission }
        return record
    }
    func choose(_ allowed: Bool, at: Date = .now, journalServices: Bool = false) throws {
        guard let owner else { throw Failure.storage }
        try save(Record(owner: owner, version: Self.version, allowed: allowed, at: at,
                        journalServicesVersion: journalServices ? 1 : nil), key: owner)
    }
    private func save(_ record: Record, key: String) throws {
        guard storageReadable else { throw Failure.storage }
        let allowed = record.allowed
        generation = UUID()
        var next = records
        next[key] = record
        if !allowed { records = next }
        // Save a deny marker before touching an old approval. A failed final write stays denied on reopen.
        withdrawals.insert(key)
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
                var cleared = withdrawals; cleared.remove(key)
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
