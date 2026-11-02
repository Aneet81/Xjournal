import SwiftUI

enum JournalSettingsRoute: Hashable { case settings, supabase, sheets, openAI }

struct ConnectionSettingsView: View {
    var body: some View {
        Form {
            NavigationLink("Supabase", value: JournalSettingsRoute.supabase)
            NavigationLink("Google Sheets", value: JournalSettingsRoute.sheets)
            NavigationLink("OpenAI key", value: JournalSettingsRoute.openAI)
        }
        .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
    }
}
