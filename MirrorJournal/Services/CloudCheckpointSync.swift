import Foundation
import Supabase

/// Owns checkpoint transport and source reconciliation; the existing capture outbox owns durable retry state.
@MainActor
final class CloudCheckpointSync {
    private let account: SupabaseAccountSession
    private let diagnostics: AppDiagnostics
    var turnCapture: ConversationTurnCapture?
    var onStatus: (String) -> Void = { _ in }
    private(set) var retiredSessionIDs = Set<String>()
    private var client: SupabaseClient? { account.client }
    private var userID: UUID? { account.userID }
    private var generation: UUID { account.generation }
    private var enabled: Bool { account.enabled }
    private typealias RemoteRow = CloudRecordContracts.RemoteRow
    init(account: SupabaseAccountSession, diagnostics: AppDiagnostics) {
        self.account = account; self.diagnostics = diagnostics
    }
    func invalidate() { retiredSessionIDs = [] }
    private func requireOwner(_ owner: UUID, token: UUID) async throws {
        try await account.requireOwner(owner, token: token)
    }
    /// Read only deletion identities; the backend owns retirement and rejects resurrection.
    func refreshRetiredSessions(owner: UUID, token: UUID) async throws {
        guard let client else { throw SupabaseBackupError.configuration }
        try await requireOwner(owner,token:token)
        let ids: [String] = try await client.rpc("retired_voice_session_ids").execute().value
        try await requireOwner(owner,token:token)
        guard ids.allSatisfy({UUID(uuidString:$0) != nil}) else { throw SupabaseBackupError.invalidRecord }
        retiredSessionIDs=Set(ids.map {$0.lowercased()})
    }

    func syncTurnCheckpoints(drainClosed: Bool = true, inspectOnly: Bool = false) async {
        guard enabled || inspectOnly, let client, let owner = userID, let turnCapture else { return }
        let token = generation,trace=diagnostics.context()
        do { try await refreshRetiredSessions(owner: owner, token: token) }
        catch { onStatus("Conversation retirement status unavailable · local text kept"); return }
        await turnCapture.sync(owner: owner.uuidString, drainClosed: drainClosed, waitForCompletion: drainClosed, immutableSessionStorage: true, storageVersion: 4, retiredSessionIDs: retiredSessionIDs, inspect: { targets in
            try await self.readClosedCheckpoints(targets.filter { !self.retiredSessionIDs.contains($0.sessionID.lowercased()) }, owner: owner, token: token)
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
                receipt = try await client.rpc("checkpoint_session_conversation", params: CloudRecordContracts.TurnUpload(checkpoint)).execute().value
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
    func readClosedCheckpoints(_ targets: [ConversationTurnCapture.ServerCheckTarget], owner: UUID,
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
        return result
    }

}
