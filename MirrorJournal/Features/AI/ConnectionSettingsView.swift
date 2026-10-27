import SwiftUI

struct ConnectionSettingsView: View {
    var body: some View {
        Form {
            NavigationLink("Cloud backup") { CloudSettingsView() }
            NavigationLink("OpenAI key") { APIKeySheet() }
        }
        .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
    }
}
