import SwiftData
import SwiftUI

struct AppRootView: View {
    @Environment(\.modelContext) private var modelContext

    private enum AppTab: Hashable {
        case journal
        case findings
    }

    @State private var selectedTab: AppTab
    @State private var archiveImportError: String?

    init() {
#if DEBUG
        let processInfo = ProcessInfo.processInfo
        let initialTab: AppTab = processInfo.environment["MIRROR_INITIAL_TAB"] == "findings"
            || processInfo.arguments.contains("--mirror-open-findings")
            ? .findings
            : .journal
#else
        let initialTab: AppTab = .journal
#endif
        _selectedTab = State(initialValue: initialTab)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                JournalView()
            }
            .tag(AppTab.journal)
            .tabItem {
                Label("Journal", systemImage: "calendar")
            }

            NavigationStack {
                AIView()
            }
            .tag(AppTab.findings)
            .tabItem {
                Label("AI Findings", systemImage: "sparkles")
            }
        }
        .task {
            do {
                _ = try JournalArchiveImporter.importBundledArchive(into: modelContext)
            } catch {
                archiveImportError = error.localizedDescription
            }
#if DEBUG
            let processInfo = ProcessInfo.processInfo
            let environment = processInfo.environment
            if let key = environment["OPENAI_API_KEY"], !key.isEmpty {
                try? KeychainStore.saveAPIKey(key)
            }
            if let syncURL = environment["JOURNAL_SYNC_URL"],
               let syncToken = environment["JOURNAL_SYNC_TOKEN"],
               !syncURL.isEmpty,
               !syncToken.isEmpty {
                try? KeychainStore.saveCloudSync(url: syncURL, token: syncToken)
            }
            guard environment["MIRROR_SKIP_NOTIFICATIONS"] != "1",
                  !processInfo.arguments.contains("--mirror-skip-notifications") else { return }
#endif
            await NotificationScheduler.requestAndScheduleIfPossible()
        }
        .alert("Historical journal import", isPresented: Binding(
            get: { archiveImportError != nil },
            set: { if !$0 { archiveImportError = nil } }
        )) {
            Button("OK", role: .cancel) { archiveImportError = nil }
        } message: {
            Text(archiveImportError ?? "")
        }
    }
}
