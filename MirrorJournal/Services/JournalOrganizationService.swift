import Foundation
import Observation

/// Shared organizer dispatch and typed-work admission. Does not own recording, journals or cloud sync.
@MainActor @Observable
final class JournalOrganizationService {
    private(set) var organizingTyped = false
    var sessionOperation: ((SessionTranscript) async throws -> FullJournalFields)?
    private let operation: (String) async throws -> FullJournalFields
    init(organize: ((String) async throws -> FullJournalFields)? = nil) {
        operation = organize ?? { transcript in
            guard let key = try AIRequestGateway.credential(), !key.isEmpty else { throw KeychainError.emptyValue }
            return try await FullTranscriptOrganizer.organize(transcript, key: key)
        }
    }
    func organize(_ text: String) async throws -> FullJournalFields { try await operation(text) }
    func organizeSession(_ transcript: SessionTranscript) async throws -> FullJournalFields {
        if let sessionOperation { return try await sessionOperation(transcript) }
        return try await organize(transcript.transcript)
    }
    func organizeTyped(_ text: String, canStart: () -> Bool) async throws -> FullJournalFields {
        guard !organizingTyped, canStart() else { throw TypedJournalOrganization.Failure.unavailable }
        organizingTyped = true
        defer { organizingTyped = false }
        return try await organize(text)
    }
}
