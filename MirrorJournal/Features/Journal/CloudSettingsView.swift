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
    @AppStorage(SheetsSyncPolicy.pauseKey) private var sheetsPaused = true
    @AppStorage(NightlyBackup.statusKey) private var nightlyStatus = "Nightly backup has not been scheduled yet."

    var body: some View {
        Group {
            Form {
                Section("Google Sheet connection") {
                    Button(sheetsPaused ? "Resume Google Sheets sync" : "Pause Google Sheets sync") {
                        sheetsPaused.toggle()
                        NightlyBackup.schedule()
                        cloud.refresh(context)
                        if !sheetsPaused { Task { await cloud.syncPending(context, persistence: persistence) } }
                    }
                    .disabled(cloud.isSyncing)
                    TextField("Apps Script deployment URL", text: $url)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    SecureField("Sync token", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button(sheetsPaused ? "Save connection" : "Save and sync") {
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
                    Text(sheetsPaused ? "Pending entries are kept. Supabase backup continues independently." : "Done and reopening retry pending entries. Nightly backup is best effort.")
                    Text("My 2025 archive is already in the Sheet.")
                }
                Section("Token mismatch?") {
                    Text("Copy SYNC_TOKEN from my deployed Apps Script into Sync token above. They must match exactly. If I changed the script, deploy a new version first. Never use the OpenAI key here.")
                }
            }
            .navigationTitle("Cloud backup")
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
