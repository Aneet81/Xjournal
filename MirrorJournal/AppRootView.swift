import SwiftData
import SwiftUI
import UIKit
import WidgetKit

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
    @State private var checkingAccount = true
    @State private var settingsPath: [JournalSettingsRoute] = []

    private var layout: PersonalLayoutStore { runtime.layout }

    @State private var showingSavedDay = false
    @State private var awaitsOpeningRestore = false
    @State private var calendar = JournalCalendarSelection()
    @State private var journalPath: [JournalSettingsRoute] = []
    @State private var fallbackPath: [JournalSettingsRoute] = []
    @State private var selectedTab: LayoutTab
    @State private var archiveImportError: String?
    #if DEBUG
        @State private var lockScreenPreviewEnded = false
    #endif

    init(runtime: JournalAppRuntime, importError: String? = nil) {
        self.runtime = runtime
        _archiveImportError = State(initialValue: importError)
        #if DEBUG
            let processInfo = ProcessInfo.processInfo
            let initialTab: LayoutTab = processInfo.environment["MIRROR_INITIAL_TAB"] == "journal" ? .journal : .voice
        #else
            let initialTab: LayoutTab = .voice
        #endif
        _selectedTab = State(initialValue: initialTab)
    }

    private var visibleTabs: [LayoutTab] {
        let tabs = layout.displayed.tabs
        return showingSavedDay && !tabs.contains(.journal) ? tabs + [.journal] : tabs
    }

    private var tabTint: Color? {
        switch layout.displayed.option("tab.accent") {
        case "green": .green
        case "blue": .blue
        case "purple": .purple
        default: nil
        }
    }

    @ViewBuilder private func destination(_ route: JournalSettingsRoute) -> some View {
        switch route {
        case .settings: ConnectionSettingsView()
        case .journalImport: JournalImportView()
        case .myUI: MyUISettingsView()
        case .supabase: SupabaseSettingsView()
        case .openAI: APIKeySheet()
        case .usage: AIUsageSettingsView()
        case .aiSharing: AISharingConsentView()
        case .profile: PersonalProfileSettingsView()
        case .diagnostics: AppDiagnosticsSettingsView()
        }
    }

    private var tabs: some View {
        TabView(selection: Binding(get: { selectedTab }, set: {
            if selectedTab != $0 { awaitsOpeningRestore = false; selectedTab = $0; showingSavedDay = false }
        })) {
            ForEach(visibleTabs) { tab in
                NavigationStack(path: tab == .voice ? $settingsPath : $journalPath) {
                    Group {
                        if tab == .voice { LiveVoiceView() }
                        else {
                            JournalView(requestedDay: voice.savedDay)
                                .toolbar {
                                    if !layout.displayed.tabs.contains(.voice) {
                                        NavigationLink(value: JournalSettingsRoute.settings) {
                                            Image(systemName: "gearshape")
                                        }.accessibilityLabel("Settings")
                                    }
                                }
                        }
                    }.tint(.accentColor).navigationDestination(for: JournalSettingsRoute.self, destination: destination)
                }.tag(tab).tabItem { Label(tab.title, systemImage: tab.icon) }
            }
            if visibleTabs.isEmpty {
                NavigationStack(path: $fallbackPath) {
                    VStack {
                        Text("Both tabs are hidden")
                        NavigationLink("My UI", value: JournalSettingsRoute.myUI)
                        Button("Reset to original layout") { layout.preview(PersonalLayout()) }
                        NavigationLink("Settings", value: JournalSettingsRoute.settings)
                    }.navigationDestination(for: JournalSettingsRoute.self, destination: destination)
                }.tag(LayoutTab.voice)
            }
        }
    }

    private var personalizedTabs: some View {
        tabs
        .environment(calendar)
        .tint(tabTint)
        .safeAreaInset(edge: .bottom) {
            if voice.isActive && (!layout.displayed.shows("mic", in: selectedTab, original: .voice)
                || !layout.displayed.tabs.contains(selectedTab) || !settingsPath.isEmpty || !journalPath.isEmpty) {
                Button("End conversation") { Task { await voice.end() } }
            }
            if layout.draft != nil {
                HStack {
                    Button("Cancel") { layout.cancel() }
                    Spacer()
                    Button("Adjust") {
                        layout.cancel()
                        let path: [JournalSettingsRoute] = [.settings, .myUI]
                        if layout.displayed.tabs.isEmpty { fallbackPath = path }
                        else if layout.displayed.tabs.contains(.voice) { selectedTab = .voice; settingsPath = path }
                        else { selectedTab = .journal; journalPath = path }
                    }
                    Spacer()
                    Button("Apply") { layout.apply() }.bold()
                }.padding().background(.regularMaterial)
            }
            if let message = layout.error { Text(message).foregroundStyle(.red) }
        }
        .task(id: [supabase.memoryScope ?? "", layout.revision.uuidString, String(scenePhase == .active)]) {
            guard scenePhase == .active, supabase.signedIn else { return }
            var delay = 2
            while !Task.isCancelled {
                do {
                    try await layout.synchronize(using: supabase.exchangeLayout)
                    delay = 60
                } catch { delay = min(delay * 2, 60) }
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
        }
        .environment(layout)
        .onChange(of: supabase.layoutOwner, initial: true) { _, owner in
            showingSavedDay = false
            layout.bind(owner)
            awaitsOpeningRestore = owner != nil && !layout.hasCachedLayout
            if owner != nil && layout.hasCachedLayout { selectedTab = layout.displayed.opening }
        }
        .onChange(of: layout.restoredRevision) { _, revision in
            if revision != nil && awaitsOpeningRestore && layout.draft == nil {
                selectedTab = layout.displayed.opening
                awaitsOpeningRestore = false
            }
        }
        .onChange(of: visibleTabs) { _, tabs in
            if !tabs.contains(selectedTab) { selectedTab = layout.displayed.opening }
        }
        .onChange(of: layout.draft) { _, proposal in
            if let proposal {
                showingSavedDay = false
                awaitsOpeningRestore = false
                settingsPath.removeAll()
                journalPath.removeAll()
                fallbackPath.removeAll()
                selectedTab = layout.previewTab ?? proposal.opening
            }
            if !layout.displayed.tabs.contains(selectedTab) { selectedTab = layout.displayed.opening }
        }
    }

    private var journalAccessible: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"] != nil,
           ProcessInfo.processInfo.environment["JOURNAL_SIGN_IN_PREVIEW"] != "1" { return true }
        #endif
        return supabase.journalAccessScope != nil
    }
    private var needsServiceChoice: Bool {
        guard let scope = supabase.journalAccessScope else { return false }
        return consent.needsJournalServiceChoice(for: scope)
    }

    var body: some View {
        Group {
            if journalAccessible {
                if needsServiceChoice { NavigationStack { AISharingConsentView(firstUse: true) } }
                else { personalizedTabs }
            } else if checkingAccount { ProgressView("Opening SELF TALK…") }
            else { AccountSignInView() }
        }
        .sheet(isPresented: Binding(get: { journalAccessible && !needsServiceChoice && WakeEditor.shared.day != nil }, set: { if !$0 { WakeEditor.shared.day = nil } })) {
            if journalAccessible, !needsServiceChoice, let day = WakeEditor.shared.day { WakeTimeEditorView(day: day, backup: supabase, kind: WakeEditor.shared.kind) }
        }
        .modifier(FeedbackToast())
        .onChange(of: voice.sourceReviewNoticeKey, initial: true) { _, key in
            feedback.showSourceReviewIfNeeded(key: key)
        }
        .environment(consent)
        .onChange(of: supabase.memoryScope, initial: true) { _, scope in consent.bind(supabase.aiSharingScope, session: scope) }
        .onChange(of: consent.generation) { _, _ in voice.live.sharingPermissionChanged() }
        .task(id: consent.generation) {
            guard consent.allowed else { return }
            await runtime.pumpTypedOrganization()
        }
        .environment(runtime)
        .environment(feedback)
        .onChange(of: supabase.memoryScope) { _, _ in runtime.documentImports.bind(force: true) }
        .onChange(of: scenePhase) { _, phase in if phase != .active { feedback.clear() } }
        .environment(voice)
        .environment(typedOrganization)
        .environment(supabase)
        .environment(profile)
        .onChange(of:supabase.diagnosticsScope,initial:true) {_,scope in
            AppDiagnostics.shared.bindOwner(scope)
        }
        .onChange(of: supabase.memoryScope) { _, _ in voice.live.authorizationScopeChanged() }
        .onChange(of: supabase.offlineRecordingScope, initial: true) { _, scope in
            SleepWakeSchedule.activeScope = scope
            if #available(iOS 18.0, *) { ControlCenter.shared.reloadControls(ofKind: WakeUpControlReceipt.kind) }
            Task { await voice.offline.scopeChanged(scope) }
        }
        .onChange(of: supabase.journalAccessScope) { _, scope in
            guard scope == nil else { return }
            settingsPath.removeAll(); journalPath.removeAll(); fallbackPath.removeAll()
            WakeEditor.shared.day = nil; feedback.clear()
        }
        .onOpenURL { url in Task { await supabase.handle(url) } }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            Task { await supabase.refreshHWMTBackend() }
        }
        .task {
            runtime.prepare(context: modelContext, persistence: persistence)
            await runtime.bootstrap()
            checkingAccount = false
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
                awaitsOpeningRestore = false
                if !voice.organizationNeedsRetry {
                    journalPath.removeAll()
                    showingSavedDay = !layout.displayed.tabs.contains(.journal)
                    selectedTab = .journal
                }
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
