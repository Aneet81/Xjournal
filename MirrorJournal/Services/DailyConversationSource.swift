import CryptoKit
import Foundation

/// Read-only bridge from verified v2 proofs to existing local fragment identities.
/// Original conversation records remain the authority for mutable recovery/organization metadata.
enum DailyConversationSource {
    struct Expansion {
        var fragmentRecords: [SupabaseRecord] = []
        var coveredSessionIDs: Set<String> = []
        var issues: [String] = []
        var orderingWarnings: [String] = []
    }
    private struct Piece: Codable {
        var id: String; var speaker: String; var text: String
        var startMS: Double?; var endMS: Double?; var sequence: Int; var receivedAt: Date
    }
    private struct Fragment: Encodable {
        var id: String; var conversationID: UUID; var sequence: Int
        var speaker: String; var text: String; var startMS: Double?; var endMS: Double?; var receivedAt: Date
    }

    static func expand(_ records: [SupabaseRecord]) throws -> Expansion {
        var result = Expansion(), dailyKeys = Set<String>(), sessionKeys = Set<String>()
        let metadata = records.filter { $0.table == "conversations" }
        guard Set(metadata.map { $0.record_key.lowercased() }).count == metadata.count else { throw SupabaseBackupError.invalidRecord }
        for daily in records where daily.table == "daily_conversations" {
            guard dailyKeys.insert(daily.record_key).inserted,
                  let day = daily.day_key, day == daily.record_key, validDay(day),
                  let document = try JSONSerialization.jsonObject(with: JSONEncoder().encode(daily.payload)) as? [String: Any],
                  document["dayKey"] as? String == day,
                  let sessions = document["sessions"] as? [[String: Any]] else { throw SupabaseBackupError.invalidRecord }
            for raw in sessions {
                guard let spelling = raw["conversationID"] as? String, UUID(uuidString: spelling) != nil,
                      sessionKeys.insert(spelling.lowercased()).inserted else { throw SupabaseBackupError.invalidRecord }
                // Legacy daily projections still need their original fragments; they have no v2 source proofs.
                guard raw["schemaVersion"] != nil else { continue }
                let session = try decoder().decode(TurnSession.self, from: JSONSerialization.data(withJSONObject: raw))
                guard session.conversationID == spelling, session.dayKey == day else { throw SupabaseBackupError.invalidRecord }
                try validateSessionShape(session)
                // Validate all raw proofs even if original metadata is missing or lagging.
                let pieces = try validate(session)
                guard let row = metadata.first(where: { $0.record_key.lowercased() == spelling.lowercased() }) else {
                    result.issues.append("Daily dialogue has verified captions but lacks original session metadata; restoration/organization is incomplete.")
                    continue
                }
                let original = try row.decode(ConversationBackup.self)
                guard original.id.uuidString.lowercased() == spelling.lowercased(), row.day_key == day,
                      original.startedAt == session.startedAt else { throw SupabaseBackupError.invalidRecord }
                guard original.nextSequence == pieces.count else {
                    result.issues.append(session.state == "capturing"
                        ? "Daily dialogue and original session metadata have different caption coverage; retain the legacy session until checkpoint sync completes."
                        : "Closed daily dialogue disagrees with original session caption coverage; both sources need review.")
                    continue
                }
                // Preserve stored UUID spelling while comparing session identity case-insensitively.
                let storedID = row.record_key
                guard let uuid = UUID(uuidString: storedID) else { throw SupabaseBackupError.invalidRecord }
                for piece in pieces.sorted(by: { $0.sequence < $1.sequence }) {
                    let fragment = Fragment(id: storedID + ":" + piece.id, conversationID: uuid,
                        sequence: piece.sequence, speaker: piece.speaker, text: piece.text,
                        startMS: piece.startMS, endMS: piece.endMS, receivedAt: piece.receivedAt)
                    result.fragmentRecords.append(try .make("transcript_fragments", fragment.id, conversation: storedID, value: fragment))
                }
                result.coveredSessionIDs.insert(storedID)
                if pieces.contains(where: { $0.startMS == nil || $0.endMS == nil }) {
                    result.orderingWarnings.append("Some caption audio times are missing; ordering and boundaries are inferred, not exact speech timing.")
                }
                if session.state == "capturing" {
                    result.issues.append("Daily dialogue checkpoint is still open; its received captions are provisional, not a completed capture.")
                }
            }
        }
        return result
    }

    /// Closed server-copy validation without inventing mutable original-conversation metadata.
    static func validatedClosedPieces(_ session: TurnSession) throws -> [TurnPiece] {
        guard session.state != "capturing" else { throw SupabaseBackupError.invalidRecord }
        return try validatedPieces(session)
    }
    static func validatedPieces(_ session: TurnSession) throws -> [TurnPiece] {
        try validateSessionShape(session)
        return try validate(session).sorted { $0.sequence < $1.sequence }.map {
            TurnPiece(id: $0.id, speaker: $0.speaker, text: $0.text, startMS: $0.startMS,
                endMS: $0.endMS, sequence: $0.sequence, receivedAt: $0.receivedAt)
        }
    }

    private static func validateSessionShape(_ session: TurnSession) throws {
        guard session.schemaVersion == 2, UUID(uuidString: session.conversationID) != nil, validDay(session.dayKey),
              session.revision > 0, ["capturing", "ended", "interrupted"].contains(session.state),
              !session.timeZone.isEmpty,
              session.timeZone == "legacy_unrecorded" || TimeZone(identifier: session.timeZone) != nil,
              finite(session.startedAt), session.endedAt.map(finite) ?? true,
              session.recoveryObservedAt.map(finite) ?? true,
              session.playback.playedFrames >= 0, session.playback.queuedFrames >= 0,
              session.integrityWarning == nil else { throw SupabaseBackupError.invalidRecord }
    }

    private static func validate(_ session: TurnSession) throws -> [Piece] {
        let rawPieces = session.sourcePieces ?? [:]
        guard Set(rawPieces.keys) == Set(session.sourceHashes.keys) else { throw SupabaseBackupError.invalidRecord }
        var pieces: [Piece] = []
        for (id, raw) in rawPieces {
            let data = Data(raw.utf8)
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard session.sourceHashes[id] == hash else { throw SupabaseBackupError.invalidRecord }
            let piece = try decoder().decode(Piece.self, from: data)
            guard !id.isEmpty, piece.id == id, ["user", "assistant"].contains(piece.speaker),
                  piece.sequence >= 0, finite(piece.receivedAt), validTime(piece.startMS), validTime(piece.endMS),
                  !(piece.startMS != nil && piece.endMS != nil && piece.startMS! > piece.endMS!) else { throw SupabaseBackupError.invalidRecord }
            pieces.append(piece)
        }
        guard Set(pieces.map(\.sequence)) == Set(0..<pieces.count) else { throw SupabaseBackupError.invalidRecord }
        pieces.sort {
            let a = $0.startMS ?? Double($0.sequence), b = $1.startMS ?? Double($1.sequence)
            return a == b ? $0.sequence < $1.sequence : a < b
        }
        var groups: [[Piece]] = []
        for piece in pieces {
            if groups.last?.last?.speaker == piece.speaker { groups[groups.count - 1].append(piece) }
            else { groups.append([piece]) }
        }
        guard Set(session.turns.map(\.id)).count == session.turns.count,
              session.turns.count == groups.count else { throw SupabaseBackupError.invalidRecord }
        for (turn, group) in zip(session.turns, groups) {
            guard turn.sessionID.lowercased() == session.conversationID.lowercased(),
                  turn.id.lowercased().hasPrefix(session.conversationID.lowercased() + ":"),
                  finite(turn.receivedAt), turn.heard == "unverified", turn.sourceEventIDs == group.map(\.id),
                  turn.speaker == group[0].speaker, turn.text == group.map(\.text).joined(),
                  turn.startMS == group.compactMap(\.startMS).min(),
                  turn.endMS == group.compactMap(\.endMS).max() else { throw SupabaseBackupError.invalidRecord }
        }
        return pieces
    }

    /// Original metadata keeps the existing numeric Foundation backup contract.
    /// TurnUpload uses numeric Foundation dates; older daily wrappers/proofs may use explicit ISO dates.
    /// Hashes are checked over original UTF-8 proof strings before this conversion; proof bytes are never re-encoded.
    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { value in
            let container = try value.singleValueContainer()
            if let number = try? container.decode(Double.self), number.isFinite { return Date(timeIntervalSinceReferenceDate: number) }
            let text = try container.decode(String.self)
            let fractional = ISO8601DateFormatter(); fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text) { return date }
            throw SupabaseBackupError.invalidRecord
        }
        return decoder
    }
    private static func finite(_ date: Date) -> Bool { date.timeIntervalSinceReferenceDate.isFinite }
    private static func validTime(_ time: Double?) -> Bool { time.map { $0.isFinite && $0 >= 0 } ?? true }
    private static func validDay(_ day: String) -> Bool {
        let formatter = DateFormatter(); formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"; formatter.isLenient = false
        return formatter.date(from: day).map { formatter.string(from: $0) == day } ?? false
    }
}
