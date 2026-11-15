import Foundation
import CryptoKit
import SwiftData
import XCTest
@testable import MirrorJournal

@MainActor
final class ServerCheckpointRecoveryTests: XCTestCase {
    private var folders: [URL] = []
    private let date = Date(timeIntervalSince1970: 1793797200), day = "2026-11-04"
    override func tearDown() { folders.forEach { try? FileManager.default.removeItem(at: $0) }; folders = [] }
    private func folder() -> URL { let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString); folders.append(url); return url }
    private func event(_ id: String, _ text: String, start: Double = 0) throws -> LiveVoiceEvent {
        try LiveVoiceEvent(data: JSONSerialization.data(withJSONObject: ["type":"session.input_transcript.delta", "event_id":id,"delta":text,"start_ms":start,"end_ms":start+50]), receivedAt: date.addingTimeInterval(start / 1000 + 0.125))
    }
    private func store(_ directory: URL, id: UUID, events: [LiveVoiceEvent]) -> ConversationTurnCapture {
        let capture = ConversationTurnCapture(enabled: true, directory: directory)
        capture.begin(id: id, startedAt: date, dayKey: day, timeZone: TimeZone(secondsFromGMT: 0)!)
        for event in events { capture.receive(event, sessionID: id) }
        capture.finish(id: id, confirmed: true, at: date.addingTimeInterval(5))
        return capture
    }
    private func server(_ id: UUID, events: [LiveVoiceEvent], revision: Int) -> TurnSession {
        var session = store(folder(), id: id, events: events).snapshots[0]; session.revision = revision
        return session
    }
    func testRecoveryFingerprintEncodingRunsOffMainAndKeepsExactDigestBytes() async throws {
        let session=TurnSession(conversationID:UUID().uuidString,dayKey:day,timeZone:"UTC",startedAt:date,state:"ended")
        let baseline=ConversationTurnCapture.RecoveryBaseline(session:session,pieces:[],conflicts:[],acknowledgedRevision:0,acknowledgedSourceIDs:[],inFlight:nil,acceptedServerDigest:nil)
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        let expected=SHA256.hash(data:try encoder.encode(baseline)).map{String(format:"%02x",$0)}.joined()
        let result=await ConversationTurnCapture.inspectionFingerprints([baseline],willHash:{XCTAssertFalse(Thread.isMainThread)})
        XCTAssertEqual(result,[expected])
        var changed=baseline;changed.acknowledgedRevision=1
        let next=await ConversationTurnCapture.inspectionFingerprints([changed])
        XCTAssertNotEqual(next,result,"Freshness must still include acknowledgment changes")
    }
    func testSchema4InterruptedAcknowledgmentAllowsLocalRecoveryCompletion() async throws {
        let directory=folder(),id=UUID()
        let capture=ConversationTurnCapture(enabled:true,directory:directory)
        capture.begin(id:id,startedAt:date,dayKey:day)
        capture.receive(try event("restart-user","Original synthetic words."),sessionID:id)
        // Reopen without End: the actual stop time is unknown.
        let reopened=ConversationTurnCapture(enabled:true,directory:directory)
        var remote:StoredConversation?
        await reopened.sync(owner:"owner",drainClosed:true,immutableSessionStorage:true,storageVersion:4) { request in
            remote=try JSONDecoder().decode(StoredConversation.self,from:JSONEncoder().encode(SessionTranscript(session:request.session_payload)));return request.session_payload.revision
        }
        let acknowledged=try XCTUnwrap(remote)
        try reopened.completeTranscriptRecovery(sessionID:id,append:nil)
        var uploaded=false
        await reopened.sync(owner:"owner",drainClosed:true,immutableSessionStorage:true,storageVersion:4,
            inspect:{_ in [try reopened.locallyProvenSnapshot(acknowledged)]}) { request in
                uploaded=true;return request.session_payload.revision
            }
        XCTAssertFalse(reopened.hasServerRecoveryHold(sessionID:id))
        XCTAssertTrue(uploaded)
        XCTAssertTrue(reopened.transcriptAcknowledged(sessionID:id,revision:try reopened.transcriptPackage(sessionID:id).revision))
    }
    func testSchema4RecoverySuffixFrozenRequestReplaysAfterLostAck() async throws {
        let directory=folder(),id=UUID()
        let capture=store(directory,id:id,events:[try event("compact-base","Original words.")])
        var remote:StoredConversation?
        await capture.sync(owner:"owner",drainClosed:true,immutableSessionStorage:true,storageVersion:4) { request in
            remote=try JSONDecoder().decode(StoredConversation.self,from:JSONEncoder().encode(SessionTranscript(session:request.session_payload)))
            return request.session_payload.revision
        }
        let acknowledged=try XCTUnwrap(remote)
        let append=SessionTranscript.RecoveryAppend(operationID:UUID(),text:"Recovered synthetic tail.")
        try capture.completeTranscriptRecovery(sessionID:id,append:append)
        var frozen:TurnCheckpoint?
        await capture.sync(owner:"owner",drainClosed:true,immutableSessionStorage:true,storageVersion:4) { request in
            frozen=request;throw URLError(.networkConnectionLost)
        }
        // Preserve an independently frozen retry whose recovery suffix was corrupted.
        // It must remain held rather than be replayed under a matching caption base.
        let corrupted=folder()
        try FileManager.default.createDirectory(at:corrupted,withIntermediateDirectories:true)
        var archive=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:directory.appending(path:"outbox.json"))) as? [String:Any])
        var records=try XCTUnwrap(archive["records"] as? [[String:Any]])
        var inFlight=try XCTUnwrap(records[0]["inFlight"] as? [String:Any])
        var payload=try XCTUnwrap(inFlight["session_payload"] as? [String:Any])
        var recovery=try XCTUnwrap(payload["recoveryAppend"] as? [String:Any])
        recovery["text"]="Conflicting frozen recovery."
        payload["recoveryAppend"]=recovery;inFlight["session_payload"]=payload
        records[0]["inFlight"]=inFlight;archive["records"]=records
        try JSONSerialization.data(withJSONObject:archive).write(to:corrupted.appending(path:"outbox.json"))
        let held=ConversationTurnCapture(enabled:true,directory:corrupted)
        await held.sync(owner:"owner",drainClosed:true,immutableSessionStorage:true,storageVersion:4,
            inspect:{_ in [try held.locallyProvenSnapshot(acknowledged)]}) {_ in XCTFail("Conflicting frozen suffix must not upload");return -1}
        XCTAssertTrue(held.hasServerRecoveryHold(sessionID:id))
        let reopened=ConversationTurnCapture(enabled:true,directory:directory)
        var requests:[TurnCheckpoint]=[]
        await reopened.sync(owner:"owner",drainClosed:true,immutableSessionStorage:true,storageVersion:4,
            inspect:{_ in [try reopened.locallyProvenSnapshot(acknowledged)]}) { request in
                requests.append(request);return request.session_payload.revision
            }
        XCTAssertEqual(requests,[try XCTUnwrap(frozen)])
        XCTAssertFalse(reopened.hasServerRecoveryHold(sessionID:id))
        let package=try reopened.transcriptPackage(sessionID:id)
        XCTAssertTrue(package.transcript.hasSuffix(append.text))
        XCTAssertTrue(reopened.transcriptAcknowledged(sessionID:id,revision:package.revision))
        var changed=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(package)) as? [String:Any])
        changed["transcript"]=package.transcript.replacingOccurrences(of:"Original words.",with:"Modified words.")
        let conflicting=try JSONDecoder().decode(StoredConversation.self,from:JSONSerialization.data(withJSONObject:changed))
        XCTAssertThrowsError(try reopened.locallyProvenSnapshot(conflicting))
    }
    private func originalFields(_ directory: URL) throws -> NSDictionary {
        let data = try Data(contentsOf: directory.appending(path: "outbox.json"))
        let archive = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let record = try XCTUnwrap((archive["records"] as? [[String: Any]])?.first)
        let keys = ["session","pieces","conflictingPieces","acknowledgedRevision","acknowledgedSourceIDs","inFlight","failure"]
        return record.filter { keys.contains($0.key) } as NSDictionary
    }
    private func discover(_ capture: ConversationTurnCapture, _ remote: [TurnSession]) async {
        await capture.sync(owner: "owner", inspect: { _ in remote }, inspectOnly: true) { _ in XCTFail("Discovery is read-only"); return -1 }
    }
    private func legacyCompletionFixture(append: SessionTranscript.RecoveryAppend? = nil) async throws -> (URL, UUID, ConversationTurnCapture, TurnSession) {
        let directory = folder(), id = UUID()
        var capture = store(directory, id: id, events: [try event("a", "Original exact words.")])
        await capture.sync(owner: "owner") { $0.session_payload.revision }
        // A real pre-full-transcript outbox has no optional local finalization marker.
        let file = directory.appending(path: "outbox.json")
        var archive = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var rows = try XCTUnwrap(archive["records"] as? [[String: Any]])
        var session = try XCTUnwrap(rows[0]["session"] as? [String: Any])
        session.removeValue(forKey: "transcriptFinalized"); rows[0]["session"] = session; archive["records"] = rows
        try JSONSerialization.data(withJSONObject: archive).write(to: file)
        capture = ConversationTurnCapture(enabled: true, directory: directory)
        let remote = capture.snapshots[0]
        try capture.completeTranscriptRecovery(sessionID: id, append: append)
        return (directory, id, capture, remote)
    }
    func testLegacyRecoveryAppendPromotesWithoutDroppingRecoveredTextAcrossLostAcknowledgment() async throws {
        let append = SessionTranscript.RecoveryAppend(operationID: UUID(), text: "Synthetic recovered words. I repeated this. I repeated this.")
        let (directory, id, capture, remote) = try await legacyCompletionFixture(append: append)
        let expected = try capture.transcriptPackage(sessionID: id)
        var conflictingBase = remote
        conflictingBase.recoveryAppend = .init(operationID: UUID(), text: "A different server recovery must stay held.")
        await discover(capture, [conflictingBase])
        XCTAssertTrue(capture.hasServerRecoveryHold(sessionID: id))
        await discover(capture, [remote])
        XCTAssertFalse(capture.hasServerRecoveryHold(sessionID: id), "A new recovery append is not a change to the acknowledged original captions")
        var frozen: TurnCheckpoint?
        await capture.sync(owner: "owner", drainClosed: true, immutableSessionStorage: true, storageVersion: 4, inspect: { _ in [remote] }) {
            frozen = $0; throw URLError(.networkConnectionLost)
        }
        XCTAssertEqual(frozen?.storageVersion, 3)
        let reopened = ConversationTurnCapture(enabled: true, directory: directory)
        var sent: [TurnCheckpoint] = []
        await reopened.sync(owner: "owner", drainClosed: true, immutableSessionStorage: true, storageVersion: 4,
                            inspect: { _ in [try reopened.locallyProvenSnapshot(StoredConversation(remote))] }) {
            sent.append($0); return $0.session_payload.revision
        }
        XCTAssertEqual(sent.first, frozen)
        XCTAssertEqual(sent.map(\.storageVersion), [3,4])
        XCTAssertEqual(sent.last?.session_payload.recoveryAppend, append)
        XCTAssertEqual(try reopened.transcriptPackage(sessionID: id), expected)
        XCTAssertTrue(expected.transcript.hasSuffix(append.text))
        XCTAssertNotNil(expected.recoveryStartUTF8)
        XCTAssertTrue(reopened.transcriptAcknowledged(sessionID: id, revision: expected.revision))
        XCTAssertFalse(reopened.hasServerRecoveryHold(sessionID: id))
        var conflicting = remote
        conflicting.recoveryAppend = .init(operationID: UUID(), text: "Different server recovery must not be replaced.")
        await discover(reopened, [conflicting])
        XCTAssertTrue(reopened.hasServerRecoveryHold(sessionID: id))
        XCTAssertEqual(try reopened.transcriptPackage(sessionID: id), expected)
    }
    func testLegacyCompletionMarkerAutomaticallyBridgesClosedAcknowledgmentWithoutChangingWords() async throws {
        let (directory, id, capture, remote) = try await legacyCompletionFixture()
        let local = capture.snapshots[0], pieces = capture.retainedPieces(for: id)
        var broken = remote; broken.turns[0].text = "Changed source must remain held."
        await discover(capture, [broken])
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let talk = VoiceConversation(date: date); talk.id = id; talk.isJournalSession = true
        talk.startedAt = remote.startedAt; talk.journalDayKey = remote.dayKey; talk.state = "readOnly"
        db.mainContext.insert(talk); try db.mainContext.save()
        let voice = VoiceJournalCoordinator(recoveryDirectory: folder(), transcribeAudio: { _,_ in XCTFail("Read-only history must not restart transcription"); return "" }, turnCapture: capture)
        voice.configure(context: db.mainContext, cloud: CloudSyncCoordinator(), persistence: JournalPersistence())
        XCTAssertThrowsError(try voice.reconcileStagedCaptions(for: talk))
        XCTAssertTrue(voice.captionProjectionNeedsRetry)
        await discover(capture, [remote])
        XCTAssertFalse(capture.hasServerRecoveryHold(sessionID: id), "An exact acknowledged source plus a local completion flag must not require review")
        var requests: [TurnCheckpoint] = []
        await capture.sync(owner: "owner", drainClosed: true, immutableSessionStorage: true, storageVersion: 4, inspect: { _ in [remote] }) { request in
            requests.append(request); return request.session_payload.revision
        }
        XCTAssertEqual(requests.map { $0.storageVersion }, [3, 4])
        XCTAssertEqual(requests.first?.session_payload, remote)
        XCTAssertEqual(requests.first?.expected_revision, remote.revision)
        XCTAssertEqual(requests.last?.session_payload, local)
        XCTAssertEqual(capture.retainedPieces(for: id), pieces)
        voice.refreshCaptionSaveStatus()
        await voice.recoverPending()
        XCTAssertFalse(voice.captionProjectionNeedsRetry)
        XCTAssertNil(voice.conversationError)
        XCTAssertFalse(talk.applied, "Status reconciliation must not organize an old journal")
        XCTAssertTrue(capture.transcriptAcknowledged(sessionID: id, revision: local.revision))
        let reopened = ConversationTurnCapture(enabled: true, directory: directory)
        XCTAssertTrue(reopened.transcriptAcknowledged(sessionID: id, revision: local.revision))
        XCTAssertFalse(reopened.hasPending)
    }
    func testLegacyPromotionLostBridgeAcknowledgmentReopensAndReplaysExactRequest() async throws {
        let (directory, id, capture, remote) = try await legacyCompletionFixture()
        var frozen: TurnCheckpoint?
        await capture.sync(owner: "owner", drainClosed: true, immutableSessionStorage: true, storageVersion: 4, inspect: { _ in [remote] }) { request in
            frozen = request; throw URLError(.networkConnectionLost)
        }
        XCTAssertEqual(frozen?.storageVersion, 3)
        let reopened = ConversationTurnCapture(enabled: true, directory: directory)
        let compactReadback = try reopened.locallyProvenSnapshot(StoredConversation(remote))
        var requests: [TurnCheckpoint] = []
        await reopened.sync(owner: "owner", drainClosed: true, immutableSessionStorage: true, storageVersion: 4, inspect: { _ in [compactReadback] }) { request in
            requests.append(request); return request.session_payload.revision
        }
        XCTAssertEqual(requests.first, frozen)
        XCTAssertEqual(requests.map(\.storageVersion), [3, 4])
        XCTAssertTrue(reopened.transcriptAcknowledged(sessionID: id, revision: reopened.snapshots[0].revision))
        XCTAssertEqual(reopened.retainedPieces(for: id), capture.retainedPieces(for: id))
    }
    func testLegacyPromotionCannotAcceptChangedSourceOrDifferentOwner() async throws {
        let (_, id, capture, remote) = try await legacyCompletionFixture()
        let changed = server(id, events: [try event("a", "Different words.")], revision: remote.revision)
        await discover(capture, [changed])
        XCTAssertTrue(capture.hasServerRecoveryHold(sessionID: id))
        await capture.sync(owner: "another-owner", drainClosed: true, immutableSessionStorage: true, storageVersion: 4, inspect: { _ in XCTFail("Wrong owner cannot inspect"); return [remote] }) { _ in XCTFail("Wrong owner cannot upload"); return -1 }
        XCTAssertTrue(capture.hasServerRecoveryHold(sessionID: id))
        XCTAssertEqual(capture.retainedPieces(for: id)?.map(\.text), ["Original exact words."])
    }
    func testPendingRepairAcceptPreservesOriginalFrozenRequestAndEffectiveSourcesAcrossRelaunch() async throws {
        let directory = folder(), id = UUID(), a = try event("a", "Original. "), b = try event("b", "Recovered.", start: 100)
        var capture: ConversationTurnCapture? = store(directory, id: id, events: [a])
        await capture!.sync(owner: "owner") { _ in throw URLError(.networkConnectionLost) }
        let original = try originalFields(directory)
        var remote = server(id, events: [a,b], revision: 20)
        remote.turns[0].id = id.uuidString + ":regrouped-a" // Derived grouping IDs may change; raw source identities may not.
        await discover(capture!, [remote])
        let row = try XCTUnwrap(capture!.recoveryRows.first)
        XCTAssertTrue(row.canAccept); XCTAssertFalse(row.accepted)
        XCTAssertEqual(capture!.recoveryPreviewPieces(id: row.id).map(\.text), ["Recovered."])
        XCTAssertEqual(capture!.snapshots[0].sourceHashes.count, 1)
        XCTAssertTrue(capture!.hasServerRecoveryHold(sessionID: id))
        await capture!.sync(owner: "owner", inspect: { _ in [remote] }) { _ in XCTFail("Quarantined stale request cannot upload"); return -1 }
        XCTAssertEqual(try capture!.acceptServerRecovery(id: row.id, owner: "owner", verifiedSession: remote), id)
        XCTAssertEqual(try originalFields(directory), original)
        XCTAssertEqual(capture!.snapshots[0], remote)
        XCTAssertEqual(capture!.retainedPieces(for: id)?.map(\.text), ["Original. ", "Recovered."])
        XCTAssertFalse(capture!.hasPending)
        XCTAssertTrue(capture!.recoveryRows[0].needsProjection)
        try capture!.markRecoveryProjection(sessionID: id, message: "Already organized source needs review.")
        capture = nil
        let reopened = ConversationTurnCapture(enabled: true, directory: directory)
        XCTAssertNil(reopened.localError); XCTAssertEqual(reopened.snapshots[0], remote)
        XCTAssertTrue(reopened.recoveryRows[0].accepted); XCTAssertTrue(reopened.recoveryRows[0].needsProjection)
        await reopened.sync(owner: "owner", inspect: { _ in [remote] }) { _ in XCTFail("Superseded original never replays after reopening"); return -1 }
        XCTAssertEqual(try originalFields(directory), original)
    }
    func testAlreadyAcknowledgedClosedRecordIsInspectedEvenWithoutPendingUploads() async throws {
        let directory = folder(), id = UUID(), a = try event("a", "Original."), capture = store(directory, id: id, events: [a])
        await capture.sync(owner: "owner") { $0.session_payload.revision }
        let original = try originalFields(directory), unchanged = capture.snapshots[0]
        XCTAssertFalse(capture.hasPending)
        var calls = 0
        await capture.sync(owner: "owner", inspect: { targets in
            calls += 1; XCTAssertEqual(targets, [.init(sessionID: id.uuidString, dayKey: self.day)])
            return [unchanged]
        }) { _ in XCTFail("Unchanged receipt must not resend"); return -1 }
        XCTAssertEqual(calls, 1); XCTAssertTrue(capture.recoveryRows.isEmpty)
        let remote = server(id, events: [a, try event("b", " Extra.", start: 100)], revision: 20)
        await discover(capture, [remote])
        XCTAssertTrue(capture.recoveryRows[0].canAccept)
        _ = try capture.acceptServerRecovery(id: capture.recoveryRows[0].id, owner: "owner", verifiedSession: remote)
        try capture.markRecoveryProjection(sessionID: id, message: nil)
        XCTAssertEqual(try originalFields(directory), original)
        XCTAssertFalse(capture.recoveryRows[0].needsProjection)
        XCTAssertFalse(capture.rows[0].status == "Synced", "Recovered lineage is labelled separately")
    }
    func testExactFrozenClosedLostReceiptUsesAutomaticIdempotentRetryWithoutManualRecovery() async throws {
        let id = UUID(), capture = store(folder(), id: id, events: [try event("a", "Exact request.")])
        var frozen: TurnCheckpoint?
        await capture.sync(owner: "owner") { request in frozen = request; throw URLError(.networkConnectionLost) }
        var uploads = 0
        await capture.sync(owner: "owner", inspect: { _ in [try XCTUnwrap(frozen).session_payload] }) { request in
            uploads += 1; XCTAssertEqual(request, frozen); return request.session_payload.revision
        }
        XCTAssertEqual(uploads, 1); XCTAssertFalse(capture.hasPending); XCTAssertTrue(capture.recoveryRows.isEmpty)
    }
    func testEqualCurrentServerWithOlderFrozenRequestRequiresExplicitReview() async throws {
        let directory = folder(), id = UUID(), capture = ConversationTurnCapture(enabled: true, directory: directory)
        capture.begin(id: id, startedAt: date, dayKey: day, timeZone: TimeZone(secondsFromGMT: 0)!)
        capture.receive(try event("a", "First. "), sessionID: id)
        await capture.sync(owner: "owner") { _ in throw URLError(.networkConnectionLost) }
        capture.receive(try event("b", "Final.", start: 100), sessionID: id)
        capture.finish(id: id, confirmed: true, at: date.addingTimeInterval(5))
        let current = capture.snapshots[0]
        await discover(capture, [current])
        XCTAssertTrue(capture.recoveryRows[0].canAccept)
        _ = try capture.acceptServerRecovery(id: capture.recoveryRows[0].id, owner: "owner", verifiedSession: current)
        XCTAssertFalse(capture.hasPending)
        let reopened = ConversationTurnCapture(enabled: true, directory: directory)
        XCTAssertNil(reopened.localError); XCTAssertEqual(reopened.snapshots[0], current); XCTAssertFalse(reopened.hasPending)
    }
    func testMissingLocalWordChangedMetadataAndSameVersionChangesAreBlocked() async throws {
        let id = UUID(), a = try event("a", "Keep this."), capture = store(folder(), id: id, events: [a])
        let original = capture.snapshots[0]
        var wrong = server(id, events: [try event("other", "Replacement.")], revision: 20)
        await discover(capture, [wrong]); XCTAssertFalse(capture.recoveryRows[0].canAccept)
        wrong = server(id, events: [a, try event("b", " Extra.", start: 100)], revision: 20)
        wrong.timeZone = "America/New_York"
        await discover(capture, [wrong]); XCTAssertFalse(capture.recoveryRows[0].canAccept)
        wrong = original; wrong.endedAt = date.addingTimeInterval(6)
        await discover(capture, [wrong]); XCTAssertFalse(capture.recoveryRows[0].canAccept)
        XCTAssertEqual(capture.snapshots[0], original)
    }
    func testObservedAndAcceptedRemoteProofsCannotBeDroppedByLaterVersion() async throws {
        let id = UUID(), a = try event("a", "Original."), x = try event("x", " X.", start: 100), y = try event("y", " Y.", start: 200)
        let capture = store(folder(), id: id, events: [a])
        let first = server(id, events: [a,x], revision: 20)
        await discover(capture, [first])
        let firstID = capture.recoveryRows[0].id
        let dropped = server(id, events: [a,y], revision: 21)
        await discover(capture, [dropped])
        XCTAssertFalse(capture.recoveryRows[0].canAccept, "Unaccepted but verified observed X cannot silently disappear")
        await discover(capture, [first])
        _ = try capture.acceptServerRecovery(id: firstID, owner: "owner", verifiedSession: first)
        await discover(capture, [dropped])
        XCTAssertEqual(capture.snapshots[0], first); XCTAssertTrue(capture.hasServerRecoveryHold(sessionID: id))
        XCTAssertThrowsError(try capture.markRecoveryProjection(sessionID: id, message: nil))
        let next = server(id, events: [a,x,y], revision: 22)
        await discover(capture, [next])
        _ = try capture.acceptServerRecovery(id: capture.recoveryRows[0].id, owner: "owner", verifiedSession: next)
        XCTAssertEqual(capture.snapshots[0], next)
    }
    func testSameRevisionDifferentPreviouslyObservedValidCopyIsHeld() async throws {
        let id = UUID(), a = try event("a", "Original."), capture = store(folder(), id: id, events: [a])
        await discover(capture, [server(id, events: [a, try event("x", " X.", start: 100)], revision: 20)])
        await discover(capture, [server(id, events: [a, try event("y", " Y.", start: 100)], revision: 20)])
        XCTAssertFalse(capture.recoveryRows[0].canAccept)
        XCTAssertTrue(capture.hasServerRecoveryHold(sessionID: id))
    }
    func testDiscoveryFailureHoldsClosedTargetButDoesNotStarveOtherActiveSession() async throws {
        let directory = folder(), first = UUID(), second = UUID(), capture = store(directory, id: first, events: [try event("a", "Closed.")])
        capture.begin(id: second, startedAt: date.addingTimeInterval(60), dayKey: day)
        capture.receive(try event("b", "Active."), sessionID: second)
        var uploaded: [String] = []
        await capture.sync(owner: "owner", inspect: { _ in throw URLError(.notConnectedToInternet) }) { request in
            uploaded.append(request.session_payload.conversationID); return request.session_payload.revision
        }
        XCTAssertEqual(uploaded, [second.uuidString])
        XCTAssertFalse(capture.hasServerRecoveryHold(sessionID: first), "Unavailable read is not proof of different speech")
        XCTAssertFalse(capture.recoveryRows[0].canAccept)
    }
    func testNewSessionSpeechAndEndDuringInspectionArePreservedAndDrained() async throws {
        let first = UUID(), second = UUID(), a = try event("a", "First."), capture = store(folder(), id: first, events: [a])
        let remote = server(first, events: [a, try event("remote", " Remote.", start: 100)], revision: 20)
        var calls = 0, uploaded: [TurnCheckpoint] = []
        await capture.sync(owner: "owner", inspect: { targets in
            calls += 1
            if calls == 1 {
                capture.begin(id: second, startedAt: self.date.addingTimeInterval(60), dayKey: self.day)
                capture.receive(try self.event("b", "New speech."), sessionID: second)
                capture.finish(id: second, confirmed: true, at: self.date.addingTimeInterval(65))
                await capture.sync(owner: "owner", drainClosed: true) { _ in XCTFail("No second uploader"); return -1 }
            }
            return targets.contains(where: { $0.sessionID == first.uuidString }) ? [remote] : []
        }) { request in uploaded.append(request); return request.session_payload.revision }
        XCTAssertGreaterThanOrEqual(calls, 2)
        XCTAssertEqual(uploaded.map { $0.session_payload.conversationID }, [second.uuidString])
        XCTAssertEqual(capture.retainedPieces(for: second)?.first?.text, "New speech.")
        XCTAssertTrue(capture.recoveryRows.contains { $0.sessionID == first.uuidString && $0.canAccept })
    }
    func testFreshRemoteMismatchOwnerSwitchAndStaleDiskCannotAcceptRecovery() async throws {
        let directory = folder(), id = UUID(), a = try event("a", "Original."), capture = store(directory, id: id, events: [a])
        let remote = server(id, events: [a, try event("b", " Extra.", start: 100)], revision: 20)
        await discover(capture, [remote]); let row = capture.recoveryRows[0]
        var changed = remote; changed.revision += 1
        XCTAssertThrowsError(try capture.acceptServerRecovery(id: row.id, owner: "owner", verifiedSession: changed))
        XCTAssertThrowsError(try capture.acceptServerRecovery(id: row.id, owner: "another-owner", verifiedSession: remote))
        _ = ConversationTurnCapture(enabled: true, directory: directory) // Separate writer advances disk generation.
        XCTAssertThrowsError(try capture.acceptServerRecovery(id: row.id, owner: "owner", verifiedSession: remote))
        XCTAssertNotNil(capture.localError)
    }
    func testAcceptanceWriteFailureDoesNotClaimAcceptedAndOriginalDiskIsRetained() async throws {
        let directory = folder(), id = UUID(), a = try event("a", "Original.")
        var fail = false
        let capture = ConversationTurnCapture(enabled: true, directory: directory) { data, url in
            if fail { throw CocoaError(.fileWriteOutOfSpace) }; try data.write(to: url, options: .atomic)
        }
        capture.begin(id: id, startedAt: date, dayKey: day, timeZone: TimeZone(secondsFromGMT: 0)!)
        capture.receive(a, sessionID: id); capture.finish(id: id, confirmed: true, at: date.addingTimeInterval(5))
        let remote = server(id, events: [a, try event("b", " Extra.", start: 100)], revision: 20)
        await discover(capture, [remote]); let row = capture.recoveryRows[0]
        let before = try Data(contentsOf: directory.appending(path: "outbox.json")); fail = true
        XCTAssertThrowsError(try capture.acceptServerRecovery(id: row.id, owner: "owner", verifiedSession: remote))
        XCTAssertEqual(try Data(contentsOf: directory.appending(path: "outbox.json")), before)
        XCTAssertFalse(capture.recoveryRows[0].accepted); XCTAssertNotNil(capture.localError)
        let reopened = ConversationTurnCapture(enabled: true, directory: directory)
        XCTAssertFalse(reopened.recoveryRows[0].accepted)
        XCTAssertEqual(reopened.snapshots[0].sourceHashes.count, 1)
    }
    func testAcceptedCopyForDifferentSessionCannotLoadAsTrustedEffectiveSource() async throws {
        let directory = folder(), id = UUID(), a = try event("a", "Original."), capture = store(directory, id: id, events: [a])
        let remote = server(id, events: [a, try event("b", " Extra.", start: 100)], revision: 20)
        await discover(capture, [remote]); _ = try capture.acceptServerRecovery(id: capture.recoveryRows[0].id, owner: "owner", verifiedSession: remote)
        let url = directory.appending(path: "outbox.json")
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var records = try XCTUnwrap(document["records"] as? [[String: Any]])
        var copies = try XCTUnwrap(records[0]["serverCopies"] as? [[String: Any]])
        let otherSession = server(UUID(), events: [a, try event("b", " Extra.", start: 100)], revision: 20)
        XCTAssertNoThrow(try DailyConversationSource.validatedClosedPieces(otherSession), "The foreign copy is otherwise fully valid")
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(otherSession)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        copies[0]["session"] = try JSONSerialization.jsonObject(with: bytes)
        copies[0]["digest"] = digest
        records[0]["acceptedServerDigest"] = digest
        records[0]["serverCopies"] = copies; document["records"] = records
        let corrupted = try JSONSerialization.data(withJSONObject: document); try corrupted.write(to: url)
        let reopened = ConversationTurnCapture(enabled: true, directory: directory)
        XCTAssertNotNil(reopened.localError); XCTAssertNil(reopened.retainedPieces(for: id))
        XCTAssertTrue(reopened.snapshots.isEmpty); XCTAssertTrue(reopened.hasServerRecoveryHold(sessionID: id))
        XCTAssertEqual(try Data(contentsOf: url), corrupted)
    }
    func testMissingServerAfterAcceptanceKeepsRecoveryCopyOfflineAndHoldsProjection() async throws {
        let id = UUID(), a = try event("a", "Original."), capture = store(folder(), id: id, events: [a])
        let remote = server(id, events: [a, try event("x", " Added.", start: 100)], revision: 20)
        await discover(capture, [remote])
        _ = try capture.acceptServerRecovery(id: capture.recoveryRows[0].id, owner: "owner", verifiedSession: remote)
        await discover(capture, [])
        XCTAssertEqual(capture.snapshots[0], remote)
        XCTAssertEqual(capture.retainedPieces(for: id)?.count, 2)
        XCTAssertTrue(capture.recoveryRows[0].accepted); XCTAssertFalse(capture.recoveryRows[0].canAccept)
        XCTAssertTrue(capture.hasServerRecoveryHold(sessionID: id))
        XCTAssertThrowsError(try capture.markRecoveryProjection(sessionID: id, message: nil))
        await capture.sync(owner: "owner", inspect: { _ in [] }) { _ in XCTFail("Missing remote copy must not resurrect old request"); return -1 }
    }
    func testAcceptanceCannotRunDuringSerializedDiscoveryOrUpload() async throws {
        let id = UUID(), a = try event("a", "Original."), capture = store(folder(), id: id, events: [a])
        let remote = server(id, events: [a, try event("b", " Added.", start: 100)], revision: 20)
        await discover(capture, [remote]); let row = capture.recoveryRows[0]
        await capture.sync(owner: "owner", inspect: { _ in
            XCTAssertThrowsError(try capture.acceptServerRecovery(id: row.id, owner: "owner", verifiedSession: remote))
            return [remote]
        }, inspectOnly: true) { _ in XCTFail("Discovery only"); return -1 }
        XCTAssertFalse(capture.recoveryRows[0].accepted)
        XCTAssertTrue(capture.recoveryRows[0].canAccept)
    }
    func testStaleProbeCannotOverwriteAnotherDiskWriterOrBecomeAnAcceptableCandidate() async throws {
        let directory = folder(), id = UUID(), a = try event("a", "Original."), capture = store(directory, id: id, events: [a])
        let remote = server(id, events: [a, try event("b", " Added.", start: 100)], revision: 20)
        var otherBytes: Data?
        await capture.sync(owner: "owner", inspect: { _ in
            _ = ConversationTurnCapture(enabled: true, directory: directory)
            otherBytes = try Data(contentsOf: directory.appending(path: "outbox.json"))
            return [remote]
        }, inspectOnly: true) { _ in XCTFail("Stale discovery cannot upload"); return -1 }
        XCTAssertNotNil(capture.localError)
        XCTAssertFalse(capture.recoveryRows[0].canAccept)
        XCTAssertEqual(try Data(contentsOf: directory.appending(path: "outbox.json")), otherBytes)
    }

    func testEndDuringSuspendedInspectOnlyPassDrainsNewClosedSessionWithoutAnotherTimer() async throws {
        let first = UUID(), second = UUID(), a = try event("a", "Original."), capture = store(folder(), id: first, events: [a])
        let remote = server(first, events: [a, try event("extra", " Server addition.", start: 100)], revision: 20)
        var release: CheckedContinuation<[TurnSession], Never>?, calls = 0, uploads: [TurnCheckpoint] = []
        let inspecting = Task {
            await capture.sync(owner: "owner", drainClosed: true, inspect: { targets in
                calls += 1
                if calls == 1 { return await withCheckedContinuation { release = $0 } }
                return targets.contains(where: { $0.sessionID == first.uuidString }) ? [remote] : []
            }, inspectOnly: true) { request in uploads.append(request); return request.session_payload.revision }
        }
        while release == nil { await Task.yield() }
        capture.begin(id: second, startedAt: date.addingTimeInterval(60), dayKey: day)
        capture.receive(try event("b", "Closed while discovery waited."), sessionID: second)
        capture.finish(id: second, confirmed: true, at: date.addingTimeInterval(65))
        await capture.sync(owner: "owner", drainClosed: true) { _ in XCTFail("The End caller must reuse the serialized uploader"); return -1 }
        release!.resume(returning: [remote])
        await inspecting.value
        XCTAssertGreaterThanOrEqual(calls, 2)
        XCTAssertEqual(uploads.map { $0.session_payload.conversationID }, [second.uuidString])
        XCTAssertEqual(uploads[0].session_payload.state, "ended")
        XCTAssertEqual(capture.retainedPieces(for: second)?.first?.text, "Closed while discovery waited.")
        XCTAssertTrue(capture.recoveryRows.contains { $0.sessionID == first.uuidString && $0.canAccept })
    }
    func testInspectOnlyPassCannotAuthorizePendingUploadsOrAnotherOwnerDrain() async throws {
        let id = UUID(), capture = store(folder(), id: id, events: [try event("a", "Pending closed words.")])
        var uploads = 0
        await capture.sync(owner: "owner", drainClosed: true, inspect: { _ in
            await capture.sync(owner: "another-owner", drainClosed: true) { _ in XCTFail("Another owner cannot authorize this drain"); return -1 }
            await capture.sync(owner: "owner", drainClosed: true, inspectOnly: true) { _ in XCTFail("Nested inspection cannot authorize writes"); return -1 }
            return []
        }, inspectOnly: true) { _ in uploads += 1; return -1 }
        XCTAssertEqual(uploads, 0)
        XCTAssertTrue(capture.hasPending)
        XCTAssertTrue(capture.recoveryRows.isEmpty)
    }

    func testMissingPreviouslyObservedServerCopyCannotResurrectUnacknowledgedFrozenRequest() async throws {
        let directory = folder(), id = UUID(), a = try event("a", "Original."), x = try event("x", " Server-only words.", start: 100)
        var capture: ConversationTurnCapture? = store(directory, id: id, events: [a])
        await capture!.sync(owner: "owner") { _ in throw URLError(.networkConnectionLost) }
        let original = try originalFields(directory), remote = server(id, events: [a,x], revision: 5)
        XCTAssertEqual(original["acknowledgedRevision"] as? Int, 0)
        await discover(capture!, [remote])
        let observedID = capture!.recoveryRows[0].id
        XCTAssertTrue(capture!.recoveryRows[0].canAccept)
        var uploads = 0
        for _ in 0..<2 {
            await capture!.sync(owner: "owner", inspect: { _ in [] }) { _ in uploads += 1; return -1 }
            XCTAssertTrue(capture!.hasServerRecoveryHold(sessionID: id))
            XCTAssertFalse(capture!.recoveryRows[0].canAccept)
        }
        XCTAssertEqual(uploads, 0)
        XCTAssertEqual(capture!.recoveryPreviewPieces(id: observedID).map(\.text), [" Server-only words."])
        XCTAssertEqual(try originalFields(directory), original)
        capture = nil
        let reopened = ConversationTurnCapture(enabled: true, directory: directory)
        XCTAssertNil(reopened.localError)
        await reopened.sync(owner: "owner", inspect: { _ in [] }) { _ in uploads += 1; return -1 }
        XCTAssertEqual(uploads, 0, "A missing server copy is not permission to replay an older subset")
        XCTAssertTrue(reopened.hasServerRecoveryHold(sessionID: id))
        XCTAssertEqual(reopened.recoveryPreviewPieces(id: observedID).map(\.text), [" Server-only words."])
        XCTAssertEqual(try originalFields(directory), original)
    }

}
