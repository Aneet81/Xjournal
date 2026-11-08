import Foundation
import Observation
import SwiftData
import Supabase
import CryptoKit

@MainActor @Observable final class SupabaseBackup {
    private(set) var email: String?
    private(set) var status = "Not signed in"
    private(set) var dayIdentityWarning: String?
    private(set) var deferredReceiptCount = 0
    private(set) var legacyReceiptHoldCount = 0
    private(set) var isBusy = false
    private(set) var receiptVersion = 0
    private var syncRequestedWhileBusy = false
    private(set) var preview: [SupabaseRecord] = []
    private(set) var restorePreview: [SupabaseRecord] = []
    private(set) var dayReview: SupabaseSnapshots.DayIdentityReview?
    private var dayReviewScope: String?
    private var restorePreviewScope: String?
    private var client: SupabaseClient?
    private var userID: UUID?
    private var container: ModelContainer?
    private let diagnostics: AppDiagnostics
    var organizationConfirmed: ((UUID, Int) throws -> Void)?
    private let defaults: UserDefaults
    private var receiptKey: String { "supabase.receipts." + (userID?.uuidString ?? "none") }
    private var approvalKey: String { "supabase.approved." + (userID?.uuidString ?? "none") }
    var profileScope: String? {
        if let userID { return "account:" + userID.uuidString }
        return defaults.string(forKey: "supabase.localOwner") == nil ? "device" : nil
    }
    var diagnosticsScope: String? {
        if let userID {return "account:"+userID.uuidString}
        if let raw=defaults.string(forKey:"supabase.localOwner"),let id=UUID(uuidString:raw) {return "account:"+id.uuidString}
        return "device"
    }
    var memoryScope: String? { userID.map { $0.uuidString + generation.uuidString } }
    var enabled: Bool { userID != nil && defaults.bool(forKey:approvalKey) }
    var configured: Bool { client != nil }
    var signedIn: Bool { userID != nil }
    private var generation = UUID()
    var turnCapture: ConversationTurnCapture?
    var profile: PersonalProfileStore?
    private(set) var profileBackupWarning: String?
    // Only day revision heads are polled repeatedly; unchanged transcript bodies remain in this transient scope-bound cache.
    private var closedCheckpointCache: [String: RemoteRow] = [:]
    private var closedCheckpointCacheScope: String?


    struct Receipt: Codable { var digest: String; var revision: Int }
    struct RemoteRow: Decodable { var record_key: String; var day_key: String?; var conversation_key: String?; var payload: [String:AnyJSON]; var revision:Int }
    struct Acknowledgement: Decodable { var table: String; var record_key: String; var revision:Int }
    struct Upload: Encodable { let records:[SupabaseRecord] }
    struct TurnUpload: Encodable {
        let session_payload: [String: AnyJSON]
        let expected_revision: Int
        init(_ checkpoint: TurnCheckpoint) throws {
            // Match the existing snapshot contract: numeric Foundation dates, regardless of the SDK's ISO encoder.
            if checkpoint.storageVersion == 4 {
                session_payload = try SupabaseRecord.make("session_conversations", checkpoint.session_payload.conversationID.lowercased(),
                    day:checkpoint.session_payload.dayKey,conversation:checkpoint.session_payload.conversationID,
                    value: SessionTranscript(session: checkpoint.session_payload)).payload
            } else {
                // Only an already-persisted old request replays its original compact format.
                session_payload = try SupabaseRecord.make("session_conversations", checkpoint.session_payload.conversationID.lowercased(),
                    day:checkpoint.session_payload.dayKey,conversation:checkpoint.session_payload.conversationID,
                    value: StoredConversation(checkpoint.session_payload)).payload
            }
            expected_revision = checkpoint.expected_revision
        }
    }

    init(defaults: UserDefaults = .standard, diagnostics: AppDiagnostics = .shared) {
        self.diagnostics=diagnostics
        self.defaults=defaults
        let env=ProcessInfo.processInfo.environment
        let url=env["SUPABASE_URL"] ?? Bundle.main.object(forInfoDictionaryKey:"SUPABASE_URL") as? String ?? ""
        let key=env["SUPABASE_PUBLISHABLE_KEY"] ?? Bundle.main.object(forInfoDictionaryKey:"SUPABASE_PUBLISHABLE_KEY") as? String ?? ""
        if let endpoint=URL(string:url), endpoint.scheme == "https", endpoint.host?.hasSuffix(".supabase.co") == true, key.hasPrefix("sb_publishable_") {
            client=SupabaseClient(supabaseURL:endpoint,supabaseKey:key,options:.init(auth:.init(storage:KeychainLocalStorage(service:"com.aneet.mirrorjournal.supabase"),emitLocalSessionAsInitialSession:true)))
        } else { status="Supabase is not configured" }
    }
    // Explicit dependency injection leaves the production URL/key and Keychain configuration unchanged.
    init(defaults: UserDefaults, client: SupabaseClient, diagnostics: AppDiagnostics = .shared) {
        self.diagnostics=diagnostics
        self.defaults = defaults
        self.client = client
    }
    func configure(_ container: ModelContainer) async {
        self.container=container
        diagnostics.bindOwner(diagnosticsScope)
        guard let client else { return }
        do { let session=try await client.auth.session; try await accept(session.user.id, email:session.user.email) }
        catch { if userID == nil { status="Sign in to Supabase" } }
    }
    private func invalidateOwnerView() {
        generation=UUID(); userID=nil; email=nil; preview=[]; restorePreview=[]; restorePreviewScope=nil
        diagnostics.bindOwner(diagnosticsScope)
        dayIdentityWarning=nil; deferredReceiptCount=0; legacyReceiptHoldCount=0; dayReview=nil; dayReviewScope=nil; closedCheckpointCache=[:]; closedCheckpointCacheScope=nil
    }
    private func requireOwner(_ owner: UUID, token: UUID) async throws {
        guard let client else { throw SupabaseBackupError.configuration }
        guard userID == owner, generation == token else { throw SupabaseBackupError.differentOwner }
        let session: Session
        do { session=try await client.auth.session }
        catch {
            if userID == owner, generation == token { invalidateOwnerView() }
            throw error
        }
        // A stale callback must not invalidate a newer, independently verified owner view.
        guard userID == owner, generation == token else { throw SupabaseBackupError.differentOwner }
        guard session.user.id == owner else { invalidateOwnerView(); throw SupabaseBackupError.differentOwner }
    }
    private func accept(_ id:UUID,email:String?) async throws {
        guard let client else { throw SupabaseBackupError.configuration }
        if userID != id { invalidateOwnerView() }
        let token=generation
        let session=try await client.auth.session
        guard generation == token else { throw SupabaseBackupError.differentOwner }
        guard session.user.id == id else { invalidateOwnerView(); throw SupabaseBackupError.differentOwner }
        let owner:Bool=try await client.rpc("is_journal_owner").execute().value
        let current=try await client.auth.session
        guard generation == token else { throw SupabaseBackupError.differentOwner }
        guard owner, current.user.id == id,
              defaults.string(forKey:"supabase.localOwner").map({ $0 == id.uuidString }) ?? true else {
            invalidateOwnerView(); throw SupabaseBackupError.differentOwner
        }
        self.userID=id; self.email=email; status=enabled ? "Ready" : "Review existing records before backup"
        diagnostics.bindOwner(diagnosticsScope)
    }
    func sendCode(_ address:String) async {
        await perform {
            guard let client=self.client else { throw SupabaseBackupError.configuration }
            try await client.auth.signInWithOTP(email:address.trimmingCharacters(in:.whitespacesAndNewlines),redirectTo:URL(string:"journalvoice://auth"),shouldCreateUser:true)
            self.status="Check your email for the sign-in link or code"
        }
    }
    func verifyCode(_ code:String,email:String) async {
        await perform {
            guard let client=self.client else { throw SupabaseBackupError.configuration }
            _ = try await client.auth.verifyOTP(email:email,token:code,type:.email)
            let session=try await client.auth.session
            try await self.accept(session.user.id,email:session.user.email)
        }
    }
    func handle(_ url:URL) async {
        guard url.scheme == "journalvoice", url.host == "auth" else { return }
        await perform {
            guard let client=self.client else { throw SupabaseBackupError.configuration }
            let session=try await client.auth.session(from:url)
            try await self.accept(session.user.id,email:session.user.email)
        }
    }
    func signOut() async {
        guard !isBusy else { return }
        await perform {
            try await self.client?.auth.signOut()
            self.invalidateOwnerView(); self.status="Signed out · local journal kept"
        }
    }
    private func captureAvailable(_ context: ModelContext) throws -> [SupabaseRecord] {
        let report = try SupabaseSnapshots.captureWithDayHolds(context,selection:.activeBackup)
        dayIdentityWarning = report.heldConversationIDs.isEmpty ? nil : "\(report.heldConversationIDs.count) conversation(s) need original journal-day review. They and their linked records stay on this phone; other records can back up."
        // A newly resolved local pin is durable before its envelope is sent; payload dates never change.
        try context.save()
        // New capture keeps exact pieces locally; cloud receives the assembled session only.
        let known = try receipts()
        deferredReceiptCount = 0; legacyReceiptHoldCount = 0
        var records = try report.records.compactMap { row in
            if row.table == "daily_findings", let state = try row.decode(FindingBackup.self).hwmt,
               state.owner != self.profileScope { throw HWMT.Failure.owner }
            guard row.table == "journal_contributions" else { return row }
            // An already-backed-up legacy receipt is retained in its original table, not migrated.
            if known[row.identity] != nil { return row }
            var sessionReceipt = row; sessionReceipt.table = "session_contributions"
            if known[sessionReceipt.identity] != nil { return sessionReceipt } // Restored acknowledged source.
            guard let id = row.conversation_key.flatMap(UUID.init(uuidString:)), turnCapture?.hasSession(id) == true else {
                legacyReceiptHoldCount += 1; return nil
            }
            guard try turnCapture?.prepareContributionUpload(sessionID: id, owner: userID?.uuidString ?? "") == true else {
                deferredReceiptCount += 1; return nil
            }
            return sessionReceipt
        }
        profileBackupWarning=nil
        if let profile {
            do {
                if let record=try profile.decisionBackupRecord() {
                    guard record.payload["owner"]?.stringValue == self.profileScope else { throw SupabaseBackupError.differentOwner }
                    records.append(record)
                }
            } catch { profileBackupWarning="Profile decisions are held on this phone: " + error.localizedDescription }
        }
        return records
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
    func preparePreview() {
        guard !isBusy, let container, signedIn else { return }
        do {
            try container.mainContext.save(); preview = try captureAvailable(container.mainContext)
            // First approval must also be possible before organization creates the first daily entry.
            preview += try (turnCapture?.snapshots ?? []).map { session in
                try SupabaseRecord.make("session_conversations", session.conversationID.lowercased(), day: session.dayKey,
                    conversation: session.conversationID, value: StoredConversation(session))
            }
            status = "Review before first upload"
        }
        catch { status=error.localizedDescription }
    }
    func approveAndUpload() async {
        guard !isBusy, !preview.isEmpty, let userID else { return }
        let token=generation
        do { try await requireOwner(userID, token:token) }
        catch { status="Supabase: \(error.localizedDescription)"; return }
        guard self.userID == userID, generation == token else { return }
        defaults.set(userID.uuidString,forKey:"supabase.localOwner")
        defaults.set(true,forKey:approvalKey)
        preview=[]
        await sync()
        await syncTurnCheckpoints()
    }
    func pause() {diagnostics.record(.backupPaused,context:diagnostics.context()); defaults.set(false,forKey:approvalKey); status="Supabase backup paused · local journal kept" }
    static func digest(_ record:SupabaseRecord) throws -> String {
        let encoder=JSONEncoder(); encoder.outputFormatting=[.sortedKeys]
        return SHA256.hash(data:try encoder.encode(record.comparablePayload)).map { String(format:"%02x",$0) }.joined()
    }
    func journalIsAcknowledged(_ entry: DailyEntry) -> Bool {
        _ = receiptVersion // Observe persisted receipt changes in SwiftUI.
        guard signedIn else { return false }
        do {
            let record = try SupabaseRecord.make("journal_entries", entry.dayKey, day: entry.dayKey, value: JournalBackup(entry))
            return try receipts()[record.identity]?.digest == Self.digest(record)
        } catch { return false }
    }
    private func receipts() throws -> [String:Receipt] {
        guard let data=defaults.data(forKey:receiptKey) else { return [:] }
        return try JSONDecoder().decode([String:Receipt].self,from:data)
    }
    func sync() async {
        guard enabled, let client, let container, let userID else { return }
        if isBusy { syncRequestedWhileBusy = true; return }
        defer {
            if syncRequestedWhileBusy {
                syncRequestedWhileBusy = false
                Task { await self.sync() }
            }
        }
        let token=generation,trace=diagnostics.context()
        diagnostics.record(.journalBackupStarted,context:trace)
        await perform(trace:trace) {
            try await self.requireOwner(userID,token:token)
            guard self.enabled else { self.status="Supabase backup paused · local journal kept"; return }
            try container.mainContext.save()
            var snapshot=try self.captureAvailable(container.mainContext)
            var receipts=try self.receipts()
            var pending=try snapshot.filter { try receipts[$0.identity]?.digest != Self.digest($0) }
            guard !pending.isEmpty else {try self.confirmOrganizedBackups(snapshot, receipts: receipts);self.diagnostics.record(.journalBackupCompleted,context:trace,count:0);self.status=self.settledStatus;return}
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
                    for table in ["journal_contributions", "session_contributions"] {
                        var candidate = original; candidate.table = table
                        if let prior = lookup[candidate.identity], prior.payload == candidate.payload,
                           prior.day_key == candidate.day_key, prior.conversation_key == candidate.conversation_key {
                            receipts[candidate.identity] = Receipt(digest: try Self.digest(candidate), revision: prior.expected_revision)
                        }
                    }
                }
                self.defaults.set(try JSONEncoder().encode(receipts),forKey:self.receiptKey)
                self.receiptVersion += 1
                snapshot = try self.captureAvailable(container.mainContext)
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
                self.defaults.set(try JSONEncoder().encode(receipts),forKey:self.receiptKey)
                self.receiptVersion += 1
                for record in batch where record.table == "session_contributions" {
                    if let id=UUID(uuidString:record.record_key) {self.diagnostics.record(.contributionAccepted,context:trace?.linked(to:id),revision:receipts[record.identity]?.revision)}
                }
            }
            self.diagnostics.record(.journalBackupCompleted,context:trace,count:completed)
            let current=try self.captureAvailable(container.mainContext)
            try self.confirmOrganizedBackups(current, receipts: receipts)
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

    func syncTurnCheckpoints(drainClosed: Bool = true, inspectOnly: Bool = false) async {
        guard enabled || inspectOnly, let client, let owner = userID, let turnCapture else { return }
        let token = generation,trace=diagnostics.context()
        if inspectOnly { closedCheckpointCache = [:] }
        await turnCapture.sync(owner: owner.uuidString, drainClosed: drainClosed, immutableSessionStorage: true, storageVersion: 4, inspect: { targets in
            try await self.readClosedCheckpoints(targets, owner: owner, token: token)
        }, inspectOnly: inspectOnly, receiptObserved: { id,revision,saved in
            guard let id=UUID(uuidString:id) else{return}
            self.diagnostics.record(saved ? .checkpointReceiptPersisted:.checkpointReceiptSaveFailed,context:trace?.linked(to:id),failure:saved ? nil:.storage,revision:revision)
        }) { checkpoint in
            guard self.userID == owner, self.generation == token else { throw SupabaseBackupError.differentOwner }
            guard self.enabled, !turnCapture.uploadsPaused else { throw ConversationTurnCapture.CaptureError.paused }
            let requestTrace=UUID(uuidString:checkpoint.session_payload.conversationID).flatMap{trace?.linked(to:$0)}
            let began=ProcessInfo.processInfo.systemUptime
            struct Receipt: Decodable { let conversationID: UUID; let revision: Int }
            let receipt: Receipt
            do {
                let sdkOwner = try await client.auth.session.user.id
                // No suspension between the complete scope/approval recheck and RPC invocation.
                guard self.userID == owner, self.generation == token, sdkOwner == owner else { throw SupabaseBackupError.differentOwner }
                guard self.enabled, !turnCapture.uploadsPaused else { throw ConversationTurnCapture.CaptureError.paused }
                self.diagnostics.record(.checkpointDispatch,context:requestTrace,revision:checkpoint.session_payload.revision)
                receipt = try await client.rpc("checkpoint_session_conversation", params: TurnUpload(checkpoint)).execute().value
            }
            catch let error as PostgrestError where error.code == "40001" {self.diagnostics.record(.checkpointFailed,context:requestTrace,failure:.conflict,elapsed:ProcessInfo.processInfo.systemUptime-began);throw ConversationTurnCapture.CaptureError.conflict}
            catch {self.diagnostics.record(.checkpointFailed,context:requestTrace,failure:.category(error),elapsed:ProcessInfo.processInfo.systemUptime-began);throw error}
            guard receipt.conversationID == UUID(uuidString: checkpoint.session_payload.conversationID),
                  receipt.revision == checkpoint.session_payload.revision else { throw SupabaseBackupError.invalidRecord }
            self.diagnostics.record(.checkpointAccepted,context:requestTrace,elapsed:ProcessInfo.processInfo.systemUptime-began,revision:receipt.revision)
            try await self.requireOwner(owner,token:token)
            return receipt.revision
        }
    }
    /// Read-only discovery includes acknowledged closed sessions. A changed day watermark reloads its exact body.
    private func readClosedCheckpoints(_ targets: [ConversationTurnCapture.ServerCheckTarget], owner: UUID,
                                       token: UUID, forceFresh: Bool = false) async throws -> [TurnSession] {
        guard let client, self.userID == owner, self.generation == token else { throw SupabaseBackupError.differentOwner }
        var result: [TurnSession] = []
        let ids = Array(Set(targets.map { $0.sessionID.lowercased() })).sorted()
        for start in stride(from: 0, to: ids.count, by: 50) {
            let batch = Array(ids[start..<min(start + 50, ids.count)])
            guard try await client.auth.session.user.id == owner,
                  self.userID == owner, self.generation == token else { throw SupabaseBackupError.differentOwner }
            let rows: [RemoteRow] = try await client.from("session_conversations")
                .select("record_key,day_key,conversation_key,payload,revision")
                .eq("user_id", value: owner.uuidString).in("record_key", values: batch).execute().value
            guard self.userID == owner, self.generation == token else { throw SupabaseBackupError.differentOwner }
            guard Set(rows.map(\.record_key)).count == rows.count else { throw SupabaseBackupError.invalidRecord }
            for row in rows {
                let stored = try SupabaseRecord(table: "session_conversations", record_key: row.record_key,
                    day_key: row.day_key, conversation_key: row.conversation_key, payload: row.payload).decode(StoredConversation.self)
                try stored.validate()
                guard stored.conversationID.lowercased() == row.record_key, stored.dayKey == row.day_key,
                      batch.contains(row.record_key), stored.revision == row.revision else { throw SupabaseBackupError.invalidRecord }
                // A compact server row is not evidence of the phone's original event-to-word mapping.
                // Reuse local proofs only on exact equality; changed server text requires explicit restore/review.
                guard let turnCapture else { throw ConversationTurnCapture.CaptureError.conflict }
                let local = try turnCapture.locallyProvenSnapshot(stored)
                result.append(local)
            }
        }
        // Older acknowledged staged sources may still exist only in a daily row.
        // Read them without importing or rewriting history; new session rows take precedence.
        let missing = targets.filter { target in !result.contains { $0.conversationID.lowercased() == target.sessionID.lowercased() } }
        for day in Set(missing.map(\.dayKey)).sorted() {
            guard try await client.auth.session.user.id == owner,
                  self.userID == owner, self.generation == token else { throw SupabaseBackupError.differentOwner }
            let rows: [RemoteRow] = try await client.from("daily_conversations")
                .select("record_key,day_key,conversation_key,payload,revision")
                .eq("user_id", value: owner.uuidString).eq("record_key", value: day).execute().value
            guard self.userID == owner, self.generation == token, rows.count <= 1 else { throw SupabaseBackupError.differentOwner }
            for row in rows {
                struct Document: Decodable { var dayKey: String; var sessions: [[String: AnyJSON]] }
                let document = try SupabaseRecord(table: "daily_conversations", record_key: day, payload: row.payload).decode(Document.self)
                guard row.day_key == day, document.dayKey == day else { throw SupabaseBackupError.invalidRecord }
                for raw in document.sessions where raw["schemaVersion"] != nil {
                    guard let id = raw["conversationID"]?.stringValue,
                          missing.contains(where: { $0.sessionID.lowercased() == id.lowercased() }) else { continue }
                    let session = try JSONDecoder().decode(TurnSession.self, from: JSONEncoder().encode(raw))
                    guard session.dayKey == day else { throw SupabaseBackupError.invalidRecord }
                    if missing.contains(where: { $0.sessionID.lowercased() == session.conversationID.lowercased() }) {
                        _ = try DailyConversationSource.validatedPieces(session)
                        result.append(session)
                    }
                }
            }
        }
        return result
    }

    /// Saving a reviewed server copy is local-only; a fresh authenticated read is required before acceptance.
    func acceptCloudConversationRecovery(_ recoveryID: String) async -> UUID? {
        guard !isBusy, let capture = turnCapture, !capture.syncing, let owner = userID,
              let row = capture.recoveryRows.first(where: { $0.id == recoveryID && $0.canAccept }) else { return nil }
        let token = generation
        var accepted: UUID?
        await perform {
            let targets = [ConversationTurnCapture.ServerCheckTarget(sessionID: row.sessionID, dayKey: row.dayKey)]
            let sessions = try await self.readClosedCheckpoints(targets, owner: owner, token: token, forceFresh: true)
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
        guard let client, let owner = userID else { throw JournalRecordingError.message("Sign in to Supabase to search saved notes.") }
        let token = generation
        try Task.checkCancellation()
        let session = try await client.auth.session
        guard session.user.id == owner, userID == owner, generation == token else { throw SupabaseBackupError.differentOwner }
        let days = try await TopicMemoryCandidates.read(client: client, owner: owner, query: query)
        try Task.checkCancellation()
        guard userID == owner, generation == token else { throw SupabaseBackupError.differentOwner }
        return days
    }

    /// The memory feature can only SELECT this signed-in owner's requested date.
    /// It never calls restore, sync, or accesses SwiftData.
    func readDayMemory(_ day:String, journalOnly:Bool = false) async throws -> DayMemory {
        try await readJournalMemory(.day(day),journalOnly:journalOnly)
    }
    /// Shared app/authorized-client contract, using the existing authenticated owner.
    func readJournal(_ request: JournalReadRequest) async throws -> JournalReadResult {
        let memory=try await readJournalMemory(request)
        let id:UUID?; if case .session(let value)=request { id=value } else { id=nil }
        return try JournalReadResult(memory:memory,sessionID:id)
    }
    private func readJournalMemory(_ request: JournalReadRequest, journalOnly:Bool = false) async throws -> DayMemory {
        guard let client, let owner=userID else {
            throw JournalRecordingError.message("Sign in to Supabase in Settings to recall a saved day.")
        }
        let token=generation
        let day:String
        switch request {
        case .day(let requested): day=requested
        case .session(let id):
            var found:String?
            for table in ["session_conversations","conversations"] {
                try Task.checkCancellation()
                try await requireOwner(owner,token:token)
                let key=table == "session_conversations" ? id.uuidString.lowercased() : id.uuidString
                let rows:[RemoteRow]=try await client.from(table).select("record_key,day_key,conversation_key,payload,revision")
                    .eq("user_id",value:owner.uuidString).eq("record_key",value:key).limit(2).execute().value
                try await requireOwner(owner,token:token)
                guard rows.count <= 1 else { throw SupabaseBackupError.invalidRecord }
                if let row=rows.first {
                    guard row.record_key == key, let value=row.day_key, DateKeys.isValidDayKey(value) else { throw SupabaseBackupError.invalidRecord }
                    found=value; break
                }
            }
            guard let found else { throw JournalRecordingError.message("No saved addressable session found. Pending phone changes are not included; historical daily-only sources can be requested by date.") }
            day=found
        }
        let result=try await DayMemoryReader.read(day:day,journalOnly:journalOnly) { table,field,value,offset in
            guard SupabaseRecord.readTables.contains(table), ["day_key","conversation_key"].contains(field),
                  self.userID==owner,self.generation==token else { throw SupabaseBackupError.differentOwner }
            let current=try await client.auth.session
            guard current.user.id==owner,self.userID==owner,self.generation==token else { throw SupabaseBackupError.differentOwner }
            let rows:[RemoteRow]=try await client.from(table)
                .select("record_key,day_key,conversation_key,payload,revision")
                .eq("user_id",value:owner.uuidString).eq(field,value:value)
                .order("record_key").range(from:offset,to:offset+499).execute().value
            guard self.userID==owner,self.generation==token else { throw SupabaseBackupError.differentOwner }
            return rows.map { SupabaseRecord(table:table,record_key:$0.record_key,day_key:$0.day_key,conversation_key:$0.conversation_key,payload:$0.payload,expected_revision:$0.revision) }
        }
        try Task.checkCancellation()
        try await requireOwner(owner,token:token)
        return result
    }

    /// Narrow, read-only evidence lookup: unrelated journals are never downloaded or restored here.
    private func fetchDayIdentityEvidence(_ ids: Set<UUID>, owner: UUID, token: UUID) async throws -> [SupabaseRecord] {
        guard let client else { throw SupabaseBackupError.configuration }
        let keys = ids.map(\.uuidString).sorted()
        var records: [SupabaseRecord] = []
        for start in stride(from: 0, to: keys.count, by: 50) {
            let batch = Array(keys[start..<min(start + 50, keys.count)])
            for table in ["conversations", "journal_contributions"] {
                guard userID == owner, generation == token,
                      try await client.auth.session.user.id == owner else { throw SupabaseBackupError.differentOwner }
                let rows: [RemoteRow] = try await client.from(table)
                    .select("record_key,day_key,conversation_key,payload,revision")
                    .eq("user_id", value: owner.uuidString).in("record_key", values: batch)
                    .order("record_key").range(from: 0, to: 499).execute().value
                guard userID == owner, generation == token else { throw SupabaseBackupError.differentOwner }
                records += rows.map { SupabaseRecord(table: table, record_key: $0.record_key,
                    day_key: $0.day_key, conversation_key: $0.conversation_key, payload: $0.payload,
                    expected_revision: $0.revision) }
            }
        }
        guard Set(records.map(\.identity)).count == records.count else { throw SupabaseBackupError.invalidRecord }
        return records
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

    private func fetchRemote() async throws -> [SupabaseRecord] {
        guard let client, let owner = userID else { throw SupabaseBackupError.configuration }
        let token = generation
        var result:[SupabaseRecord]=[]
        for table in SupabaseRecord.readTables + (profile == nil ? [] : ["profile_decisions"]) {
            var offset=0
            while true {
                guard self.userID == owner, self.generation == token else { throw SupabaseBackupError.differentOwner }
                let session = try await client.auth.session
                guard session.user.id == owner, self.userID == owner, self.generation == token else { throw SupabaseBackupError.differentOwner }
                let page:[RemoteRow]=try await client.from(table).select("record_key,day_key,conversation_key,payload,revision")
                    .eq("user_id", value: owner.uuidString).order("record_key").range(from:offset,to:offset+499).execute().value
                guard self.userID == owner, self.generation == token else { throw SupabaseBackupError.differentOwner }
                result += page.map { SupabaseRecord(table:table,record_key:$0.record_key,day_key:$0.day_key,conversation_key:$0.conversation_key,payload:$0.payload,expected_revision:$0.revision) }
                if page.count < 500 { break }; offset += page.count
            }
        }
        // Concurrent inserts during offset pagination may repeat a record. Fail for a fresh read;
        // never feed duplicate identities into a uniqueness constructor or claim a complete restore.
        guard Set(result.map(\.identity)).count == result.count else { throw SupabaseBackupError.invalidRecord }
        return result
    }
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
            let decisions=try self.profileRestoreValue(self.restorePreview)
            try SupabaseSnapshots.restore(self.restorePreview.filter { $0.table != "profile_decisions" },container:container)
            // Separate atomic stores: a failed profile write leaves preview/receipts pending.
            // Missing-only journal restore is replayable, then retries the file replacement.
            if let decisions { try self.profile?.restoreDecisions(decisions) }
            var receipts=try self.receipts()
            for r in self.restorePreview where SupabaseRecord.tables.contains(r.table) || r.table == "session_contributions" || r.table == "profile_decisions" { receipts[r.identity]=Receipt(digest:try Self.digest(r),revision:r.expected_revision) }
            self.defaults.set(try JSONEncoder().encode(receipts),forKey:self.receiptKey)
            self.receiptVersion += 1
            self.defaults.set(userID.uuidString,forKey:"supabase.localOwner")
            self.restorePreview=[]; self.restorePreviewScope=nil; self.status="Restored · local audio was not backed up"
        }
    }
    private func profileRestoreValue(_ rows: [SupabaseRecord]) throws -> PersonalProfileStore.DecisionBackup? {
        let rows=rows.filter { $0.table == "profile_decisions" }
        guard rows.count <= 1 else { throw SupabaseBackupError.invalidRecord }
        guard let row=rows.first else { return nil }
        guard let profile, row.record_key == "profile", row.day_key == nil, row.conversation_key == nil,
              row.expected_revision > 0 else { throw SupabaseBackupError.invalidRecord }
        let value=try row.decode(PersonalProfileStore.DecisionBackup.self)
        guard value.owner == profileScope else { throw SupabaseBackupError.differentOwner }
        try profile.validateDecisionRestore(value)
        return value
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
            self.defaults.set(try JSONEncoder().encode(receipts),forKey:self.receiptKey)
            self.receiptVersion += 1
            self.status="Profile decisions restored · source evidence is rechecked before Talk"
        }
    }
    private func perform(trace:AppDiagnostics.Context? = nil,_ action:() async throws -> Void) async {
        guard !isBusy else { return }; isBusy=true; defer { isBusy=false }
        do { try await action() } catch {diagnostics.record(.journalBackupFailed,context:trace,failure:.category(error));status="Supabase: \(error.localizedDescription)"}
    }
}
