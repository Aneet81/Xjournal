#if DEBUG
import Foundation
import SwiftData

/// A bounded diagnostic export. Never includes journal text, URLs, tokens or keys.
@MainActor
enum DebugHealthReport {
    static func write(context: ModelContext, cloud: CloudSyncCoordinator, persistence: JournalPersistence) {
        do {
            let entries = try context.fetch(FetchDescriptor<DailyEntry>())
            let report: [String: Any] = [
                "generatedAt": Date.now.ISO8601Format(),
                "voiceProvider": "OpenAI",
                "entries": entries.count,
                "archive2025Entries": entries.filter { $0.dayKey.hasPrefix("2025-") }.count,
                "archiveV2Entries": entries.filter { $0.archiveImportVersion == 2 }.count,
                "pendingSyncCount": entries.filter(\.needsCloudSync).count,
                "hasCloudConfiguration": try KeychainStore.readCloudSync() != nil,
                "hasOpenAIKey": try KeychainStore.readAPIKey() != nil,
                "isSyncing": cloud.isSyncing,
                "canRetrySync": cloud.canRetry,
                "localSaveFailed": persistence.errorMessage != nil
            ]
            let data = try JSONSerialization.data(withJSONObject: report, options: .sortedKeys)
            try data.write(to: URL.cachesDirectory.appending(path: "JournalHealth.json"), options: .atomic)
        } catch {
            // Diagnostic failure must not modify or block the journal.
        }
    }
}
#endif
