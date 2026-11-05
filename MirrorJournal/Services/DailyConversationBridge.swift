import Foundation

/// Read/restore adapter only. Daily rows are never inserted into the legacy snapshot upload list.
enum DailyConversationBridge {
    struct Result { var records: [SupabaseRecord]; var issues: [String] }
    static func normalize(_ records: [SupabaseRecord], requireComplete: Bool = false) throws -> Result {
        guard Set(records.map(\.identity)).count == records.count,
              records.allSatisfy({ SupabaseRecord.readTables.contains($0.table) }) else { throw SupabaseBackupError.invalidRecord }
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
        return Result(records: result, issues: expanded.issues + expanded.orderingWarnings)
    }
}
