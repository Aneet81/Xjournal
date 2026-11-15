import SwiftUI

enum JournalSettingsRoute: Hashable { case settings, supabase, openAI, usage, profile, diagnostics, aiSharing }

struct ConnectionSettingsView: View {
    var body: some View {
        Form {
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
