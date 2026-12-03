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
        return syntheticOverride ?? (JournalUITestFixture.id != nil)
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
        #if DEBUG && targetEnvironment(simulator)
        let organizer = JournalUITestFixture.organizer() ?? JournalOrganizationService()
        #else
        let organizer = JournalOrganizationService()
        #endif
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
        let supabase = self.supabase, profile = self.profile
        let token = {
            #if DEBUG && targetEnvironment(simulator)
            if AccountUITestFixture.enabled { throw AIRequestGateway.Failure.unavailable }
            #endif
            return try await supabase.aiGatewayToken()
        }
        let info = Bundle.main
        if let origin = AIRequestGateway.configuredURL,
           let publishableKey = info.object(forInfoDictionaryKey: "SUPABASE_PUBLISHABLE_KEY") as? String,
           !publishableKey.isEmpty,
           let gateway = try? AIRequestGateway(url: origin, scope: { supabase.memoryScope }, authorize: token) {
            if let endpoints = LiveWebRTCSetup.hostedEndpoints(
                setup: info.object(forInfoDictionaryKey: "JournalWebRTCSetupURL") as? String,
                organization: info.object(forInfoDictionaryKey: "JournalTalkOrganizationURL") as? String,
                project: origin) {
                voice.webRTCSetup = LiveWebRTCSetup.configured(url: endpoints.setup, publishableKey: publishableKey, pilot: LiveResponsesPilot.environment, authorize: token)
            }
            organizer.sessionOperation = { try await FullTranscriptOrganizer.organizeTalk($0, gateway: gateway, publishableKey: publishableKey) }
        }
        let voice = self.voice
        supabase.localAnalysisHandoverSources = { [weak voice] in
            guard let voice else { throw HWMT.Failure.held }; return try voice.hwmt.handoverSources()
        }
        supabase.beginLocalAnalysisHandover = { [weak voice] in
            guard let voice else { throw HWMT.Failure.held }; try voice.hwmt.beginHandover()
        }
        supabase.endLocalAnalysisHandover = { [weak voice] in voice?.hwmt.endHandover() }
        supabase.unfinishedLocalAnalysis = { [weak voice] in
            guard let voice else { throw HWMT.Failure.held }
            return try voice.hwmt.hasRetainedWork()
        }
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

    private func resumeSavedWork() async {
        guard !imported, context != nil, persistence != nil else { return }
        imported = true
        guard !isSynthetic else { return }
            // The foreground loop may have run before authentication finished. Retry retained
            // checkpoints as soon as configuration is ready instead of waiting for its next tick.
            await supabase.syncTurnCheckpoints()
            await voice.resumeAcknowledgedOrganization()
            voice.refreshCaptionSaveStatus()
            await pumpTypedOrganization()
            guard startupSideEffects else { return }
        if startupSideEffects { NightlyBackup.schedule() }
    }

    func pumpTypedOrganization() async {
        guard let context else { return }
        await typedOrganization.pump(context:context,sharingAllowed:{self.consent.allowed},scope:{self.supabase.profileScope},stamp:{self.supabase.memoryScope ?? self.supabase.profileScope},idle:{!self.voice.isActive && !self.voice.isProcessing && !self.voice.isFinalizing},organize:{try await self.organizer.organizeTyped($0, canStart: { self.voice.canOrganizeTyped })},backup:{await self.supabase.sync()})
    }

    var offlineTranscribe: (URL) async throws -> String = OfflineRecordingQueue.transcribe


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
        await resumeSavedWork()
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
                await supabase.completeRetainedAnalysisHandover()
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
