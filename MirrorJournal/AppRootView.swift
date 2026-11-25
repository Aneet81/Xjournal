import SwiftData
import SwiftUI
import UIKit

struct AppRootView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(JournalPersistence.self) private var persistence
    let runtime: JournalAppRuntime
    private var consent: AISharingConsent { runtime.consent }
    private var feedback: AppFeedback { runtime.feedback }
    private var voice: VoiceJournalCoordinator { runtime.voice }
    private var profile: PersonalProfileStore { runtime.profile }
    private var typedOrganization: TypedJournalOrganization { runtime.typedOrganization }
    private var supabase: SupabaseBackup { runtime.supabase }
    @State private var settingsPath: [JournalSettingsRoute] = []

    private enum AppTab: Hashable {
        case journal
        case voice
    }

    @State private var selectedTab: AppTab
    @State private var archiveImportError: String?
    #if DEBUG
        @State private var lockScreenPreviewEnded = false
    #endif

    init(runtime: JournalAppRuntime, importError: String? = nil) {
        self.runtime = runtime
        _archiveImportError = State(initialValue: importError)
        #if DEBUG
            let processInfo = ProcessInfo.processInfo
            let initialTab: AppTab = processInfo.environment["MIRROR_INITIAL_TAB"] == "journal" ? .journal : .voice
        #else
            let initialTab: AppTab = .voice
        #endif
        _selectedTab = State(initialValue: initialTab)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack(path: $settingsPath) {
                LiveVoiceView().navigationDestination(for: JournalSettingsRoute.self) { route in
                    switch route {
                    case .settings: ConnectionSettingsView()
                    case .supabase: SupabaseSettingsView()
                    case .openAI: APIKeySheet()
                    case .usage: AIUsageSettingsView()
                    case .aiSharing: AISharingConsentView()
                    case .profile: PersonalProfileSettingsView()
                    case .diagnostics: AppDiagnosticsSettingsView()
                    }
                }
            }
                .tag(AppTab.voice)
                .tabItem { Label("Let’s Talk", systemImage: "waveform") }
            NavigationStack {
                JournalView(requestedDay: voice.savedDay)
            }
            .tag(AppTab.journal)
            .tabItem {
                Label("Today’s Journal", systemImage: "calendar")
            }

        }
        .sheet(isPresented: Binding(get: { WakeEditor.shared.day != nil }, set: { if !$0 { WakeEditor.shared.day = nil } })) {
            if let day = WakeEditor.shared.day { WakeTimeEditorView(day: day, backup: supabase) }
        }
        .modifier(FeedbackToast())
        .environment(consent)
        .onChange(of: supabase.memoryScope, initial: true) { _, scope in consent.bind(supabase.aiSharingScope, session: scope) }
        .onChange(of: consent.generation) { _, _ in voice.live.sharingPermissionChanged() }
        .task(id: consent.generation) {
            guard consent.allowed else { return }
            await runtime.pumpTypedOrganization()
        }
        .environment(runtime)
        .environment(feedback)
        .onChange(of: scenePhase) { _, phase in if phase != .active { feedback.clear() } }
        .environment(voice)
        .environment(typedOrganization)
        .environment(supabase)
        .environment(profile)
        .onChange(of:supabase.diagnosticsScope,initial:true) {_,scope in
            AppDiagnostics.shared.bindOwner(scope)
        }
        .onChange(of: supabase.memoryScope) { _, _ in voice.live.authorizationScopeChanged() }
        .onChange(of: supabase.offlineRecordingScope) { _, scope in
            Task { await voice.offline.scopeChanged(scope) }
        }
        .onOpenURL { url in Task { await supabase.handle(url) } }
        .task {
            runtime.prepare(context: modelContext, persistence: persistence)
            await runtime.bootstrap()
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            runtime.prepare(context: modelContext, persistence: persistence)
            async let offlineRecovery: Void = runtime.runOfflineRecovery()
            await runtime.runForeground()
            await offlineRecovery
        }
        .onChange(of: voice.savedDay) { _, day in
            if day != nil {
                if !voice.organizationNeedsRetry { selectedTab = .journal }
            }
        }
        .safeAreaInset(edge: .top) {
            #if DEBUG
                if lockScreenPreviewEnded {
                    Text("Lock Screen End received").font(.caption)
                        .accessibilityIdentifier("lock-screen-end-received")
                }
            #endif
            if let archiveImportError = runtime.startupError ?? archiveImportError {
                Text(archiveImportError).font(.caption).foregroundStyle(.red).padding(5)
            }
            if let error = persistence.errorMessage {
                VStack(alignment: .leading) {
                    Text(error).font(.callout).foregroundStyle(.red)
                    Button("Retry saving") { persistence.save(modelContext) }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.regularMaterial)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { runtime.enterBackground() }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await runtime.runDayEnd()
        }
        .task {
            NotificationScheduler.disableReminders()
            #if DEBUG
                if ProcessInfo.processInfo.environment["JOURNAL_LOCK_SCREEN_PREVIEW"] == "1" {
                    let preview = JournalVoiceActivity()
                    _ = preview.start(sessionID: "lock-screen-preview")
                    preview.update("Listening")
                    JournalVoiceActivityBridge.end = { id in
                        if id == "lock-screen-preview" {
                            lockScreenPreviewEnded = true
                            preview.end()
                        }
                    }
                    return
                }
            #endif
        }
    }
}
