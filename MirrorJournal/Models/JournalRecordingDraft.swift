import Foundation
import SwiftData

/// Saved separately from the day's committed entry; applying both is one transaction.
@Model
final class JournalRecordingDraft {
    @Attribute(.unique) var id: UUID
    var date: Date
    var transcript: String = ""
    var proposal: Data?
    var baselineUpdatedAt: Date
    var applied: Bool = false
    var audioNames: [String] = []

    init(entry: DailyEntry) {
        id = UUID()
        date = entry.date
        baselineUpdatedAt = entry.updatedAt
    }
}

struct JournalOrganization: Codable, Equatable, Sendable {
    struct Item: Codable, Equatable, Sendable {
        var value: String
        var evidence: String
    }
    var wakeUp: Item?
    var studyHours: Item?
    var workHours: Item?
    var didRight: Item?
    var learned: Item?
    var forTomorrow: Item?
    var didWrong: Item?
    var bedtime: Item?

    static let empty = Self()

    func validate(transcript: String) throws {
        for item in [wakeUp, studyHours, workHours, didRight, learned, forTomorrow, didWrong, bedtime].compactMap({ $0 }) {
            guard !item.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !item.evidence.isEmpty, transcript.contains(item.evidence) else {
                throw JournalRecordingError.message("A proposed section isn't supported by your words. Your recording is kept; try organizing again.")
            }
        }
    }
}

enum JournalRecordingError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { text } else { nil } }
}

@MainActor
enum JournalRecordingCommit {
    static func apply(_ draft: JournalRecordingDraft, organization: JournalOrganization, to entry: DailyEntry, context: ModelContext, now: Date = .now) throws {
        guard !draft.applied else { return }
        guard DateKeys.dayKey(for: draft.date) == entry.dayKey, DateEditPolicy.isEditable(draft.date, now: now) else {
            throw JournalRecordingError.message("This draft belongs to an older day. It is kept, but that day is read-only.")
        }
        guard entry.updatedAt == draft.baselineUpdatedAt else {
            throw JournalRecordingError.message("This day changed while you were recording. Read the latest entry and review again before saving.")
        }
        guard !draft.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw JournalRecordingError.message("There are no words to save yet.")
        }
        let old = (entry.wakeUp, entry.studyHours, entry.workHours, entry.didRight, entry.learned, entry.forTomorrow, entry.journal, entry.didWrong, entry.bedtime, entry.updatedAt, entry.needsCloudSync)
        if let item = organization.wakeUp { entry.wakeUp = item.value }
        if let item = organization.studyHours { entry.studyHours = item.value }
        if let item = organization.workHours { entry.workHours = item.value }
        if let item = organization.bedtime { entry.bedtime = item.value }
        entry.didRight = append(entry.didRight, organization.didRight?.value)
        entry.learned = append(entry.learned, organization.learned?.value)
        entry.forTomorrow = append(entry.forTomorrow, organization.forTomorrow?.value)
        entry.didWrong = append(entry.didWrong, organization.didWrong?.value)
        // Preserve every original word, not an AI summary, in Journal.
        entry.journal = append(entry.journal, draft.transcript)
        entry.updatedAt = now
        entry.needsCloudSync = true
        draft.applied = true
        do { try context.save() }
        catch {
            (entry.wakeUp, entry.studyHours, entry.workHours, entry.didRight, entry.learned, entry.forTomorrow, entry.journal, entry.didWrong, entry.bedtime, entry.updatedAt, entry.needsCloudSync) = old
            draft.applied = false
            throw error
        }
    }

    private static func append(_ original: String, _ addition: String?) -> String {
        guard let addition, !addition.isEmpty else { return original }
        return original.isEmpty ? addition : original + "\n" + addition
    }
}
