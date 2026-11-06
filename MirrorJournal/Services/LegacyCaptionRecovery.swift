import Foundation

/// Failure-only local retry evidence. This is not the staged cloud outbox and never uploads itself.
@MainActor final class LegacyCaptionRecovery {
    struct Entry: Codable, Equatable {
        var sessionID: UUID
        var dayKey: String
        var startedAt: Date
        var piece: TurnPiece
        var alternatives: [TurnPiece] = []
        // Nil for older/fixed-order entries. A read failure can make this slot provisional.
        var unresolvedSequenceBase: Int? = nil
        var key: String { sessionID.uuidString + ":" + piece.id }
    }
    private struct Archive: Codable { var version = 1; var entries: [Entry] = [] }
    private let url: URL
    private let write: (Data, URL) throws -> Void
    private var archive = Archive()
    private var diskBytes: Data?
    private var volatile: [Entry] = []
    private(set) var loadFailed = false
    var needsRetry: Bool { loadFailed || !archive.entries.isEmpty || !volatile.isEmpty }
    var hasUnconfirmedWrites: Bool { !volatile.isEmpty }
    var sessionIDs: Set<UUID> { Set((archive.entries + volatile).map(\.sessionID)) }

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "CaptionRetry"),
         write: @escaping (Data, URL) throws -> Void = { data, url in
             try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
             try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
         }) {
        #if DEBUG
        let standard = URL.applicationSupportDirectory.appending(path: "CaptionRetry")
        let directory = directory == standard ? (ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"].map { directory.appending(path: "UITests/" + $0) } ?? directory) : directory
        #endif
        url = directory.appending(path: "pending.json"); self.write = write
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                guard try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeRegular else { throw failure() }
                let data = try Data(contentsOf: url), saved = try JSONDecoder().decode(Archive.self, from: data)
                guard saved.version == 1, Set(saved.entries.map(\.key)).count == saved.entries.count,
                      saved.entries.allSatisfy({ entry in DateKeys.isValidDayKey(entry.dayKey) && (entry.unresolvedSequenceBase.map { $0 >= 0 } ?? true) && entry.startedAt.timeIntervalSinceReferenceDate.isFinite && Self.valid(entry.piece) && entry.alternatives.allSatisfy { Self.valid($0) && $0.id == entry.piece.id } }) else { throw failure() }
                archive = saved; diskBytes = data
            }
        } catch { loadFailed = true }
    }
    private static func valid(_ piece: TurnPiece) -> Bool {
        !piece.id.isEmpty && piece.sequence >= 0 && ["user", "assistant"].contains(piece.speaker)
            && piece.receivedAt.timeIntervalSinceReferenceDate.isFinite
            && (piece.startMS?.isFinite ?? true) && (piece.endMS?.isFinite ?? true)
    }
    private func failure() -> JournalRecordingError { .message("Caption retry storage needs review. Existing files and both sources are kept; retry or reopen the app.") }
    func requireReadable() throws { guard !loadFailed else { throw failure() } }
    func pending(_ id: UUID) -> [Entry] { (archive.entries + volatile).filter { $0.sessionID == id } }
    static func sameEvent(_ a: TurnPiece, _ b: TurnPiece) -> Bool {
        a.id == b.id && a.speaker == b.speaker && a.text == b.text && a.startMS == b.startMS && a.endMS == b.endMS
    }
    private func merged(_ input: [Entry], into entries: [Entry]) -> [Entry] {
        var next = entries
        for incoming in input {
            if let i = next.firstIndex(where: { $0.key == incoming.key }) {
                // Receipt time may differ on transport replay; preserve the first receipt/sequence.
                if !Self.sameEvent(next[i].piece, incoming.piece) || next[i].dayKey != incoming.dayKey || next[i].startedAt != incoming.startedAt {
                    if !next[i].alternatives.contains(incoming.piece) { next[i].alternatives.append(incoming.piece) }
                }
                // Failed writes can themselves collect several versions in RAM. Preserve every one.
                for alternative in incoming.alternatives where !next[i].alternatives.contains(alternative) {
                    next[i].alternatives.append(alternative)
                }
            } else { next.append(incoming) }
        }
        return next
    }
    private func commit(_ next: [Entry]) throws {
        try requireReadable()
        let manager = FileManager.default
        if manager.fileExists(atPath: url.path) {
            guard try manager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeRegular else { throw failure() }
        }
        let actual = manager.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
        guard actual == diskBytes else { throw failure() } // Never overwrite a different writer/relaunch's evidence.
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700, .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        guard try manager.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.type] as? FileAttributeType == .typeDirectory else { throw failure() }
        let data = try JSONEncoder().encode(Archive(entries: next))
        try write(data, url)
        archive.entries = next; diskBytes = data
    }
    func retain(_ entry: Entry) throws {
        let next = merged(volatile + [entry], into: archive.entries)
        do { try commit(next); volatile.removeAll() }
        catch { volatile = merged([entry], into: volatile); throw error }
        guard pending(entry.sessionID).allSatisfy({ $0.alternatives.isEmpty }) else { throw failure() }
    }
    func flushVolatile() throws {
        try requireReadable()
        guard !volatile.isEmpty else { return }
        try commit(merged(volatile, into: archive.entries)); volatile.removeAll()
    }
    func acknowledge(_ confirmed: [Entry]) throws {
        guard !confirmed.isEmpty else { return }
        // Retire only the exact locally committed evidence, never another session/newer entry.
        try commit(archive.entries.filter { !confirmed.contains($0) })
    }
}
