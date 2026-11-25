import Foundation
import CryptoKit
import Observation

/// GPT-Live does not provide completed-turn IDs or word-aligned playback receipts.
struct TurnPlayback: Codable, Equatable, Sendable {
    var playedFrames: Int64 = 0
    var queuedFrames: Int64 = 0
    var stopped = false
    var interrupted = false
}

struct CapturedTurn: Codable, Equatable, Identifiable {
    var id: String
    var sessionID: String
    var speaker: String
    var startMS: Double?
    var endMS: Double?
    var receivedAt: Date
    var text: String
    var sourceEventIDs: [String]
    var interrupted: Bool
    var interruptionStatus: String = "none_observed"
    var completion: String
    var boundary: String = "speaker_change_inferred"
    // Frame counts cannot establish which words were heard, even after the queue drains.
    var heard: String = "unverified"
    var changedAtRevision: Int
}

struct TurnSession: Codable, Equatable, Sendable {
    var schemaVersion = 2
    var conversationID: String
    var dayKey: String
    var timeZone: String
    var startedAt: Date
    var endedAt: Date?
    var recoveryObservedAt: Date?
    var state = "capturing"
    var revision = 1
    var turns: [CapturedTurn] = []
    var sourceHashes: [String: String] = [:]
    // Exact encoded pieces let the server verify wording and speaker, including after late-caption regrouping.
    var sourcePieces: [String: String]? = [:]
    var playback = TurnPlayback()
    var integrityWarning: String?
    var recoveryAppend: SessionTranscript.RecoveryAppend?
    var transcriptFinalized: Bool?
}

/// Compact cloud document. Exact caption pieces/hashes remain only in the phone outbox.
struct StoredConversation: Codable, Equatable {
    struct Turn: Codable, Equatable {
        var id: String; var speaker: String; var text: String
        var startMS: Double?; var endMS: Double?; var receivedAt: Date
        var interrupted: Bool; var completion: String; var boundary: String
        var interruptionStatus: String; var heard: String
        init(_ turn: CapturedTurn) {
            id = turn.id; speaker = turn.speaker; text = turn.text
            startMS = turn.startMS; endMS = turn.endMS; receivedAt = turn.receivedAt
            interrupted = turn.interrupted; completion = turn.completion; boundary = turn.boundary
            interruptionStatus = turn.interruptionStatus; heard = turn.heard
        }
    }
    var schemaVersion = 3
    var transcriptPackage: SessionTranscript?
    var conversationID: String; var dayKey: String; var timeZone: String
    var startedAt: Date; var endedAt: Date?; var recoveryObservedAt: Date?
    var state: String; var revision: Int; var turns: [Turn]; var playback: TurnPlayback
    init(_ session: TurnSession) {
        conversationID = session.conversationID; dayKey = session.dayKey; timeZone = session.timeZone
        startedAt = session.startedAt; endedAt = session.endedAt; recoveryObservedAt = session.recoveryObservedAt
        state = session.state; revision = session.revision; turns = session.turns.map(Turn.init); playback = session.playback
    }
    private enum CodingKeys: String, CodingKey {
        case schemaVersion, conversationID, dayKey, timeZone, startedAt, endedAt, recoveryObservedAt, state, revision, turns, playback
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if try c.decode(Int.self, forKey: .schemaVersion) == 4 {
            let package = try SessionTranscript(from: decoder)
            self.init(try package.readerSession())
            schemaVersion = 4; transcriptPackage = package
            return
        }
        self.init(TurnSession(conversationID: try c.decode(String.self, forKey: .conversationID),
            dayKey: try c.decode(String.self, forKey: .dayKey), timeZone: try c.decode(String.self, forKey: .timeZone),
            startedAt: try c.decode(Date.self, forKey: .startedAt)))
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        conversationID = try c.decode(String.self, forKey: .conversationID)
        dayKey = try c.decode(String.self, forKey: .dayKey)
        timeZone = try c.decode(String.self, forKey: .timeZone)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt)
        recoveryObservedAt = try c.decodeIfPresent(Date.self, forKey: .recoveryObservedAt)
        state = try c.decode(String.self, forKey: .state)
        revision = try c.decode(Int.self, forKey: .revision)
        turns = try c.decode([Turn].self, forKey: .turns)
        playback = try c.decode(TurnPlayback.self, forKey: .playback)
    }
    func encode(to encoder: Encoder) throws {
        if let transcriptPackage { try transcriptPackage.encode(to: encoder); return }
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(conversationID, forKey: .conversationID)
        try c.encode(dayKey, forKey: .dayKey); try c.encode(timeZone, forKey: .timeZone)
        try c.encode(startedAt, forKey: .startedAt); try c.encodeIfPresent(endedAt, forKey: .endedAt)
        try c.encodeIfPresent(recoveryObservedAt, forKey: .recoveryObservedAt)
        try c.encode(state, forKey: .state); try c.encode(revision, forKey: .revision)
        try c.encode(turns, forKey: .turns); try c.encode(playback, forKey: .playback)
    }
    func validate() throws {
        if let transcriptPackage { try transcriptPackage.validate(); return }
        guard schemaVersion == 3, UUID(uuidString: conversationID) != nil, DateKeys.isValidDayKey(dayKey),
              TimeZone(identifier: timeZone) != nil || timeZone == "legacy_unrecorded",
              revision > 0, ["capturing", "ended", "interrupted"].contains(state), (state != "ended" || endedAt != nil), startedAt.timeIntervalSinceReferenceDate.isFinite,
              endedAt.map({ $0.timeIntervalSinceReferenceDate.isFinite }) ?? true,
              recoveryObservedAt.map({ $0.timeIntervalSinceReferenceDate.isFinite }) ?? true,
              playback.playedFrames >= 0, playback.queuedFrames >= 0,
              Set(turns.map(\.id)).count == turns.count else { throw SupabaseBackupError.invalidRecord }
        for turn in turns {
            guard turn.id.lowercased().hasPrefix(conversationID.lowercased() + ":"),
                  ["user", "assistant"].contains(turn.speaker), turn.heard == "unverified",
                  turn.receivedAt.timeIntervalSinceReferenceDate.isFinite,
                  turn.startMS.map({ $0.isFinite && $0 >= 0 }) ?? true,
                  turn.endMS.map({ $0.isFinite && $0 >= 0 }) ?? true,
                  !(turn.startMS != nil && turn.endMS != nil && turn.startMS! > turn.endMS!),
                  ["provisional", "session_closed", "interrupted", "uncertain_after_interruption"].contains(turn.completion),
                  !(state == "ended" && turn.completion == "provisional"),
                  ["speaker_change_inferred", "overlap_inferred"].contains(turn.boundary),
                  ["none_observed", "output_stopped_with_audio_queued", "possible_session_interruption"].contains(turn.interruptionStatus)
            else { throw SupabaseBackupError.invalidRecord }
        }
    }
}

struct TurnCheckpoint: Codable, Equatable, Sendable {
    var session_payload: TurnSession
    var expected_revision: Int
    // Persist the request format so upgrading cannot change a lost-ack replay.
    var storageVersion: Int? = nil
}

/// Local event pieces are recovery evidence during staging, never new cloud rows in this protocol.
struct TurnPiece: Codable, Equatable, Sendable {
    var id: String; var speaker: String; var text: String
    var startMS: Double?; var endMS: Double?; var sequence: Int; var receivedAt: Date
}
private struct ServerRecoveryCopy: Codable {
    var digest: String
    var baselineFingerprint: String
    var session: TurnSession
}
private struct ServerRecoveryHold: Codable, Equatable {
    var kind: String
    var status: String
    var candidateDigest: String?
    var remoteRevision: Int?
}
private struct TurnOutbox: Codable {
    var session: TurnSession
    var pieces: [TurnPiece] = []
    var conflictingPieces: [TurnPiece] = []
    var acknowledgedRevision = 0
    var acknowledgedStorageVersion: Int?
    // Exact, freshly inspected legacy acknowledgement used only for additive compact-table promotion.
    // It never replaces the local capture or authorizes accepting changed words.
    var legacyAcknowledgedSession: TurnSession?
    var acknowledgedSourceIDs: Set<String>? = []
    // Persist before sending. A lost acknowledgement must replay THIS snapshot before a newer one.
    var inFlight: TurnCheckpoint?
    var failure: String?
    // Additive local-only fields: original session/pieces/inFlight/acknowledgements remain untouched.
    var serverCopies: [ServerRecoveryCopy]?
    var acceptedServerDigest: String?
    var serverHold: ServerRecoveryHold?
    var recoveryProjectionState: String?
    var recoveryProjectionMessage: String?
}

@MainActor @Observable final class ConversationTurnCapture {
    struct StatusRow: Identifiable {
        var id: String; var speaker: String; var date: Date; var status: String
    }
    struct ServerCheckTarget: Equatable, Sendable { var sessionID: String; var dayKey: String }
    struct ServerRecoveryRow: Identifiable {
        var id: String; var sessionID: String; var dayKey: String
        var canAccept: Bool; var accepted: Bool; var needsProjection: Bool; var status: String
        var localRevision: Int; var remoteRevision: Int?; var newCaptionCount: Int
    }
    private struct Archive: Codable {
        var version = 1
        var generation = 0
        var owner: String?
        var records: [TurnOutbox] = []
        // Optional so existing outboxes remain readable. Explicit saved choices outrank launch hints.
        var canaryEnabled: Bool?
        var uploadsPaused: Bool?
    }
    private let launchDefault: Bool
    var enabled: Bool { archive.canaryEnabled ?? launchDefault }
    var uploadsPaused: Bool { archive.uploadsPaused ?? !enabled }
    var hasRetainedData: Bool { loadFailed || !archive.records.isEmpty }
    func hasSession(_ id: UUID) -> Bool { !loadFailed && archive.records.contains { $0.session.conversationID == id.uuidString } }
    var canChangeCanary: Bool { !loadFailed && diskCurrent && !localConflict && !syncing && !archive.records.contains { $0.session.state == "capturing" } }
    private let url: URL
    private let write: (Data, URL) throws -> Void
    private var archive = Archive()
    // RAM-only proof of exact bytes already fully decoded, or encoded by this writer.
    // Disk is still read/hashed on every persist; metadata alone is never trusted.
    @ObservationIgnored private var verifiedDisk: (digest: SHA256.Digest, generation: Int)?
    #if DEBUG
    @ObservationIgnored private(set) var diskValidationDecodeCount = 0
    #endif
    private var loadFailed = false
    private var localConflict = false
    private var diskCurrent = true
    private(set) var localError: String?
    private(set) var syncError: String?
    private(set) var syncing = false
    private var closedDrainRequested = false
    private var syncWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var retiredCloudSessions = Set<String>()
    private var requestedRevisions: [String: Int] = [:]
    var canRetryLocalSave: Bool { !loadFailed && !localConflict }
    var snapshots: [TurnSession] { loadFailed ? [] : archive.records.map { effectiveSession($0) } }
    var hasPending: Bool { pendingCheckpointCount > 0 }
    var pendingCheckpointCount: Int {
        archive.records.filter { !retiredCloudSessions.contains($0.session.conversationID.lowercased()) && $0.acceptedServerDigest == nil && ($0.inFlight != nil || $0.acknowledgedRevision < $0.session.revision) }.count
    }
    var pendingSourceEventCount: Int {
        archive.records.reduce(0) { count, record in
            guard !retiredCloudSessions.contains(record.session.conversationID.lowercased()), record.acceptedServerDigest == nil, record.acknowledgedRevision < record.session.revision else { return count }
            return count + Set(record.pieces.map(\.id)).subtracting(record.acknowledgedSourceIDs ?? []).count
        }
    }
    var rows: [StatusRow] {
        guard !loadFailed else { return [] }
        return archive.records.flatMap { record in effectiveSession(record).turns.map { turn in
            let status: String
            if retiredCloudSessions.contains(record.session.conversationID.lowercased()) { status = "Historical cloud test retired · local copy kept" }
            else if !diskCurrent { status = "Not saved · retry" }
            else if let hold = record.serverHold { status = hold.status }
            else if record.acceptedServerDigest != nil {
                status = record.recoveryProjectionState == "saved" ? "Server recovery saved on phone" : "Server recovery saved · journal source review needed"
            } else if record.session.integrityWarning != nil { status = "Saved on phone · caption needs review" }
            else if turn.changedAtRevision <= record.acknowledgedRevision { status = "Synced" }
            else if uploadsPaused { status = "Saved on phone · uploads paused" }
            else { status = record.failure == nil ? "Saved on phone · waiting" : "Saved on phone · sync failed" }
            return StatusRow(id: turn.id, speaker: turn.speaker == "user" ? "You" : "GPT",
                date: turn.startMS.map { effectiveSession(record).startedAt.addingTimeInterval($0 / 1000) } ?? turn.receivedAt, status: status)
        } }
    }
    var recoveryRows: [ServerRecoveryRow] {
        guard !loadFailed else { return [] }
        return archive.records.compactMap { record in
            guard !retiredCloudSessions.contains(record.session.conversationID.lowercased()) else { return nil }
            let digest = record.serverHold?.candidateDigest ?? record.acceptedServerDigest
            let copy = record.serverCopies?.first { $0.digest == digest }
            guard record.serverHold != nil || record.acceptedServerDigest != nil else { return nil }
            let accepted = digest != nil && digest == record.acceptedServerDigest
            let pendingProjection = record.acceptedServerDigest != nil && record.recoveryProjectionState != "saved"
            return ServerRecoveryRow(id: digest ?? record.session.conversationID + ":server-check", sessionID: record.session.conversationID,
                dayKey: record.session.dayKey, canAccept: record.serverHold?.candidateDigest != nil && !accepted && diskCurrent && !syncing,
                accepted: accepted, needsProjection: pendingProjection,
                status: record.serverHold?.status ?? record.recoveryProjectionMessage ?? (pendingProjection ? "Recovered raw copy saved; journal source review needed" : "Recovered source projected on phone"),
                localRevision: record.session.revision, remoteRevision: copy?.session.revision ?? record.serverHold?.remoteRevision,
                newCaptionCount: max(0, (copy?.session.sourceHashes.count ?? 0) - record.session.sourceHashes.count))
        }
    }
    func hasServerRecoveryHold(sessionID: UUID) -> Bool {
        if loadFailed { return true }
        guard let hold = archive.records.first(where: { $0.session.conversationID == sessionID.uuidString })?.serverHold else { return false }
        return hold.kind != "unavailable"
    }
    private func acceptedCopy(_ record: TurnOutbox) -> ServerRecoveryCopy? {
        record.serverCopies?.first { $0.digest == record.acceptedServerDigest }
    }
    private func effectiveSession(_ record: TurnOutbox) -> TurnSession { acceptedCopy(record)?.session ?? record.session }

    init(enabled: Bool? = nil,
         directory: URL = URL.applicationSupportDirectory.appending(path: "TurnCaptureStage"),
         write: @escaping (Data, URL) throws -> Void = { try $0.write(to: $1, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }) {
        #if DEBUG
        let defaultDirectory = URL.applicationSupportDirectory.appending(path: "TurnCaptureStage")
        let directory = directory == defaultDirectory ? ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"].map { directory.appending(path: "UITests/" + $0) } ?? directory : directory
        #endif
        self.launchDefault = enabled ?? (ProcessInfo.processInfo.environment["JOURNAL_TURN_CAPTURE_STAGE"] != "0")
        self.url = directory.appending(path: "outbox.json"); self.write = write
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                let data = try Data(contentsOf: url)
                archive = try JSONDecoder().decode(Archive.self, from: data)
                guard archive.version == 1 else { throw CaptureError.invalid }
                for record in archive.records {
                    for copy in record.serverCopies ?? [] {
                        guard copy.digest == (try serverDigest(copy.session)) else { throw CaptureError.invalid }
                        try validateRecovery(copy.session, for: record, restoringCopy: true)
                    }
                    if record.acceptedServerDigest != nil, acceptedCopy(record) == nil { throw CaptureError.invalid }
                }
                verifiedDisk = (SHA256.hash(data: data), archive.generation)
                for i in archive.records.indices where archive.records[i].session.state == "capturing" {
                    archive.records[i].session.state = "interrupted"
                    // The restart time is not the actual time speech stopped.
                    archive.records[i].session.recoveryObservedAt = .now
                    archive.records[i].session.revision += 1
                    rebuild(i)
                }
                try persist()
            }
        } catch {
            loadFailed = true; diskCurrent = false
            localError = "Conversation checkpoint could not be opened. Existing files were kept."
        }
    }

    /// Applies only to new sessions. Retained sources are always loaded, including after rollback.
    func setCanaryEnabled(_ value: Bool) throws {
        guard canChangeCanary else { throw CaptureError.busy }
        try updateControls { state in
            state.canaryEnabled = value
            if !value { state.uploadsPaused = true }
            else if state.uploadsPaused == nil { state.uploadsPaused = false }
        }
    }
    /// Does not cancel an already dispatched request: its exact acknowledgement is still recorded.
    func setUploadsPaused(_ value: Bool) throws {
        guard !loadFailed, diskCurrent, !localConflict else { throw CaptureError.invalid }
        try updateControls { $0.uploadsPaused = value }
    }
    private func updateControls(_ change: (inout Archive) -> Void) throws {
        let previous = archive
        change(&archive)
        do { try persist() }
        catch { archive = previous; throw error }
    }

    func begin(id: UUID, startedAt: Date, dayKey: String, timeZone: TimeZone = .current) {
        guard enabled, !loadFailed, !archive.records.contains(where: { $0.session.conversationID == id.uuidString }) else { return }
        archive.records.append(.init(session: .init(conversationID: id.uuidString, dayKey: dayKey, timeZone: timeZone.identifier, startedAt: startedAt)))
        save()
    }

    /// Adopt retained local captions without rewriting/deleting the legacy store.
    func adoptClosedSession(_ session: TurnSession, pieces: [TurnPiece]) throws {
        guard !loadFailed, diskCurrent, !localConflict, session.state != "capturing",
              session.endedAt != nil, UUID(uuidString: session.conversationID) != nil,
              Set(pieces.map(\.id)).count == pieces.count,
              pieces.map(\.sequence).sorted() == Array(0..<pieces.count) else { throw CaptureError.invalid }
        if hasSession(UUID(uuidString: session.conversationID)!) { return }
        let previous = archive
        archive.records.append(.init(session: session, pieces: pieces))
        rebuild(archive.records.count - 1)
        do { try persist() } catch { archive = previous; throw error }
    }

    func receive(_ event: LiveVoiceEvent, sessionID: UUID) {
        guard !loadFailed, let speaker = event.speaker, let text = event.text,
              let i = archive.records.firstIndex(where: { $0.session.conversationID == sessionID.uuidString }),
              archive.records[i].session.state == "capturing" else { return }
        if let old = archive.records[i].pieces.first(where: { $0.id == event.id }) {
            if old.text != text || old.speaker != speaker || old.startMS != event.startMS || old.endMS != event.endMS {
                archive.records[i].conflictingPieces.append(.init(id: event.id, speaker: speaker, text: text,
                    startMS: event.startMS, endMS: event.endMS, sequence: archive.records[i].pieces.count, receivedAt: event.receivedAt))
                archive.records[i].session.integrityWarning = "Conflicting caption identity; both received versions are kept locally."
                archive.records[i].session.revision += 1
                save()
            }
            return
        }
        if (event.object["event_id"] as? String)?.isEmpty != false {
            archive.records[i].session.integrityWarning = "Caption identity is missing; retries cannot be verified."
        }
        archive.records[i].pieces.append(.init(id: event.id, speaker: speaker, text: text, startMS: event.startMS, endMS: event.endMS, sequence: archive.records[i].pieces.count, receivedAt: event.receivedAt))
        archive.records[i].session.revision += 1
        rebuild(i); save()
    }

    func completeTranscriptRecovery(sessionID: UUID, append: SessionTranscript.RecoveryAppend?) throws {
        guard !loadFailed, diskCurrent,
              let i = archive.records.firstIndex(where: { $0.session.conversationID == sessionID.uuidString }),
              archive.records[i].session.state != "capturing" else { throw CaptureError.invalid }
        if let prior = archive.records[i].session.recoveryAppend {
            guard prior == append else { throw CaptureError.conflict }
            return
        }
        if archive.records[i].session.transcriptFinalized == true && append == nil { return }
        let previous = archive
        archive.records[i].session.recoveryAppend = append
        archive.records[i].session.transcriptFinalized = true
        archive.records[i].session.revision += 1
        do { try persist() } catch { archive = previous; throw error }
    }
    func transcriptPackage(sessionID: UUID) throws -> SessionTranscript {
        guard !loadFailed, diskCurrent,
              let record = archive.records.first(where: { $0.session.conversationID == sessionID.uuidString }),
              record.session.integrityWarning == nil else { throw CaptureError.invalid }
        let result = SessionTranscript(session: record.session)
        try result.validate()
        return result
    }

    func journalWords(for package: SessionTranscript) throws -> String {
        guard let record = archive.records.first(where: { $0.session.conversationID == package.conversationID }),
              SessionTranscript(session: record.session) == package else { throw CaptureError.invalid }
        let words = record.session.turns.filter { $0.speaker == "user" }.map(\.text).joined(separator: "\n")
        return SessionTranscript.assemble(live: words, recovery: record.session.recoveryAppend?.text)
    }

    func prepareFullTranscriptUpload(sessionID: UUID) throws {
        guard !loadFailed, diskCurrent, !localConflict,
              let i = archive.records.firstIndex(where: { $0.session.conversationID == sessionID.uuidString }),
              archive.records[i].session.state != "capturing" else { throw CaptureError.invalid }
        let record = archive.records[i]
        let oldAcknowledgment = record.acknowledgedRevision >= record.session.revision && record.acknowledgedStorageVersion != 4
        let oldPending = record.inFlight.map { $0.storageVersion != 4 && $0.session_payload.revision == record.session.revision } ?? false
        guard oldAcknowledgment || oldPending else { return }
        let previous = archive
        archive.records[i].session.revision += 1
        do { try persist() } catch { archive = previous; throw error }
    }

    func transcriptAcknowledged(sessionID: UUID, revision: Int) -> Bool {
        guard !loadFailed, diskCurrent, !localConflict,
              let record = archive.records.first(where: { $0.session.conversationID == sessionID.uuidString }) else { return false }
        return record.serverHold == nil && record.acceptedServerDigest == nil && record.inFlight == nil
            && record.session.revision == revision && record.acknowledgedRevision == revision
            && record.acknowledgedStorageVersion == 4
    }

    func observePlayback(_ playback: TurnPlayback, sessionID: UUID) {
        guard !loadFailed, let i = archive.records.firstIndex(where: { $0.session.conversationID == sessionID.uuidString }),
              archive.records[i].session.state == "capturing", archive.records[i].session.playback != playback else { return }
        archive.records[i].session.playback = playback
        // Ordinary per-buffer totals are best effort; captions/checkpoints persist the latest totals.
        // Stops and interruptions must still be durable immediately.
        guard playback.stopped || playback.interrupted else { return }
        archive.records[i].session.revision += 1
        rebuild(i); save()
    }

    func finish(id: UUID, confirmed: Bool, at: Date = .now) {
        guard !loadFailed, let i = archive.records.firstIndex(where: { $0.session.conversationID == id.uuidString }),
              archive.records[i].session.state == "capturing" else { return }
        archive.records[i].session.state = confirmed ? "ended" : "interrupted"
        archive.records[i].session.transcriptFinalized = confirmed
        archive.records[i].session.endedAt = at
        archive.records[i].session.revision += 1
        rebuild(i); save()
    }

    private func rebuild(_ i: Int) {
        let previous = archive.records[i].session.turns
        let session = archive.records[i].session
        let pieces = archive.records[i].pieces.sorted {
            let a = $0.startMS ?? Double($0.sequence), b = $1.startMS ?? Double($1.sequence)
            return a == b ? $0.sequence < $1.sequence : a < b
        }
        var groups: [[TurnPiece]] = []
        // Silence/network gaps never finalize a turn. Overlapping speaker runs remain explicitly inferred.
        for piece in pieces {
            if groups.last?.last?.speaker == piece.speaker { groups[groups.count - 1].append(piece) }
            else { groups.append([piece]) }
        }
        var used = Set<String>()
        var turns: [CapturedTurn] = []
        for group in groups {
            let ids = group.map(\.id)
            let old = previous.first { !used.contains($0.id) && !$0.sourceEventIDs.filter(ids.contains).isEmpty }
            // A logical turn is not a provider caption event. Preserve existing identities,
            // including older persisted ones referenced by HWMT/receipts, but allocate
            // an opaque ID for every newly assembled run (not one ID per word).
            let id = old?.id ?? session.conversationID + ":turn:" + UUID().uuidString.lowercased()
            used.insert(id)
            let start = group.compactMap(\.startMS).min(), end = group.compactMap(\.endMS).max()
            var turn = CapturedTurn(id: id, sessionID: session.conversationID, speaker: group[0].speaker,
                startMS: start, endMS: end, receivedAt: old?.receivedAt ?? group[0].receivedAt,
                text: group.map(\.text).joined(), sourceEventIDs: ids,
                interrupted: false, completion: session.state == "capturing" ? "provisional" : "session_closed",
                changedAtRevision: session.revision)
            if let prior = turns.last, let start, let priorEnd = prior.endMS, start < priorEnd { turn.boundary = "overlap_inferred" }
            if let old, old.text == turn.text, old.sourceEventIDs == ids, old.startMS == start, old.endMS == end,
               old.completion == turn.completion, old.boundary == turn.boundary, !old.interrupted { turn.changedAtRevision = old.changedAtRevision }
            turns.append(turn)
        }
        if session.state == "interrupted" || session.playback.interrupted {
            if let last = turns.lastIndex(where: { $0.speaker == "assistant" }) {
                let confirmedStop = session.playback.stopped && session.playback.queuedFrames > 0
                turns[last].interrupted = confirmedStop
                turns[last].interruptionStatus = confirmedStop ? "output_stopped_with_audio_queued" : "possible_session_interruption"
                turns[last].completion = confirmedStop ? "interrupted" : "uncertain_after_interruption"
                turns[last].changedAtRevision = session.revision
            }
        }
        archive.records[i].session.turns = turns
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let encoded = archive.records[i].pieces.map { piece -> (String, Data) in
            (piece.id, try! encoder.encode(piece))
        }
        archive.records[i].session.sourcePieces = Dictionary(uniqueKeysWithValues: encoded.map {
            ($0.0, String(decoding: $0.1, as: UTF8.self))
        })
        archive.records[i].session.sourceHashes = Dictionary(uniqueKeysWithValues: encoded.map {
            ($0.0, SHA256.hash(data: $0.1).map { String(format: "%02x", $0) }.joined())
        })
    }

    /// Reconstruct a compact server checkpoint only from independently retained local event proofs.
    /// Unknown or changed server words are held, never assigned invented original event identities.
    func locallyProvenSnapshot(_ stored: StoredConversation) throws -> TurnSession {
        try stored.validate()
        guard let record = archive.records.first(where: { $0.session.conversationID.lowercased() == stored.conversationID.lowercased() }) else { throw CaptureError.conflict }
        if let package = stored.transcriptPackage {
            for candidate in [effectiveSession(record), record.inFlight?.session_payload].compactMap({ $0 }) {
                if SessionTranscript(session: candidate) == package { return candidate }
            }
            guard package.revision == record.acknowledgedRevision else { throw CaptureError.conflict }
            let ids = record.acknowledgedSourceIDs ?? []
            let pieces = record.pieces.filter { ids.contains($0.id) }.sorted {
                let a = $0.startMS ?? Double($0.sequence), b = $1.startMS ?? Double($1.sequence)
                return a == b ? $0.sequence < $1.sequence : a < b
            }
            var groups: [[TurnPiece]] = []
            for piece in pieces {
                if groups.last?.last?.speaker == piece.speaker { groups[groups.count - 1].append(piece) }
                else { groups.append([piece]) }
            }
            var proof = record.session
            proof.state = package.state; proof.revision = package.revision; proof.endedAt = package.endedAt
            if package.recoveryStartUTF8 == nil { proof.recoveryAppend = nil }
            proof.sourceHashes = proof.sourceHashes.filter { ids.contains($0.key) }
            proof.sourcePieces = proof.sourcePieces?.filter { ids.contains($0.key) }
            proof.turns = groups.enumerated().map { index, group in
                CapturedTurn(id: package.conversationID + ":ack:" + String(index), sessionID: package.conversationID,
                    speaker: group[0].speaker, startMS: group.compactMap(\.startMS).min(), endMS: group.compactMap(\.endMS).max(),
                    receivedAt: group[0].receivedAt, text: group.map(\.text).joined(), sourceEventIDs: group.map(\.id),
                    interrupted: false, completion: package.state == "capturing" ? "provisional" : "session_closed", changedAtRevision: package.revision)
            }
            guard SessionTranscript(session: proof) == package else { throw CaptureError.conflict }
            return proof
        }
        for candidate in [effectiveSession(record), record.inFlight?.session_payload, record.legacyAcknowledgedSession].compactMap({ $0 }) where StoredConversation(candidate) == stored { return candidate }
        guard stored.revision == record.acknowledgedRevision, stored.state == "capturing" else { throw CaptureError.conflict }
        let ids = record.acknowledgedSourceIDs ?? []
        var proof = record.session
        proof.state = stored.state; proof.revision = stored.revision; proof.endedAt = stored.endedAt
        proof.recoveryObservedAt = stored.recoveryObservedAt; proof.playback = stored.playback
        proof.sourcePieces = proof.sourcePieces?.filter { ids.contains($0.key) }
        proof.sourceHashes = proof.sourceHashes.filter { ids.contains($0.key) }
        let pieces = record.pieces.filter { ids.contains($0.id) }.sorted {
            let a = $0.startMS ?? Double($0.sequence), b = $1.startMS ?? Double($1.sequence)
            return a == b ? $0.sequence < $1.sequence : a < b
        }
        var groups: [[TurnPiece]] = []
        for piece in pieces {
            if groups.last?.last?.speaker == piece.speaker { groups[groups.count - 1].append(piece) }
            else { groups.append([piece]) }
        }
        guard groups.count == stored.turns.count else { throw CaptureError.conflict }
        proof.turns = zip(stored.turns, groups).map { turn, group in
            CapturedTurn(id: turn.id, sessionID: stored.conversationID, speaker: turn.speaker,
                startMS: turn.startMS, endMS: turn.endMS, receivedAt: turn.receivedAt, text: turn.text,
                sourceEventIDs: group.map(\.id), interrupted: turn.interrupted,
                interruptionStatus: turn.interruptionStatus, completion: turn.completion, boundary: turn.boundary,
                heard: turn.heard, changedAtRevision: stored.revision)
        }
        _ = try DailyConversationSource.validatedPieces(proof)
        guard StoredConversation(proof) == stored else { throw CaptureError.conflict }
        return proof
    }

    /// A receipt can reference only a durable acknowledged closed schema-3 parent.
    /// Replays an older staged acknowledgement into the compact table only when a new receipt needs it.
    func prepareContributionUpload(sessionID: UUID, owner: String) throws -> Bool {
        guard !loadFailed, !localConflict, diskCurrent,
              archive.owner == nil || archive.owner == owner,
              let i = archive.records.firstIndex(where: { $0.session.conversationID == sessionID.uuidString }),
              archive.records[i].session.state != "capturing", archive.records[i].session.integrityWarning == nil,
              archive.records[i].serverHold == nil, archive.records[i].acceptedServerDigest == nil else { return false }
        if ![3, 4].contains(archive.records[i].acknowledgedStorageVersion ?? 0),
           archive.records[i].inFlight == nil, archive.records[i].acknowledgedRevision >= archive.records[i].session.revision {
            let previous = archive
            archive.records[i].inFlight = .init(session_payload: archive.records[i].session,
                expected_revision: archive.records[i].acknowledgedRevision)
            do { try persist() } catch { archive = previous; throw error }
        }
        return [3, 4].contains(archive.records[i].acknowledgedStorageVersion ?? 0) && archive.records[i].inFlight == nil
            && archive.records[i].acknowledgedRevision >= archive.records[i].session.revision
    }

    /// Immutable local sources can rebuild a failed derived SwiftData insert without changing the outbox.
    func hwmtSnapshots(owner: String?) throws -> [TurnSession] {
        guard !loadFailed, !localConflict, diskCurrent else { throw HWMT.Failure.held }
        if let bound = archive.owner, bound != owner { throw HWMT.Failure.owner }
        if FileManager.default.fileExists(atPath:url.path) {
            struct Head: Decodable { var generation: Int }
            guard try JSONDecoder().decode(Head.self,from:Data(contentsOf:url)).generation == archive.generation else { throw HWMT.Failure.held }
        } else if !archive.records.isEmpty { throw HWMT.Failure.held }
        return archive.records.map { record in
            var session = effectiveSession(record)
            if record.serverHold != nil || (record.acceptedServerDigest != nil && record.recoveryProjectionState != "saved") {
                session.integrityWarning = "Server source needs review"
            }
            return session
        }
    }

    func retainedPieces(for sessionID: UUID) -> [TurnPiece]? {
        guard !loadFailed, !localConflict,
              let record = archive.records.first(where: { $0.session.conversationID == sessionID.uuidString }) else { return nil }
        if let accepted = acceptedCopy(record) { return try? DailyConversationSource.validatedClosedPieces(accepted.session) }
        return record.pieces
    }

    func retryLocalSave() { guard canRetryLocalSave else { return }; save() }
    private func save() {
        do { try persist(); diskCurrent = true; localError = nil }
        catch {
            diskCurrent = false
            localConflict = (error as? CaptureError) == .conflict
            localError = localConflict ? "The disk checkpoint changed elsewhere. Its newer copy was kept; this capture needs review." : "Conversation is not saved to disk. Retry saving; the existing checkpoint was kept."
        }
    }
    private func persist() throws {
        // One app writer, serialized by MainActor. Reject a second instance's stale disk snapshot.
        if FileManager.default.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            let digest = SHA256.hash(data: data)
            if verifiedDisk?.generation != archive.generation || verifiedDisk?.digest != digest {
                #if DEBUG
                diskValidationDecodeCount += 1
                #endif
                // Changed bytes still undergo the original complete decode. A matching
                // generation alone must not accept malformed records or a stale writer.
                let disk = try JSONDecoder().decode(Archive.self, from: data)
                guard disk.generation == archive.generation else { throw CaptureError.conflict }
            }
        }
        var next = archive; next.generation += 1
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(next)
        try write(data, url)
        archive.generation = next.generation
        verifiedDisk = (SHA256.hash(data: data), next.generation)
    }

    /// Joining End callers wait for the existing serialized pass, not a new uploader.
    /// Cancellation releases only that caller; it cannot cancel another session's upload.
    private func waitForCurrentSync() async {
        guard syncing else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume() }
                else { syncWaiters[id] = continuation }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.syncWaiters.removeValue(forKey: id)?.resume() }
        }
    }

    func sync(owner: String, drainClosed: Bool = false, waitForCompletion: Bool = false, immutableSessionStorage: Bool = false, storageVersion: Int = 3, retiredSessionIDs: Set<String> = [],
              inspect: (([ServerCheckTarget]) async throws -> [TurnSession])? = nil,
              inspectOnly: Bool = false, receiptObserved: ((String,Int,Bool)->Void)? = nil, upload: (TurnCheckpoint) async throws -> Int) async {
        guard !loadFailed, diskCurrent, inspectOnly || !uploadsPaused || !retiredSessionIDs.isEmpty else { return }
        if syncing {
            if !inspectOnly, archive.owner == owner {
                closedDrainRequested = closedDrainRequested || drainClosed
                for record in archive.records { requestedRevisions[record.session.conversationID] = record.session.revision }
                if waitForCompletion { await waitForCurrentSync() }
            }
            return
        }
        syncing = true; closedDrainRequested = inspectOnly ? false : drainClosed
        defer {
            syncing = false; closedDrainRequested = false; requestedRevisions = [:]
            let completed = Array(syncWaiters.values); syncWaiters.removeAll()
            completed.forEach { $0.resume() }
        }
        do {
            guard archive.owner == nil || archive.owner == owner else { throw CaptureError.owner }
            if archive.owner == nil { archive.owner = owner; try persist() }
        } catch {
            syncError = "Conversation backup could not bind this phone checkpoint to the signed-in owner."
            save()
            return
        }
        retiredCloudSessions = Set(retiredSessionIDs.map { $0.lowercased() })
        var inspected: [String: String] = [:]
        var failures: [String] = []
        // Start with this pass's snapshot, then discover closed sessions arriving during awaits.
        // A failed session is attempted once per pass, so it cannot starve an independently closed session.
        let initialIDs = Set(archive.records.map { $0.session.conversationID })
        var attemptedRevision: [String: Int] = [:]
        var failedIDs = Set<String>()
        while true {
            if let inspect { await inspectClosed(owner: owner, fingerprints: &inspected, skippingImmutable: immutableSessionStorage && !inspectOnly, inspect: inspect) }
            // Read-only discovery cannot authorize writes itself. A separate same-owner End request may.
            guard !uploadsPaused, !inspectOnly || closedDrainRequested || !requestedRevisions.isEmpty else { break }
            guard let next = archive.records.first(where: { record in
            let id = record.session.conversationID
            guard !retiredCloudSessions.contains(id.lowercased()), !failedIDs.contains(id), record.acceptedServerDigest == nil, record.serverHold == nil else { return false }
            if initialIDs.contains(id), attemptedRevision[id] == nil { return true }
            let pending = record.inFlight != nil || record.session.revision > record.acknowledgedRevision
            let requested = (requestedRevisions[id] ?? 0) > (attemptedRevision[id] ?? 0)
            return (requested || closedDrainRequested && record.session.state != "capturing") && pending
                && attemptedRevision[id] != record.session.revision
            }) else { break }
            guard diskCurrent else { break }
            let id = next.session.conversationID
            attemptedRevision[id] = next.session.revision
            requestedRevisions.removeValue(forKey: id)
            guard let i = archive.records.firstIndex(where: { $0.session.conversationID == id }),
                  archive.records[i].inFlight != nil || archive.records[i].session.revision > archive.records[i].acknowledgedRevision else { continue }
            do {
                guard archive.records[i].session.integrityWarning == nil else { throw CaptureError.invalid }
                // At End, a lost-receipt replay may precede the final closed snapshot.
                // The closed source cannot grow, so at most two requests are needed.
                var attempts = closedDrainRequested && archive.records[i].session.state != "capturing" ? 2 : 1
                while attempts > 0 {
                    attempts -= 1
                    guard archive.records[i].inFlight != nil || archive.records[i].session.revision > archive.records[i].acknowledgedRevision else { break }
                    if archive.records[i].inFlight == nil {
                        let record = archive.records[i]
                        if immutableSessionStorage, ![3, 4].contains(record.acknowledgedStorageVersion ?? 0),
                           let legacy = record.legacyAcknowledgedSession {
                            // Existing RPC safely copies this exact old acknowledgement into the compact table.
                            // Freeze/replay it before the newer full-transcript request, including after lost ack.
                            archive.records[i].inFlight = .init(session_payload: legacy, expected_revision: legacy.revision, storageVersion: 3)
                        } else {
                            archive.records[i].inFlight = .init(session_payload: record.session, expected_revision: record.acknowledgedRevision, storageVersion: immutableSessionStorage ? storageVersion : nil)
                        }
                        try persist()
                    }
                    guard !uploadsPaused else { break }
                    let request = archive.records[i].inFlight!
                    let ack = try await upload(request)
                    guard ack == request.session_payload.revision else { throw CaptureError.invalid }
                    archive.records[i].acknowledgedRevision = ack
                    if immutableSessionStorage { archive.records[i].acknowledgedStorageVersion = request.storageVersion ?? 3 }
                    if immutableSessionStorage, request.storageVersion == 4 { archive.records[i].legacyAcknowledgedSession = nil }
                    archive.records[i].acknowledgedSourceIDs = Set(request.session_payload.sourceHashes.keys)
                    // Retire only this acknowledged envelope; keep newer words and canonical local sources.
                    archive.records[i].inFlight = nil; archive.records[i].failure = nil
                    do {try persist();receiptObserved?(id,ack,true)}
                    catch {receiptObserved?(id,ack,false);throw error}
                    inspected[id] = try baseFingerprint(archive.records[i])
                    // End may have requested a drain while this upload was suspended. Reuse this
                    // serialized uploader for the final closed snapshot; do not wait for another timer.
                    if closedDrainRequested, archive.records[i].session.state != "capturing",
                       archive.records[i].session.revision > archive.records[i].acknowledgedRevision {
                        attempts = max(attempts, 1)
                    }
                }
            } catch {
                if (error as? CaptureError) == .paused { break }
                failedIDs.insert(id)
                let message = (error as? CaptureError) == .conflict
                    ? "Cloud has a newer checkpoint. Your phone copy is kept; review is needed before replacing anything."
                    : "Conversation backup failed. Your phone checkpoint is kept; retry backup."
                failures.append(message)
                archive.records[i].failure = "sync failed"
                save()
            }
        }
        syncError = failures.first ?? archive.records.filter { !retiredCloudSessions.contains($0.session.conversationID.lowercased()) }.compactMap { $0.serverHold?.status }.first
    }

    struct RecoveryBaseline: Encodable, Sendable {
        var session: TurnSession; var pieces: [TurnPiece]; var conflicts: [TurnPiece]
        var acknowledgedRevision: Int; var acknowledgedSourceIDs: [String]; var inFlight: TurnCheckpoint?
        var acceptedServerDigest: String?
    }
    nonisolated private static func encodedDigest<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return SHA256.hash(data: try encoder.encode(value)).map { String(format: "%02x", $0) }.joined()
    }
    nonisolated static func inspectionFingerprints(_ baselines: [RecoveryBaseline],
                                                   willHash: (@Sendable () -> Void)? = nil) async -> [String?] {
        await Task.detached(priority: .utility) {
            willHash?()
            return baselines.map { try? Self.encodedDigest($0) }
        }.value
    }
    private func serverDigest(_ session: TurnSession) throws -> String { try Self.encodedDigest(session) }
    private func baseFingerprint(_ record: TurnOutbox) throws -> String {
        try Self.encodedDigest(RecoveryBaseline(session: record.session, pieces: record.pieces, conflicts: record.conflictingPieces,
            acknowledgedRevision: record.acknowledgedRevision, acknowledgedSourceIDs: (record.acknowledgedSourceIDs ?? []).sorted(),
            inFlight: record.inFlight, acceptedServerDigest: record.acceptedServerDigest))
    }
    private func requireProofSubset(_ prior: TurnSession, of remote: TurnSession) throws {
        guard prior.conversationID == remote.conversationID, prior.dayKey == remote.dayKey,
              prior.startedAt == remote.startedAt, prior.timeZone == remote.timeZone else { throw CaptureError.conflict }
        for (event, hash) in prior.sourceHashes {
            guard let raw = prior.sourcePieces?[event], remote.sourceHashes[event] == hash,
                  remote.sourcePieces?[event] == raw else { throw CaptureError.conflict }
        }
    }
    private func validateRecovery(_ remote: TurnSession, for record: TurnOutbox, restoringCopy: Bool = false) throws {
        let pieces = try DailyConversationSource.validatedClosedPieces(remote)
        let current = restoringCopy ? record.session : effectiveSession(record)
        guard current.state != "capturing", record.conflictingPieces.isEmpty,
              remote.conversationID == current.conversationID, remote.dayKey == current.dayKey,
              remote.timeZone == current.timeZone, remote.startedAt == current.startedAt,
              remote.endedAt == current.endedAt, remote.state == current.state,
              remote.recoveryObservedAt == current.recoveryObservedAt,
              remote.playback == current.playback, remote.integrityWarning == current.integrityWarning else { throw CaptureError.conflict }
        let pending = record.inFlight != nil || record.acknowledgedRevision < record.session.revision
        guard remote.revision > current.revision || (pending && remote == current && (restoringCopy || record.acceptedServerDigest == nil)),
              remote.revision >= record.acknowledgedRevision else { throw CaptureError.conflict }
        let originalPieces = try DailyConversationSource.validatedClosedPieces(record.session)
        guard originalPieces == record.pieces.sorted(by: { $0.sequence < $1.sequence }) else { throw CaptureError.conflict }
        try requireProofSubset(record.session, of: remote)
        if let frozen = record.inFlight { try requireProofSubset(frozen.session_payload, of: remote) }
        if !restoringCopy, let accepted = acceptedCopy(record) { try requireProofSubset(accepted.session, of: remote) }
        for observed in record.serverCopies ?? [] where !restoringCopy || observed.session.revision <= remote.revision {
            guard observed.session.revision <= remote.revision else { throw CaptureError.conflict }
            if observed.session.revision == remote.revision { guard observed.session == remote else { throw CaptureError.conflict } }
            try requireProofSubset(observed.session, of: remote)
        }
        let byID = Dictionary(uniqueKeysWithValues: pieces.map { ($0.id, $0) })
        guard record.pieces.allSatisfy({ byID[$0.id] == $0 }) else { throw CaptureError.conflict }
    }

    /// A local-only completion flag can advance the local revision without changing cloud dialogue.
    /// Compare the entire validated source, allowing only that explicitly identified metadata difference.
    private func matchesAcknowledgedClosedSource(_ remote: TurnSession, record: TurnOutbox) throws -> Bool {
        guard record.session.state != "capturing", remote.state != "capturing",
              remote.revision == record.acknowledgedRevision, remote.revision <= record.session.revision,
              record.acceptedServerDigest == nil, (record.serverCopies ?? []).isEmpty,
              record.conflictingPieces.isEmpty else { return false }
        if record.acknowledgedStorageVersion == 4 {
            // Compact readback reconstructs local proof turns with compatibility IDs.
            // Those IDs are not part of the acknowledged wire transcript.
            _ = try DailyConversationSource.validatedClosedPieces(remote)
            let localPieces = try DailyConversationSource.validatedClosedPieces(record.session)
            guard localPieces == record.pieces.sorted(by: { $0.sequence < $1.sequence }) else { return false }
            if let pending = record.inFlight {
                guard pending.storageVersion == 4,
                      pending.expected_revision == record.acknowledgedRevision else { return false }
                if let frozenRecovery = pending.session_payload.recoveryAppend {
                    guard frozenRecovery == record.session.recoveryAppend else { return false }
                }
                _ = try DailyConversationSource.validatedClosedPieces(pending.session_payload)
                try requireProofSubset(remote, of: pending.session_payload)
                try requireProofSubset(pending.session_payload, of: record.session)
            } else { try requireProofSubset(remote, of: record.session) }
            var acknowledgedBase = record.session
            acknowledgedBase.revision = remote.revision
            if remote.recoveryAppend == nil, acknowledgedBase.recoveryAppend != nil {
                guard record.session.revision > remote.revision,
                      record.session.transcriptFinalized == true else { return false }
                acknowledgedBase.recoveryAppend = nil
            }
            return SessionTranscript(session: acknowledgedBase) == SessionTranscript(session: remote)
        }
        if let pending = record.inFlight {
            guard pending.storageVersion == 3, pending.session_payload == remote else { return false }
        }
        _ = try DailyConversationSource.validatedClosedPieces(remote)
        let localPieces = try DailyConversationSource.validatedClosedPieces(record.session)
        guard localPieces == record.pieces.sorted(by: { $0.sequence < $1.sequence }) else { return false }
        var comparable = record.session
        comparable.revision = remote.revision
        if remote.transcriptFinalized == nil { comparable.transcriptFinalized = nil }
        if remote.recoveryAppend == nil, record.session.recoveryAppend != nil {
            // Recovery adds a durable suffix after the old acknowledgment; it does not rewrite
            // the acknowledged captions. Compare the original base, then upload the whole local
            // package (including this suffix and its boundary) at the newer revision.
            guard record.session.revision > remote.revision,
                  record.session.transcriptFinalized == true else { return false }
            try SessionTranscript(session: record.session).validate()
            comparable.recoveryAppend = nil
        }
        return comparable == remote
    }

    private func inspectClosed(owner: String, fingerprints: inout [String: String], skippingImmutable: Bool,
                               inspect: ([ServerCheckTarget]) async throws -> [TurnSession]) async {
        while diskCurrent && archive.owner == owner {
            // Snapshot only immutable values on MainActor. Sorted JSON encoding and
            // hashing every retained source belongs off the UI executor.
            let candidates = archive.records.filter { record in
                !retiredCloudSessions.contains(record.session.conversationID.lowercased()) && record.session.state != "capturing"
                    && !(skippingImmutable && [3, 4].contains(record.acknowledgedStorageVersion ?? 0)
                         && record.serverHold == nil && record.inFlight == nil && record.acknowledgedRevision >= record.session.revision)
            }.map { record in
                RecoveryBaseline(session: record.session, pieces: record.pieces, conflicts: record.conflictingPieces,
                    acknowledgedRevision: record.acknowledgedRevision,
                    acknowledgedSourceIDs: (record.acknowledgedSourceIDs ?? []).sorted(),
                    inFlight: record.inFlight, acceptedServerDigest: record.acceptedServerDigest)
            }
            guard !candidates.isEmpty else { return }
            let calculated = await Self.inspectionFingerprints(candidates)
            guard !Task.isCancelled, diskCurrent, archive.owner == owner else { return }
            let targets = zip(candidates, calculated).compactMap { candidate, digest -> (ServerCheckTarget, String)? in
                guard let digest, fingerprints[candidate.session.conversationID] != digest else { return nil }
                return (ServerCheckTarget(sessionID: candidate.session.conversationID, dayKey: candidate.session.dayKey), digest)
            }
            guard !targets.isEmpty else { return }
            for scopedTarget in targets {
                guard archive.owner == owner else { return }
                let targets = [scopedTarget]
            do {
                let remote = try await inspect(targets.map { $0.0 })
                guard archive.owner == owner else { throw CaptureError.owner }
                let requested = Set(targets.map { $0.0.sessionID })
                guard Set(remote.map { $0.conversationID.lowercased() }).count == remote.count,
                      remote.allSatisfy({ requested.contains($0.conversationID) }) else { throw CaptureError.invalid }
                var changed = false
                for (target, baseline) in targets {
                    guard let index = archive.records.firstIndex(where: { $0.session.conversationID == target.sessionID }),
                          (try? baseFingerprint(archive.records[index])) == baseline else { continue }
                    fingerprints[target.sessionID] = baseline
                    let record = archive.records[index], previous = record.serverHold
                    do {
                        if let server = remote.first(where: { $0.conversationID == target.sessionID }) {
                            let current = effectiveSession(record)
                            let highestSeen = record.serverCopies?.map { $0.session.revision }.max() ?? 0
                            guard server.revision >= highestSeen, server.revision >= record.acknowledgedRevision else { throw CaptureError.conflict }
                            if server == current && (record.acceptedServerDigest != nil || (record.inFlight == nil && record.acknowledgedRevision >= record.session.revision) || record.inFlight?.session_payload == server) {
                                _ = try DailyConversationSource.validatedClosedPieces(server)
                                archive.records[index].serverHold = nil
                            } else if try matchesAcknowledgedClosedSource(server, record: record) {
                                if ![3, 4].contains(record.acknowledgedStorageVersion ?? 0), record.legacyAcknowledgedSession != server {
                                    archive.records[index].legacyAcknowledgedSession = server
                                    changed = true
                                }
                                archive.records[index].serverHold = nil
                            } else if server.state == "capturing", record.acceptedServerDigest == nil, server.revision < current.revision {
                                _ = try DailyConversationSource.validatedPieces(server)
                                try requireProofSubset(server, of: current)
                                archive.records[index].serverHold = nil // Normal unfinished server checkpoint can receive its final snapshot.
                            } else {
                                try validateRecovery(server, for: record)
                                let digest = try serverDigest(server)
                                if !(record.serverCopies ?? []).contains(where: { $0.digest == digest && $0.baselineFingerprint == baseline }) {
                                    if archive.records[index].serverCopies == nil { archive.records[index].serverCopies = [] }
                                    archive.records[index].serverCopies!.append(ServerRecoveryCopy(digest: digest, baselineFingerprint: baseline, session: server))
                                    changed = true
                                }
                                archive.records[index].serverHold = ServerRecoveryHold(kind: "candidate", status: "Server checkpoint available · review recovery before changing the phone's effective copy", candidateDigest: digest, remoteRevision: server.revision)
                            }
                        } else if record.acknowledgedRevision > 0 || record.acceptedServerDigest != nil
                            || !(record.serverCopies ?? []).isEmpty
                            || ["candidate", "blocked", "missing"].contains(record.serverHold?.kind ?? "") {
                            archive.records[index].serverHold = ServerRecoveryHold(kind: "missing", status: "Previously saved server checkpoint is missing · phone copy kept for review", candidateDigest: nil, remoteRevision: nil)
                        } else { archive.records[index].serverHold = nil }
                    } catch {
                        archive.records[index].serverHold = ServerRecoveryHold(kind: "blocked", status: "Server checkpoint cannot be reconciled safely · both sources need review", candidateDigest: nil, remoteRevision: remote.first { $0.conversationID == target.sessionID }?.revision)
                    }
                    changed = changed || previous != archive.records[index].serverHold
                }
                if changed { save() }
            } catch {
                var changed = false
                for (target, baseline) in targets {
                    guard let index = archive.records.firstIndex(where: { $0.session.conversationID == target.sessionID }),
                          (try? baseFingerprint(archive.records[index])) == baseline else { continue }
                    fingerprints[target.sessionID] = baseline
                    // A failed read is not evidence of new speech; it blocks upload, not local organization.
                    if archive.records[index].serverHold?.kind == "candidate" || archive.records[index].serverHold?.kind == "blocked" || archive.records[index].serverHold?.kind == "missing" { continue }
                    let hold = ServerRecoveryHold(kind: "unavailable", status: "Server checkpoint check unavailable · phone copy kept; retry discovery", candidateDigest: nil, remoteRevision: nil)
                    changed = changed || archive.records[index].serverHold != hold
                    archive.records[index].serverHold = hold
                }
                if changed { save() }
                continue
            }
            }
        }
    }

    /// Review only additional validated caption pieces; original phone pieces remain separately archived.
    func recoveryPreviewPieces(id: String) -> [TurnPiece] {
        for record in archive.records {
            guard let copy = record.serverCopies?.first(where: { $0.digest == id }),
                  (try? validateRecovery(copy.session, for: record, restoringCopy: true)) != nil,
                  let pieces = try? DailyConversationSource.validatedClosedPieces(copy.session) else { continue }
            let original = Set(record.pieces.map(\.id))
            return pieces.filter { !original.contains($0.id) }
        }
        return []
    }

    @discardableResult
    func acceptServerRecovery(id: String, owner: String, verifiedSession: TurnSession) throws -> UUID {
        guard !loadFailed, !localConflict, diskCurrent, !syncing, archive.owner == owner,
              let index = archive.records.firstIndex(where: { $0.serverHold?.candidateDigest == id }),
              let copy = archive.records[index].serverCopies?.last(where: { $0.digest == id }),
              copy.session == verifiedSession, (try serverDigest(verifiedSession)) == id,
              (try baseFingerprint(archive.records[index])) == copy.baselineFingerprint,
              let sessionID = UUID(uuidString: copy.session.conversationID) else { throw CaptureError.conflict }
        try validateRecovery(verifiedSession, for: archive.records[index])
        let previous = archive.records[index]
        archive.records[index].acceptedServerDigest = id
        archive.records[index].serverHold = nil
        archive.records[index].recoveryProjectionState = "pending"
        archive.records[index].recoveryProjectionMessage = nil
        do { try persist(); diskCurrent = true; localError = nil }
        catch {
            archive.records[index] = previous
            diskCurrent = false
            localConflict = (error as? CaptureError) == .conflict
            localError = "Server recovery choice could not be saved. Original checkpoint and copies were kept; reopen or retry local saving."
            throw error
        }
        return sessionID
    }

    func markRecoveryProjection(sessionID: UUID, message: String?) throws {
        guard let index = archive.records.firstIndex(where: { $0.session.conversationID == sessionID.uuidString }),
              archive.records[index].acceptedServerDigest != nil else { throw CaptureError.invalid }
        if message == nil, hasServerRecoveryHold(sessionID: sessionID) { throw CaptureError.conflict }
        let previous = archive.records[index]
        archive.records[index].recoveryProjectionState = message == nil ? "saved" : "held"
        archive.records[index].recoveryProjectionMessage = message
        do { try persist(); diskCurrent = true; localError = nil }
        catch {
            archive.records[index] = previous; diskCurrent = false
            localError = "Server copy is retained, but its projection status could not be saved. Retry local saving."
            throw error
        }
    }

    enum CaptureError: Error, Equatable { case invalid, conflict, owner, busy, paused }
}
