import Foundation
import Supabase

/// Read/restore adapter only. Daily rows are never inserted into the legacy snapshot upload list.
enum DailyConversationBridge {
    struct Result { var records: [SupabaseRecord]; var issues: [String] }
    static func normalize(_ records: [SupabaseRecord], requireComplete: Bool = false) throws -> Result {
        guard Set(records.map(\.identity)).count == records.count,
              records.allSatisfy({ SupabaseRecord.readTables.contains($0.table) }) else { throw SupabaseBackupError.invalidRecord }
        // Normalize receipt storage only for local consumers; raw server identities/revisions
        // remain intact in SupabaseBackup's receipt ledger.
        var normalizedReceipts: [SupabaseRecord] = []
        var receiptIdentities: [String: SupabaseRecord] = [:]
        let sessionIDs = Set(records.filter { $0.table == "session_conversations" }.compactMap { $0.conversation_key?.lowercased() })
        for var row in records {
            if row.table == "session_contributions" {
                guard let id = row.conversation_key, sessionIDs.contains(id.lowercased()) else { throw SupabaseBackupError.invalidRecord }
                row.table = "journal_contributions"
            }
            if row.table == "journal_contributions" {
                guard let id = row.conversation_key, let uuid = UUID(uuidString: id),
                      UUID(uuidString: row.record_key) == uuid else { throw SupabaseBackupError.invalidRecord }
                if let prior = receiptIdentities[uuid.uuidString] {
                    // Only the exact same legacy/current receipt may collapse. A case alias
                    // or different evidence is a visible conflict, never first-row-wins.
                    guard prior.record_key == row.record_key, prior.conversation_key == row.conversation_key,
                          prior.day_key == row.day_key, prior.payload == row.payload else { throw SupabaseBackupError.conflict }
                } else { receiptIdentities[uuid.uuidString] = row }
            }
            if let prior = normalizedReceipts.first(where: { $0.identity == row.identity }) {
                guard row.table == "journal_contributions", prior.payload == row.payload,
                      prior.day_key == row.day_key, prior.conversation_key == row.conversation_key else { throw SupabaseBackupError.conflict }
            } else { normalizedReceipts.append(row) }
        }
        let sessionIssues = try normalizedReceipts.filter { $0.table == "session_conversations" }.flatMap { row -> [String] in
            let session = try row.decode(StoredConversation.self)
            var issues: [String] = []
            if session.state == "capturing" { issues.append("Cloud session is still open; its saved turns are provisional, not a completed capture.") }
            if receiptIdentities[UUID(uuidString: session.conversationID)?.uuidString ?? ""] == nil {
                issues.append(VoiceOrganizationRecovery.restoredHoldMessage)
            }
            if session.turns.contains(where: { $0.startMS == nil || $0.endMS == nil }) { issues.append("Some caption timing is unknown; turn boundaries and order remain inferred.") }
            return issues
        }
        let records = try sessionDocuments(normalizedReceipts)
        let expanded = try DailyConversationSource.expand(records)
        if requireComplete && !expanded.issues.isEmpty { throw SupabaseBackupError.invalidRecord }
        let proofs = Dictionary(uniqueKeysWithValues: expanded.fragmentRecords.map { ($0.identity, $0) })
        var result: [SupabaseRecord] = []
        var retained = Set<String>()
        for record in records where record.table != "daily_conversations" {
            if record.table == "transcript_fragments", expanded.coveredSessionIDs.contains(record.conversation_key ?? "") {
                // Old writers may have additional/different evidence. Never hide it behind a daily row.
                guard let proof = proofs[record.identity], proof.payload == record.payload else { throw SupabaseBackupError.conflict }
                retained.insert(record.identity)
            }
            result.append(record)
        }
        result += expanded.fragmentRecords.filter { !retained.contains($0.identity) }
        return Result(records: result, issues: sessionIssues + expanded.issues + expanded.orderingWarnings)
    }
    /// Restore one local piece per cloud turn; these are explicitly derived turn identities,
    /// never a claim that the original caption-event boundaries can be recovered from cloud.
    private static func sessionDocuments(_ input: [SupabaseRecord]) throws -> [SupabaseRecord] {
        let rows = input.filter { $0.table == "session_conversations" }
        guard !rows.isEmpty else { return input }
        var result = input.filter { $0.table != "session_conversations" && $0.table != "daily_conversations" }
        var sessions: [String: StoredConversation] = [:]
        for row in rows {
            let session = try row.decode(StoredConversation.self); try session.validate()
            guard row.record_key == session.conversationID.lowercased(), row.day_key == session.dayKey,
                  row.conversation_key == session.conversationID, row.expected_revision == session.revision,
                  sessions.updateValue(session, forKey: session.conversationID.lowercased()) == nil else { throw SupabaseBackupError.invalidRecord }
            let id = session.conversationID
            struct Metadata: Encodable {
                var id: UUID; var date: Date; var startedAt: Date; var endedAt: Date?
                var state: String; var closeConfirmed: Bool; var applied: Bool; var isJournalSession = true
                var nextSequence: Int; var durationSeconds: Double; var recoveredUserWords: String?; var failure: String?
            }
            let receipt = try result.first { $0.table == "journal_contributions" && $0.conversation_key?.lowercased() == id.lowercased() }?.decode(ContributionBackup.self)
            if let receipt {
                guard receipt.conversationID.uuidString.lowercased() == id.lowercased(), receipt.dayKey == session.dayKey, session.state != "capturing" else { throw SupabaseBackupError.conflict }
                let sections = try JSONDecoder().decode(VoiceJournalSections.self, from: receipt.sections)
                if session.schemaVersion == 4 {
                    guard receipt.sourceRevision == session.revision, sections.organizationSourceRevision == session.revision,
                          sections.sourceKind == "fullTranscript" else { throw SupabaseBackupError.conflict }
                }
                try sections.validate(userWords: receipt.userWords)
            }
            let formatter = DateFormatter(); formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyy-MM-dd"
            formatter.timeZone = TimeZone(identifier: session.timeZone) ?? TimeZone(secondsFromGMT: 0)!
            guard let date = formatter.date(from: session.dayKey) else { throw SupabaseBackupError.invalidRecord }
            // Compact rows own raw capture coverage; do not reintroduce lagging legacy metadata/fragments.
            let prior = try result.first { $0.table == "conversations" && $0.record_key.lowercased() == id.lowercased() }?.decode(ConversationBackup.self)
            if let prior { guard prior.startedAt == session.startedAt else { throw SupabaseBackupError.conflict } }
            result.removeAll { ($0.table == "conversations" && $0.record_key.lowercased() == id.lowercased()) || ($0.table == "transcript_fragments" && $0.conversation_key?.lowercased() == id.lowercased()) }
            let metadata = Metadata(id: UUID(uuidString: id)!, date: date, startedAt: session.startedAt, endedAt: session.endedAt,
                state: receipt != nil ? "saved" : VoiceOrganizationRecovery.restoredHoldState, closeConfirmed: session.state == "ended", applied: receipt != nil,
                nextSequence: session.turns.count, durationSeconds: max(0, (session.endedAt ?? session.startedAt).timeIntervalSince(session.startedAt)), recoveredUserWords: prior?.recoveredUserWords,
                failure: receipt == nil ? VoiceOrganizationRecovery.restoredHoldMessage : nil)
            result.append(try .make("conversations", id, day: session.dayKey, value: metadata))
            struct Fragment: Encodable {
                var id: String; var conversationID: UUID; var sequence: Int; var speaker: String; var text: String
                var startMS: Double?; var endMS: Double?; var receivedAt: Date
            }
            for (index, turn) in session.turns.enumerated() {
                let key = id + ":restored-turn:" + turn.id
                let fragment = Fragment(id: key, conversationID: UUID(uuidString: id)!, sequence: index,
                    speaker: turn.speaker, text: turn.text, startMS: turn.startMS, endMS: turn.endMS, receivedAt: turn.receivedAt)
                result.append(try .make("transcript_fragments", key, conversation: id, value: fragment))
            }
        }
        for row in input where row.table == "daily_conversations" {
            struct Document: Codable { var dayKey: String; var sessions: [[String: AnyJSON]] }
            var document = try row.decode(Document.self)
            guard document.dayKey == row.day_key, document.dayKey == row.record_key else { throw SupabaseBackupError.invalidRecord }
            document.sessions = try document.sessions.filter { raw in
                guard let id = raw["conversationID"]?.stringValue else { throw SupabaseBackupError.invalidRecord }
                guard let replacement = sessions[id.lowercased()] else { return true }
                guard replacement.dayKey == document.dayKey else { throw SupabaseBackupError.conflict }
                if raw["schemaVersion"] != nil {
                    let old = try JSONDecoder().decode(TurnSession.self, from: JSONEncoder().encode(raw))
                    _ = try DailyConversationSource.validatedPieces(old)
                    guard old.turns.map({ ($0.speaker, $0.text) }).elementsEqual(replacement.turns.map { ($0.speaker, $0.text) }, by: { $0.0 == $1.0 && $0.1 == $1.1 }) else { throw SupabaseBackupError.conflict }
                } else if case let .array(turns)? = raw["turns"], !turns.isEmpty {
                    // Legacy evidence cannot be silently hidden behind a new source.
                    throw SupabaseBackupError.conflict
                }
                return false
            }
            if !document.sessions.isEmpty { result.append(try .make("daily_conversations", row.record_key, day: document.dayKey, value: document)) }
        }
        return result
    }
}
