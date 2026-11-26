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
    @FocusState private var composing: Bool
    var body: some View {
        @Bindable var layout = layout
        VStack(spacing: 22) {
            Spacer()
            if layout.available {
                Text("How would you like to change your app?")
                    .font(.title2).multilineTextAlignment(.center)
                HStack(alignment: .bottom) {
                    TextField("Describe your change", text: $layout.request, axis: .vertical)
                        .lineLimit(1...5).focused($composing).autocorrectionDisabled()
                        .frame(minHeight: 44)
                    Button {
                        do {
                            let proposal = try LayoutRequest.parse(layout.request, current: layout.displayed)
                            problem = nil
                            layout.preview(proposal)
                        } catch { problem = error.localizedDescription }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.largeTitle)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Update my UI")
                    .disabled(layout.request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(10).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 26))
                if let problem { Text(problem).font(.callout).foregroundStyle(.secondary) }
            } else { Text("Sign in to personalize your layout.") }
            Spacer()
        }
        .padding().navigationTitle("My UI").navigationBarTitleDisplayMode(.inline)
        .onAppear { composing = layout.available }
        .toolbar {
            if layout.canUndo {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { layout.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                        .accessibilityLabel("Undo last change")
                }
            }
            if layout.available {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Reset to original layout") { layout.preview(PersonalLayout()) }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("Layout options")
                }
            }
        }
    }
}
