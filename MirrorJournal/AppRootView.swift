import SwiftData
import SwiftUI
import UIKit

struct AppRootView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(JournalPersistence.self) private var persistence
    @Environment(CloudSyncCoordinator.self) private var cloud
    @State private var consent = AISharingConsent.shared
    @State private var feedback = AppFeedback()
    @State private var voice = VoiceJournalCoordinator()
    @State private var profile = PersonalProfileStore()
    @State private var typedOrganization = TypedJournalOrganization()
    @State private var supabase = SupabaseBackup()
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

    init(importError: String? = nil) {
        _archiveImportError = State(initialValue: importError)
        #if DEBUG
            let processInfo = ProcessInfo.processInfo
            let initialTab: AppTab = processInfo.environment["MIRROR_INITIAL_TAB"] == "journal" ? .journal : .voice
        #else
            let initialTab: AppTab = .voice
        #endif
        _selectedTab = State(initialValue: initialTab)
    }

    private func pumpTypedOrganization() async {
        await typedOrganization.pump(context:modelContext,sharingAllowed:{consent.allowed},scope:{supabase.profileScope},stamp:{supabase.memoryScope ?? supabase.profileScope},idle:{!voice.isActive && !voice.isProcessing && !voice.isFinalizing},organize:{try await voice.organizeTypedTranscript($0)},backup:{await supabase.sync()})
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack(path: $settingsPath) {
                LiveVoiceView().navigationDestination(for: JournalSettingsRoute.self) { route in
                    switch route {
                    case .settings: ConnectionSettingsView()
                    case .supabase: SupabaseSettingsView()
                    case .sheets: CloudSettingsView()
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
        .modifier(FeedbackToast())
        .environment(consent)
        .onChange(of: supabase.memoryScope, initial: true) { _, scope in consent.bind(supabase.aiSharingScope, session: scope) }
        .onChange(of: consent.generation) { _, _ in voice.live.sharingPermissionChanged() }
        .task(id: consent.generation) {
            guard consent.allowed else { return }
            await pumpTypedOrganization()
        }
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
        .onOpenURL { url in Task { await supabase.handle(url) } }
        .task {
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"] != nil { return }
            #endif
            AppDiagnostics.shared.bindOwner(supabase.diagnosticsScope)
            AppDiagnostics.shared.record(.appOpened,context:AppDiagnostics.shared.context())
            supabase.aiSharingConsent = consent
            supabase.turnCapture = voice.turnCapture
            supabase.organizationConfirmed = { id, revision in
                guard voice.audioRecovery.record(id)?.transcriptWorkflow == true else { return }
                try voice.audioRecovery.confirmOrganization(id: id, revision: revision)
            }
            await supabase.configure(modelContext.container)
            if let url = AIRequestGateway.configuredURL, !url.isEmpty {
                AIRequestGateway.shared = try? AIRequestGateway(url: url,
                    scope: { supabase.memoryScope }, authorize: { try await supabase.aiGatewayToken() })
            }
            #if DEBUG
            do {
                if try ManualTimeEditRepair.importIfPresent(ownerScope: supabase.profileScope, context: modelContext) { await supabase.sync() }
            } catch { archiveImportError = "Time correction allowance needs review; saved time is kept." }
            #endif
            #if DEBUG
            do {try TypedJournalOrganization.enrollRequestedExistingJournal(environment:ProcessInfo.processInfo.environment,owner:supabase.profileScope,context:modelContext)}
            catch {archiveImportError="Requested typed organization could not be queued; saved journal is kept."}
            #endif
            // The foreground loop may have run before authentication finished. Retry retained
            // checkpoints as soon as configuration is ready instead of waiting for its next tick.
            await supabase.syncTurnCheckpoints()
            await voice.resumeAcknowledgedOrganization()
            voice.refreshCaptionSaveStatus()
            await pumpTypedOrganization()
            #if DEBUG
            if let day=ProcessInfo.processInfo.environment["JOURNAL_DAY_MEMORY_PROBE"] {
                await DayMemoryProbe.run(day:day,backup:supabase)
            }
            #endif
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            if !voice.isActive { profile.prepareTalkHistory(today: DateKeys.dayKey(for: .now), calendar: .current) }
            while !Task.isCancelled {
                await supabase.sync()
                await voice.hwmt.pump()
                if !voice.isActive {
                    if voice.hasQueuedAudioRecovery { await voice.recoverPending() }
                    if !voice.isProcessing { profile.refresh() }
                    voice.maintainRecoveryAudio()
                    await supabase.syncTurnCheckpoints()
                    await voice.resumeAcknowledgedOrganization()
                    voice.refreshCaptionSaveStatus()
                    await pumpTypedOrganization()
                }
                do { try await Task.sleep(for:.seconds(30)) } catch { return }
            }
        }
        .onChange(of: voice.savedDay) { _, day in
            if day != nil {
                if !voice.organizationNeedsRetry { selectedTab = .journal }
            }
        }
        .onChange(of: cloud.isSyncing) { _, syncing in
            // Let a large owner-requested backup finish while the app is foregrounded.
            // Restore normal Auto-Lock on completion or backgrounding; manual lock still works.
            UIApplication.shared.isIdleTimerDisabled = syncing && scenePhase == .active
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .task {
            #if DEBUG
                if ProcessInfo.processInfo.environment["JOURNAL_LOCK_SCREEN_PREVIEW"] == "1" { return }
            #endif
            profile.configure(container: modelContext.container, scope: { supabase.profileScope })
            profile.prepareTalkHistory(today: DateKeys.dayKey(for: .now), calendar: .current)
            supabase.profile = profile
            voice.configure(context: modelContext, cloud: cloud, persistence: persistence,
                            memoryRead: { day in try await supabase.readDayMemory(day) },
                            memoryScope: { supabase.memoryScope },
                            startupContext: { day, calendar in profile.startupContext(today: day, calendar: calendar) },
                            journalRead: { day in try profile.readTalkJournal(day: day) },
                            monthRead: { month in try await supabase.readJournalMonth(month) },
                            topicSearch: { query in try await supabase.searchTopicDays(query) },
                            topicRead: { day in try await supabase.readDayMemory(day, journalOnly: true) },
                            syncTurns: { drainClosed in await supabase.syncTurnCheckpoints(drainClosed: drainClosed) },
                            organizationSaved: { await supabase.sync() },
                            reflectionScope: { supabase.profileScope })
        }
        .safeAreaInset(edge: .top) {
            #if DEBUG
                if lockScreenPreviewEnded {
                    Text("Lock Screen End received").font(.caption)
                        .accessibilityIdentifier("lock-screen-end-received")
                }
            #endif
            if let archiveImportError {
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
            if phase == .active {
                AppDiagnostics.shared.record(.appActive,context:AppDiagnostics.shared.context())
                UIApplication.shared.isIdleTimerDisabled = cloud.isSyncing
                Task { await cloud.syncPending(modelContext, persistence: persistence) }
                Task {
                    await voice.recoverPending()
                    await voice.reflectCompletedDay()
                }
            } else if phase == .background {
                AppDiagnostics.shared.record(.appBackground,context:AppDiagnostics.shared.context())
                UIApplication.shared.isIdleTimerDisabled = false
                // An active audio conversation continues through screen lock/background.
                if voice.live.state == .connecting { voice.live.cancelConnecting() }
                persistence.save(modelContext)
                NightlyBackup.schedule()
            }
        }
        .task(id: scenePhase) {
            #if DEBUG && targetEnvironment(simulator)
                if ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"] != nil { return }
            #endif
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                guard let next = NightlyBackup.nextDate(after: .now) else { return }
                do { try await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow))) } catch { return }
                guard !Task.isCancelled else { return }
                await cloud.syncPending(modelContext, persistence: persistence)
                await voice.hwmt.pump()
                await supabase.sync()
            }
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
            #if DEBUG && targetEnvironment(simulator)
                if ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"] != nil { return }
            #endif
            do {
                _ = try JournalArchiveImporter.importAvailableBundledArchive(into: modelContext)
            } catch {
                archiveImportError = error.localizedDescription
            }
            #if DEBUG
                let processInfo = ProcessInfo.processInfo
                let environment = processInfo.environment
                if environment["JOURNAL_MICROPHONE_PROBE"] == "1" {
                    await LiveVoiceSession.probeMicrophone()
                    return
                }
                if let key = environment["OPENAI_API_KEY"], !key.isEmpty {
                    do { try KeychainStore.saveAPIKey(key) } catch {
                        archiveImportError = "API key setup failed: \(error.localizedDescription)"
                    }
                }
                if let syncURL = environment["JOURNAL_SYNC_URL"],
                    let syncToken = environment["JOURNAL_SYNC_TOKEN"],
                    !syncURL.isEmpty,
                    !syncToken.isEmpty
                {
                    do { try KeychainStore.saveCloudSync(url: syncURL, token: syncToken) } catch {
                        archiveImportError = "Cloud setup failed: \(error.localizedDescription)"
                    }
                }
            #endif
            await cloud.syncPending(modelContext, persistence: persistence)
            await voice.recoverPending()
            await voice.reflectCompletedDay()
            NightlyBackup.schedule()
            #if DEBUG
                DebugHealthReport.write(context: modelContext, cloud: cloud, persistence: persistence)
            // Do not run unrelated paid AI checks on every normal launch.
            #endif
        }
    }
}
