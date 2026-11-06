import SwiftUI

enum JournalSettingsRoute: Hashable { case settings, supabase, sheets, openAI, usage, profile }

struct ConnectionSettingsView: View {
    var body: some View {
        Form {
            NavigationLink("Supabase", value: JournalSettingsRoute.supabase)
            NavigationLink("Google Sheets", value: JournalSettingsRoute.sheets)
            NavigationLink("OpenAI key", value: JournalSettingsRoute.openAI)
            NavigationLink("AI usage", value: JournalSettingsRoute.usage)
            NavigationLink("Personal profile", value: JournalSettingsRoute.profile)
        }
        .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
    }
}
