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

    init(date: Date = .now) {
        id = UUID()
        self.date = DateKeys.startOfDay(for: date)
        startedAt = date
    }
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
        endMS: Double? = nil
    ) {
        id = conversation.id.uuidString + ":" + eventID
        conversationID = conversation.id
        sequence = conversation.nextSequence
        self.speaker = speaker
        self.text = text
        self.startMS = startMS
        self.endMS = endMS
        receivedAt = .now
    }
}

@Model
final class VoiceJournalContribution {
    @Attribute(.unique) var conversationID: UUID
    var dayKey: String
    var createdAt: Date
    var sections: Data
    var userWords: String

    init(conversation: VoiceConversation, sections: Data, userWords: String) {
        conversationID = conversation.id
        dayKey = DateKeys.dayKey(for: conversation.date)
        createdAt = .now
        self.sections = sections
        self.userWords = userWords
    }
}

enum VoiceDatabase {
    static var schema: Schema {
        Schema([
            DailyEntry.self, AIFinding.self, JournalRecordingDraft.self,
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
    static func fragments(for conversation: VoiceConversation, context: ModelContext) throws
        -> [VoiceTranscriptFragment]
    {
        let id = conversation.id
        return try context.fetch(
            FetchDescriptor<VoiceTranscriptFragment>(
                predicate: #Predicate { $0.conversationID == id }, sortBy: [SortDescriptor(\.sequence)])
        )
        .sorted { left, right in
            if let a = left.startMS, let b = right.startMS, a != b { return a < b }
            return left.sequence < right.sequence
        }
    }

    static func userWords(for conversation: VoiceConversation, context: ModelContext) throws -> String {
        if let recovered = conversation.recoveredUserWords { return recovered }
        return try fragments(for: conversation, context: context).filter { $0.speaker == "user" }.map(\.text).joined()
    }

    static func receive(_ fragment: VoiceTranscriptFragment, conversation: VoiceConversation, context: ModelContext)
        throws
    {
        let id = fragment.id
        guard
            try context.fetchCount(FetchDescriptor<VoiceTranscriptFragment>(predicate: #Predicate { $0.id == id })) == 0
        else { return }
        context.insert(fragment)
        conversation.nextSequence += 1
        try context.save()
    }

    /// The contribution receipt, day update, and processed marker commit together.
    static func apply(_ sections: VoiceJournalSections, conversation: VoiceConversation, context: ModelContext, now: Date = .now) throws
        -> DailyEntry
    {
        let key = DateKeys.dayKey(for: conversation.date)
        let existing = try context.fetch(FetchDescriptor<DailyEntry>(predicate: #Predicate { $0.dayKey == key })).first
        if conversation.applied, let existing { return existing }
        guard DateEditPolicy.isEditable(conversation.date, now: now) else {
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
        let sourced = try withSources(sections, conversation: conversation, context: context)
        let entry = existing ?? DailyEntry(date: conversation.date)
        if existing == nil { context.insert(entry) }
        let org = sections.organization
        if let value = org.wakeUp { entry.wakeUp = value.value }
        if let value = org.bedtime { entry.bedtime = value.value }
        if let value = org.studyHours { entry.studyHours = value.value }
        if let value = org.workHours { entry.workHours = value.value }
        if let rating = sections.rating { entry.rating = Int(rating.value) }
        entry.didRight = append(entry.didRight, org.didRight?.value)
        entry.didWrong = append(entry.didWrong, org.didWrong?.value)
        entry.learned = append(entry.learned, org.learned?.value)
        entry.forTomorrow = append(entry.forTomorrow, org.forTomorrow?.value)
        entry.journal = append(entry.journal, sections.journal?.value)
        entry.updatedAt = .now
        entry.needsCloudSync = true
        let receipt = VoiceJournalContribution(
            conversation: conversation, sections: try JSONEncoder().encode(sourced), userWords: words)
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

    private static func append(_ original: String, _ addition: String?) -> String {
        guard let addition, !addition.isEmpty else { return original }
        return original.isEmpty ? addition : original + "\n" + addition
    }

    private static func withSources(_ sections: VoiceJournalSections, conversation: VoiceConversation, context: ModelContext) throws -> VoiceJournalSections {
        var result = sections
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
