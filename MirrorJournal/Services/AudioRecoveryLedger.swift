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
    struct Record: Codable, Identifiable {
        var id: UUID
        var audioName: String
        var managed: Bool
        var stoppedAt: Date?
        var phase = "recording"
        var attempts: [Attempt] = []
        var choice: String?
        var latestText: String? { attempts.last(where: { $0.text != nil })?.text }
        var needsReview: Bool { phase == "review" }
        var resolved: Bool { phase == "resolved" }
        func overdue(_ now: Date) -> Bool {
            stoppedAt.map { now.timeIntervalSince($0) >= 48 * 3600 } ?? false
        }
    }
    private(set) var records: [Record] = []
    private(set) var loadFailed = false
    let url: URL
    init(directory: URL = URL.applicationSupportDirectory.appending(path: "AudioRecovery", directoryHint: .isDirectory)) {
        url = directory.appending(path: "recovery.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            records = try JSONDecoder().decode([Record].self, from: Data(contentsOf: url))
            // A suspended/killed analyzer cannot still own the work after process restart.
            for i in records.indices where records[i].phase == "running" { records[i].phase = "queued" }
        } catch { loadFailed = true }
    }
    func save() throws {
        guard !loadFailed else { throw JournalRecordingError.message("Recovery records couldn't be opened. Existing files are kept.") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(records).write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }
    func register(id: UUID, audioName: String) throws {
        guard !records.contains(where: { $0.id == id }) else { return }
        records.append(.init(id: id, audioName: audioName, managed: true))
        try save()
    }
    func stopped(id: UUID, audioName: String, at: Date, interrupted: Bool) throws {
        if !records.contains(where: { $0.id == id }) {
            records.append(.init(id: id, audioName: audioName, managed: false))
        }
        try update(id) {
            $0.stoppedAt = $0.stoppedAt ?? at
            if $0.phase == "recording" { $0.phase = interrupted ? "queued" : "resolved" }
        }
    }
    func update(_ id: UUID, _ body: (inout Record) -> Void) throws {
        guard let i = records.firstIndex(where: { $0.id == id }) else { return }
        body(&records[i]); try save()
    }
    func record(_ id: UUID) -> Record? { records.first { $0.id == id } }
    /// Exact equality only. No fuzzy matching, sentence removal or inferred speaker identity.
    static func agrees(captions: String, recovered: String) -> Bool { captions == recovered }
    func eligibleForExpiry(_ record: Record, applied: Bool, now: Date) -> Bool {
        record.managed && record.resolved && record.overdue(now) && applied
    }
    func expire(appliedIDs: Set<UUID>, directory: URL, now: Date = .now,
                remove: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) throws {
        for record in records where eligibleForExpiry(record, applied: appliedIDs.contains(record.id), now: now) {
            // Refuse path traversal or any directory-wide deletion.
            guard record.audioName == URL(fileURLWithPath: record.audioName).lastPathComponent,
                  record.audioName.hasPrefix("live-"), record.audioName.hasSuffix(".caf") else { continue }
            let file = directory.appending(path: record.audioName)
            if FileManager.default.fileExists(atPath: file.path) { try remove(file) }
            try update(record.id) { $0.phase = "expired" }
        }
    }
}
