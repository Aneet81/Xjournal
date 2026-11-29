import Foundation
import SwiftData

@Model
final class VoiceConversation {
    @Attribute(.unique) var id: UUID
    var date: Date
    var startedAt: Date
    var endedAt: Date?
    var state: String = "capturing"
    var closeConfirmed: Bool = false
    var applied: Bool = false
    var isJournalSession: Bool = false
    var failure: String?
    var remoteID: String?
    var audioName: String = ""
    var nextSequence: Int = 0
    var durationSeconds: Double = 0
    var recoveredUserWords: String? = nil
    // Local-only durable civil day. Nil for pre-pin stores; never included in ConversationBackup JSON.
    var journalDayKey: String? = nil
    // Original compact cloud IDs/revision retained for HWMT references after blank restore.
    var hwmtRestoredSession: Data? = nil

    init(date: Date = .now, calendar: Calendar = .current) {
        id = UUID()
        let normalizedDate = DateKeys.startOfDay(for: date, calendar: calendar)
        self.date = normalizedDate
        journalDayKey = DateKeys.dayKey(for: normalizedDate, calendar: calendar)
        startedAt = date
    }
}

// Read compatibility for already-saved recordings. This determines recovery evidence,
// never which journal organizer or account rules execute. No stored-model change.
extension VoiceConversation {
    var hasMicrophoneRecording: Bool { !audioName.hasPrefix("webrtc-captions-") }
}

@Model
final class VoiceTranscriptFragment {
    @Attribute(.unique) var id: String
    var conversationID: UUID
    var sequence: Int
    var speaker: String
    var text: String
    var startMS: Double?
    var endMS: Double?
    var receivedAt: Date

    init(
        conversation: VoiceConversation, eventID: String, speaker: String, text: String, startMS: Double? = nil,
        endMS: Double? = nil, receivedAt: Date = .now
    ) {
        id = conversation.id.uuidString + ":" + eventID
        conversationID = conversation.id
        sequence = conversation.nextSequence
        self.speaker = speaker
        self.text = text
        self.startMS = startMS
        self.endMS = endMS
        self.receivedAt = receivedAt
    }
}

@Model
final class VoiceJournalContribution {
    @Attribute(.unique) var conversationID: UUID
    var dayKey: String
    var createdAt: Date
    var sections: Data
    var userWords: String

    init(conversation: VoiceConversation, sections: Data, userWords: String, dayKey: String? = nil) {
        conversationID = conversation.id
        self.dayKey = dayKey ?? conversation.journalDayKey ?? "" // Unverified legacy source must be resolved before production insertion.
        createdAt = .now
        self.sections = sections
        self.userWords = userWords
    }
}

enum VoiceDatabase {
    static var schema: Schema {
        Schema([
            DailyEntry.self, AIFinding.self, JournalRecordingDraft.self, OfflineRecording.self,
            VoiceConversation.self, VoiceTranscriptFragment.self, VoiceJournalContribution.self,
        ])
    }
}

struct VoiceJournalSections: Codable, Equatable {
    var organization: JournalOrganization
    var rating: JournalOrganization.Item?
    var journal: JournalOrganization.Item?
    // Stored in the existing receipt JSON; optional so older receipts still decode without migration.
    var evidenceBySection: [String: [String]]? = nil
    var fragmentIDsBySection: [String: [String]]? = nil
    var sourceKind: String? = nil
    var organizationSourceRevision: Int? = nil
    // A reversible projection checkpoint, not model-generated journal content.
    var dailyProjection: DailyJournalProjection? = nil
    var organizationOperations: [VoiceOrganizationOperation]? = nil

    var items: [String: JournalOrganization.Item] {
        let values: [String: JournalOrganization.Item?] = [
            "wakeUp": organization.wakeUp, "studyHours": organization.studyHours,
            "workHours": organization.workHours, "didRight": organization.didRight,
            "learned": organization.learned, "forTomorrow": organization.forTomorrow,
            "didWrong": organization.didWrong, "bedtime": organization.bedtime,
            "rating": rating, "journal": journal,
        ]
        return values.compactMapValues { $0 }
    }

    mutating func set(_ item: JournalOrganization.Item, for name: String) {
        switch name {
        case "wakeUp": organization.wakeUp = item
        case "studyHours": organization.studyHours = item
        case "workHours": organization.workHours = item
        case "didRight": organization.didRight = item
        case "learned": organization.learned = item
        case "forTomorrow": organization.forTomorrow = item
        case "didWrong": organization.didWrong = item
        case "bedtime": organization.bedtime = item
        case "rating": rating = item
        case "journal": journal = item
        default: break
        }
    }

    func validate(userWords: String) throws {
        if sourceKind == "fullTranscript" { return } // Typed direct fields; no sentence/quote matching.
        try organization.validate(transcript: userWords)
        for quotes in (evidenceBySection ?? [:]).values {
            guard !quotes.isEmpty, quotes.allSatisfy({ !$0.isEmpty && userWords.contains($0) }) else {
                throw JournalRecordingError.message("A section's sources aren't supported by your words. Your conversation is kept.")
            }
        }
        if let journal {
            guard !journal.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                !journal.evidence.isEmpty, userWords.contains(journal.evidence)
            else {
                throw JournalRecordingError.message(
                    "The journal isn't supported by your words. Your conversation is saved.")
            }
        }
        if let rating {
            guard let number = Int(rating.value), (1...5).contains(number),
                !rating.evidence.isEmpty, userWords.contains(rating.evidence)
            else {
                throw JournalRecordingError.message(
                    "The rating isn't supported by your words. Your conversation is saved.")
            }
        }
    }
}

@MainActor
enum VoiceConversationStore {
    enum DayIdentityError: LocalizedError {
        case missing, conflicting, invalid
        var errorDescription: String? {
            switch self {
            case .missing: "This older talk has no verified journal day. It is kept locally for review."
            case .conflicting: "The talk has conflicting journal-day evidence. Original data is kept for review."
            case .invalid: "The talk has an invalid journal-day identity. Original data is kept for review."
            }
        }
    }

    private static func strongDayKeys(for conversation: VoiceConversation, context: ModelContext) throws -> Set<String> {
        let id = conversation.id
        var keys: [String] = conversation.journalDayKey.map { [$0] } ?? []
        keys += try context.fetch(FetchDescriptor<VoiceJournalContribution>(predicate: #Predicate { $0.conversationID == id })).map(\.dayKey)
        guard keys.allSatisfy(DateKeys.isValidDayKey) else { throw DayIdentityError.invalid }
        return Set(keys)
    }

    /// Strong pins/receipts take precedence. Exact-date entries are weak evidence and must be unique.
    /// Conflict-only capture does not promote a weak candidate before checking an incoming restore envelope.
    static func resolveDayKey(for conversation: VoiceConversation, context: ModelContext, establishPin: Bool = true) throws -> String {
        var keys = try strongDayKeys(for: conversation, context: context)
        if keys.isEmpty {
            let date = conversation.date
            let candidates = try context.fetch(FetchDescriptor<DailyEntry>(predicate: #Predicate { $0.date == date })).map(\.dayKey)
            guard candidates.allSatisfy(DateKeys.isValidDayKey) else { throw DayIdentityError.invalid }
            keys = Set(candidates)
        }
        guard keys.count == 1, let key = keys.first else {
            throw keys.isEmpty ? DayIdentityError.missing : DayIdentityError.conflicting
        }
        if establishPin { conversation.journalDayKey = key }
        return key
    }

    /// A validated restore envelope is strong identity; unrelated absolute-date entry collisions cannot override it.
    static func pinDayKey(_ key: String, for conversation: VoiceConversation, context: ModelContext) throws {
        guard DateKeys.isValidDayKey(key) else { throw DayIdentityError.invalid }
        let keys = try strongDayKeys(for: conversation, context: context)
        guard keys.isEmpty || keys == [key] else { throw DayIdentityError.conflicting }
        conversation.journalDayKey = key
    }

    static func fragments(for conversation: VoiceConversation, context: ModelContext) throws
        -> [VoiceTranscriptFragment]
    {
        let id = conversation.id
        return try context.fetch(
            FetchDescriptor<VoiceTranscriptFragment>(
                predicate: #Predicate { $0.conversationID == id }, sortBy: [SortDescriptor(\.sequence)])
        )
        .sorted { left, right in
            let a = left.startMS ?? Double(left.sequence), b = right.startMS ?? Double(right.sequence)
            if a != b { return a < b }
            return left.sequence < right.sequence
        }
    }

    static func userWords(for conversation: VoiceConversation, context: ModelContext) throws -> String {
        if let recovered = conversation.recoveredUserWords { return recovered }
        return try fragments(for: conversation, context: context).filter { $0.speaker == "user" }.map(\.text).joined()
    }

    static func receive(_ fragment: VoiceTranscriptFragment, conversation: VoiceConversation, context: ModelContext,
                        save: (ModelContext) throws -> Void = { try $0.save() }) throws
    {
        let id = fragment.id
        guard
            try context.fetchCount(FetchDescriptor<VoiceTranscriptFragment>(predicate: #Predicate { $0.id == id })) == 0
        else { return }
        context.insert(fragment)
        conversation.nextSequence += 1
        do { try save(context) } catch {
            context.rollback()
            throw error
        }
    }

    /// Atomically materialize a derived projection from immutable staged captions. Existing differences are held.
    static func materialize(_ pieces: [TurnPiece], conversation: VoiceConversation, context: ModelContext,
                            save: (ModelContext) throws -> Void = { try $0.save() }) throws {
        let ordered = pieces.sorted { $0.sequence < $1.sequence }
        let ids = ordered.map { conversation.id.uuidString + ":" + $0.id }
        guard conversation.isJournalSession, Set(ids).count == ordered.count,
              ordered.map(\.sequence) == Array(0..<ordered.count), conversation.nextSequence <= ordered.count else {
            throw JournalRecordingError.message("Saved caption identities need review. Existing text and the checkpoint are kept.")
        }
        let existing = try fragments(for: conversation, context: context)
        let expected = Dictionary(uniqueKeysWithValues: zip(ids, ordered))
        for fragment in existing {
            guard let piece = expected[fragment.id], fragment.sequence == piece.sequence,
                  fragment.speaker == piece.speaker, fragment.text == piece.text,
                  fragment.startMS == piece.startMS, fragment.endMS == piece.endMS,
                  fragment.receivedAt == piece.receivedAt else {
                throw JournalRecordingError.message("Local transcript and saved checkpoint differ. Both are kept; review is needed.")
            }
        }
        let existingIDs = Set(existing.map(\.id))
        let missing = zip(ids, ordered).filter { !existingIDs.contains($0.0) }
        guard missing.isEmpty || (!conversation.applied && conversation.state != "partiallySaved") else {
            throw JournalRecordingError.message("An organized transcript needs source review. Its journal and checkpoint are unchanged.")
        }
        guard !missing.isEmpty || conversation.nextSequence != ordered.count else { return }
        for (_, piece) in missing {
            let fragment = VoiceTranscriptFragment(conversation: conversation, eventID: piece.id,
                speaker: piece.speaker, text: piece.text, startMS: piece.startMS, endMS: piece.endMS, receivedAt: piece.receivedAt)
            fragment.sequence = piece.sequence
            context.insert(fragment)
        }
        conversation.nextSequence = ordered.count
        do { try save(context) } catch { context.rollback(); throw error }
    }

    /// The contribution receipt, day update, and processed marker commit together.
    static func apply(_ sections: VoiceJournalSections, conversation: VoiceConversation, context: ModelContext, now: Date = .now) throws
        -> DailyEntry
    {
        try VoiceOrganizationRecovery.requireKnownOrganization(conversation)
        let key = try resolveDayKey(for: conversation, context: context)
        let existing = try context.fetch(FetchDescriptor<DailyEntry>(predicate: #Predicate { $0.dayKey == key })).first
        if conversation.applied, let existing { return existing }
        guard DateEditPolicy.isEditable(dayKey: key, now: now) else {
            throw JournalRecordingError.message("This talk is kept locally, but its journal date is now read-only.")
        }
        guard conversation.endedAt != nil else {
            throw JournalRecordingError.message("Finish the conversation before updating the journal.")
        }
        let words = try userWords(for: conversation, context: context)
        guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw JournalRecordingError.message("No spoken words were received. Your audio is kept.")
        }
        try sections.validate(userWords: words)
        let id = conversation.id
        guard
            try context.fetchCount(
                FetchDescriptor<VoiceJournalContribution>(predicate: #Predicate { $0.conversationID == id })) == 0
        else {
            throw JournalRecordingError.message("This conversation already has a saved journal contribution.")
        }
        var sourced = try withSources(sections, conversation: conversation, context: context)
        guard let displayDate = DateKeys.date(forDayKey: key) else { throw DayIdentityError.invalid }
        let entry = existing ?? DailyEntry(date: displayDate)
        let receipts = try context.fetch(FetchDescriptor<VoiceJournalContribution>(predicate: #Predicate { $0.dayKey == key }))
            .sorted { $0.createdAt == $1.createdAt ? $0.conversationID.uuidString < $1.conversationID.uuidString : $0.createdAt < $1.createdAt }
        let sessions = try context.fetch(FetchDescriptor<VoiceConversation>())
        let starts = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0.startedAt) })
        let previous = try receipts.map { receipt in
            DailyJournalProjection.Part(id: receipt.conversationID.uuidString,
                startedAt: starts[receipt.conversationID] ?? receipt.createdAt,
                sections: try JSONDecoder().decode(VoiceJournalSections.self, from: receipt.sections))
        }
        let projection = DailyJournalProjection.make(current: entry, previous: previous,
            incoming: .init(id: conversation.id.uuidString, startedAt: conversation.startedAt, sections: sourced))
        sourced.dailyProjection = projection
        // Encode before mutating SwiftData; then one save commits every changed model.
        let encoded = try JSONEncoder().encode(sourced)
        if existing == nil { context.insert(entry) }
        for (name, path) in DailyJournalProjection.paths { entry[keyPath: path] = projection.rendered[name] ?? "" }
        entry.rating = projection.rendered["rating"].flatMap(Int.init)
        entry.ratingNumber = entry.rating == nil ? projection.rendered["rating"].flatMap(Double.init) : nil
        entry.updatedAt = now
        entry.needsCloudSync = true
        let receipt = VoiceJournalContribution(
            conversation: conversation, sections: encoded, userWords: words, dayKey: key)
        context.insert(receipt)
        conversation.applied = true
        conversation.state = "saved"
        conversation.failure = nil
        do { try context.save() } catch {
            context.rollback()
            throw error
        }
        return entry
    }

    static func withSources(_ sections: VoiceJournalSections, conversation: VoiceConversation, context: ModelContext) throws -> VoiceJournalSections {
        var result = sections
        if sections.sourceKind == "fullTranscript" { return result }
        let quotes = sections.evidenceBySection ?? sections.items.mapValues { [$0.evidence] }
        result.evidenceBySection = quotes
        result.sourceKind = conversation.recoveredUserWords == nil ? "transcriptFragments" : "recoveredAudio"
        result.fragmentIDsBySection = [:]
        // Recovered speech has its own stored text/audio source; never invent transcript fragment links.
        guard conversation.recoveredUserWords == nil else { return result }
        let parts = try fragments(for: conversation, context: context).filter { $0.speaker == "user" }
        let text = parts.map(\.text).joined() as NSString
        var offset = 0
        let ranges = parts.map { part -> (String, NSRange) in
            let length = (part.text as NSString).length
            defer { offset += length }
            return (part.id, NSRange(location: offset, length: length))
        }
        for (name, evidence) in quotes {
            var ids = Set<String>()
            for quote in evidence {
                var search = NSRange(location: 0, length: text.length)
                while search.length > 0 {
                    let match = text.range(of: quote, options: .literal, range: search)
                    guard match.location != NSNotFound else { break }
                    for (id, range) in ranges where NSIntersectionRange(match, range).length > 0 { ids.insert(id) }
                    search = NSRange(location: NSMaxRange(match), length: text.length - NSMaxRange(match))
                }
            }
            result.fragmentIDsBySection?[name] = ranges.map(\.0).filter { ids.contains($0) }
        }
        return result
    }
}

/// Rebuilds only machine-owned additions. A manual edit rebases that field, including an intentional clear.
struct DailyJournalProjection: Codable, Equatable {
    struct Part { let id: String; let startedAt: Date; let sections: VoiceJournalSections }
    var baseline: [String: String]
    var excluded: [String: [String]]
    var rendered: [String: String]
    var scalarNotBefore: [String: Date]? = nil
    static let reflective: Set<String> = ["journal", "learned", "didRight", "didWrong", "forTomorrow"]
    static let paths: [String: ReferenceWritableKeyPath<DailyEntry, String>] = [
        "wakeUp": \.wakeUp, "bedtime": \.bedtime, "studyHours": \.studyHours, "workHours": \.workHours,
        "journal": \.journal, "learned": \.learned, "didRight": \.didRight, "didWrong": \.didWrong, "forTomorrow": \.forTomorrow,
    ]

    @MainActor static func make(current: DailyEntry, previous: [Part], incoming: Part) -> Self {
        make(current: current, previous: previous, additions: [incoming], checkpoint: nil)
    }

    @MainActor static func make(current: DailyEntry, previous: [Part], additions: [Part], checkpoint: Self?, replacing: Set<String> = []) -> Self {
        var values = paths.mapValues { current[keyPath: $0] }
        values["rating"] = current.ratingText
        let seed = checkpoint ?? previous.last?.sections.dailyProjection
        var state = seed ?? Self(baseline: values, excluded: [:], rendered: values)
        let oldIDs = previous.map(\.id)
        if seed == nil {
            // Upgrade legacy receipts only when their exact suffix is still intact. Otherwise preserve the manual text.
            for name in values.keys {
                let additions = previous.compactMap { $0.sections.items[name]?.value }
                if reflective.contains(name), !additions.isEmpty {
                    let suffix = additions.joined(separator: "\n")
                    let text = values[name] ?? ""
                    if text == suffix { state.baseline[name] = "" }
                    else if text.hasSuffix("\n" + suffix) { state.baseline[name] = String(text.dropLast(suffix.count + 1)) }
                    else {
                        state.excluded[name] = oldIDs
                    }
                } else if !reflective.contains(name) {
                    let latest = previous.sorted(by: chronological).last(where: { $0.sections.items[name] != nil })
                    if latest?.sections.items[name]?.value == values[name] { state.baseline[name] = "" }
                    else {
                        state.excluded[name] = oldIDs
                        if !previous.isEmpty { state.scalarNotBefore = (state.scalarNotBefore ?? [:]).merging([name: current.updatedAt]) { _, new in new } }
                    }
                }
            }
        } else {
            for name in values.keys where values[name] != state.rendered[name] {
                state.baseline[name] = values[name]
                state.excluded[name] = oldIDs
                if !reflective.contains(name) { state.scalarNotBefore = (state.scalarNotBefore ?? [:]).merging([name: current.updatedAt]) { _, new in new } }
                // A delayed old session must not overwrite a later manual edit.
                state.excluded[name]?.append(contentsOf: additions.filter { $0.startedAt < current.updatedAt }.map(\.id))
            }
        }
        let parts = (previous.filter { !replacing.contains($0.id) } + additions).sorted(by: chronological)
        for name in values.keys {
            let additions = parts.filter {
                !(state.excluded[name] ?? []).contains($0.id)
                    && (reflective.contains(name) || $0.startedAt > (state.scalarNotBefore?[name] ?? .distantPast))
            }.compactMap { $0.sections.items[name]?.value }
            let base = state.baseline[name] ?? ""
            state.rendered[name] = reflective.contains(name)
                ? ([base] + additions).filter { !$0.isEmpty }.joined(separator: "\n")
                : (additions.last ?? base)
        }
        return state
    }

    private static func chronological(_ a: Part, _ b: Part) -> Bool {
        a.startedAt == b.startedAt ? a.id < b.id : a.startedAt < b.startedAt
    }
}
