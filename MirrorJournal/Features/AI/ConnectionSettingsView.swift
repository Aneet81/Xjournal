import SwiftUI
import UserNotifications

enum JournalSettingsRoute: Hashable { case settings, supabase, openAI, usage, profile, diagnostics, aiSharing }

struct ConnectionSettingsView: View {
    @State private var wakeSetupStatus = ""
    var body: some View {
        Form {
            Section("Lock Screen wake-up") {
                Button("Enable wake-up confirmations") {
                    Task {
                        do {
                            let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                            wakeSetupStatus = allowed ? "Add I’m up when customizing your Lock Screen. In iPhone Settings, allow Xjournal notifications on the Lock Screen and add Xjournal to Sleep Focus’s allowed apps." : "Allow notifications for Xjournal in iPhone Settings to see confirmations."
                        } catch { wakeSetupStatus = "Notification permission could not be requested." }
                    }
                }
                if !wakeSetupStatus.isEmpty { Text(wakeSetupStatus).font(.caption) }
            }
            NavigationLink("Supabase", value: JournalSettingsRoute.supabase)
            #if DEBUG
            if AIRequestGateway.configuredURL?.isEmpty != false {
                NavigationLink("OpenAI key", value: JournalSettingsRoute.openAI)
            }
            #endif
            NavigationLink("AI sharing", value: JournalSettingsRoute.aiSharing)
            NavigationLink("AI usage", value: JournalSettingsRoute.usage)
            NavigationLink("Personal profile", value: JournalSettingsRoute.profile)
            NavigationLink("Technical logs",value:JournalSettingsRoute.diagnostics)
        }
        .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
    }
}
