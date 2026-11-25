import Foundation

/// Private recovery evidence, separate from speaker-labelled captions and committed journals.
/// Existing audio is never enrolled in automatic expiry.
@MainActor
final class AudioRecoveryLedger {
    struct Attempt: Codable, Equatable {
        var at: Date
        var text: String?
        var outcome: String
    }
    nonisolated static let choiceHoldMessage = "Audio source choice is not confirmed; review recovery."
    struct Choice: Codable, Equatable {
        var id = UUID()
        var previousRecovered: String?
        var selectedRecovered: String?
        var previousFailure: String?
        var useRecovered: Bool
    }
    struct Record: Codable, Identifiable, Equatable {
        var id: UUID
        var audioName: String
        var managed: Bool
        var stoppedAt: Date?
        var phase = "recording"
        var attempts: [Attempt] = []
        var choice: String?
        var pendingChoice: Choice?
        var choiceHistory: [Choice]?
        // Full-transcript workflow: additive so prior evidence remains readable.
        var transcriptWorkflow: Bool?
        var recoveryOperationID: UUID?
        var recoveryAppend: SessionTranscript.RecoveryAppend?
        var transcriptionFailures: Int?
        var transcriptionRunning: Bool?
        var finalTranscript: SessionTranscript?
        var organizedFields: FullJournalFields?
        var organizationEditVersions: [String: Int]?
        var organizationRevision: Int?
        var confirmedOrganizationRevision: Int?
        var lifecycleUpdatedAt: Date?
        var cleanupAfterFailedTranscription: Bool?
        var transcriptStatus: String {
            if transcriptionRunning == true { return "Recovering interrupted audio…" }
            if cleanupAfterFailedTranscription == true { return "Transcription failed after two retries · live text retained · audio eligible for cleanup" }
            if let revision = organizationRevision, confirmedOrganizationRevision == revision { return "Journal backed up · audio eligible for the next cleanup" }
            if organizedFields != nil { return "Journal result saved on phone · waiting for backup confirmation" }
            if recoveryAppend != nil { return "Recovered text appended once · waiting for organization" }
            return finalTranscript == nil ? "Audio fallback pending" : "Complete transcript saved · waiting for organization"
        }
        var latestText: String? { attempts.last(where: { $0.text != nil })?.text }
        var needsReview: Bool { transcriptWorkflow != true && (phase == "review" || pendingChoice != nil) }
        var resolved: Bool { phase == "resolved" && pendingChoice == nil }
        func overdue(_ now: Date) -> Bool {
            stoppedAt.map { now.timeIntervalSince($0) >= 48 * 3600 } ?? false
        }
    }
    private(set) var records: [Record] = []
    private(set) var loadFailed = false
    let url: URL
    private let write: (Data, URL) throws -> Void
    init(directory: URL = URL.applicationSupportDirectory.appending(path: "AudioRecovery", directoryHint: .isDirectory),
         write: @escaping (Data, URL) throws -> Void = { try $0.write(to: $1, options: [.atomic, .completeFileProtectionUnlessOpen]) }) {
        self.write = write
        #if DEBUG
        let standard = URL.applicationSupportDirectory.appending(path: "AudioRecovery", directoryHint: .isDirectory)
        let directory = directory == standard ? (ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"].map { directory.appending(path: "UITests/" + $0) } ?? directory) : directory
        #endif
        url = directory.appending(path: "recovery.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            records = try JSONDecoder().decode([Record].self, from: Data(contentsOf: url))
            // A suspended/killed analyzer cannot still own the work after process restart.
            for i in records.indices {
                if records[i].phase == "running" { records[i].phase = "queued" }
                if records[i].transcriptionRunning == true { records[i].transcriptionRunning = false }
            }
        } catch { loadFailed = true }
    }
    private func commit(_ body: (inout [Record]) -> Void) throws {
        guard !loadFailed else { throw JournalRecordingError.message("Recovery records couldn't be opened. Existing files are kept.") }
        var next = records
        body(&next)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try write(JSONEncoder().encode(next), url)
        records = next
    }
    func register(id: UUID, audioName: String) throws {
        guard !records.contains(where: { $0.id == id }) else { return }
        try commit { $0.append(.init(id: id, audioName: audioName, managed: true)) }
    }
    func stopped(id: UUID, audioName: String, at: Date, interrupted: Bool) throws {
        try commit { next in
            if !next.contains(where: { $0.id == id }) { next.append(.init(id: id, audioName: audioName, managed: false)) }
            guard let i = next.firstIndex(where: { $0.id == id }) else { return }
            next[i].stoppedAt = next[i].stoppedAt ?? at
            if next[i].phase == "recording" { next[i].phase = interrupted ? "queued" : "resolved" }
        }
    }
    func update(_ id: UUID, _ body: (inout Record) -> Void) throws {
        guard let i = records.firstIndex(where: { $0.id == id }) else { return }
        try commit { body(&$0[i]) }
    }
    func record(_ id: UUID) -> Record? { records.first { $0.id == id } }
    /// Exact equality only. No fuzzy matching, sentence removal or inferred speaker identity.
    static func agrees(captions: String, recovered: String) -> Bool { captions == recovered }
    /// Start or resume a single append operation. Two failed retries follow the initial attempt.
    func beginTranscriptRecovery(id: UUID, now: Date = .now) throws -> UUID? {
        guard let record = record(id), record.recoveryAppend == nil, record.transcriptionRunning != true,
              (record.transcriptionFailures ?? 0) < 3 else { return nil }
        let operation = UUID()
        try update(id) {
            $0.transcriptWorkflow = true; $0.recoveryOperationID = operation
            $0.transcriptionRunning = true; $0.lifecycleUpdatedAt = now
        }
        return operation
    }
    func finishTranscriptRecovery(id: UUID, operation: UUID, text: String, now: Date = .now) throws {
        guard let record = record(id), record.recoveryOperationID == operation else {
            throw JournalRecordingError.message("Recovery attempt no longer owns this session. Existing text is kept.")
        }
        if let prior = record.recoveryAppend {
            guard prior.operationID == operation, prior.text == text else {
                throw JournalRecordingError.message("Recovery already has a saved result. It was not appended again.")
            }
            return
        }
        guard record.transcriptionRunning == true else {
            throw JournalRecordingError.message("Recovery attempt is no longer running. Existing text is kept.")
        }
        try update(id) {
            $0.recoveryAppend = .init(operationID: operation, text: text)
            $0.attempts.append(.init(at: now, text: text, outcome: "appendUnchanged"))
            $0.transcriptionRunning = false; $0.lifecycleUpdatedAt = now
        }
    }
    func failTranscriptRecovery(id: UUID, operation: UUID, cancelled: Bool, now: Date = .now) throws {
        guard let record = record(id), record.recoveryOperationID == operation,
              record.transcriptionRunning == true, record.recoveryAppend == nil else { return }
        try update(id) {
            $0.transcriptionRunning = false; $0.lifecycleUpdatedAt = now
            if !cancelled { $0.transcriptionFailures = ($0.transcriptionFailures ?? 0) + 1 }
            $0.cleanupAfterFailedTranscription = ($0.transcriptionFailures ?? 0) >= 3
            $0.attempts.append(.init(at: now, text: nil, outcome: cancelled ? "suspended" : "recognitionFailed"))
        }
    }
    func freezeTranscript(id: UUID, package: SessionTranscript, now: Date = .now) throws {
        try package.validate()
        guard UUID(uuidString: package.conversationID) == id, package.state != "capturing", let record = record(id) else {
            throw JournalRecordingError.message("A closed saved session is required for organization.")
        }
        if let prior = record.finalTranscript {
            guard prior == package else { throw JournalRecordingError.message("This session already has a frozen organization source. Both versions are kept for review.") }
            return
        }
        try update(id) { $0.transcriptWorkflow = true; $0.finalTranscript = package; $0.lifecycleUpdatedAt = now }
    }
    func preserveOrganizationEditVersions(id: UUID, revision: Int, versions: [String: Int]) throws -> [String: Int] {
        guard let record = record(id), record.finalTranscript?.revision == revision else {
            throw JournalRecordingError.message("Organization source changed.")
        }
        if let existing = record.organizationEditVersions { return existing }
        try update(id) { $0.organizationEditVersions = versions }
        return versions
    }

    func saveOrganizedFields(id: UUID, revision: Int, fields: FullJournalFields, now: Date = .now) throws {
        guard let record = record(id), record.finalTranscript?.revision == revision else {
            throw JournalRecordingError.message("Organization result does not match its saved session version.")
        }
        if let existing = record.organizedFields {
            guard existing == fields else { throw JournalRecordingError.message("A different organization result is already saved. It was not replaced.") }
            return
        }
        try update(id) {
            $0.organizedFields = fields; $0.organizationRevision = revision
            $0.confirmedOrganizationRevision = nil; $0.lifecycleUpdatedAt = now
        }
    }

    func organized(id: UUID, revision: Int, now: Date = .now) throws {
        guard revision > 0, let record = record(id), revision >= (record.organizationRevision ?? 0) else {
            throw JournalRecordingError.message("Invalid organization session/version.")
        }
        if record.organizationRevision == revision { return }
        try update(id) {
            $0.transcriptWorkflow = true; $0.organizationRevision = revision
            $0.confirmedOrganizationRevision = nil; $0.lifecycleUpdatedAt = now
        }
    }
    func confirmOrganization(id: UUID, revision: Int, now: Date = .now) throws {
        guard let record = record(id), record.organizationRevision == revision else {
            throw JournalRecordingError.message("Organization confirmation does not match this session version.")
        }
        if record.confirmedOrganizationRevision == revision { return }
        try update(id) { $0.confirmedOrganizationRevision = revision; $0.lifecycleUpdatedAt = now }
    }
    func eligibleForTranscriptCleanup(_ record: Record) -> Bool {
        guard record.transcriptWorkflow == true else { return false }
        return record.cleanupAfterFailedTranscription == true ||
            (record.organizationRevision != nil && record.confirmedOrganizationRevision == record.organizationRevision)
    }

    /// Cleanup cadence, not a minimum file age. Work resumes on the next permitted app execution.
    func cleanupTranscriptAudio(directory: URL, now: Date = .now,
                                remove: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) throws {
        guard !loadFailed else { throw JournalRecordingError.message("Recovery storage needs retry before cleanup.") }
        let schedule = url.deletingLastPathComponent().appending(path: "transcript-cleanup.json")
        if FileManager.default.fileExists(atPath: schedule.path) {
            let last = try JSONDecoder().decode(Date.self, from: Data(contentsOf: schedule))
            guard now.timeIntervalSince(last) >= 2 * 86400 else { return }
        }
        for record in records where record.managed && record.phase != "expired" && eligibleForTranscriptCleanup(record) {
            guard record.audioName == URL(fileURLWithPath: record.audioName).lastPathComponent,
                  record.audioName.hasPrefix("live-"), record.audioName.hasSuffix(".caf") else { continue }
            if FileManager.default.fileExists(atPath: directory.path) {
                guard try FileManager.default.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
                    throw JournalRecordingError.message("Audio cleanup directory needs review.")
                }
            }
            let file = directory.appending(path: record.audioName)
            if FileManager.default.fileExists(atPath: file.path) {
                guard try FileManager.default.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType == .typeRegular else {
                    throw JournalRecordingError.message("Audio cleanup found an unexpected file type.")
                }
                try remove(file)
            }
            try update(record.id) { $0.phase = "expired" }
        }
        try FileManager.default.createDirectory(at: schedule.deletingLastPathComponent(), withIntermediateDirectories: true)
        try write(JSONEncoder().encode(now), schedule)
    }

    #if DEBUG
    struct RecordingInventory: Codable {
        let id: UUID
        let audioName: String
        let stoppedAt: Date?
        let phase: String
        let managed: Bool
        let transcriptWorkflow: Bool
        let organizationRevision: Int?
        let confirmedOrganizationRevision: Int?
    }
    func deleteReviewedAudio(_ selection: [RecordingInventory], directory: URL) throws {
        guard !loadFailed, !selection.isEmpty, Set(selection.map(\.id)).count == selection.count,
              Set(selection.map(\.audioName)).count == selection.count else { throw SupabaseBackupError.invalidRecord }
        for item in selection {
            guard let record = records.first(where: { $0.id == item.id }), record.audioName == item.audioName,
                  record.stoppedAt == item.stoppedAt, record.phase != "recording", record.phase != "running", record.transcriptionRunning != true,
                  record.audioName == URL(fileURLWithPath: record.audioName).lastPathComponent,
                  record.audioName.hasPrefix("live-"), record.audioName.hasSuffix(".caf"),
                  !records.contains(where: { $0.id != item.id && $0.audioName == item.audioName }) else { throw SupabaseBackupError.invalidRecord }
            if FileManager.default.fileExists(atPath: directory.path) {
                guard try FileManager.default.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else { throw SupabaseBackupError.invalidRecord }
            }
            let file = directory.appending(path: item.audioName)
            if FileManager.default.fileExists(atPath: file.path) {
                guard try FileManager.default.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType == .typeRegular else { throw SupabaseBackupError.invalidRecord }
            }
        }
        for item in selection {
            let file = directory.appending(path: item.audioName)
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            try update(item.id) { $0.phase = "expired" }
        }
    }
    func recordingInventory() throws -> [RecordingInventory] {
        guard !loadFailed else { throw JournalRecordingError.message("Recovery metadata unreadable.") }
        return records.filter { $0.phase != "expired" }.map {
            RecordingInventory(id: $0.id, audioName: $0.audioName, stoppedAt: $0.stoppedAt,
                phase: $0.phase, managed: $0.managed, transcriptWorkflow: $0.transcriptWorkflow == true,
                organizationRevision: $0.organizationRevision, confirmedOrganizationRevision: $0.confirmedOrganizationRevision)
        }
    }
    #endif

    func eligibleForExpiry(_ record: Record, applied: Bool, now: Date) -> Bool {
        record.transcriptWorkflow != true && record.managed && record.resolved && record.overdue(now) && applied
    }
    func expire(appliedIDs: Set<UUID>, directory: URL, now: Date = .now,
                remove: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) throws {
        for record in records where eligibleForExpiry(record, applied: appliedIDs.contains(record.id), now: now) {
            // Refuse path traversal or any directory-wide deletion.
            guard record.audioName == URL(fileURLWithPath: record.audioName).lastPathComponent,
                  record.audioName.hasPrefix("live-"), record.audioName.hasSuffix(".caf") else { continue }
            if FileManager.default.fileExists(atPath: directory.path) {
                guard try FileManager.default.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
                    throw JournalRecordingError.message("Audio cleanup directory needs review. Existing files are kept.")
                }
            }
            let file = directory.appending(path: record.audioName)
            if FileManager.default.fileExists(atPath: file.path) {
                guard try FileManager.default.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType == .typeRegular else {
                    throw JournalRecordingError.message("Audio cleanup found an unexpected file type. It is kept for review.")
                }
                try remove(file)
            }
            try update(record.id) { $0.phase = "expired" }
        }
    }
}
