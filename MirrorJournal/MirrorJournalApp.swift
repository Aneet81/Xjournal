import SwiftData
import SwiftUI

@main
struct MirrorJournalApp: App {
    @State private var persistence = JournalPersistence()
    @State private var runtime = JournalAppRuntime()
    @State private var container: ModelContainer?
    @State private var storageError: String?
    @State private var documentImportError: String?

    init() {
        WakeEditor.shared.register()
        let accountAccess = runtime.supabase
        do {
            _container = State(initialValue: try Self.openContainer(accountAccess: accountAccess))
        } catch {
            _storageError = State(initialValue: error.localizedDescription)
        }
    }

    @MainActor
    private static func openContainer(accountAccess: SupabaseBackup) throws -> ModelContainer {
        #if DEBUG && targetEnvironment(simulator)
        if let loaded = try JournalUITestFixture.makeContainer(accountAccess: accountAccess) { return loaded }
        #endif
        let loaded = try ModelContainer(for: VoiceDatabase.schema)
        WakeUpLogging.install(container: loaded, canAccess: { accountAccess.localJournalReady }, scope: { accountAccess.offlineRecordingScope })
        return loaded
    }

    var body: some Scene {
        WindowGroup {
            if let container {
                AppRootView(runtime: runtime, importError: documentImportError)
                    .environment(persistence)
                    .modelContainer(container)
            } else {
                VStack(spacing: 16) {
                    ContentUnavailableView("Journal storage could not open", systemImage: "externaldrive.badge.exclamationmark", description: Text("Your existing journal has not been deleted. \(storageError ?? "")"))
                    Button("Retry opening journal") {
                        do {
                            container = try Self.openContainer(accountAccess: runtime.supabase)
                            storageError = nil
                        } catch { storageError = error.localizedDescription }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()
            }
        }
        .backgroundTask(.appRefresh(JournalAppRuntime.layoutRefreshID)) {
            await runtime.retryLayoutInBackground()
        }
        .backgroundTask(.appRefresh(NightlyBackup.identifier)) {
            await performNightlyBackup()
        }
    }

    @MainActor
    private func performNightlyBackup() async {
        guard let container else { return }
        await runtime.runBackground(container: container, persistence: persistence)
    }
}
