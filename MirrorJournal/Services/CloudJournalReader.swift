import Foundation
import Supabase

/// Read-only cloud queries. No model context, restoration, or upload. Authentication failure can invalidate account authority.
@MainActor
final class CloudJournalReader {
    private let account: SupabaseAccountSession
    private var client: SupabaseClient? { account.client }
    private var userID: UUID? { account.userID }
    private var generation: UUID { account.generation }
    private typealias RemoteRow = CloudRecordContracts.RemoteRow
    init(account: SupabaseAccountSession) { self.account = account }
    private func requireOwner(_ owner: UUID, token: UUID) async throws {
        try await account.requireOwner(owner, token: token)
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
    func readJournalMonth(_ month: String) async throws -> [DayMemory] {
        guard let bounds = JournalMonthRequest.bounds(month), let client, let owner = userID else { throw SupabaseBackupError.invalidRecord }
        let token = generation
        try await requireOwner(owner, token: token)
        let rows: [RemoteRow] = try await client.from("journal_entries")
            .select("record_key,day_key,conversation_key,payload,revision")
            .eq("user_id", value: owner.uuidString).gte("day_key", value: bounds.0).lt("day_key", value: bounds.1)
            .order("day_key").limit(32).execute().value
        try Task.checkCancellation()
        try await requireOwner(owner, token: token)
        guard rows.count <= 31, Set(rows.compactMap(\.day_key)).count == rows.count else { throw SupabaseBackupError.invalidRecord }
        return try rows.map { row in
            guard let day = row.day_key, day >= bounds.0, day < bounds.1 else { throw SupabaseBackupError.invalidRecord }
            return DayMemory(day: day, records: [.init(table: "journal_entries", record_key: row.record_key, day_key: day, payload: row.payload)], issues: [])
        }
    }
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
            for table in ["session_conversations"] {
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
            guard let found else { throw JournalRecordingError.message("No saved addressable session found. Pending phone changes are not included; organized journal entries can still be requested by date.") }
            day=found
        }
        let result=try await DayMemoryReader.read(day:day,journalOnly:journalOnly) { table,field,value,offset in
            guard SupabaseRecord.cloudReadTables.contains(table), ["day_key","conversation_key"].contains(field),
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
    func fetchDayIdentityEvidence(_ ids: Set<UUID>, owner: UUID, token: UUID) async throws -> [SupabaseRecord] {
        guard let client else { throw SupabaseBackupError.configuration }
        let keys = ids.map(\.uuidString).sorted()
        var records: [SupabaseRecord] = []
        for start in stride(from: 0, to: keys.count, by: 50) {
            let batch = Array(keys[start..<min(start + 50, keys.count)])
            for table in ["session_conversations", "session_contributions"] {
                guard userID == owner, generation == token,
                      try await client.auth.session.user.id == owner else { throw SupabaseBackupError.differentOwner }
                let rows: [RemoteRow] = try await client.from(table)
                    .select("record_key,day_key,conversation_key,payload,revision")
                    .eq("user_id", value: owner.uuidString).in("record_key", values: table == "session_conversations" ? batch.map { $0.lowercased() } : batch)
                    .order("record_key").range(from: 0, to: 499).execute().value
                guard userID == owner, generation == token else { throw SupabaseBackupError.differentOwner }
                records += rows.map { SupabaseRecord(table: table, record_key: $0.record_key,
                    day_key: $0.day_key, conversation_key: $0.conversation_key, payload: $0.payload,
                    expected_revision: $0.revision) }
            }
        }
        guard Set(records.map(\.identity)).count == records.count else { throw SupabaseBackupError.invalidRecord }
        return try DailyConversationBridge.normalize(records).records
    }
}
