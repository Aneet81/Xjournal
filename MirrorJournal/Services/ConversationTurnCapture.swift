import Foundation
import CryptoKit
import Observation

/// GPT-Live does not provide completed-turn IDs or word-aligned playback receipts.
struct TurnPlayback: Codable, Equatable {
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

struct TurnSession: Codable, Equatable {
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
}

struct TurnCheckpoint: Codable, Equatable {
    var session_payload: TurnSession
    var expected_revision: Int
}

/// Local event pieces are recovery evidence during staging, never new cloud rows in this protocol.
struct TurnPiece: Codable {
    var id: String; var speaker: String; var text: String
    var startMS: Double?; var endMS: Double?; var sequence: Int; var receivedAt: Date
}
private struct TurnOutbox: Codable {
    var session: TurnSession
    var pieces: [TurnPiece] = []
    var conflictingPieces: [TurnPiece] = []
    var acknowledgedRevision = 0
    var acknowledgedSourceIDs: Set<String>? = []
    // Persist before sending. A lost acknowledgement must replay THIS snapshot before a newer one.
    var inFlight: TurnCheckpoint?
    var failure: String?
}

@MainActor @Observable final class ConversationTurnCapture {
    struct StatusRow: Identifiable {
        var id: String; var speaker: String; var date: Date; var status: String
    }
    private struct Archive: Codable {
        var version = 1
        var generation = 0
        var owner: String?
        var records: [TurnOutbox] = []
    }
    let enabled: Bool
    private let url: URL
    private let write: (Data, URL) throws -> Void
    private var archive = Archive()
    private var loadFailed = false
    private var localConflict = false
    private var diskCurrent = true
    private(set) var localError: String?
    private(set) var syncError: String?
    private(set) var syncing = false
    private var closedDrainRequested = false
    var canRetryLocalSave: Bool { enabled && !loadFailed && !localConflict }
    var snapshots: [TurnSession] { archive.records.map(\.session) }
    var hasPending: Bool { pendingCheckpointCount > 0 }
    var pendingCheckpointCount: Int {
        archive.records.filter { $0.inFlight != nil || $0.acknowledgedRevision < $0.session.revision }.count
    }
    var pendingSourceEventCount: Int {
        archive.records.reduce(0) { count, record in
            guard record.acknowledgedRevision < record.session.revision else { return count }
            return count + Set(record.pieces.map(\.id)).subtracting(record.acknowledgedSourceIDs ?? []).count
        }
    }
    var rows: [StatusRow] {
        archive.records.flatMap { r in r.session.turns.map { turn in
            StatusRow(id: turn.id, speaker: turn.speaker == "user" ? "You" : "GPT",
                date: turn.startMS.map { r.session.startedAt.addingTimeInterval($0 / 1000) } ?? turn.receivedAt,
                status: !diskCurrent ? "Not saved · retry" : r.session.integrityWarning != nil ? "Saved on phone · caption needs review" : turn.changedAtRevision <= r.acknowledgedRevision ? "Synced" : r.failure == nil ? "Saved on phone · waiting" : "Saved on phone · sync failed")
        } }
    }

    init(enabled: Bool = ProcessInfo.processInfo.environment["JOURNAL_TURN_CAPTURE_STAGE"] == "1",
         directory: URL = URL.applicationSupportDirectory.appending(path: "TurnCaptureStage"),
         write: @escaping (Data, URL) throws -> Void = { try $0.write(to: $1, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }) {
        self.enabled = enabled; self.url = directory.appending(path: "outbox.json"); self.write = write
        guard enabled else { return }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                archive = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: url))
                guard archive.version == 1 else { throw CaptureError.invalid }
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

    func begin(id: UUID, startedAt: Date, dayKey: String, timeZone: TimeZone = .current) {
        guard enabled, !loadFailed, !archive.records.contains(where: { $0.session.conversationID == id.uuidString }) else { return }
        archive.records.append(.init(session: .init(conversationID: id.uuidString, dayKey: dayKey, timeZone: timeZone.identifier, startedAt: startedAt)))
        save()
    }

    func receive(_ event: LiveVoiceEvent, sessionID: UUID) {
        guard enabled, !loadFailed, let speaker = event.speaker, let text = event.text,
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

    func observePlayback(_ playback: TurnPlayback, sessionID: UUID) {
        guard enabled, !loadFailed, let i = archive.records.firstIndex(where: { $0.session.conversationID == sessionID.uuidString }),
              archive.records[i].session.state == "capturing", archive.records[i].session.playback != playback else { return }
        archive.records[i].session.playback = playback
        // Ordinary per-buffer totals are best effort; captions/checkpoints persist the latest totals.
        // Stops and interruptions must still be durable immediately.
        guard playback.stopped || playback.interrupted else { return }
        archive.records[i].session.revision += 1
        rebuild(i); save()
    }

    func finish(id: UUID, confirmed: Bool, at: Date = .now) {
        guard enabled, !loadFailed, let i = archive.records.firstIndex(where: { $0.session.conversationID == id.uuidString }),
              archive.records[i].session.state == "capturing" else { return }
        archive.records[i].session.state = confirmed ? "ended" : "interrupted"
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
            let id = old?.id ?? session.conversationID + ":" + ids[0]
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

    /// Immutable local sources can rebuild a failed derived SwiftData insert without changing the outbox.
    func retainedPieces(for sessionID: UUID) -> [TurnPiece]? {
        guard enabled, !loadFailed, !localConflict,
              let record = archive.records.first(where: { $0.session.conversationID == sessionID.uuidString }) else { return nil }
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
            let disk = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: url))
            guard disk.generation == archive.generation else { throw CaptureError.conflict }
        }
        var next = archive; next.generation += 1
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try write(JSONEncoder().encode(next), url)
        archive.generation = next.generation
    }

    func sync(owner: String, drainClosed: Bool = false, upload: (TurnCheckpoint) async throws -> Int) async {
        guard enabled, !loadFailed, diskCurrent else { return }
        if syncing {
            closedDrainRequested = closedDrainRequested || drainClosed
            return
        }
        syncing = true; closedDrainRequested = drainClosed
        defer { syncing = false; closedDrainRequested = false }
        do {
            guard archive.owner == nil || archive.owner == owner else { throw CaptureError.owner }
            if archive.owner == nil { archive.owner = owner; try persist() }
        } catch {
            syncError = "Conversation backup could not bind this phone checkpoint to the signed-in owner."
            save()
            return
        }
        var failures: [String] = []
        // Start with this pass's snapshot, then discover closed sessions arriving during awaits.
        // A failed session is attempted once per pass, so it cannot starve an independently closed session.
        let initialIDs = Set(archive.records.map { $0.session.conversationID })
        var attemptedRevision: [String: Int] = [:]
        var failedIDs = Set<String>()
        while let next = archive.records.first(where: { record in
            let id = record.session.conversationID
            guard !failedIDs.contains(id) else { return false }
            if initialIDs.contains(id), attemptedRevision[id] == nil { return true }
            let pending = record.inFlight != nil || record.session.revision > record.acknowledgedRevision
            return closedDrainRequested && record.session.state != "capturing" && pending
                && attemptedRevision[id] != record.session.revision
        }) {
            guard diskCurrent else { break }
            let id = next.session.conversationID
            attemptedRevision[id] = next.session.revision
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
                        archive.records[i].inFlight = .init(session_payload: archive.records[i].session, expected_revision: archive.records[i].acknowledgedRevision)
                        try persist()
                    }
                    let request = archive.records[i].inFlight!
                    let ack = try await upload(request)
                    guard ack == request.session_payload.revision else { throw CaptureError.invalid }
                    archive.records[i].acknowledgedRevision = ack
                    archive.records[i].acknowledgedSourceIDs = Set(request.session_payload.sourceHashes.keys)
                    // Retire only this acknowledged envelope; keep newer words and canonical local sources.
                    archive.records[i].inFlight = nil; archive.records[i].failure = nil
                    try persist()
                    // End may have requested a drain while this upload was suspended. Reuse this
                    // serialized uploader for the final closed snapshot; do not wait for another timer.
                    if closedDrainRequested, archive.records[i].session.state != "capturing",
                       archive.records[i].session.revision > archive.records[i].acknowledgedRevision {
                        attempts = max(attempts, 1)
                    }
                }
            } catch {
                failedIDs.insert(id)
                let message = (error as? CaptureError) == .conflict
                    ? "Cloud has a newer checkpoint. Your phone copy is kept; review is needed before replacing anything."
                    : "Conversation backup failed. Your phone checkpoint is kept; retry backup."
                failures.append(message)
                archive.records[i].failure = "sync failed"
                save()
            }
        }
        syncError = failures.first
    }

    enum CaptureError: Error, Equatable { case invalid, conflict, owner }
}
