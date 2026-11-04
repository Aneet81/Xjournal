#if DEBUG
import Foundation
import SwiftData
import Speech

/// A bounded diagnostic export. Never includes journal text, URLs, tokens or keys.
@MainActor
enum DebugHealthReport {
    static func checkSyntheticOrganization() async {
        guard ProcessInfo.processInfo.arguments.contains("--journal-test-organization") else { return }
        var report: [String: Any] = ["generatedAt": Date.now.ISO8601Format(), "syntheticOnly": true]
        do {
            guard let key = try KeychainStore.readAPIKey() else { throw OpenAIError.missingOutput }
            let result = try await JournalCategorizer.organize("I woke up at 8 AM. I studied two hours. Tomorrow I will call customers.", apiKey: key)
            report["success"] = true
            report["wakeUpExtracted"] = result.wakeUp != nil
            report["studyHoursExtracted"] = result.studyHours != nil
            report["tomorrowExtracted"] = result.forTomorrow != nil
            report["missingFieldsEmpty"] = result.learned == nil && result.didWrong == nil && result.workHours == nil && result.bedtime == nil
        } catch {
            report["success"] = false
            report["error"] = error.localizedDescription
        }
        do {
            try JSONSerialization.data(withJSONObject: report, options: .sortedKeys)
                .write(to: URL.cachesDirectory.appending(path: "JournalOrganizationCheck.json"), options: .atomic)
        } catch {}
    }

    /// Checks actual hardware support without recording or downloading assets.
    static func writeSpeechCompatibility() async {
        var report: [String: Any] = ["generatedAt": Date.now.ISO8601Format()]
        if #available(iOS 26.0, *) {
            let available = SpeechTranscriber.isAvailable
            report["transcriberAvailable"] = available
            // English is the journal's current recording language.
            if available, let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) {
                report["supportedLocale"] = locale.identifier
                let module = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
                if ProcessInfo.processInfo.arguments.contains("--journal-prepare-native-speech") {
                    do {
                        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                            try await request.downloadAndInstall()
                        }
                    } catch { report["assetPreparationFailed"] = true }
                }
                report["assetStatus"] = String(describing: await AssetInventory.status(forModules: [module]))
            }
        } else {
            report["transcriberAvailable"] = false
            report["reason"] = "Requires iOS 26"
        }
        do {
            let data = try JSONSerialization.data(withJSONObject: report, options: .sortedKeys)
            try data.write(to: URL.cachesDirectory.appending(path: "JournalSpeechCompatibility.json"), options: .atomic)
        } catch {
            // A diagnostic must never change journal data.
        }
    }

    static func write(context: ModelContext, cloud: CloudSyncCoordinator, persistence: JournalPersistence) {
        do {
            let entries = try context.fetch(FetchDescriptor<DailyEntry>())
            let report: [String: Any] = [
                "generatedAt": Date.now.ISO8601Format(),
                "voiceProvider": "OpenAI",
                "googleSheetsPaused": SheetsSyncPolicy.isPaused,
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
