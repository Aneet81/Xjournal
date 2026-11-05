import Foundation
import SwiftData
import Supabase

/// Stable identities and literal strings: no date/time parsing or semantic deduplication.
struct SupabaseRecord: Codable, Equatable {
    var table: String
    var record_key: String
    var day_key: String?
    var conversation_key: String?
    var payload: [String: AnyJSON]
    var expected_revision: Int = 0
    var identity: String { table + ":" + record_key }

    static let tables = ["journal_entries", "daily_findings", "conversations", "transcript_fragments", "journal_contributions"]
    static let readTables = tables + ["daily_conversations"]
    static func make<T: Encodable>(_ table: String, _ key: String, day: String? = nil, conversation: String? = nil, value: T) throws -> Self {
        let data = try JSONEncoder().encode(value)
        return Self(table: table, record_key: key, day_key: day, conversation_key: conversation,
                    payload: try JSONDecoder().decode([String: AnyJSON].self, from: data))
    }
    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(payload))
    }
}

struct JournalBackup: Codable, Equatable {
    var dayKey: String
    var date: Date
    var wakeUp: String; var studyHours: String; var workHours: String
    var didRight: String; var learned: String; var forTomorrow: String; var journal: String
    var didWrong: String; var bedtime: String; var rating: Int?
    var updatedAt: Date; var archiveImportVersion: Int
    init(_ e: DailyEntry) {
        dayKey=e.dayKey; date=e.date; wakeUp=e.wakeUp; studyHours=e.studyHours; workHours=e.workHours
        didRight=e.didRight; learned=e.learned; forTomorrow=e.forTomorrow; journal=e.journal
        didWrong=e.didWrong; bedtime=e.bedtime; rating=e.rating; updatedAt=e.updatedAt; archiveImportVersion=e.archiveImportVersion
    }
    func restore(_ c: ModelContext) throws {
        guard dayKey == DateKeys.dayKey(for: date), rating == nil || (0...5).contains(rating!) else { throw SupabaseBackupError.invalidRecord }
        let e=DailyEntry(date: date)
        e.wakeUp=wakeUp; e.studyHours=studyHours; e.workHours=workHours; e.didRight=didRight
        e.learned=learned; e.forTomorrow=forTomorrow; e.journal=journal; e.didWrong=didWrong
        e.bedtime=bedtime; e.rating=rating; e.updatedAt=updatedAt; e.archiveImportVersion=archiveImportVersion
        e.needsCloudSync=true; c.insert(e)
    }
}
struct FindingBackup: Codable {
    var health: String; var wealth: String; var mood: String; var time: String
    var date: Date; var createdAt: Date; var sourceUpdatedAt: Date?
    init(_ f: AIFinding) { health=f.health; wealth=f.wealth; mood=f.mood; time=f.time; date=f.date; createdAt=f.createdAt; sourceUpdatedAt=f.sourceUpdatedAt }
}
struct ConversationBackup: Codable {
    var id: UUID; var date: Date; var startedAt: Date; var endedAt: Date?
    var state: String; var closeConfirmed: Bool; var applied: Bool; var isJournalSession: Bool
    var failure: String?; var remoteID: String?; var nextSequence: Int; var durationSeconds: Double; var recoveredUserWords: String?
    init(_ s: VoiceConversation) {
        id=s.id; date=s.date; startedAt=s.startedAt; endedAt=s.endedAt; state=s.state
        closeConfirmed=s.closeConfirmed; applied=s.applied; isJournalSession=s.isJournalSession
        failure=s.failure; remoteID=s.remoteID; nextSequence=s.nextSequence; durationSeconds=s.durationSeconds; recoveredUserWords=s.recoveredUserWords
    }
}
struct FragmentBackup: Codable {
    var id: String; var conversationID: UUID; var sequence: Int; var speaker: String; var text: String
    var startMS: Double?; var endMS: Double?; var receivedAt: Date
    init(_ f: VoiceTranscriptFragment) { id=f.id; conversationID=f.conversationID; sequence=f.sequence; speaker=f.speaker; text=f.text; startMS=f.startMS; endMS=f.endMS; receivedAt=f.receivedAt }
}
struct ContributionBackup: Codable {
    var conversationID: UUID; var dayKey: String; var createdAt: Date; var sections: Data; var userWords: String
    init(_ r: VoiceJournalContribution) { conversationID=r.conversationID; dayKey=r.dayKey; createdAt=r.createdAt; sections=r.sections; userWords=r.userWords }
}

@MainActor enum SupabaseSnapshots {
    static func capture(_ context: ModelContext, includeLocalOnly: Bool = false) throws -> [SupabaseRecord] {
        var records: [SupabaseRecord] = []
        for e in try context.fetch(FetchDescriptor<DailyEntry>(sortBy: [SortDescriptor(\.date)])) {
            records.append(try .make("journal_entries", e.dayKey, day: e.dayKey, value: JournalBackup(e)))
        }
        for f in try context.fetch(FetchDescriptor<AIFinding>()) {
            records.append(try .make("daily_findings", f.dayKey, day: f.dayKey, value: FindingBackup(f)))
        }
        // Old development conversations remain local; only real journaling is backed up.
        let conversations = try context.fetch(FetchDescriptor<VoiceConversation>()).filter { includeLocalOnly || $0.isJournalSession }
        let ids = Set(conversations.map(\.id))
        for s in conversations { records.append(try .make("conversations", s.id.uuidString, day: DateKeys.dayKey(for:s.date), value: ConversationBackup(s))) }
        for f in try context.fetch(FetchDescriptor<VoiceTranscriptFragment>(sortBy: [SortDescriptor(\.sequence)])) where includeLocalOnly || ids.contains(f.conversationID) {
            records.append(try .make("transcript_fragments", f.id, conversation:f.conversationID.uuidString, value: FragmentBackup(f)))
        }
        for r in try context.fetch(FetchDescriptor<VoiceJournalContribution>()) where includeLocalOnly || ids.contains(r.conversationID) {
            records.append(try .make("journal_contributions", r.conversationID.uuidString, day:r.dayKey, conversation:r.conversationID.uuidString, value: ContributionBackup(r)))
        }
        return records
    }

    /// Missing-only restoration, all-or-nothing. Never merges across accounts or overwrites an existing local record.
    static func restore(_ records: [SupabaseRecord], container: ModelContainer) throws {
        let records = try DailyConversationBridge.normalize(records, requireComplete: true).records
        let c=ModelContext(container); c.autosaveEnabled=false
        // Local-only development/held records are protected too; @unique must never silently upsert them.
        let existing=Dictionary(uniqueKeysWithValues: try capture(c, includeLocalOnly: true).map { ($0.identity,$0.payload) })
        for r in records {
            if let prior=existing[r.identity], prior != r.payload { throw SupabaseBackupError.conflict }
        }
        var conversations=Dictionary(uniqueKeysWithValues: try c.fetch(FetchDescriptor<VoiceConversation>()).map {($0.id,$0)})
        for table in SupabaseRecord.tables {
            for r in records where r.table == table && existing[r.identity] == nil {
                switch table {
                case "journal_entries":
                    let d=try r.decode(JournalBackup.self)
                    guard d.dayKey == r.record_key else { throw SupabaseBackupError.invalidRecord }
                    try d.restore(c)
                case "daily_findings":
                    let d=try r.decode(FindingBackup.self)
                    let f=AIFinding(dayKey:r.record_key,date:d.date,payload:FindingPayload(health:d.health,wealth:d.wealth,mood:d.mood,time:d.time))
                    f.createdAt=d.createdAt; f.sourceUpdatedAt=d.sourceUpdatedAt; c.insert(f)
                case "conversations":
                    let d=try r.decode(ConversationBackup.self)
                    guard d.id.uuidString == r.record_key else { throw SupabaseBackupError.invalidRecord }
                    let s=VoiceConversation(date:d.startedAt); s.id=d.id; s.date=d.date; s.endedAt=d.endedAt
                    s.state=d.state; s.closeConfirmed=d.closeConfirmed; s.applied=d.applied; s.isJournalSession=d.isJournalSession
                    s.failure=d.failure; s.remoteID=d.remoteID; s.nextSequence=d.nextSequence; s.durationSeconds=d.durationSeconds
                    s.recoveredUserWords=d.recoveredUserWords; s.audioName="" // Audio was never uploaded.
                    c.insert(s); conversations[s.id]=s
                case "transcript_fragments":
                    let d=try r.decode(FragmentBackup.self)
                    guard let s=conversations[d.conversationID], d.id == r.record_key, d.conversationID.uuidString == r.conversation_key else { throw SupabaseBackupError.invalidRecord }
                    let f=VoiceTranscriptFragment(conversation:s,eventID:"restored",speaker:d.speaker,text:d.text,startMS:d.startMS,endMS:d.endMS)
                    f.id=d.id; f.sequence=d.sequence; f.receivedAt=d.receivedAt; c.insert(f)
                case "journal_contributions":
                    let d=try r.decode(ContributionBackup.self)
                    guard let s=conversations[d.conversationID], d.conversationID.uuidString == r.record_key else { throw SupabaseBackupError.invalidRecord }
                    let receipt=VoiceJournalContribution(conversation:s,sections:d.sections,userWords:d.userWords)
                    receipt.dayKey=d.dayKey; receipt.createdAt=d.createdAt; c.insert(receipt)
                default: throw SupabaseBackupError.invalidRecord
                }
            }
        }
        try c.save()
    }
}

enum SupabaseBackupError: LocalizedError {
    case conflict, invalidRecord, differentOwner, configuration
    var errorDescription: String? {
        switch self {
        case .conflict: "Local and cloud records differ. Both copies are kept; resolve the difference before syncing."
        case .invalidRecord: "The backup contains an invalid record. Nothing was replaced."
        case .differentOwner: "This local journal belongs to another signed-in account. Sign in with its original account."
        case .configuration: "Supabase is not configured."
        }
    }
}
