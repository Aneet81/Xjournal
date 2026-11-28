import BackgroundTasks
import Foundation
import Observation
import SwiftData
import UIKit

/// The single process-owned service graph; views forward events, never construct recovery owners.
@MainActor @Observable
final class JournalAppRuntime {
    let consent: AISharingConsent
    let feedback = AppFeedback()
    let layout: PersonalLayoutStore
    static let layoutRefreshID = "com.aneet.mirrorjournal.layout-sync"

    let voice: VoiceJournalCoordinator
    private let organizer: JournalOrganizationService
    let profile: PersonalProfileStore
    let typedOrganization = TypedJournalOrganization()
    let documentImports = JournalImportCoordinator()
    let supabase: SupabaseBackup
    private let syntheticOverride: Bool?
    private let startupSideEffects: Bool
    private(set) var startupError: String?
    private var context: ModelContext?
    private var persistence: JournalPersistence?
    private let execution = WorkflowExecution()
    private var imported = false
    private var isPreview: Bool {
        #if DEBUG
        return JournalRuntimeMode(environment: ProcessInfo.processInfo.environment).isPreview
        #else
        return false
        #endif
    }
    private var isSynthetic: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return syntheticOverride ?? (ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"] != nil)
        #else
        return false
        #endif
    }

    init() {
        layout = PersonalLayoutStore()
        consent = .shared
        #if DEBUG && targetEnvironment(simulator)
        supabase = AccountUITestFixture.backup() ?? SupabaseBackup()
        #else
        supabase = SupabaseBackup()
        #endif
        profile = PersonalProfileStore(); syntheticOverride = nil; startupSideEffects = true
        let organizer = JournalOrganizationService()
        self.organizer = organizer
        voice = VoiceJournalCoordinator(organizationService: organizer)
        supabase.aiSharingConsent = consent
    }

    #if DEBUG
    /// Isolated integration tests retain real orchestration while replacing external dependencies.
    init(voice: VoiceJournalCoordinator, supabase: SupabaseBackup, consent: AISharingConsent,
         organizer: JournalOrganizationService, profile: PersonalProfileStore, layout: PersonalLayoutStore? = nil) {
        self.layout = layout ?? PersonalLayoutStore()
        self.voice = voice; self.supabase = supabase; self.consent = consent
        self.organizer = organizer; self.profile = profile; syntheticOverride = false; startupSideEffects = false
        supabase.aiSharingConsent = consent
    }
    #endif

    func prepare(context: ModelContext, persistence: JournalPersistence) {
        guard self.context == nil, !isPreview else { return }
        self.context = context; self.persistence = persistence
        documentImports.configure(container: context.container, owner: { [supabase] in
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.environment["JOURNAL_IMPORT_PREVIEW"] == "1", ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"] != nil {
                return "account:synthetic-import-ui-" + (ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"] ?? "")
            }
            #endif
            return supabase.journalAccessScope
        })
        let supabase = self.supabase, profile = self.profile
        let token = {
            #if DEBUG && targetEnvironment(simulator)
            if AccountUITestFixture.enabled { throw AIRequestGateway.Failure.unavailable }
            #endif
            return try await supabase.aiGatewayToken()
        }
        let info = Bundle.main
        let testID = (info.object(forInfoDictionaryKey: "JournalHostedTalkTestID") as? String).flatMap(UUID.init(uuidString:))?.uuidString.lowercased()
        if let endpoints = LiveWebRTCSetup.hostedEndpoints(
            setup: info.object(forInfoDictionaryKey: "JournalWebRTCSetupURL") as? String,
            organization: info.object(forInfoDictionaryKey: "JournalTalkOrganizationURL") as? String,
            project: info.object(forInfoDictionaryKey: "SUPABASE_URL") as? String
        ), let publishableKey = info.object(forInfoDictionaryKey: "SUPABASE_PUBLISHABLE_KEY") as? String,
           !publishableKey.isEmpty, let gateway = try? AIRequestGateway(url: endpoints.project.absoluteString,
                                               scope: { supabase.memoryScope }, authorize: token) {
            voice.webRTCSetup = LiveWebRTCSetup.configured(url: endpoints.setup, publishableKey: publishableKey, testID: testID, authorize: token)
            voice.organizeHostedTalk = { try await FullTranscriptOrganizer.organizeTalk($0, gateway: gateway, publishableKey: publishableKey, testID: testID) }
        }
        #if DEBUG
        if let value = ProcessInfo.processInfo.environment["JOURNAL_WEBRTC_SETUP_URL"],
           let url = URL(string: value), AIRequestGateway.configuredURL?.isEmpty == false,
           let setup = LiveWebRTCSetup.configured(url: url, authorize: token) {
            voice.webRTCSetup = setup
            voice.organizeHostedTalk = nil
        }
        #endif
            profile.configure(container: context.container, scope: { supabase.profileScope })
            supabase.profile = profile
            voice.configure(context: context, persistence: persistence,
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

    func bootstrap() async {
        guard let context else { return }
        let supabase = self.supabase, voice = self.voice
        await execution.initialize { [self] in
            if isSynthetic {
                #if DEBUG && targetEnvironment(simulator)
                if AccountUITestFixture.enabled { await supabase.configure(context.container) }
                do { try await prepareMicFailureFixture(context: context) }
                catch { startupError = error.localizedDescription; return false }
                #endif
                return true
            }
            AppDiagnostics.shared.bindOwner(supabase.diagnosticsScope)
            AppDiagnostics.shared.record(.appOpened,context:AppDiagnostics.shared.context())
            supabase.aiSharingConsent = consent
            supabase.turnCapture = voice.turnCapture
            supabase.organizationConfirmed = { id, revision in
                guard voice.audioRecovery.record(id)?.transcriptWorkflow == true else { return }
                try voice.audioRecovery.confirmOrganization(id: id, revision: revision)
            }
            await supabase.configure(context.container)
            guard !Task.isCancelled else { return false }
            if let url = AIRequestGateway.configuredURL, !url.isEmpty {
                AIRequestGateway.shared = try? AIRequestGateway(url: url,
                    scope: { supabase.memoryScope }, authorize: { try await supabase.aiGatewayToken() })
            }

            return supabase.signedIn || !supabase.configured

        }
    }

    private func importAndRecover() async {
        guard !imported, let context, let persistence else { return }
        imported = true
        guard !isSynthetic else { return }
            if startupSideEffects {
            #if DEBUG
            do {
                if try ManualTimeEditRepair.importIfPresent(ownerScope: supabase.profileScope, context: context) { await supabase.sync() }
            } catch { startupError = "Time correction allowance needs review; saved time is kept." }
            #endif
            #if DEBUG
            do {try TypedJournalOrganization.enrollRequestedExistingJournal(environment:ProcessInfo.processInfo.environment,owner:supabase.profileScope,context:context)}
            catch {startupError="Requested typed organization could not be queued; saved journal is kept."}
            #endif
            }
            // The foreground loop may have run before authentication finished. Retry retained
            // checkpoints as soon as configuration is ready instead of waiting for its next tick.
            await supabase.syncTurnCheckpoints()
            await voice.resumeAcknowledgedOrganization()
            voice.refreshCaptionSaveStatus()
            await pumpTypedOrganization()
            guard startupSideEffects else { return }
            #if DEBUG
            if let day=ProcessInfo.processInfo.environment["JOURNAL_DAY_MEMORY_PROBE"] {
                await DayMemoryProbe.run(day:day,backup:supabase)
            }
            #endif

        do { _ = try JournalArchiveImporter.importAvailableBundledArchive(into: context,
            allowPrivateBootstrap: JournalArchiveImporter.privateBootstrapAllowed(
                environment: ProcessInfo.processInfo.environment, ownerScope: supabase.profileScope)) }
        catch { startupError = error.localizedDescription }
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if environment["JOURNAL_MICROPHONE_PROBE"] == "1" {
            await LiveVoiceSession.probeMicrophone(); return
        }
        if let key = environment["OPENAI_API_KEY"], !key.isEmpty {
            do { try KeychainStore.saveAPIKey(key) }
            catch { startupError = "API key setup failed: \(error.localizedDescription)" }
        }
        DebugHealthReport.write(context: context, persistence: persistence)
        #endif
        if startupSideEffects { NightlyBackup.schedule() }
    }

    func pumpTypedOrganization() async {
        guard let context else { return }
        await typedOrganization.pump(context:context,sharingAllowed:{self.consent.allowed},scope:{self.supabase.profileScope},stamp:{self.supabase.memoryScope ?? self.supabase.profileScope},idle:{!self.voice.isActive && !self.voice.isProcessing && !self.voice.isFinalizing},organize:{try await self.organizer.organizeTyped($0, canStart: { self.voice.canOrganizeTyped })},backup:{await self.supabase.sync()})
    }

    private var offlineTranscribe: (URL) async throws -> String = OfflineRecordingQueue.transcribe

    #if DEBUG && targetEnvironment(simulator)
    private func prepareMicFailureFixture(context: ModelContext) async throws {
        let env = ProcessInfo.processInfo.environment
        guard let id = env["JOURNAL_UI_TEST_ID"], UUID(uuidString: id) != nil,
              let fixture = env["JOURNAL_MIC_FAILURE_FIXTURE"] else { return }
        voice.offline.useConnectedFixture()
        switch fixture {
        case "start":
            voice.webRTCSetup = nil
            voice.startCredential = { nil }
            consent.bind(supabase.aiSharingScope)
            try consent.choose(true, journalServices: true)
        case "transcription":
            guard let scope = supabase.offlineRecordingScope else { return }
            let job = OfflineRecording(owner: scope)
            job.failures = 2
            context.insert(job)
            try context.save()
            offlineTranscribe = { _ in throw URLError(.cannotDecodeContentData) }
            await processOfflineRecordings()
            offlineTranscribe = { _ in "Synthetic microphone retry succeeded." }
        default: break
        }
    }
    #endif

    func processOfflineRecordings(retry: Bool = false) async {
        guard let context, !voice.isActive, !voice.isProcessing else { return }
        let session = supabase.memoryScope
        await voice.offline.process(container: context.container, owner: { self.supabase.offlineRecordingScope },
                                    retry: retry, authorized: {
            !self.voice.isActive && !self.voice.isProcessing &&
                self.supabase.memoryScope == session && self.supabase.offlineRecordingScope == self.supabase.profileScope
        }, transcribe: offlineTranscribe)
    }

    func runOfflineRecovery() async {
        guard !isPreview, !isSynthetic else { return }
        voice.offline.monitorNetwork()
        while !Task.isCancelled {
            if voice.offline.online && supabase.profileScope == nil && supabase.offlineRecordingScope != nil {
                await bootstrap()
            }
            await processOfflineRecordings()
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
        }
    }

    func runForeground() async {
        guard !isPreview else { return }
        await bootstrap()
        guard !Task.isCancelled else { return }
        await importAndRecover()
        guard !Task.isCancelled else { return }
        AppDiagnostics.shared.record(.appActive,context:AppDiagnostics.shared.context())
        if !voice.isActive { profile.prepareTalkHistory(today: DateKeys.dayKey(for: .now), calendar: .current) }
        await execution.perform {
            await self.voice.recoverPending()
            guard !Task.isCancelled else { return }
            await self.voice.reflectCompletedDay()
        }
        while !Task.isCancelled {
            await execution.perform { [self] in
                await supabase.sync()
                guard !Task.isCancelled else { return }
                await voice.hwmt.pump()
                if !voice.isActive && !Task.isCancelled {
                    if voice.hasQueuedAudioRecovery { await voice.recoverPending() }
                    guard !Task.isCancelled else { return }
                    if !voice.isProcessing { profile.refresh() }
                    voice.maintainRecoveryAudio()
                    await supabase.syncTurnCheckpoints()
                    guard !Task.isCancelled else { return }
                    await voice.resumeAcknowledgedOrganization()
                    voice.refreshCaptionSaveStatus()
                    await pumpTypedOrganization()
                }
            }
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
        }
    }

    func runDayEnd() async {
        guard !isSynthetic, !isPreview else { return }
        await bootstrap()
        while !Task.isCancelled {
            guard let next = NightlyBackup.nextDate(after: .now) else { return }
            do { try await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow))) } catch { return }
            await performDayEnd()
        }
    }

    func performDayEnd(background: Bool = false) async {
        guard !Task.isCancelled else { return }
        await execution.perform { [self] in
            await voice.hwmt.pump()
            guard !Task.isCancelled else { return }
            await supabase.sync(scope: background ? .background : .foreground)
        }
    }

    func runBackground(container: ModelContainer, persistence: JournalPersistence) async {
        prepare(context: container.mainContext, persistence: persistence)
        if startupSideEffects { NightlyBackup.schedule() }
        // Authenticate without import, microphone, profile scans or foreground recovery.
        await bootstrap()
        guard !Task.isCancelled else { return }
        await performDayEnd(background: true)
    }

    private func requestLayoutRetry() {
        guard layout.hasPendingWrite, startupSideEffects, !isSynthetic, !isPreview else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.layoutRefreshID)
        request.earliestBeginDate = .now.addingTimeInterval(60)
        // Foreground retry and durable pending state also cover unavailable background refresh.
        try? BGTaskScheduler.shared.submit(request)
    }

    func retryLayoutInBackground() async {
        guard !isSynthetic, !isPreview, !Task.isCancelled else { return }
        layout.bind(supabase.layoutOwner)
        guard layout.hasPendingWrite else { return }
        defer { requestLayoutRetry() }
        try? await layout.synchronize(using: supabase.exchangeLayout)
    }

    func enterBackground() {
        requestLayoutRetry()
        AppDiagnostics.shared.record(.appBackground,context:AppDiagnostics.shared.context())
        UIApplication.shared.isIdleTimerDisabled = false
        if voice.live.state == .connecting { voice.live.cancelConnecting() }
        if let context, let persistence { persistence.save(context) }
        if startupSideEffects { NightlyBackup.schedule() }
    }
}
