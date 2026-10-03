import SwiftData
import SwiftUI

struct AppRootView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(JournalPersistence.self) private var persistence
    @Environment(CloudSyncCoordinator.self) private var cloud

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
        .safeAreaInset(edge: .top) {
            if let error = persistence.errorMessage {
                VStack(alignment: .leading) {
                    Text(error).font(.callout).foregroundStyle(.red)
                    Button("Retry saving") { persistence.save(modelContext) }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.regularMaterial)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await cloud.syncPending(modelContext, persistence: persistence) }
            } else if phase == .background {
                persistence.save(modelContext)
                NightlyBackup.schedule()
            }
        }
        .task(id: scenePhase) {
#if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"] != nil { return }
#endif
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                guard let next = NightlyBackup.nextDate(after: .now) else { return }
                do { try await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow))) }
                catch { return }
                guard !Task.isCancelled else { return }
                await cloud.syncPending(modelContext, persistence: persistence)
            }
        }
        .task {
#if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"] != nil { return }
#endif
            do {
                _ = try JournalArchiveImporter.importBundledArchive(into: modelContext)
            } catch {
                archiveImportError = error.localizedDescription
            }
#if DEBUG
            let processInfo = ProcessInfo.processInfo
            let environment = processInfo.environment
            if let key = environment["OPENAI_API_KEY"], !key.isEmpty {
                do { try KeychainStore.saveAPIKey(key) }
                catch { archiveImportError = "API key setup failed: \(error.localizedDescription)" }
            }
            if let syncURL = environment["JOURNAL_SYNC_URL"],
               let syncToken = environment["JOURNAL_SYNC_TOKEN"],
               !syncURL.isEmpty,
               !syncToken.isEmpty {
                do { try KeychainStore.saveCloudSync(url: syncURL, token: syncToken) }
                catch { archiveImportError = "Cloud setup failed: \(error.localizedDescription)" }
            }
#endif
            await cloud.syncPending(modelContext, persistence: persistence)
            NightlyBackup.schedule()
#if DEBUG
            DebugHealthReport.write(context: modelContext, cloud: cloud, persistence: persistence)
            guard environment["MIRROR_SKIP_NOTIFICATIONS"] != "1",
                  !processInfo.arguments.contains("--mirror-skip-notifications") else { return }
#endif
            await NotificationScheduler.requestAndScheduleIfPossible()
        }
        .alert("Journal setup", isPresented: Binding(
            get: { archiveImportError != nil },
            set: { if !$0 { archiveImportError = nil } }
        )) {
            Button("OK", role: .cancel) { archiveImportError = nil }
        } message: {
            Text(archiveImportError ?? "")
        }
    }
}
