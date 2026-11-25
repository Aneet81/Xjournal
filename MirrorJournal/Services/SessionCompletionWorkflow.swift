import Foundation
import SwiftData

/// Closed-session workflow: freeze source → exact cloud acknowledgment → durable result → atomic application.
/// Live audio, navigation and presentation remain with their existing owners.
@MainActor
final class SessionCompletionWorkflow {
    enum Phase { case saving, organizing, finished }
    struct Result { let empty: Bool; let day: String? }
    private let turnCapture: ConversationTurnCapture
    private let audioRecovery: AudioRecoveryLedger
    init(turnCapture: ConversationTurnCapture, audioRecovery: AudioRecoveryLedger) {
        self.turnCapture = turnCapture; self.audioRecovery = audioRecovery
    }
    func run(_ conversation: VoiceConversation, context: ModelContext,
             reconcile: () throws -> Void, needsFallback: () -> Bool,
             ownerScope: () -> String?, sync: () async -> Void,
             organize: (SessionTranscript) async throws -> FullJournalFields,
             phase: (Phase) -> Void) async throws -> Result {
        try reconcile()
        let scope = ownerScope()
        let day = try VoiceConversationStore.resolveDayKey(for: conversation, context: context)
        guard DateEditPolicy.isEditable(dayKey: day) else {
            conversation.state = "readOnly"
            try context.save()
            throw JournalRecordingError.message("This older journal date is read-only. The complete conversation is kept.")
        }
        guard conversation.endedAt != nil else { throw JournalRecordingError.message("Finish the conversation before organization.") }
        if needsFallback() {
            guard let record = audioRecovery.record(conversation.id),
                  record.recoveryAppend != nil || (record.transcriptionFailures ?? 0) >= 3 else {
                throw JournalRecordingError.message("Interrupted audio recovery is pending. The live transcript is saved; retry recovery.")
            }
            try turnCapture.completeTranscriptRecovery(sessionID: conversation.id, append: record.recoveryAppend)
        }
        try turnCapture.prepareFullTranscriptUpload(sessionID: conversation.id)
        let package = try turnCapture.transcriptPackage(sessionID: conversation.id)
        guard !package.transcript.isEmpty else { throw JournalRecordingError.message("No transcript text was received. The session is kept.") }
        try audioRecovery.register(id: conversation.id, audioName: conversation.audioName)
        try audioRecovery.freezeTranscript(id: conversation.id, package: package)
        conversation.hwmtRestoredSession = try JSONEncoder().encode(package)
        try context.save()
        phase(.saving)
        defer { phase(.finished) }
        await sync()
        try Task.checkCancellation()
        guard ownerScope() == scope else { throw SupabaseBackupError.differentOwner }
        guard turnCapture.transcriptAcknowledged(sessionID: conversation.id, revision: package.revision) else {
            // Legacy partial-save states carry provenance holds; never replace them
            // with the new full-transcript wait marker.
            if ["pending","interrupted","awaitingTranscriptAck"].contains(conversation.state) {
                conversation.state = "awaitingTranscriptAck"
                try context.save()
            }
            throw JournalRecordingError.message("Conversation is saved on this phone and waiting for Supabase confirmation. Organization will retry after backup.")
        }
        // Stop the backup-only automatic retry before any provider request. Provider/save
        // failures keep their existing explicit/activation recovery behavior, not a paid timer loop.
        if conversation.state == "awaitingTranscriptAck" {
            conversation.state = "pending"
            try context.save()
        }
        // The recovered source is now finalized and durably acknowledged. A prior
        // Live disconnection error no longer describes this organization attempt.
        // New provider/application failures are still surfaced by the caller.
        phase(.organizing)
        let journal = try turnCapture.journalWords(for: package)
        let record = audioRecovery.record(conversation.id)
        let versions: [String: Int]
        var fields: FullJournalFields
        if let saved = record?.organizedFields {
            // Older cached results have no matching edit baseline. Protect any manually edited fields.
            versions = record?.organizationEditVersions ?? [:]
            fields = saved
        } else {
            versions = try audioRecovery.preserveOrganizationEditVersions(id: conversation.id,
                revision: package.revision, versions: editVersions(day: day, context: context))
            fields = try await organize(package)
            try Task.checkCancellation()
            guard ownerScope() == scope else { throw SupabaseBackupError.differentOwner }
            guard try turnCapture.transcriptPackage(sessionID: conversation.id) == package else { throw SupabaseBackupError.conflict }
            fields.journal = journal
            try audioRecovery.saveOrganizedFields(id: conversation.id, revision: package.revision, fields: fields)
        }
        let currentVersions = try editVersions(day: day, context: context)
        if versions["learned", default: 0] != currentVersions["learned", default: 0] { fields.learned = "" }
        if versions["forTomorrow", default: 0] != currentVersions["forTomorrow", default: 0] { fields.forTomorrow = "" }
        if versions["didRight", default: 0] != currentVersions["didRight", default: 0] { fields.didRight = "" }
        if versions["didWrong", default: 0] != currentVersions["didWrong", default: 0] { fields.didWrong = "" }
        fields.journal = journal
        let outcome = try VoiceOrganizationRecovery.applyFull(fields, package: package, talk: conversation, context: context)
        // A valid empty response finishes this session without adding journal text.
        // Keep its receipt/source and avoid a fabricated journal-save confirmation or tab jump.
        return Result(empty: fields.sections.items.isEmpty, day: outcome.entry?.dayKey)
    }

    private func editVersions(day: String, context: ModelContext) throws -> [String: Int] {
        let entry = try context.fetch(FetchDescriptor<DailyEntry>(predicate: #Predicate { $0.dayKey == day })).first
        return try entry.map(ManualJournalEdit.editVersions) ?? [:]
    }
}
