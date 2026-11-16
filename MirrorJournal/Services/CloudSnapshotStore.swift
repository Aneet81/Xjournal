import Foundation
import SwiftData
import Supabase
import CryptoKit

/// Local snapshot/receipt storage and restore application. Preserves the existing wire and persisted formats.
@MainActor
final class CloudSnapshotStore {
    struct Receipt: Codable { var digest: String; var revision: Int }
    private let account: SupabaseAccountSession
    private let defaults: UserDefaults
    private let checkpoints: CloudCheckpointSync
    var profile: PersonalProfileStore?
    var hwmtSchedule: CloudRecordContracts.HWMTBackendSchedule?
    private(set) var dayIdentityWarning: String?
    private(set) var deferredReceiptCount = 0
    private(set) var legacyReceiptHoldCount = 0
    private(set) var profileBackupWarning: String?
    private var userID: UUID? { account.userID }
    private var generation: UUID { account.generation }
    private var client: SupabaseClient? { account.client }
    private var profileScope: String? { account.profileScope }
    private var turnCapture: ConversationTurnCapture? { checkpoints.turnCapture }
    private var retiredSessionIDs: Set<String> { checkpoints.retiredSessionIDs }
    private var receiptKey: String { "supabase.receipts." + (userID?.uuidString ?? "none") }
    private typealias RemoteRow = CloudRecordContracts.RemoteRow
    init(account: SupabaseAccountSession, defaults: UserDefaults, checkpoints: CloudCheckpointSync) {
        self.account = account; self.defaults = defaults; self.checkpoints = checkpoints
    }
    func invalidate() {
        dayIdentityWarning = nil; deferredReceiptCount = 0; legacyReceiptHoldCount = 0
        profileBackupWarning = nil; hwmtSchedule = nil
    }
    func receipts() throws -> [String: Receipt] {
        guard let data = defaults.data(forKey: receiptKey) else { return [:] }
        return try JSONDecoder().decode([String: Receipt].self, from: data)
    }
    func saveReceipts(_ receipts: [String: Receipt]) throws {
        defaults.set(try JSONEncoder().encode(receipts), forKey: receiptKey)
    }
    static func digest(_ record: SupabaseRecord) throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return SHA256.hash(data: try encoder.encode(record.comparablePayload)).map { String(format: "%02x", $0) }.joined()
    }
    func restore(_ rows: [SupabaseRecord], container: ModelContainer) throws {
        let decisions = try profileRestoreValue(rows)
        try SupabaseSnapshots.restore(rows.filter { $0.table != "profile_decisions" }, container: container)
        // Separate atomic stores: a failed profile write leaves the caller's preview/receipts pending.
        if let decisions { try profile?.restoreDecisions(decisions) }
    }
    func captureAvailable(_ context: ModelContext, scope: CloudRecordContracts.SyncScope = .foreground) throws -> [SupabaseRecord] {
        let report = try SupabaseSnapshots.captureWithDayHolds(context,selection:.activeBackup)
        dayIdentityWarning = report.heldConversationIDs.isEmpty ? nil : "\(report.heldConversationIDs.count) conversation(s) need original journal-day review. They and their linked records stay on this phone; other records can back up."
        // A newly resolved local pin is durable before its envelope is sent; payload dates never change.
        try context.save()
        // New capture keeps exact pieces locally; cloud receives the assembled session only.
        let known = try receipts()
        deferredReceiptCount = 0; legacyReceiptHoldCount = 0
        var records = try report.records.compactMap { row -> SupabaseRecord? in
            if row.table == "daily_findings", let schedule = hwmtSchedule, schedule.managed, let day = row.day_key, day >= schedule.first_day { return nil }
            if row.table == "daily_findings", let state = try row.decode(FindingBackup.self).hwmt,
               state.owner != self.profileScope { throw HWMT.Failure.owner }
            guard row.table == "journal_contributions" else { return row }
            // Owner-approved historical retirement must not be undone by retained phone copies.
            if let id=row.conversation_key, retiredSessionIDs.contains(id.lowercased()) { return nil }
            if known[row.identity] != nil { return nil }
            var sessionReceipt = row; sessionReceipt.table = "session_contributions"
            if known[sessionReceipt.identity] != nil { return sessionReceipt } // Restored acknowledged source.
            guard scope == .foreground, let id = row.conversation_key.flatMap(UUID.init(uuidString:)), turnCapture?.hasSession(id) == true else {
                legacyReceiptHoldCount += 1; return nil
            }
            guard try turnCapture?.prepareContributionUpload(sessionID: id, owner: userID?.uuidString ?? "") == true else {
                deferredReceiptCount += 1; return nil
            }
            return sessionReceipt
        }
        profileBackupWarning=nil
        if scope == .foreground, let profile {
            do {
                if let record=try profile.decisionBackupRecord() {
                    guard record.payload["owner"]?.stringValue == self.profileScope else { throw SupabaseBackupError.differentOwner }
                    records.append(record)
                }
            } catch { profileBackupWarning="Profile decisions are held on this phone: " + error.localizedDescription }
        }
        return records
    }
    func fetchRemote() async throws -> [SupabaseRecord] {
        guard let client, let owner = userID else { throw SupabaseBackupError.configuration }
        let token = generation
        var result:[SupabaseRecord]=[]
        for table in SupabaseRecord.cloudReadTables + (profile == nil ? [] : ["profile_decisions"]) {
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
    func profileRestoreValue(_ rows: [SupabaseRecord]) throws -> PersonalProfileStore.DecisionBackup? {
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
}
