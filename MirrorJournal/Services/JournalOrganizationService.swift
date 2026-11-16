import Foundation
import Observation

/// Shared organizer dispatch and typed-work admission. Does not own recording, journals or cloud sync.
@MainActor @Observable
final class JournalOrganizationService {
    private(set) var organizingTyped = false
    private let usesDefaultOperation: Bool
    private let operation: (String) async throws -> FullJournalFields
    init(organize: ((String) async throws -> FullJournalFields)? = nil) {
        usesDefaultOperation = organize == nil
        operation = organize ?? { transcript in
            guard let key = try AIRequestGateway.credential(), !key.isEmpty else { throw KeychainError.emptyValue }
            return try await FullTranscriptOrganizer.organize(transcript, key: key)
        }
    }
    func organize(_ text: String) async throws -> FullJournalFields { try await operation(text) }
    func organizeTyped(_ text: String, canStart: () -> Bool) async throws -> FullJournalFields {
        guard !organizingTyped, canStart() else { throw TypedJournalOrganization.Failure.unavailable }
        organizingTyped = true
        defer { organizingTyped = false }
        #if DEBUG && targetEnvironment(simulator)
        if usesDefaultOperation, ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"] != nil {
            let preview = ProcessInfo.processInfo.environment["JOURNAL_TYPED_ORGANIZATION_PREVIEW"] == "1"
            return FullJournalFields(wakeUp:"",studyHours:"",workHours:"",didRight:preview ? "Sorted synthetic progress.":"",learned:preview ? "Sorted synthetic lesson.":"",forTomorrow:"",journal:"",didWrong:"",bedtime:"",rating:nil)
        }
        #endif
        return try await organize(text)
    }
}
