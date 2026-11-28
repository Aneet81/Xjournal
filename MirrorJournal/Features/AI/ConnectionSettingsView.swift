import SwiftUI
import UserNotifications
import WidgetKit

enum JournalSettingsRoute: Hashable { case settings, journalImport, supabase, openAI, usage, profile, diagnostics, aiSharing, myUI }

struct ConnectionSettingsView: View {
    @State private var wakeSetupStatus = ""
    var body: some View {
        Form {
            NavigationLink("My UI", value: JournalSettingsRoute.myUI)
            NavigationLink("Import journals", value: JournalSettingsRoute.journalImport)
            Section("Sleep / Wake") {
                NavigationLink("Sleep and wake times") { SleepWakeSettingsView() }
                Button("Enable time confirmations") {
                    Task {
                        do {
                            let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                            wakeSetupStatus = allowed ? "Add Sleep / Wake when customizing your Lock Screen. In iPhone Settings, allow Xjournal notifications on the Lock Screen and add Xjournal to Sleep Focus’s allowed apps." : "Allow notifications for Xjournal in iPhone Settings to see confirmations."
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

struct SleepWakeSettingsView: View {
    @Environment(JournalAppRuntime.self) private var runtime
    @State private var schedule = SleepWakeSchedule.standard
    @State private var loadedScope: String?
    @State private var message: String?
    private var scope: String? { runtime.supabase.offlineRecordingScope }
    private func clock(_ minute: Int) -> Date {
        // Use a stable reference day so a DST jump today cannot alter a configured wall-clock boundary.
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = .current
        return calendar.date(from: DateComponents(year: 2001, month: 1, day: 15, hour: minute / 60, minute: minute % 60)) ?? .now
    }
    private func minute(_ date: Date) -> Int {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }
    private func time(_ value: Int) -> String { clock(value).formatted(date: .omitted, time: .shortened) }
    var body: some View {
        Form {
            if let scope, loadedScope == scope {
                DatePicker("Usually sleep from", selection: Binding(get: { clock(schedule.sleepMinute) }, set: { schedule.sleepMinute = minute($0); message = nil }), displayedComponents: .hourAndMinute)
                    .accessibilityIdentifier("sleep-window-start")
                DatePicker("Usually wake from", selection: Binding(get: { clock(schedule.wakeMinute) }, set: { schedule.wakeMinute = minute($0); message = nil }), displayedComponents: .hourAndMinute)
                    .accessibilityIdentifier("wake-window-start")
                Text("Sleep: " + time(schedule.sleepMinute) + " – " + time(schedule.wakeMinute)).accessibilityIdentifier("sleep-window-summary")
                Text("Wake: " + time(schedule.wakeMinute) + " – " + time(schedule.sleepMinute)).accessibilityIdentifier("wake-window-summary")
                Text("Uses your phone’s local time. Bedtime belongs to the date its sleep window started. Existing times are kept on repeat taps.").font(.caption)
                if !schedule.isValid { Text("Choose two different start times.").foregroundStyle(.red) }
                Button("Save") {
                    do {
                        try schedule.save(scope: scope, defaults: SleepWakeSchedule.sharedDefaults)
                        SleepWakeSchedule.activeScope = scope
                        if #available(iOS 18.0, *) { ControlCenter.shared.reloadControls(ofKind: WakeUpControlReceipt.kind) }
                        message = "Saved"
                    } catch { message = "Times could not be saved. Try again." }
                }.disabled(!schedule.isValid)
                Button("Use defaults") { schedule = .standard; message = nil }
                if let message { Text(message).accessibilityIdentifier("sleep-wake-save-status") }
            } else { Text("Open your journal account to change its sleep and wake times.") }
        }
        .navigationTitle("Sleep and wake times").navigationBarTitleDisplayMode(.inline)
        .task(id: scope) {
            loadedScope = nil; message = nil
            if let scope {
                schedule = SleepWakeSchedule.load(scope: scope, defaults: SleepWakeSchedule.sharedDefaults)
                loadedScope = scope
            }
        }
    }
}
