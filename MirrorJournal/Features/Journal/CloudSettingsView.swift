import SwiftData
import SwiftUI

struct CloudSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(CloudSyncCoordinator.self) private var cloud
    @Environment(JournalPersistence.self) private var persistence
    @State private var url = ""
    @State private var token = ""
    @State private var error: String?
    @AppStorage(NightlyBackup.statusKey) private var nightlyStatus = "Nightly backup has not been scheduled yet."

    var body: some View {
        NavigationStack {
            Form {
                Section("Google Sheet connection") {
                    TextField("Apps Script deployment URL", text: $url)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    SecureField("Sync token", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Save and sync") {
                        do {
                            try KeychainStore.saveCloudSync(url: url, token: token)
                            NightlyBackup.schedule()
                            error = nil
                            Task { await cloud.syncPending(context, persistence: persistence) }
                        } catch { self.error = error.localizedDescription }
                    }
                    .disabled(cloud.isSyncing)
                    Text(cloud.status)
                    if let error { Text(error).foregroundStyle(.red) }
                }
                Section("When backup runs") {
                    Text(nightlyStatus)
                    Text("Done saves and syncs your entry. Pending changes also retry when you reopen the app. A nightly background backup is requested for 11:59 PM; iOS decides when it can run, so the exact minute is not guaranteed.")
                    Text("My 2025 archive is already in the Sheet.")
                }
                Section("Token mismatch?") {
                    Text("Copy SYNC_TOKEN from my deployed Apps Script into Sync token above. They must match exactly. If I changed the script, deploy a new version first. Never use the OpenAI key here.")
                }
            }
            .navigationTitle("Cloud backup")
            .toolbar { Button("Close") { dismiss() } }
            .task {
                do {
                    if let saved = try KeychainStore.readCloudSync() {
                        url = saved.url
                        token = saved.token
                    }
                } catch { self.error = error.localizedDescription }
                cloud.refresh(context)
            }
        }
    }
}
