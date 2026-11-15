import Foundation

/// The shared wire/organizer source. Caption evidence and recovery operation IDs stay local.
struct SessionTranscript: Codable, Equatable {
    var schemaVersion = 4
    let conversationID: String
    let revision: Int
    let dayKey: String
    let startedAt: Date
    let endedAt: Date?
    let state: String
    let transcript: String
    let recoveryStartUTF8: Int?

    init(session: TurnSession, recovery: RecoveryAppend? = nil) {
        conversationID = session.conversationID
        revision = session.revision
        dayKey = session.dayKey
        startedAt = session.startedAt
        endedAt = session.endedAt
        state = session.state
        let live = session.turns.map { "\($0.speaker == "user" ? "User" : "Assistant"): \($0.text)" }.joined(separator: "\n")
        let candidate = recovery ?? session.recoveryAppend
        let recovery = candidate.flatMap { $0.text.isEmpty ? nil : $0 }
        transcript = Self.assemble(live: live, recovery: recovery?.text)
        recoveryStartUTF8 = recovery.map { _ in live.isEmpty ? 0 : live.utf8.count + 1 }
    }

    static func assemble(live: String, recovery: String?) -> String {
        guard let recovery, !recovery.isEmpty else { return live }
        return live.isEmpty ? recovery : live + "\n" + recovery
    }

    /// Identity deduplicates an operation, never words within its result.
    struct RecoveryAppend: Codable, Equatable, Sendable {
        let operationID: UUID
        let text: String
    }

    /// Compatibility view for existing local readers only. The canonical cloud value
    /// remains the untouched transcript; these identities/timings are never uploaded.
    func readerSession() throws -> TurnSession {
        try validate()
        let bytes = Array(transcript.utf8)
        let live: String, recovered: String?
        if let offset = recoveryStartUTF8 {
            live = offset == 0 ? "" : String(decoding: bytes.prefix(offset - 1), as: UTF8.self)
            recovered = String(decoding: bytes.dropFirst(offset), as: UTF8.self)
        } else { live = transcript; recovered = nil }
        var groups: [(speaker: String, text: String)] = []
        if !live.isEmpty {
            for line in live.components(separatedBy: "\n") {
                if line.hasPrefix("User: ") { groups.append(("user", String(line.dropFirst(6)))) }
                else if line.hasPrefix("Assistant: ") { groups.append(("assistant", String(line.dropFirst(11)))) }
                else if !groups.isEmpty { groups[groups.count - 1].text += "\n" + line }
                else { throw SupabaseBackupError.invalidRecord }
            }
        }
        if let recovered, !recovered.isEmpty { groups.append(("user", recovered)) }
        var result = TurnSession(conversationID: conversationID, dayKey: dayKey, timeZone: "legacy_unrecorded", startedAt: startedAt, endedAt: endedAt, state: state, revision: revision)
        result.turns = groups.enumerated().map { index, group in
            CapturedTurn(id: conversationID + ":script:" + String(index), sessionID: conversationID,
                speaker: group.speaker, startMS: nil, endMS: nil, receivedAt: startedAt, text: group.text,
                sourceEventIDs: [], interrupted: false,
                completion: state == "capturing" ? "provisional" : "session_closed", changedAtRevision: revision)
        }
        return result
    }

    func validate() throws {
        guard schemaVersion == 4, UUID(uuidString: conversationID) != nil, revision > 0, DateKeys.isValidDayKey(dayKey),
              ["capturing", "ended", "interrupted"].contains(state),
              startedAt.timeIntervalSinceReferenceDate.isFinite,
              endedAt.map({ $0.timeIntervalSinceReferenceDate.isFinite && $0 >= startedAt }) ?? (state != "ended") else {
            throw SupabaseBackupError.invalidRecord
        }
        if let offset = recoveryStartUTF8 {
            let bytes = Array(transcript.utf8)
            guard offset >= 0, offset <= bytes.count,
                  offset == 0 || bytes[offset - 1] == 10,
                  String(bytes: bytes.prefix(offset), encoding: .utf8) != nil,
                  String(bytes: bytes.dropFirst(offset), encoding: .utf8) != nil else {
                throw SupabaseBackupError.invalidRecord
            }
        }
    }
}
