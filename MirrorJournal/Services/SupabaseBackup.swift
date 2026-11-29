import Foundation
import Observation
import SwiftData
import Supabase

@MainActor @Observable final class SupabaseBackup {
    var email: String? { account.email }
    private(set) var status = "Not signed in"
    private(set) var dayIdentityWarning: String?
    private(set) var deferredReceiptCount = 0
    private(set) var legacyReceiptHoldCount = 0
    private(set) var isBusy = false
    private(set) var receiptVersion = 0
    private var syncRequestedWhileBusy: SyncScope?
    private(set) var preview: [SupabaseRecord] = []
    private(set) var restorePreview: [SupabaseRecord] = []
    private(set) var dayReview: SupabaseSnapshots.DayIdentityReview?
    private var dayReviewScope: String?
    private var restorePreviewScope: String?
    @ObservationIgnored private lazy var reader = CloudJournalReader(account: account)
    @ObservationIgnored private lazy var checkpoints: CloudCheckpointSync = {
        let value = CloudCheckpointSync(account: account, diagnostics: diagnostics)
        value.onStatus = { [weak self] in self?.status = $0 }
        return value
    }()
    @ObservationIgnored private lazy var snapshots = CloudSnapshotStore(account: account, defaults: defaults, checkpoints: checkpoints)
    private let account: SupabaseAccountSession
    private var client: SupabaseClient? { account.client }
    private var userID: UUID? { account.userID }
    private var container: ModelContainer?
    private let diagnostics: AppDiagnostics
    var localAnalysisHandoverSources: (() throws -> [CloudRecordContracts.AnalysisHandoverSource])?
    var beginLocalAnalysisHandover: (() throws -> Void)?
    var endLocalAnalysisHandover: (() -> Void)?
    var unfinishedLocalAnalysis: (() throws -> Bool)?
    var organizationConfirmed: ((UUID, Int) throws -> Void)?
    private let defaults: UserDefaults
    private var approvalKey: String { "supabase.approved." + (userID?.uuidString ?? "none") }
    var profileScope: String? { account.profileScope }
    var journalAccessScope: String? { account.journalAccessScope }
    var localJournalReady: Bool {
        guard let scope = journalAccessScope, let consent = aiSharingConsent else { return false }
        return !consent.needsJournalServiceChoice(for: scope)
    }
    var offlineRecordingScope: String? { account.offlineRecordingScope }
    var diagnosticsScope: String? { account.diagnosticsScope }
    var memoryScope: String? { account.memoryScope }
    var enabled: Bool { account.enabled }
    var configured: Bool { client != nil }
    var layoutOwner: UUID? {
        #if DEBUG && targetEnvironment(simulator)
        if let fixture = ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"] {
            return UUID(uuidString: fixture)
        }
        #endif
        return account.layoutOwner
    }
    var signedIn: Bool { userID != nil }
    private var retiredSessionIDs: Set<String> { checkpoints.retiredSessionIDs }
    private var generation: UUID { account.generation }
    var aiSharingScope: String? { account.aiSharingScope }
    var aiSharingConsent: AISharingConsent? {
        get { account.aiSharingConsent }
        set { account.aiSharingConsent = newValue }
    }
    private var signOutRevision: UUID { account.signOutRevision }
    var turnCapture: ConversationTurnCapture? {
        get { checkpoints.turnCapture }
        set { checkpoints.turnCapture = newValue }
    }
    var profile: PersonalProfileStore? { didSet { snapshots.profile = profile } }
    private(set) var profileBackupWarning: String?
    typealias Receipt = CloudSnapshotStore.Receipt
    typealias RemoteRow = CloudRecordContracts.RemoteRow
    typealias Acknowledgement = CloudRecordContracts.Acknowledgement
    typealias Upload = CloudRecordContracts.Upload
    typealias TurnUpload = CloudRecordContracts.TurnUpload

    init(defaults: UserDefaults = .standard, diagnostics: AppDiagnostics = .shared) {
        self.diagnostics=diagnostics
        self.defaults=defaults
        let env=ProcessInfo.processInfo.environment
        let url=env["SUPABASE_URL"] ?? Bundle.main.object(forInfoDictionaryKey:"SUPABASE_URL") as? String ?? ""
        let key=env["SUPABASE_PUBLISHABLE_KEY"] ?? Bundle.main.object(forInfoDictionaryKey:"SUPABASE_PUBLISHABLE_KEY") as? String ?? ""
        let configuredClient: SupabaseClient?
        if let endpoint=URL(string:url), endpoint.scheme == "https", endpoint.host?.hasSuffix(".supabase.co") == true, key.hasPrefix("sb_publishable_") {
            configuredClient=SupabaseClient(supabaseURL:endpoint,supabaseKey:key,options:.init(auth:.init(storage:KeychainLocalStorage(service:"com.aneet.mirrorjournal.supabase"),emitLocalSessionAsInitialSession:true)))
        } else { configuredClient = nil; status="Supabase is not configured" }
        account = SupabaseAccountSession(client: configuredClient, defaults: defaults, diagnostics: diagnostics)
        connectAccount()
    }
    // Explicit dependency injection leaves the production URL/key and Keychain configuration unchanged.
    init(defaults: UserDefaults, client: SupabaseClient, diagnostics: AppDiagnostics = .shared) {
        self.diagnostics=diagnostics
        self.defaults = defaults
        account = SupabaseAccountSession(client: client, defaults: defaults, diagnostics: diagnostics)
        connectAccount()
    }
    private func connectAccount() {
        account.onInvalidated = { [weak self] in self?.invalidateOwnerView() }
        account.onAccepted = { [weak self] in await self?.refreshHWMTBackend() }
        account.onStatus = { [weak self] in self?.status = $0 }
    }
    func configure(_ container: ModelContainer) async {
        self.container = container
        await account.configure()
    }
    private func invalidateOwnerView() {
        hwmtSchedule=nil
        checkpoints.invalidate(); snapshots.invalidate()
        preview=[]; restorePreview=[]; restorePreviewScope=nil
        diagnostics.bindOwner(diagnosticsScope)
        dayIdentityWarning=nil; deferredReceiptCount=0; legacyReceiptHoldCount=0; dayReview=nil; dayReviewScope=nil
    }
    private func requireOwner(_ owner: UUID, token: UUID) async throws { try await account.requireOwner(owner, token: token) }
    func aiGatewayToken() async throws -> String { try await account.aiGatewayToken() }
    func sendCode(_ address: String) async { await perform { try await self.account.sendCode(address) } }
    func verifyCode(_ code: String, email: String) async { await perform { try await self.account.verifyCode(code, email: email) } }
    func handle(_ url: URL) async {
        guard url.scheme == "journalvoice", url.host == "auth" else { return }
        await perform { try await self.account.handle(url) }
    }
    func signOut() async { await account.signOut() }
    typealias SyncScope = CloudRecordContracts.SyncScope

    private func captureAvailable(_ context: ModelContext, scope: SyncScope = .foreground) throws -> [SupabaseRecord] {
        snapshots.hwmtSchedule = hwmtSchedule
        defer {
            dayIdentityWarning = snapshots.dayIdentityWarning
            deferredReceiptCount = snapshots.deferredReceiptCount
            legacyReceiptHoldCount = snapshots.legacyReceiptHoldCount
            profileBackupWarning = snapshots.profileBackupWarning
        }
        return try snapshots.captureAvailable(context, scope: scope)
    }
    private var settledStatus: String {
        if profileBackupWarning != nil { return "Journal backed up · profile decisions need attention" }
        if dayIdentityWarning != nil { return "Available records backed up · journal-day review needed" }
        if deferredReceiptCount > 0 { return "Journal backed up · organization receipt waiting for conversation backup" }
        if legacyReceiptHoldCount > 0 { return "Journal backed up · older conversation receipts need review" }
        if let turnCapture, !turnCapture.enabled { return "Journal backed up · new conversation capture is off" }
        if let turnCapture, turnCapture.hasPending || turnCapture.localError != nil || turnCapture.syncError != nil {
            return "Journal backed up · conversation checkpoints need attention"
        }
        return "Backed up to Supabase"
    }
    private var journalPreviewScope: String?
    var journalPreviewReady: Bool { memoryScope != nil && journalPreviewScope == memoryScope }
    func preparePreview() {
        journalPreviewScope = nil
        guard !isBusy, let container, signedIn else { return }
        do {
            try container.mainContext.save(); preview = try captureAvailable(container.mainContext)
            // First approval must also be possible before organization creates the first daily entry.
            preview += try (turnCapture?.snapshots ?? []).filter { !retiredSessionIDs.contains($0.conversationID.lowercased()) }.map { session in
                try SupabaseRecord.make("session_conversations", session.conversationID.lowercased(), day: session.dayKey,
                    conversation: session.conversationID, value: StoredConversation(session))
            }
            journalPreviewScope = memoryScope
            status = "Review before first upload"
        }
        catch { status=error.localizedDescription }
    }
    var journalScheduleBusy: Bool { hwmtScheduleBusy || hwmtScheduleSaveBusy }
    private(set) var journalSetupBusy = false
    private(set) var journalSetupStatus: String?
    private var withdrawalKey: String { "journalServices.withdrawal." + (userID?.uuidString ?? "none") }
    var journalWithdrawalPending: Bool { defaults.bool(forKey: withdrawalKey) }
    var canResumeJournalBackup: Bool { account.hasCombinedConsent }

    func resumeJournalBackup() async {
        guard account.hasCombinedConsent, !journalSetupBusy, let owner = userID,
              let consent = aiSharingConsent else { return }
        let token = generation
        do {
            let permission = try consent.requirePermission()
            try await requireOwner(owner, token: token)
            try consent.validate(permission)
            guard account.hasCombinedConsent else { return }
            defaults.set(true, forKey: approvalKey)
            await sync()
            await syncTurnCheckpoints()
        } catch { status = "Cloud saving could not resume · reconnect and retry" }
    }

    /// The combined disclosure is accepted once. Existing independent approvals never widen implicitly.
    func enableJournalServices(minute: Int, threshold: Int) async -> Bool {
        guard !journalSetupBusy, !isBusy, !journalWithdrawalPending, let owner = userID, let consent = aiSharingConsent else { return false }
        guard enabled || journalPreviewReady else {
            journalSetupStatus = "Existing records could not be previewed · reopen setup to retry"
            return false
        }
        journalSetupBusy = true
        defer {
            journalSetupBusy = false
            if userID == owner, journalWithdrawalPending {
                Task {
                    guard self.userID == owner else { return }
                    _ = await self.stopJournalAI()
                }
            }
        }
        let token = generation, initialConsentGeneration = consent.generation
        do {
            try await requireOwner(owner, token: token)
            guard consent.generation == initialConsentGeneration, !journalWithdrawalPending else {
                journalSetupStatus = "Setup stopped · your local-only choice is kept"
                return false
            }
            // Persist the accepted disclosure separately from active phone permission.
            if !consent.journalServicesAccepted { try consent.choose(false, journalServices: true) }
            let choiceGeneration = consent.generation
            guard await saveHWMTSchedule(enabled: true, minute: minute, threshold: threshold,
                                         consentVersion: AISharingConsent.version) else {
                journalSetupStatus = "Approval saved · schedule setup needs retry"
                return false
            }
            try await requireOwner(owner, token: token)
            guard consent.journalServicesAccepted, consent.generation == choiceGeneration else {
                journalSetupStatus = "Setup stopped · server withdrawal pending"
                return false
            }
            try consent.choose(true, journalServices: true)
            defaults.set(owner.uuidString, forKey: "supabase.localOwner")
            defaults.set(true, forKey: approvalKey)
            defaults.removeObject(forKey: withdrawalKey)
            preview = []
            journalSetupStatus = hwmtSchedule?.local_recovery_pending == true ? "AI and cloud saving enabled · earlier analysis is finishing before the schedule starts" : "Voice, scheduled analysis and cloud saving enabled"
            await sync()
            await syncTurnCheckpoints()
            return true
        } catch {
            journalSetupStatus = "Setup incomplete · server may be enabled; retry setup or stop AI"
            return false
        }
    }

    /// Remember local-only immediately, including offline return, without changing data ownership.
    @discardableResult func keepJournalLocal() async -> Bool {
        guard let scope = journalAccessScope, let consent = aiSharingConsent,
              let owner = UUID(uuidString: String(scope.dropFirst(8))) else { return false }
        do { try consent.chooseLocalOnly(for: scope) }
        catch { journalSetupStatus = "Your choice could not be saved. Retry; sharing stays off."; return false }
        defaults.set(false, forKey: "supabase.approved." + owner.uuidString)
        defaults.set(true, forKey: "journalServices.withdrawal." + owner.uuidString)
        journalSetupStatus = "Local-only journaling · saved work stays on this phone"
        if signedIn { _ = await stopJournalAI() }
        return true
    }

    /// Local withdrawal takes effect before network work; the server acknowledgment stays explicit.
    func stopJournalAI() async -> Bool {
        guard let owner = userID, let consent = aiSharingConsent else { return false }
        defaults.set(true, forKey: withdrawalKey)
        defaults.set(false, forKey: approvalKey)
        do { try consent.choose(false) }
        catch {
            journalSetupStatus = "Stopping AI needs retry · server stop is unconfirmed"
            return false
        }
        guard !journalSetupBusy else {
            journalSetupStatus = "AI and cloud saving stopped on this phone · server stop pending"
            return false
        }
        journalSetupBusy = true
        defer { journalSetupBusy = false }
        let token = generation
        guard await saveHWMTSchedule(enabled: false, minute: 0, threshold: 1200),
              userID == owner, generation == token else {
            journalSetupStatus = "AI and cloud saving stopped on this phone · server stop pending, reconnect and retry"
            return false
        }
        defaults.removeObject(forKey: withdrawalKey)
        journalSetupStatus = "AI and cloud saving stopped · saved journals kept"
        return true
    }

    func pause() {
        diagnostics.record(.backupPaused,context:diagnostics.context())
        defaults.set(false,forKey:approvalKey)
        status="Supabase backup paused · local journal kept"
    }
    static func digest(_ record: SupabaseRecord) throws -> String { try CloudSnapshotStore.digest(record) }
    func journalIsAcknowledged(_ entry: DailyEntry) -> Bool {
        _ = receiptVersion // Observe persisted receipt changes in SwiftUI.
        guard signedIn else { return false }
        do {
            let record = try SupabaseRecord.make("journal_entries", entry.dayKey, day: entry.dayKey, value: JournalBackup(entry))
            return try receipts()[record.identity]?.digest == Self.digest(record)
        } catch { return false }
    }
    private func receipts() throws -> [String: Receipt] { try snapshots.receipts() }
    typealias HWMTBackendSchedule = CloudRecordContracts.HWMTBackendSchedule
    private(set) var hwmtSchedule: HWMTBackendSchedule?
    private(set) var hwmtScheduleStatus = "Checking server schedule…"
    var hwmtCurrentTimeZone: () -> String = { TimeZone.autoupdatingCurrent.identifier }
    private var hwmtScheduleBusy = false
    private var hwmtScheduleSaveBusy = false
    private var hwmtScheduleRevision = UUID()
    private var hwmtScheduleReadWaiters: [CheckedContinuation<Void, Never>] = []

    /// Setup must join an admission refresh before reading its initial selected time.
    func refreshJournalSetup() async {
        await refreshHWMTBackend()
        await waitForHWMTScheduleRead()
    }
    private func waitForHWMTScheduleRead() async {
        guard hwmtScheduleBusy else { return }
        await withCheckedContinuation { hwmtScheduleReadWaiters.append($0) }
    }
    func refreshHWMTBackend(allowDuringSave: Bool = false) async {
        guard let client, let owner = userID, let container,
              !hwmtScheduleBusy, !hwmtScheduleSaveBusy || allowDuringSave else { return }
        hwmtScheduleBusy = true
        defer {
            hwmtScheduleBusy = false
            let waiters = hwmtScheduleReadWaiters; hwmtScheduleReadWaiters.removeAll()
            waiters.forEach { $0.resume() }
        }
        let revision = hwmtScheduleRevision
        let token = generation, scope = "account:" + owner.uuidString
        do {
            try await requireOwner(owner, token: token)
            guard revision == hwmtScheduleRevision else { return }
            let rows: [HWMTBackendSchedule] = try await client.from("hwmt_backend_settings").select().eq("user_id", value: owner.uuidString).limit(1).execute().value
            try await requireOwner(owner, token: token)
            guard revision == hwmtScheduleRevision else { return }
            var reported = rows.first
            if let schedule = reported {
                reported = try await followHWMTTimeZone(schedule, owner: owner, token: token, revision: revision)
            }
            try await requireOwner(owner, token: token)
            guard revision == hwmtScheduleRevision else { return }
            hwmtSchedule = reported
            defaults.set(true, forKey: "hwmt.backendKnown." + scope)
            defaults.set(rows.first?.managed ?? false, forKey: "hwmt.backendManaged." + scope)
            guard let schedule = reported, schedule.managed else {
                hwmtScheduleStatus = reported?.local_recovery_pending == true ? "Finishing retained analysis before scheduled analysis starts" : "Server schedule not enabled"
                return
            }
            var result: [RemoteRow] = []; var offset = 0
            while true {
                let page: [RemoteRow] = try await client.from("daily_findings").select().eq("user_id", value: owner.uuidString)
                    .gte("day_key", value: schedule.first_day).order("day_key").range(from: offset, to: offset + 499).execute().value
                try await requireOwner(owner, token: token)
                guard revision == hwmtScheduleRevision else { return }
                result += page; if page.count < 500 { break }; offset += 500
            }
            let c = ModelContext(container); c.autosaveEnabled = false
            let all = try c.fetch(FetchDescriptor<AIFinding>())
            var updates: [(SupabaseRecord, Int)] = []
            for row in result {
                let record = SupabaseRecord(table: "daily_findings", record_key: row.record_key, day_key: row.day_key,
                    payload: row.payload, expected_revision: row.revision)
                let d = try record.decode(FindingBackup.self)
                guard let state = d.hwmt, state.owner.lowercased() == scope.lowercased(), row.record_key == row.day_key else { throw SupabaseBackupError.invalidRecord }
                try HWMT.validateBackup(state, day: row.record_key, payload: .init(health: d.health, wealth: d.wealth, mood: d.mood, time: d.time, connection: d.connection))
                let f = all.first { $0.dayKey == row.record_key } ?? AIFinding(dayKey: row.record_key, date: d.date, payload: HWMT.empty)
                if !all.contains(where: { $0.dayKey == row.record_key }) { c.insert(f) }
                f.health = d.health; f.wealth = d.wealth; f.mood = d.mood; f.time = d.time; f.connection = d.connection
                f.date = d.date; f.createdAt = d.createdAt; f.sourceUpdatedAt = d.sourceUpdatedAt
                let local = try f.hwmtState.map { try JSONDecoder().decode(HWMT.State.self, from: $0) }
                f.hwmtState = try JSONEncoder().encode(HWMT.retainingLocalRecovery(state, local: local, day: row.record_key))
                updates.append((record, row.revision))
            }
            guard revision == hwmtScheduleRevision else { return }
            guard generation == token, userID == owner else { throw SupabaseBackupError.differentOwner }
            try c.save()
            var acknowledged = try receipts()
            for (record, revision) in updates { acknowledged[record.identity] = Receipt(digest: try Self.digest(record), revision: revision) }
            try snapshots.saveReceipts(acknowledged)
            hwmtScheduleStatus = schedule.enabled ? (schedule.hasAIConsent ? "Automatic server analysis enabled" : "Server AI sharing permission needed · review and save schedule") : "Server analysis paused"
            struct JobStatus: Decodable { var state: String; var error_code: String? }
            let jobs: [JobStatus] = try await client.from("hwmt_backend_jobs").select("state,error_code").eq("user_id", value: owner.uuidString)
                .order("created_at", ascending: false).limit(20).execute().value
            try await requireOwner(owner, token: token)
            guard revision == hwmtScheduleRevision else { return }
            if jobs.contains(where: { $0.state == "held" || $0.error_code == "source_changed" }) {
                hwmtScheduleStatus = "Some saved conversations need analysis review · earlier findings are kept"
            } else if jobs.contains(where: { $0.state == "failed" }) {
                hwmtScheduleStatus = "Server analysis needs a retry · saved conversations are kept"
            }

        } catch {
            guard revision == hwmtScheduleRevision, generation == token, userID == owner else { return }
            // A pre-deployment client can retain its existing local route; a managed owner never silently reverts.
            if let error = error as? PostgrestError, error.code == "PGRST205", !defaults.bool(forKey: "hwmt.backendManaged." + scope) {
                defaults.set(true, forKey: "hwmt.backendKnown." + scope)
                hwmtScheduleStatus = "Server runner is not deployed yet"
            } else { hwmtScheduleStatus = "Server schedule/results unavailable · retry when connected" }
        }
    }
    /// Report device travel without rewriting clock, consent, activation day or pause state.
    private func followHWMTTimeZone(_ schedule: HWMTBackendSchedule, owner: UUID,
                                   token: UUID, revision: UUID) async throws -> HWMTBackendSchedule {
        let zone = hwmtCurrentTimeZone()
        guard schedule.managed, schedule.time_zone != zone, TimeZone(identifier: zone) != nil,
              let previousStamp = schedule.updated_at, let client,
              let consent = aiSharingConsent, consent.journalServicesAccepted else { return schedule }
        let consentGeneration = consent.generation
        try await requireOwner(owner, token: token)
        guard revision == hwmtScheduleRevision, consent.generation == consentGeneration,
              consent.owner == "account:" + owner.uuidString, consent.journalServicesAccepted,
              hwmtCurrentTimeZone() == zone else { return schedule }
        struct ZoneChange: Encodable { let time_zone: String; let updated_at: String }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let rows: [HWMTBackendSchedule] = try await client.from("hwmt_backend_settings")
            .update(ZoneChange(time_zone: zone, updated_at: formatter.string(from: .now)))
            .eq("user_id", value: owner.uuidString).eq("time_zone", value: schedule.time_zone)
            .eq("updated_at", value: previousStamp).select().execute().value
        try await requireOwner(owner, token: token)
        guard revision == hwmtScheduleRevision, consent.generation == consentGeneration,
              consent.owner == "account:" + owner.uuidString, consent.journalServicesAccepted else { return schedule }
        // Another device or a manual edit won: reload on the existing retry cycle, never overwrite it.
        guard let saved = rows.first else { return schedule }
        guard saved.time_zone == zone, saved.minute_of_day == schedule.minute_of_day,
              saved.enabled == schedule.enabled, saved.managed == schedule.managed,
              saved.word_threshold == schedule.word_threshold, saved.first_day == schedule.first_day,
              saved.ai_consent_version == schedule.ai_consent_version,
              saved.ai_consent_at == schedule.ai_consent_at, saved.ai_consent_id == schedule.ai_consent_id else {
            throw SupabaseBackupError.invalidRecord
        }
        return saved
    }

    func saveHWMTSchedule(enabled: Bool, minute: Int, threshold: Int, consentVersion: Int? = nil) async -> Bool {
        guard !enabled || (consentVersion == AISharingConsent.version && aiSharingConsent?.journalServicesAccepted == true) else { hwmtScheduleStatus = "Review OpenAI sharing before enabling server analysis"; return false }
        guard let client, let owner = userID else { hwmtScheduleStatus = "Sign in to Supabase before saving a server schedule"; return false }
        guard !hwmtScheduleSaveBusy, !enabled || (!isBusy && !hwmtScheduleBusy) else { hwmtScheduleStatus = "Wait for the current schedule change, then retry"; return false }
        hwmtScheduleSaveBusy = true
        hwmtScheduleRevision = UUID() // Reads begun before this mutation cannot restore old consent.
        let consent = aiSharingConsent
        let consentGeneration = consent?.generation
        defer {
            hwmtScheduleSaveBusy = false
            if enabled, userID == owner, journalWithdrawalPending, !journalSetupBusy {
                Task {
                    guard self.userID == owner else { return }
                    _ = await self.stopJournalAI()
                }
            }
        }
        let token = generation
        do {
            // Preserve all dates and short enrolled cohorts before transferring the writer.
            if enabled && hwmtSchedule?.managed != true {
                guard let container else { throw SupabaseBackupError.configuration }
                var retained = try unfinishedLocalAnalysis?() == true
                for finding in try container.mainContext.fetch(FetchDescriptor<AIFinding>()) {
                    guard let data = finding.hwmtState else { continue }
                    let state = try JSONDecoder().decode(HWMT.State.self, from: data)
                    retained = retained || state.pending != nil || state.continuationTarget != nil || state.replacementTarget != nil || state.reviewRequired || state.heldJobs.contains(where: { $0.epoch >= state.displayEpoch }) || (unfinishedLocalAnalysis == nil && !state.enrolledSessions.isEmpty)
                }
                if retained {
                    struct Recovery: Encodable { let p_minute: Int; let p_zone: String; let p_threshold: Int; let p_consent_version: Int }
                    try await requireOwner(owner, token: token)
                    guard let consent, consent.generation == consentGeneration, consent.journalServicesAccepted else { return false }
                    let saved: HWMTBackendSchedule = try await client.rpc("prepare_journal_recovery", params: Recovery(p_minute: minute, p_zone: hwmtCurrentTimeZone(), p_threshold: threshold, p_consent_version: AISharingConsent.version)).execute().value
                    try await requireOwner(owner, token: token)
                    guard consent.generation == consentGeneration, consent.owner == "account:" + owner.uuidString, consent.journalServicesAccepted,
                          saved.local_recovery_pending == true, !saved.enabled, !saved.managed, saved.hasAIConsent else { return false }
                    hwmtSchedule = saved
                    defaults.set(true, forKey: "hwmt.backendKnown.account:" + owner.uuidString)
                    defaults.set(false, forKey: "hwmt.backendManaged.account:" + owner.uuidString)
                    hwmtScheduleStatus = "Finishing retained analysis before scheduled analysis starts"
                    return true
                }
            }
            struct Params: Encodable { var p_enabled: Bool; var p_minute: Int; var p_zone: String; var p_threshold: Int; var p_consent_version: Int? }
            try await requireOwner(owner, token: token)
            if enabled {
                guard let consent, consent.generation == consentGeneration,
                      consent.owner == "account:" + owner.uuidString, consent.journalServicesAccepted else { return false }
            }
            let saved: HWMTBackendSchedule = try await client.rpc("set_hwmt_schedule_consent", params: Params(p_enabled: enabled, p_minute: minute,
                p_zone: hwmtCurrentTimeZone(), p_threshold: threshold, p_consent_version: consentVersion)).execute().value
            try await requireOwner(owner, token: token)
            if enabled {
                guard let consent, consent.generation == consentGeneration,
                      consent.owner == "account:" + owner.uuidString, consent.journalServicesAccepted else { return false }
            }
            guard saved.enabled == enabled, (saved.managed || (!enabled && saved.local_recovery_pending == false)),
                  enabled ? saved.hasAIConsent
                          : (saved.ai_consent_version == nil && saved.ai_consent_at == nil && saved.ai_consent_id == nil) else { throw SupabaseBackupError.invalidRecord }
            hwmtSchedule = saved; hwmtScheduleStatus = enabled ? "Automatic server analysis enabled" : "Server analysis paused"
            defaults.set(saved.managed, forKey: "hwmt.backendManaged.account:" + owner.uuidString)
            // The server withdrawal and cached deny are already committed; only refresh waits.
            await waitForHWMTScheduleRead()
            try await requireOwner(owner, token: token)
            await refreshHWMTBackend(allowDuringSave: true)
            return true
        } catch { hwmtScheduleStatus = "Schedule not saved · reconnect and retry"; return false }
    }
    /// Resume the paused migration only after exact receipts cover every eligible local snapshot.
    func completeRetainedAnalysisHandover() async {
        guard let schedule = hwmtSchedule, schedule.local_recovery_pending == true,
              let consent = aiSharingConsent, consent.allowed, let owner = userID,
              let client, let container, let consentID = schedule.ai_consent_id,
              let unfinishedLocalAnalysis, let beginLocalAnalysisHandover, let endLocalAnalysisHandover, let localAnalysisHandoverSources,
              !journalWithdrawalPending,
              !hwmtScheduleSaveBusy, !journalSetupBusy else { return }
        let token = generation
        do {
            guard try !unfinishedLocalAnalysis() else { return }
            let permission = try consent.requirePermission()
            await sync()
            try consent.validate(permission)
            try await requireOwner(owner, token: token)
            guard !hwmtScheduleSaveBusy, !journalWithdrawalPending,
                  hwmtSchedule?.ai_consent_id == consentID,
                  hwmtSchedule?.local_recovery_pending == true else { return }
            let current = try captureAvailable(container.mainContext), acknowledged = try receipts()
            guard dayIdentityWarning == nil, deferredReceiptCount == 0, legacyReceiptHoldCount == 0,
                  try current.allSatisfy({ try acknowledged[$0.identity]?.digest == Self.digest($0) }) else { return }
            try beginLocalAnalysisHandover()
            hwmtScheduleSaveBusy = true
            defer {
                hwmtScheduleSaveBusy = false
                endLocalAnalysisHandover()
                if userID == owner, journalWithdrawalPending { Task { if self.userID == owner { _ = await self.stopJournalAI() } } }
            }
            struct Completion: Encodable { let p_consent_id: String; let p_sources: [CloudRecordContracts.AnalysisHandoverSource] }
            try consent.validate(permission)
            guard try !unfinishedLocalAnalysis() else { return }
            // A lost acknowledgment must stop local admission until a fresh server read settles ownership.
            defaults.set(false, forKey: "hwmt.backendKnown.account:" + owner.uuidString)
            let saved: HWMTBackendSchedule = try await client.rpc("complete_journal_recovery", params: Completion(p_consent_id: consentID, p_sources: try localAnalysisHandoverSources())).execute().value
            try await requireOwner(owner, token: token)
            try consent.validate(permission)
            guard saved.enabled, saved.managed, saved.local_recovery_pending == false, saved.ai_consent_id == consentID else { return }
            hwmtSchedule = saved
            defaults.set(true, forKey: "hwmt.backendManaged.account:" + owner.uuidString)
            defaults.set(true, forKey: "hwmt.backendKnown.account:" + owner.uuidString)
            hwmtScheduleStatus = "Automatic server analysis enabled"
        } catch { hwmtScheduleStatus = "Recovery handover waits for a connection · saved work is kept" }
    }

    func sync(scope: SyncScope = .foreground) async {
        await refreshHWMTBackend()
        guard enabled, let client, let container, let userID else { return }
        if isBusy {
            if syncRequestedWhileBusy == nil || scope == .foreground { syncRequestedWhileBusy = scope }
            return
        }
        defer {
            if let requested = syncRequestedWhileBusy {
                syncRequestedWhileBusy = nil
                Task { await self.sync(scope: requested) }
            }
        }
        let token=generation,trace=diagnostics.context()
        diagnostics.record(.journalBackupStarted,context:trace)
        await perform(trace:trace) {
            try await self.requireOwner(userID,token:token)
            guard self.enabled else { self.status="Supabase backup paused · local journal kept"; return }
            try container.mainContext.save()
            try await self.refreshRetiredSessions(owner: userID, token: token)
            var snapshot=try self.captureAvailable(container.mainContext, scope: scope)
            var receipts=try self.receipts()
            var pending=try snapshot.filter { try receipts[$0.identity]?.digest != Self.digest($0) }
            guard !pending.isEmpty else {if scope == .foreground { try self.confirmOrganizedBackups(snapshot, receipts: receipts) };self.diagnostics.record(.journalBackupCompleted,context:trace,count:0);self.status=self.settledStatus;return}
            // On first upload/restore inspect cloud records before assigning baseline revisions.
            if receipts.isEmpty {
                let remote=try await self.fetchRemote()
                let lookup=Dictionary(uniqueKeysWithValues:remote.map {($0.identity,$0)})
                for r in snapshot {
                    if let prior=lookup[r.identity] {
                        if prior.payload != r.payload, r.table == "profile_decisions" { continue }
                        guard prior.comparablePayload == r.comparablePayload else { throw SupabaseBackupError.conflict }
                        receipts[r.identity]=Receipt(digest:try Self.digest(r),revision:prior.expected_revision)
                    }
                }
                // Bootstrap only exact matching receipt copies; never adopt an unrelated cloud payload.
                let local = try SupabaseSnapshots.captureWithDayHolds(container.mainContext,selection:.contributionReceipts).records
                for original in local where original.table == "journal_contributions" {
                    for table in ["session_contributions"] {
                        var candidate = original; candidate.table = table
                        if let prior = lookup[candidate.identity], prior.payload == candidate.payload,
                           prior.day_key == candidate.day_key, prior.conversation_key == candidate.conversation_key {
                            receipts[candidate.identity] = Receipt(digest: try Self.digest(candidate), revision: prior.expected_revision)
                        }
                    }
                }
                try self.snapshots.saveReceipts(receipts)
                self.receiptVersion += 1
                snapshot = try self.captureAvailable(container.mainContext, scope: scope)
                pending=try snapshot.filter { try receipts[$0.identity]?.digest != Self.digest($0) }
            }
            // A conflicting HWMT day must not roll back an unrelated journal/receipt batch.
            let hwmt = pending.filter { $0.table == "daily_findings" && $0.payload["hwmt"] != nil }
            let decisions = pending.filter { $0.table == "profile_decisions" }
            let ordinary = pending.filter { row in row.table != "profile_decisions" && !hwmt.contains(where: { $0.identity == row.identity }) }
            let groups = stride(from:0,to:ordinary.count,by:50).map { Array(ordinary[$0..<min($0+50,ordinary.count)]) } + hwmt.map { [$0] } + decisions.map { [$0] }
            var completed = 0
            for group in groups {
                try Task.checkCancellation()
                guard self.generation == token, self.userID == userID else { throw CancellationError() }
                let batch=group.map { r -> SupabaseRecord in
                    var r=r; r.expected_revision=receipts[r.identity]?.revision ?? 0; return r
                }
                self.status="Backing up \(completed+batch.count) / \(pending.count)…"
                completed += batch.count
                try await self.requireOwner(userID,token:token)
                guard self.enabled else { self.status="Supabase backup paused · local journal kept"; return }
                let ack:[Acknowledgement]=try await client.rpc("sync_journal_records",params:Upload(records:batch)).execute().value
                try await self.requireOwner(userID,token:token)
                guard ack.count == batch.count, Set(ack.map {$0.table+":"+$0.record_key}) == Set(batch.map(\.identity)) else { throw SupabaseBackupError.invalidRecord }
                for r in batch {
                    guard let receipt=ack.first(where:{$0.table==r.table && $0.record_key==r.record_key}),receipt.revision>0 else { throw SupabaseBackupError.invalidRecord }
                    receipts[r.identity]=Receipt(digest:try Self.digest(r),revision:receipt.revision)
                }
                try self.snapshots.saveReceipts(receipts)
                self.receiptVersion += 1
                for record in batch where record.table == "session_contributions" {
                    if let id=UUID(uuidString:record.record_key) {self.diagnostics.record(.contributionAccepted,context:trace?.linked(to:id),revision:receipts[record.identity]?.revision)}
                }
            }
            self.diagnostics.record(.journalBackupCompleted,context:trace,count:completed)
            let current=try self.captureAvailable(container.mainContext, scope: scope)
            if scope == .foreground { try self.confirmOrganizedBackups(current, receipts: receipts) }
            let waiting=try current.contains { try receipts[$0.identity]?.digest != Self.digest($0) }
            self.status = !self.enabled ? "Supabase backup paused · local journal kept" : waiting ? "New changes waiting to back up" : self.settledStatus
        }
    }
    static func confirmedOrganizations(_ snapshot: [SupabaseRecord], receipts: [String: Receipt]) throws -> [(UUID, Int)] {
        var result: [(UUID, Int)] = []
        for record in snapshot where record.table == "session_contributions" {
            let source = try record.decode(ContributionBackup.self)
            guard let revision = source.sourceRevision, revision > 0,
                  let journal = snapshot.first(where: { $0.table == "journal_entries" && $0.day_key == record.day_key }),
                  receipts[record.identity]?.digest == (try digest(record)),
                  receipts[journal.identity]?.digest == (try digest(journal)) else { continue }
            result.append((source.conversationID, revision))
        }
        return result
    }
    private func confirmOrganizedBackups(_ snapshot: [SupabaseRecord], receipts: [String: Receipt]) throws {
        for (id, revision) in try Self.confirmedOrganizations(snapshot, receipts: receipts) {
            try organizationConfirmed?(id, revision)
        }
    }

    private func refreshRetiredSessions(owner: UUID, token: UUID) async throws {
        try await checkpoints.refreshRetiredSessions(owner: owner, token: token)
    }
    func syncTurnCheckpoints(drainClosed: Bool = true, inspectOnly: Bool = false) async {
        await checkpoints.syncTurnCheckpoints(drainClosed: drainClosed, inspectOnly: inspectOnly)
    }
    /// Saving a reviewed server copy is local-only; a fresh authenticated read is required before acceptance.
    func acceptCloudConversationRecovery(_ recoveryID: String) async -> UUID? {
        guard !isBusy, let capture = turnCapture, !capture.syncing, let owner = userID,
              let row = capture.recoveryRows.first(where: { $0.id == recoveryID && $0.canAccept }) else { return nil }
        let token = generation
        var accepted: UUID?
        await perform {
            let targets = [ConversationTurnCapture.ServerCheckTarget(sessionID: row.sessionID, dayKey: row.dayKey)]
            let sessions = try await self.checkpoints.readClosedCheckpoints(targets, owner: owner, token: token, forceFresh: true)
            guard self.userID == owner, self.generation == token,
                  let verified = sessions.first(where: { $0.conversationID.lowercased() == row.sessionID.lowercased() }) else {
                throw SupabaseBackupError.conflict
            }
            accepted = try capture.acceptServerRecovery(id: recoveryID, owner: owner.uuidString, verifiedSession: verified)
            self.defaults.set(owner.uuidString, forKey: "supabase.localOwner")
            self.status = "Reviewed cloud copy saved on phone · original version kept"
        }
        return accepted
    }

    func searchTopicDays(_ query: TopicMemoryQuery) async throws -> [String] {
        try await reader.searchTopicDays(query)
    }
    func readJournalMonth(_ month: String) async throws -> [DayMemory] {
        try await reader.readJournalMonth(month)
    }
    func readDayMemory(_ day: String, journalOnly: Bool = false) async throws -> DayMemory {
        try await reader.readDayMemory(day, journalOnly: journalOnly)
    }
    func readJournal(_ request: JournalReadRequest) async throws -> JournalReadResult {
        try await reader.readJournal(request)
    }
    private func fetchDayIdentityEvidence(_ ids: Set<UUID>, owner: UUID, token: UUID) async throws -> [SupabaseRecord] {
        try await reader.fetchDayIdentityEvidence(ids, owner: owner, token: token)
    }
    func prepareDayReview() async {
        guard !isBusy, let container, let owner = userID else { return }
        let token = generation
        await perform {
            let held = try SupabaseSnapshots.previewDayIdentities([], container: container).heldConversationIDs
            let records = try await self.fetchDayIdentityEvidence(held, owner: owner, token: token)
            guard self.userID == owner, self.generation == token else { throw SupabaseBackupError.differentOwner }
            self.dayReview = try SupabaseSnapshots.previewDayIdentities(records, container: container)
            self.dayReviewScope = self.memoryScope
            self.status = "Review original journal days · no journal text will be replaced"
        }
    }
    func applyDayReview() async {
        guard !isBusy, let container, let owner = userID, let reviewed = dayReview, !reviewed.candidates.isEmpty,
              dayReviewScope == memoryScope else { return }
        let token = generation
        await perform {
            // Re-fetch and revalidate after review, including source digests and the signed-in scope.
            let records = try await self.fetchDayIdentityEvidence(reviewed.heldConversationIDs, owner: owner, token: token)
            guard self.userID == owner, self.generation == token else { throw SupabaseBackupError.differentOwner }
            let result = try SupabaseSnapshots.reconcileDayIdentities(records, container: container, expectedCandidates: reviewed.candidates)
            self.dayReview = nil; self.dayReviewScope = nil; self.preview = []
            self.dayIdentityWarning = result.unresolvedConversationIDs.isEmpty ? nil
                : "\(result.unresolvedConversationIDs.count) conversation(s) still need original journal-day review. Original data stays on this phone."
            self.status = "Original journal-day review saved on phone · journal text kept"
        }
    }
    func cancelDayReview() { dayReview = nil; dayReviewScope = nil }

    private func fetchRemote() async throws -> [SupabaseRecord] { try await snapshots.fetchRemote() }
    func prepareRestore() async {
        await perform {
            let scope=self.memoryScope
            self.restorePreview=[]; self.restorePreviewScope=nil
            let records=try await self.fetchRemote()
            guard self.memoryScope == scope else { throw SupabaseBackupError.differentOwner }
            self.restorePreview=records; self.restorePreviewScope=scope
            if let container = self.container {
                let held = try SupabaseSnapshots.previewDayIdentities([], container: container).heldConversationIDs
                self.dayIdentityWarning = held.isEmpty ? nil
                    : "\(held.count) conversation(s) need original journal-day review. Original data stays on this phone."
            }
            self.status = "Review cloud records before restoring"
        }
    }
    func restore() async {
        guard !restorePreview.isEmpty, let container, let userID else { return }
        let token=generation
        await perform {
            try await self.requireOwner(userID,token:token)
            guard self.restorePreviewScope == self.memoryScope else { throw SupabaseBackupError.differentOwner }
            try self.snapshots.restore(self.restorePreview, container: container)
            var receipts=try self.receipts()
            for r in self.restorePreview where SupabaseRecord.tables.contains(r.table) || r.table == "session_contributions" || r.table == "profile_decisions" { receipts[r.identity]=Receipt(digest:try Self.digest(r),revision:r.expected_revision) }
            try self.snapshots.saveReceipts(receipts)
            self.receiptVersion += 1
            self.defaults.set(userID.uuidString,forKey:"supabase.localOwner")
            self.restorePreview=[]; self.restorePreviewScope=nil; self.status="Restored · local audio was not backed up"
        }
    }
    private func profileRestoreValue(_ rows: [SupabaseRecord]) throws -> PersonalProfileStore.DecisionBackup? {
        try snapshots.profileRestoreValue(rows)
    }
    /// Independent of journal restore conflicts; never overwrites a different local choice.
    func restoreProfileDecisions() async {
        guard let client, let owner=userID, profile != nil else { return }
        let token=generation
        await perform {
            try await self.requireOwner(owner,token:token)
            let rows:[RemoteRow]=try await client.from("profile_decisions").select("record_key,day_key,conversation_key,payload,revision")
                .eq("user_id",value:owner.uuidString).eq("record_key",value:"profile").limit(2).execute().value
            try await self.requireOwner(owner,token:token)
            let records=rows.map { SupabaseRecord(table:"profile_decisions",record_key:$0.record_key,day_key:$0.day_key,conversation_key:$0.conversation_key,payload:$0.payload,expected_revision:$0.revision) }
            guard let value=try self.profileRestoreValue(records), let row=records.first else { self.status="No backed-up profile decisions found"; return }
            try self.profile?.restoreDecisions(value)
            var receipts=try self.receipts()
            receipts[row.identity]=Receipt(digest:try Self.digest(row),revision:row.expected_revision)
            try self.snapshots.saveReceipts(receipts)
            self.receiptVersion += 1
            self.status="Profile decisions restored · source evidence is rechecked before Talk"
        }
    }
    private func perform(trace:AppDiagnostics.Context? = nil,_ action:() async throws -> Void) async {
        guard !isBusy else { return }; isBusy=true; defer { isBusy=false }
        let token=generation, logout=signOutRevision
        do { try await action() } catch {
            diagnostics.record(.journalBackupFailed,context:trace,failure:.category(error))
            if logout == signOutRevision, token == generation || userID == nil { status="Supabase: \(error.localizedDescription)" }
        }
    }
}

struct LayoutCloudRow: Codable {
    let user_id: UUID
    let revision: UUID
    let version: Int
    let layout: PersonalLayout
}

extension SupabaseBackup {
    private func requireLayoutOwner(_ owner: UUID, token: UUID, client: SupabaseClient) async throws {
        if signedIn {
            try await requireOwner(owner, token: token)
            return
        }
        // Background refresh can authorize the cached session without running journal restore.
        guard layoutOwner == owner, generation == token, !Task.isCancelled else { throw SupabaseBackupError.differentOwner }
        let session = try await client.auth.session
        guard session.user.id == owner else { throw SupabaseBackupError.differentOwner }
        let enrolled: Bool = try await client.rpc("is_journal_owner").execute().value
        guard enrolled, layoutOwner == owner, generation == token, !Task.isCancelled else {
            throw SupabaseBackupError.differentOwner
        }
    }

    func exchangeLayout(owner: UUID, pending: LayoutCloudRow?, bases: [UUID]) async throws -> LayoutCloudRow? {
        let token = generation
        guard !Task.isCancelled, let client else { throw SupabaseBackupError.differentOwner }
        try await requireLayoutOwner(owner, token: token, client: client)
        let table = client.from("personal_layouts")
        let rows: [LayoutCloudRow] = try await table.select().eq("user_id", value: owner).limit(1).execute().value
        guard !Task.isCancelled else { throw CancellationError() }
        try await requireLayoutOwner(owner, token: token, client: client)
        let current = rows.first
        guard let pending, pending.user_id == owner else { return current }
        // No result leaves a consent-blocked local edit pending instead of restoring the old cloud row.
        guard account.hasCombinedConsent else { return nil }
        if let current {
            guard bases.contains(current.revision), current.revision != pending.revision else { return current }
            struct Changes: Encodable {
                let revision: UUID
                let layout: PersonalLayout
            }
            let result: [LayoutCloudRow] = try await table.update(Changes(revision: pending.revision, layout: pending.layout))
                .eq("user_id", value: owner).eq("revision", value: current.revision).select().execute().value
            return result.first
        }
        let result: [LayoutCloudRow] = try await table.insert(pending).select().execute().value
        return result.first
    }
}
