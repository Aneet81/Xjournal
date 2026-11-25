import SwiftUI
import UserNotifications

enum JournalSettingsRoute: Hashable { case settings, supabase, openAI, usage, profile, diagnostics, aiSharing, myUI }

struct ConnectionSettingsView: View {
    @State private var wakeSetupStatus = ""
    var body: some View {
        Form {
            NavigationLink("My UI", value: JournalSettingsRoute.myUI)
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

struct MyUISettingsView: View {
    @Environment(PersonalLayoutStore.self) private var layout
    @State private var problem: String?
    private struct Match {
        let title: String
        let icon: String?
        let example: String
    }
    private var matches: [Match] {
        let all = [Match(title: "Let’s Talk", icon: "waveform", example: "Open Talk first"),
                   Match(title: "Today’s Journal", icon: "calendar", example: "Open Journal first"),
                   Match(title: "Talk microphone", icon: "mic.fill", example: "Make my mic green"),
                   Match(title: "Calendar", icon: "calendar", example: "Show only this week"),
                   Match(title: "Learned", icon: nil, example: "Hide What I Learned Today"),
                   Match(title: "Tomorrow", icon: nil, example: "Move Tomorrow above Learned")]
        let tokens = layout.request.lowercased().split { !$0.isLetter }.filter { $0.count > 2 }
        let found = all.filter { item in tokens.contains { item.title.lowercased().contains($0) } }
        return found.isEmpty ? all : found
    }
    var body: some View {
        @Bindable var layout = layout
        Form {
            if layout.available {
                TextField("What would you like to change?", text: $layout.request, axis: .vertical)
                Button("Update my UI") {
                    do {
                        let proposal = try LayoutRequest.parse(layout.request, current: layout.displayed)
                        problem = nil
                        layout.preview(proposal)
                    } catch { problem = error.localizedDescription }
                }.disabled(layout.request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let problem {
                    Text(problem)
                    ForEach(matches, id: \.title) { match in
                        Button {
                            layout.request = match.example
                            self.problem = nil
                        } label: {
                            if let icon = match.icon { Label(match.title, systemImage: icon) }
                            else { Text(match.title) }
                        }
                    }
                }
                if layout.canUndo { Button("Undo last change") { layout.undo() } }
                Button("Reset to original layout") { layout.preview(PersonalLayout()) }
                NavigationLink("Supported changes and examples") {
                    List {
                        Text("Make my mic green and add a subtle effect")
                        Text("Set my microphone to purple")
                        Text("Make the Talk button blue")
                        Text("Open Journal first")
                        Text("Hide Talk")
                        Text("Put Journal first")
                        Text("Move the mic to Journal")
                        Text("Put the calendar in Let’s Talk")
                        Text("Align the mic left")
                        Text("Make my tabs purple")
                        Text("Show only this week")
                        Text("Make the calendar bigger")
                        Text("Show my full journal")
                        Text("Hide What I Learned Today")
                        Text("Rename Learned to What I Learned Today")
                        Text("Move Tomorrow above Learned")
                        Text("Reset my UI")
                    }.navigationTitle("Supported changes")
                }
            } else { Text("Sign in to personalize your layout.") }
        }.navigationTitle("My UI")
    }
}
