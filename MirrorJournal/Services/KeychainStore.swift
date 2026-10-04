import Foundation
import Security

enum KeychainStore {
#if DEBUG
    /// Developer-assisted setup: import once, before any sync starts. Never bundle credentials.
    static func importCloudSetupIfPresent() throws {
        let file = URL.cachesDirectory.appending(path: "JournalCloudSetup.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        struct Setup: Decodable { let url: String; let token: String }
        let setup = try JSONDecoder().decode(Setup.self, from: Data(contentsOf: file))
        try saveCloudSync(url: setup.url, token: setup.token)
        try FileManager.default.removeItem(at: file)
    }
#endif
    private static let openAIService = "com.aneet.mirrorjournal.openai"
    private static let openAIAccount = "OPENAI_API_KEY"
    private static let syncService = "com.aneet.mirrorjournal.cloud-sync"
    private static let syncURLAccount = "JOURNAL_SYNC_URL"
    private static let syncTokenAccount = "JOURNAL_SYNC_TOKEN"

    static func saveAPIKey(_ key: String) throws {
        try save(key, service: openAIService, account: openAIAccount)
    }

    static func readAPIKey() throws -> String? {
        try read(service: openAIService, account: openAIAccount)
    }

    static func saveCloudSync(url: String, token: String) throws {
        guard let parsed = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
              parsed.scheme == "https", parsed.host == "script.google.com",
              parsed.path.hasSuffix("/exec"), !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw KeychainError.invalidURL
        }
        try save(url, service: syncService, account: syncURLAccount)
        try save(token, service: syncService, account: syncTokenAccount)
    }

    static func readCloudSync() throws -> CloudSyncConfiguration? {
        guard let url = try read(service: syncService, account: syncURLAccount),
              let token = try read(service: syncService, account: syncTokenAccount)
        else { return nil }
        return CloudSyncConfiguration(url: url, token: token)
    }

    private static func save(_ value: String, service: String, account: String) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw KeychainError.emptyValue }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: Data(trimmed.utf8)] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainError.status(update) }
        var item = query
        item[kSecValueData as String] = Data(trimmed.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.status(status) }
    }

    private static func read(service: String, account: String) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8)
        else {
            throw KeychainError.status(status)
        }
        return value
    }
}

enum KeychainError: LocalizedError {
    case emptyValue
    case invalidURL
    case status(OSStatus)

    var errorDescription: String? {
        switch self {
        case .emptyValue:
            "Enter a value first."
        case .invalidURL:
            "Enter the HTTPS Apps Script deployment URL ending in /exec and a nonempty sync token."
        case .status:
            "The value could not be stored securely."
        }
    }
}
