import Foundation
import Security

enum KeychainStore {
    private static let openAIService = "com.aneet.mirrorjournal.openai"
    private static let openAIAccount = "OPENAI_API_KEY"

    static func saveAPIKey(_ key: String) throws {
        try save(key, service: openAIService, account: openAIAccount)
    }

    static func readAPIKey() throws -> String? {
        try read(service: openAIService, account: openAIAccount)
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
    case status(OSStatus)

    var errorDescription: String? {
        switch self {
        case .emptyValue:
            "Enter a value first."
        case .status:
            "The value could not be stored securely."
        }
    }
}
