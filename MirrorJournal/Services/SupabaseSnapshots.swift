import Foundation
import CryptoKit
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
    static let cloudReadTables = ["journal_entries", "daily_findings", "session_conversations", "session_contributions"]
    static let readTables = tables + ["daily_conversations", "session_conversations", "session_contributions"]
    static func make<T: Encodable>(_ table: String, _ key: String, day: String? = nil, conversation: String? = nil, value: T) throws -> Self {
        let data = try JSONEncoder().encode(value)
        var payload = try JSONDecoder().decode([String: AnyJSON].self, from: data)
        if table == "journal_entries", payload["rating"] == nil { payload["rating"] = .null }
        return Self(table: table, record_key: key, day_key: day, conversation_key: conversation, payload: payload)
    }
    // An explicit unrated key must not enqueue unchanged historical snapshots.
    var comparablePayload: [String: AnyJSON] {
        var value = payload
        if table == "journal_entries", value["rating"] == .null { value.removeValue(forKey: "rating") }
        return value
    }
    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(payload))
    }
}

struct JournalBackup: Codable, Equatable {
    var typedSources: [TypedJournalSource]? = nil
    var wakeEditedAt: Date? = nil
    var sleepEditedAt: Date? = nil
    var dayKey: String
    var date: Date
    var wakeUp: String; var studyHours: String; var workHours: String
    var didRight: String; var learned: String; var forTomorrow: String; var journal: String
    var didWrong: String; var bedtime: String; var rating: Int?
    var ratingNumber: Double? = nil
    var updatedAt: Date; var archiveImportVersion: Int
    init(_ e: DailyEntry) throws {
        let sources = try TypedJournalSource.load(e.originalTypedSourcesData)
        typedSources = sources.isEmpty ? nil : sources
        wakeEditedAt=e.wakeEditedAt; sleepEditedAt=e.sleepEditedAt
        dayKey=e.dayKey; date=e.date; wakeUp=e.wakeUp; studyHours=e.studyHours; workHours=e.workHours
        didRight=e.didRight; learned=e.learned; forTomorrow=e.forTomorrow; journal=e.journal
        didWrong=e.didWrong; bedtime=e.bedtime; rating=e.rating; ratingNumber=e.ratingNumber; updatedAt=e.updatedAt; archiveImportVersion=e.archiveImportVersion
    }
    func restore(_ c: ModelContext, calendar: Calendar = .current) throws {
        guard DateKeys.isValidDayKey(dayKey), date.timeIntervalSinceReferenceDate.isFinite, rating == nil || (0...5).contains(rating!) else { throw SupabaseBackupError.invalidRecord }
        guard ratingNumber.map({ $0.isFinite }) ?? true else { throw SupabaseBackupError.invalidRecord }
        let e=DailyEntry(date: date, calendar: calendar)
        e.originalTypedSourcesData = try typedSources.map { try JSONEncoder().encode($0) }
        _ = try TypedJournalSource.load(e.originalTypedSourcesData)
        e.dayKey=dayKey; e.date=date // Preserve both explicit identity and original absolute source timestamp.
        e.wakeEditedAt=wakeEditedAt; e.sleepEditedAt=sleepEditedAt
        e.wakeUp=wakeUp; e.studyHours=studyHours; e.workHours=workHours; e.didRight=didRight
        e.learned=learned; e.forTomorrow=forTomorrow; e.journal=journal; e.didWrong=didWrong
        e.bedtime=bedtime; e.rating=rating; e.ratingNumber=ratingNumber; e.updatedAt=updatedAt; e.archiveImportVersion=archiveImportVersion
        e.needsCloudSync=true; c.insert(e)
    }
}
struct FindingBackup: Codable {
    var connection: String? = nil
    var health: String; var wealth: String; var mood: String; var time: String
    var date: Date; var createdAt: Date; var sourceUpdatedAt: Date?
    var hwmt: HWMT.State? = nil
    init(_ f: AIFinding) throws {
        connection=f.connection
        health=f.health; wealth=f.wealth; mood=f.mood; time=f.time; date=f.date; createdAt=f.createdAt; sourceUpdatedAt=f.sourceUpdatedAt
        if let data=f.hwmtState {
            var value=try JSONDecoder().decode(HWMT.State.self,from:data)
            value.pending=nil; value.heldJobs=[] // Private prompt snapshots are not uploaded.
            hwmt=value
        }
    }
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
    var sourceRevision: Int?
    init(_ r: VoiceJournalContribution) throws {
        conversationID=r.conversationID; dayKey=r.dayKey; createdAt=r.createdAt; sections=r.sections; userWords=r.userWords
        sourceRevision = nil
        // Historical sections were opaque backup bytes; do not newly require their modern schema.
        if let object = try? JSONSerialization.jsonObject(with: r.sections) as? [String: Any],
           object["sourceKind"] as? String == "fullTranscript" {
            let parsed = try JSONDecoder().decode(VoiceJournalSections.self, from: r.sections)
            guard let revision = parsed.organizationSourceRevision, revision > 0 else { throw SupabaseBackupError.invalidRecord }
            sourceRevision = revision
        }
    }
}

@MainActor enum SupabaseSnapshots {
    /// Full is the lossless restore/conflict contract; narrow modes never construct excluded raw rows.
    enum CaptureSelection {
        case full, activeBackup, contributionReceipts
        var includesJournal: Bool {self != .contributionReceipts}
        var includesRaw: Bool {self == .full}
    }
    struct CaptureReport {
        var records: [SupabaseRecord]
        var heldConversationIDs: Set<UUID>
    }
    static func capture(_ context: ModelContext, includeLocalOnly: Bool = false, calendar: Calendar = .current) throws -> [SupabaseRecord] {
        let report = try captureWithDayHolds(context, includeLocalOnly: includeLocalOnly, calendar: calendar)
        guard includeLocalOnly || report.heldConversationIDs.isEmpty else { throw SupabaseBackupError.unresolvedDayIdentity }
        return report.records
    }

    /// Unknown legacy days are held without starving unrelated journal or newly pinned conversation uploads.
    static func captureWithDayHolds(_ context: ModelContext, includeLocalOnly: Bool = false, calendar: Calendar = .current,
                                    selection: CaptureSelection = .full) throws -> CaptureReport {
        var records: [SupabaseRecord] = []
        if selection.includesJournal {
            for e in try context.fetch(FetchDescriptor<DailyEntry>(sortBy: [SortDescriptor(\.date)])) {
                if selection == .activeBackup && e.documentImportCloudHold { continue }
                records.append(try .make("journal_entries", e.dayKey, day: e.dayKey, value: JournalBackup(e)))
            }
            for f in try context.fetch(FetchDescriptor<AIFinding>()) {
                records.append(try .make("daily_findings", f.dayKey, day: f.dayKey, value: try FindingBackup(f)))
            }
        }
        // Day validation and receipt eligibility still include every relevant conversation,
        // even when its legacy payload is intentionally absent from active uploads.
        // Old development conversations remain local; only real journaling is backed up.
        let conversations = try context.fetch(FetchDescriptor<VoiceConversation>()).filter { includeLocalOnly || $0.isJournalSession }
        var ids = Set<UUID>(), held = Set<UUID>(), establishedPin = false
        for conversation in conversations {
            let before = conversation.journalDayKey
            do {
                let key = try VoiceConversationStore.resolveDayKey(for: conversation, context: context, establishPin: !includeLocalOnly)
                establishedPin = establishedPin || before != conversation.journalDayKey
                if selection.includesRaw {records.append(try .make("conversations", conversation.id.uuidString, day: key, value: ConversationBackup(conversation)))}
                ids.insert(conversation.id)
            } catch is VoiceConversationStore.DayIdentityError {
                held.insert(conversation.id)
                if includeLocalOnly {
                    if selection.includesRaw {records.append(try .make("conversations", conversation.id.uuidString, day: nil, value: ConversationBackup(conversation)))}
                    ids.insert(conversation.id)
                }
            }
        }
        if selection.includesRaw {
            for f in try context.fetch(FetchDescriptor<VoiceTranscriptFragment>(sortBy: [SortDescriptor(\.sequence)])) where includeLocalOnly || ids.contains(f.conversationID) {
                records.append(try .make("transcript_fragments", f.id, conversation:f.conversationID.uuidString, value: FragmentBackup(f)))
            }
        }
        for r in try context.fetch(FetchDescriptor<VoiceJournalContribution>()) where includeLocalOnly || ids.contains(r.conversationID) {
            records.append(try .make("journal_contributions", r.conversationID.uuidString, day:r.dayKey, conversation:r.conversationID.uuidString, value: ContributionBackup(r)))
        }
        // Conflict-only capture runs in a separate restore transaction; never save it before all checks succeed.
        if establishedPin && !includeLocalOnly { try context.save() }
        return CaptureReport(records: records, heldConversationIDs: held)
    }

    /// Validate even identical-payload replays: envelope metadata participates in remote receipt identity.
    private static func validateRestoreEnvelope(_ record: SupabaseRecord) throws {
        switch record.table {
        case "journal_entries":
            let value = try record.decode(JournalBackup.self)
            guard DateKeys.isValidDayKey(value.dayKey), record.record_key == value.dayKey,
                  record.day_key == value.dayKey, record.conversation_key == nil else { throw SupabaseBackupError.invalidRecord }
        case "daily_findings":
            let value = try record.decode(FindingBackup.self)
            if let state=value.hwmt { try HWMT.validateBackup(state, day:record.record_key, payload:.init(health:value.health,wealth:value.wealth,mood:value.mood,time:value.time,connection:value.connection)) }
            guard DateKeys.isValidDayKey(record.record_key), record.day_key == record.record_key,
                  record.conversation_key == nil else { throw SupabaseBackupError.invalidRecord }
        case "conversations":
            let value = try record.decode(ConversationBackup.self)
            guard value.id.uuidString == record.record_key, let day = record.day_key,
                  DateKeys.isValidDayKey(day), record.conversation_key == nil else { throw SupabaseBackupError.invalidRecord }
        case "transcript_fragments":
            let value = try record.decode(FragmentBackup.self)
            guard value.id == record.record_key, value.conversationID.uuidString == record.conversation_key else { throw SupabaseBackupError.invalidRecord }
        case "journal_contributions":
            let value = try record.decode(ContributionBackup.self)
            guard value.conversationID.uuidString == record.record_key,
                  record.conversation_key == record.record_key, DateKeys.isValidDayKey(value.dayKey),
                  record.day_key == value.dayKey else { throw SupabaseBackupError.invalidRecord }
        default: throw SupabaseBackupError.invalidRecord
        }
    }

    struct DayIdentityCandidate: Identifiable, Equatable {
        var id: UUID
        var dayKey: String
        var payloadDigest: String
    }
    struct DayIdentityReview: Equatable {
        var candidates: [DayIdentityCandidate]
        var heldConversationIDs: Set<UUID>
        var unresolvedConversationIDs: Set<UUID> { heldConversationIDs.subtracting(candidates.map(\.id)) }
    }

    /// Narrow review only: unrelated journal/finding values are not imported or conflict-bypassed.
    static func previewDayIdentities(_ records: [SupabaseRecord], container: ModelContainer) throws -> DayIdentityReview {
        let context = ModelContext(container); context.autosaveEnabled = false
        defer { context.rollback() }
        return try dayIdentityReview(records, context: context)
    }

    /// Rechecks reviewed evidence, then changes only verified local pins. No cloud receipts or text are imported.
    static func reconcileDayIdentities(_ records: [SupabaseRecord], container: ModelContainer,
                                      expectedCandidates: [DayIdentityCandidate]? = nil) throws -> DayIdentityReview {
        let context = ModelContext(container); context.autosaveEnabled = false
        do {
            let review = try dayIdentityReview(records, context: context)
            if let expectedCandidates, expectedCandidates != review.candidates { throw SupabaseBackupError.conflict }
            // An isolated save must not leave a cached main-context nil pin that can be re-derived incorrectly.
            // Validate the live cached metadata too; don't rollback or save unrelated pending editor changes.
            let main = container.mainContext
            let cached = Dictionary(uniqueKeysWithValues: try main.fetch(FetchDescriptor<VoiceConversation>()).map { ($0.id, $0) })
            var confirmed: [(VoiceConversation, String)] = []
            for candidate in review.candidates {
                guard let local = cached[candidate.id], local.isJournalSession,
                      let remote = records.first(where: { $0.table == "conversations" && $0.record_key == candidate.id.uuidString }) else { throw SupabaseBackupError.conflict }
                let payload = try SupabaseRecord.make("conversations", candidate.id.uuidString, value: ConversationBackup(local)).payload
                guard payload == remote.payload else { throw SupabaseBackupError.conflict }
                let previous = local.journalDayKey
                do {
                    try VoiceConversationStore.pinDayKey(candidate.dayKey, for: local, context: main)
                    local.journalDayKey = previous
                } catch {
                    local.journalDayKey = previous
                    throw error
                }
                confirmed.append((local, candidate.dayKey))
            }
            try context.save()
            // Only these verified fields are mirrored after the atomic isolated save succeeds.
            for (local, key) in confirmed { local.journalDayKey = key }
            return review
        } catch {
            context.rollback()
            throw error
        }
    }

    private static func dayIdentityReview(_ records: [SupabaseRecord], context: ModelContext) throws -> DayIdentityReview {
        let local = try context.fetch(FetchDescriptor<VoiceConversation>()).filter(\.isJournalSession)
        var held = Set<UUID>()
        for conversation in local {
            do { _ = try VoiceConversationStore.resolveDayKey(for: conversation, context: context, establishPin: false) }
            catch is VoiceConversationStore.DayIdentityError { held.insert(conversation.id) }
        }
        // Only evidence addressing held local UUIDs is in scope. This is not a general conflict-ignoring restore.
        let evidence = records.filter { record in
            guard record.table == "conversations" || record.table == "journal_contributions" else { return false }
            return UUID(uuidString: record.record_key).map(held.contains) == true
                || record.conversation_key.flatMap(UUID.init(uuidString:)).map(held.contains) == true
        }
        guard Set(evidence.map(\.identity)).count == evidence.count else { throw SupabaseBackupError.invalidRecord }
        for record in evidence { try validateRestoreEnvelope(record) }
        var candidates: [DayIdentityCandidate] = []
        for conversation in local.filter({ held.contains($0.id) }).sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            let id = conversation.id
            guard let remote = evidence.first(where: { $0.table == "conversations" && $0.record_key == id.uuidString }),
                  let key = remote.day_key else { continue }
            let localPayload = try SupabaseRecord.make("conversations", id.uuidString, value: ConversationBackup(conversation)).payload
            guard localPayload == remote.payload else { throw SupabaseBackupError.conflict }
            let receipts = evidence.filter { $0.table == "journal_contributions" && $0.record_key == id.uuidString }
            guard receipts.allSatisfy({ $0.day_key == key }) else { throw SupabaseBackupError.conflict }
            let localReceipts = try context.fetch(FetchDescriptor<VoiceJournalContribution>(predicate: #Predicate { $0.conversationID == id }))
            for receipt in receipts {
                if let previous = localReceipts.first {
                    let payload = try SupabaseRecord.make("journal_contributions", id.uuidString, value: ContributionBackup(previous)).payload
                    guard payload == receipt.payload else { throw SupabaseBackupError.conflict }
                }
            }
            try VoiceConversationStore.pinDayKey(key, for: conversation, context: context)
            var fingerprint = [remote] + receipts
            for index in fingerprint.indices { fingerprint[index].expected_revision = 0 }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let digest = SHA256.hash(data: try encoder.encode(fingerprint)).map { String(format: "%02x", $0) }.joined()
            candidates.append(DayIdentityCandidate(id: id, dayKey: key, payloadDigest: digest))
        }
        return DayIdentityReview(candidates: candidates, heldConversationIDs: held)
    }

    /// Missing-only restoration, all-or-nothing. Never merges across accounts or overwrites an existing local record.
    static func restore(_ records: [SupabaseRecord], container: ModelContainer, calendar: Calendar = .current) throws {
        let compact = try records.filter { $0.table == "session_conversations" }.map { try $0.decode(StoredConversation.self) }
        var records = try DailyConversationBridge.normalize(records, requireComplete: true).records
        if !compact.isEmpty {
            // A same-phone restore must preserve original caption IDs, recovery choices and receipts.
            // Compare assembled speaker/text/timing, then retain local evidence rather than inserting
            // turn-sized cloud projections beside the original event-sized pieces.
            let localContext = ModelContext(container); localContext.autosaveEnabled = false
            let local = try capture(localContext, includeLocalOnly: true)
            for session in compact {
                guard let metadata = local.first(where: { $0.table == "conversations" && $0.record_key.lowercased() == session.conversationID.lowercased() }) else { continue }
                let original = try metadata.decode(ConversationBackup.self)
                guard metadata.day_key == session.dayKey, original.startedAt == session.startedAt else { throw SupabaseBackupError.conflict }
                let fragments = try local.filter { $0.table == "transcript_fragments" && $0.conversation_key == metadata.record_key }.map { try $0.decode(FragmentBackup.self) }.sorted {
                    let a = $0.startMS ?? Double($0.sequence), b = $1.startMS ?? Double($1.sequence)
                    return a == b ? $0.sequence < $1.sequence : a < b
                }
                var groups: [[FragmentBackup]] = []
                for piece in fragments {
                    if groups.last?.last?.speaker == piece.speaker { groups[groups.count - 1].append(piece) }
                    else { groups.append([piece]) }
                }
                if let package = session.transcriptPackage {
                    let localTalk = try localContext.fetch(FetchDescriptor<VoiceConversation>()).first { $0.id == original.id }
                    let saved = try localTalk?.hwmtRestoredSession.map { try JSONDecoder().decode(StoredConversation.self, from: $0) }
                    let localScript = groups.map { ($0[0].speaker == "user" ? "User: " : "Assistant: ") + $0.map(\.text).joined() }.joined(separator: "\n")
                    if let offset = package.recoveryStartUTF8 {
                        let live = offset == 0 ? "" : String(decoding: package.transcript.utf8.prefix(offset - 1), as: UTF8.self)
                        let recovered = String(decoding: package.transcript.utf8.dropFirst(offset), as: UTF8.self)
                        guard saved?.transcriptPackage == package || original.recoveredUserWords == recovered else { throw SupabaseBackupError.conflict }
                        let restoredProjection = groups.count == session.turns.count && zip(groups, session.turns).allSatisfy { group,turn in group[0].speaker == turn.speaker && group.map(\.text).joined() == turn.text }
                        guard localScript == live || restoredProjection else { throw SupabaseBackupError.conflict }
                    } else { guard localScript == package.transcript else { throw SupabaseBackupError.conflict } }
                } else {
                    guard groups.count == session.turns.count else { throw SupabaseBackupError.conflict }
                    for (group, turn) in zip(groups, session.turns) {
                        guard group[0].speaker == turn.speaker, group.map(\.text).joined() == turn.text,
                              group.compactMap(\.startMS).min() == turn.startMS, group.compactMap(\.endMS).max() == turn.endMS else { throw SupabaseBackupError.conflict }
                    }
                }
                records.removeAll { ($0.table == "conversations" && $0.record_key.lowercased() == session.conversationID.lowercased()) || ($0.table == "transcript_fragments" && $0.conversation_key?.lowercased() == session.conversationID.lowercased()) }
                records.append(metadata)
                records += local.filter { $0.table == "transcript_fragments" && $0.conversation_key == metadata.record_key }
            }
        }
        for record in records { try validateRestoreEnvelope(record) }
        let c=ModelContext(container); c.autosaveEnabled=false
        // Local-only development/held records are protected too; @unique must never silently upsert them.
        let existing=Dictionary(uniqueKeysWithValues: try capture(c, includeLocalOnly: true, calendar: calendar).map { ($0.identity,$0.comparablePayload) })
        for r in records {
            if let prior=existing[r.identity], prior != r.comparablePayload { throw SupabaseBackupError.conflict }
        }
        var conversations=Dictionary(uniqueKeysWithValues: try c.fetch(FetchDescriptor<VoiceConversation>()).map {($0.id,$0)})
        for r in records where r.table == "conversations" {
            let payload = try r.decode(ConversationBackup.self)
            guard payload.id.uuidString == r.record_key, let day = r.day_key, DateKeys.isValidDayKey(day) else { throw SupabaseBackupError.invalidRecord }
            if let local = conversations[payload.id] { try VoiceConversationStore.pinDayKey(day, for: local, context: c) }
        }
        for table in SupabaseRecord.tables {
            for r in records where r.table == table && existing[r.identity] == nil {
                switch table {
                case "journal_entries":
                    let d=try r.decode(JournalBackup.self)
                    guard d.dayKey == r.record_key else { throw SupabaseBackupError.invalidRecord }
                    guard r.day_key == d.dayKey else { throw SupabaseBackupError.invalidRecord }
                    try d.restore(c, calendar: calendar)
                case "daily_findings":
                    let d=try r.decode(FindingBackup.self)
                    let f=AIFinding(dayKey:r.record_key,date:d.date,payload:FindingPayload(health:d.health,wealth:d.wealth,mood:d.mood,time:d.time,connection:d.connection))
                    f.createdAt=d.createdAt; f.sourceUpdatedAt=d.sourceUpdatedAt
                    if let hwmt=d.hwmt { f.hwmtState=try JSONEncoder().encode(hwmt) }; c.insert(f)
                case "conversations":
                    let d=try r.decode(ConversationBackup.self)
                    guard d.id.uuidString == r.record_key, let day = r.day_key, DateKeys.isValidDayKey(day) else { throw SupabaseBackupError.invalidRecord }
                    let s=VoiceConversation(date:d.startedAt); s.id=d.id; s.date=d.date; s.endedAt=d.endedAt
                    s.state=d.state; s.closeConfirmed=d.closeConfirmed; s.applied=d.applied; s.isJournalSession=d.isJournalSession
                    s.failure=d.failure; s.remoteID=d.remoteID; s.nextSequence=d.nextSequence; s.durationSeconds=d.durationSeconds
                    s.recoveredUserWords=d.recoveredUserWords; s.audioName="" // Audio was never uploaded.
                    s.journalDayKey=nil // Discard only the detached initializer's guessed pin; use the validated original envelope.
                    try VoiceConversationStore.pinDayKey(day, for: s, context: c)
                    c.insert(s); conversations[s.id]=s
                case "transcript_fragments":
                    let d=try r.decode(FragmentBackup.self)
                    guard let s=conversations[d.conversationID], d.id == r.record_key, d.conversationID.uuidString == r.conversation_key else { throw SupabaseBackupError.invalidRecord }
                    let f=VoiceTranscriptFragment(conversation:s,eventID:"restored",speaker:d.speaker,text:d.text,startMS:d.startMS,endMS:d.endMS)
                    f.id=d.id; f.sequence=d.sequence; f.receivedAt=d.receivedAt; c.insert(f)
                case "journal_contributions":
                    let d=try r.decode(ContributionBackup.self)
                    guard let s=conversations[d.conversationID], d.conversationID.uuidString == r.record_key else { throw SupabaseBackupError.invalidRecord }
                    guard r.day_key == d.dayKey, r.conversation_key == s.id.uuidString, DateKeys.isValidDayKey(d.dayKey) else { throw SupabaseBackupError.invalidRecord }
                    try VoiceConversationStore.pinDayKey(d.dayKey, for: s, context: c)
                    let receipt=VoiceJournalContribution(conversation:s,sections:d.sections,userWords:d.userWords,dayKey:d.dayKey)
                    receipt.dayKey=d.dayKey; receipt.createdAt=d.createdAt; c.insert(receipt)
                default: throw SupabaseBackupError.invalidRecord
                }
            }
        }
        for raw in compact {
            try raw.validate()
            guard let id=UUID(uuidString:raw.conversationID), let talk=conversations[id] else { throw SupabaseBackupError.invalidRecord }
            talk.hwmtRestoredSession=try JSONEncoder().encode(raw)
        }
        try c.save()
    }
}

enum SupabaseBackupError: LocalizedError {
    case conflict, invalidRecord, differentOwner, configuration, unresolvedDayIdentity
    var errorDescription: String? {
        switch self {
        case .conflict: "Local and cloud records differ. Both copies are kept; resolve the difference before syncing."
        case .invalidRecord: "The backup contains an invalid record. Nothing was replaced."
        case .differentOwner: "This local journal belongs to another signed-in account. Sign in with its original account."
        case .configuration: "Supabase is not configured."
        case .unresolvedDayIdentity: "Some older conversations have no verified journal day. They remain on this phone for review; backup is incomplete."
        }
    }
}
