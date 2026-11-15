import Foundation

enum JournalReadRequest { case day(String), session(UUID) }

/// A read-only, versioned response. Journal/findings are always scoped to `day`, even
/// when dialogue is narrowed to one session. No local outbox completeness is implied.
struct JournalReadResult: Codable {
    struct Turn: Codable, Equatable {
        var ordinal: Int
        var speaker: String
        var text: String
        var startMS: Double?
        var endMS: Double?
    }
    struct Session: Codable {
        var id: String
        var source: String
        var revision: Int?
        var state: String
        var closeConfirmed: Bool
        var organizationConfirmed: Bool
        var turns: [Turn]
        var transcript: String? = nil
    }
    var version = 1
    var day: String
    var selectedSessionID: String?
    var sessions: [Session]
    var journal: [DayMemorySource]
    var findings: [DayMemorySource]
    var sources: [DayMemorySource]
    var issues: [String]
    var localPendingState = "unknown; this response describes saved cloud data, not unsent phone changes"
    var consistency = "bounded multi-request read; not a transactional snapshot across tables"

    init(memory: DayMemory, sessionID: UUID? = nil) throws {
        guard DateKeys.isValidDayKey(memory.day) else { throw SupabaseBackupError.invalidRecord }
        let normalized = try DailyConversationBridge.normalize(memory.records)
        var records=normalized.records
        let allSessions=records.filter { $0.table == "conversations" }
        if let sessionID {
            guard allSessions.contains(where: { UUID(uuidString:$0.record_key) == sessionID }) else { throw SupabaseBackupError.invalidRecord }
            records.removeAll { row in
                if row.table == "conversations" { return UUID(uuidString:row.record_key) != sessionID }
                if ["transcript_fragments","journal_contributions"].contains(row.table) { return UUID(uuidString:row.conversation_key ?? "") != sessionID }
                return false
            }
        }
        day=memory.day; selectedSessionID=sessionID?.uuidString
        sessions=[]
        var sessionRows:[(row:SupabaseRecord,value:ConversationBackup)]=[]
        for row in records where row.table == "conversations" { sessionRows.append((row,try row.decode(ConversationBackup.self))) }
        sessionRows.sort { left,right in
            if left.value.startedAt != right.value.startedAt { return left.value.startedAt < right.value.startedAt }
            return left.row.record_key < right.row.record_key
        }
        for (row,value) in sessionRows {
            guard row.day_key == day, UUID(uuidString:row.record_key) == value.id else { throw SupabaseBackupError.invalidRecord }
            let compact=try memory.records.first(where: { $0.table == "session_conversations" && UUID(uuidString:$0.record_key) == value.id })?.decode(StoredConversation.self)
            var turns:[Turn]=[]
            if let compact {
                turns=compact.turns.enumerated().map { Turn(ordinal:$0.offset,speaker:$0.element.speaker,text:$0.element.text,startMS:$0.element.startMS,endMS:$0.element.endMS) }
            } else {
                let pieces=try records.filter { $0.table == "transcript_fragments" && UUID(uuidString:$0.conversation_key ?? "") == value.id }.map { try $0.decode(FragmentBackup.self) }.sorted {
                    let a=$0.startMS ?? Double($0.sequence),b=$1.startMS ?? Double($1.sequence)
                    return a == b ? $0.sequence < $1.sequence : a < b
                }
                guard pieces.allSatisfy({ $0.conversationID == value.id && ["user","assistant"].contains($0.speaker) }),
                      Set(pieces.map(\.sequence)).count == pieces.count else { throw SupabaseBackupError.invalidRecord }
                for piece in pieces {
                    if turns.last?.speaker == piece.speaker {
                        let index=turns.count-1; turns[index].text += piece.text
                        turns[index].startMS=[turns[index].startMS,piece.startMS].compactMap{$0}.min()
                        turns[index].endMS=[turns[index].endMS,piece.endMS].compactMap{$0}.max()
                    } else { turns.append(Turn(ordinal:turns.count,speaker:piece.speaker,text:piece.text,startMS:piece.startMS,endMS:piece.endMS)) }
                }
            }
            sessions.append(Session(id:value.id.uuidString,source:compact == nil ? "legacy saved captions" : "compact session",
                revision:compact?.revision,state:compact?.state ?? value.state,closeConfirmed:value.closeConfirmed,
                organizationConfirmed:compact?.schemaVersion == 4 && value.applied,turns:turns,transcript:compact?.transcriptPackage?.transcript))
        }
        let evidence=DayMemory(day:day,records:records,issues:memory.issues + normalized.issues,absenceNotices:memory.absenceNotices).sources()
        sources=evidence.0
        for index in sessions.indices {
            let evidenceID="journal_contributions:" + sessions[index].id + ":userWords"
            sessions[index].organizationConfirmed = sessions[index].organizationConfirmed || evidence.0.contains { $0.id == evidenceID }
        }
        journal=evidence.0.filter { $0.id.hasPrefix("journal_entries:") }
        findings=evidence.0.filter { $0.id.hasPrefix("daily_findings:") }
        issues=Array(Set(evidence.1)).sorted()
    }
}
