import XCTest
import Foundation
import Supabase
import CryptoKit
import SwiftData
@testable import MirrorJournal

@MainActor final class ConversationTurnCaptureTests: XCTestCase {
    private var folders: [URL] = []
    override func tearDown() { for folder in folders { try? FileManager.default.removeItem(at: folder) }; folders=[] }
    private func directory() -> URL {
        let value=FileManager.default.temporaryDirectory.appending(path: "TurnCaptureTests-"+UUID().uuidString)
        folders.append(value); return value
    }
    private func event(_ id: String, _ text: String, _ speaker: String = "user", _ start: Double = 0, _ end: Double = 100) throws -> LiveVoiceEvent {
        try LiveVoiceEvent(data: JSONSerialization.data(withJSONObject: ["type":speaker == "user" ? "session.input_transcript.delta" : "session.output_transcript.delta", "event_id":id,"delta":text,"start_ms":start,"end_ms":end]))
    }
    private let day="2026-11-04"
    private let date=Date(timeIntervalSince1970:1793797200)

    func testKnownDiskBytesAvoidFullArchiveDecodeAcrossCaptionsAndReceipts() async throws {
        let folder = directory(), id = UUID()
        let store = ConversationTurnCapture(enabled: true, directory: folder)
        store.begin(id: id, startedAt: date, dayKey: day)
        for index in 0..<30 {
            store.receive(try event("cached-\(index)", "Original words. ", index.isMultiple(of: 2) ? "user" : "assistant", Double(index * 1000), Double(index * 1000 + 500)), sessionID: id)
        }
        store.finish(id: id, confirmed: true)
        await store.sync(owner: "owner", drainClosed: true) { $0.session_payload.revision }
        XCTAssertNil(store.localError)
        XCTAssertEqual(store.diskValidationDecodeCount, 0)
        XCTAssertFalse(store.hasPending)
        let expected = store.snapshots[0]
        let reopened = ConversationTurnCapture(enabled: true, directory: folder)
        XCTAssertEqual(reopened.snapshots[0], expected)
        XCTAssertEqual(reopened.diskValidationDecodeCount, 0)
    }
    func testChangedSameGenerationMalformedRecordsCannotUseVerifiedDiskCache() throws {
        let folder = directory(), id = UUID(), url = folder.appending(path: "outbox.json")
        let store = ConversationTurnCapture(enabled: true, directory: folder)
        store.begin(id: id, startedAt: date, dayKey: day)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        object["records"] = "malformed records with unchanged generation"
        let changed = try JSONSerialization.data(withJSONObject: object)
        try changed.write(to: url, options: .atomic)
        store.receive(try event("late", "Keep this pending."), sessionID: id)
        XCTAssertEqual(store.diskValidationDecodeCount, 1)
        XCTAssertNotNil(store.localError)
        XCTAssertEqual(try Data(contentsOf: url), changed)
    }
    func testChangedValidSameGenerationBytesStillUseOriginalGenerationValidation() throws {
        let folder = directory(), id = UUID(), url = folder.appending(path: "outbox.json")
        let store = ConversationTurnCapture(enabled: true, directory: folder)
        store.begin(id: id, startedAt: date, dayKey: day)
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]).write(to: url, options: .atomic)
        store.receive(try event("next", "Saved after equivalent JSON formatting."), sessionID: id)
        XCTAssertNil(store.localError)
        XCTAssertEqual(store.diskValidationDecodeCount, 1)
        store.receive(try event("last", " Still saved.", "user", 200, 300), sessionID: id)
        XCTAssertEqual(store.diskValidationDecodeCount, 1)
    }
    func testJoiningEndWaitsForFinalClosedAckWithOneUploaderAndMultipleWaiters() async throws {
        let store=ConversationTurnCapture(enabled:true,directory:directory()),id=UUID()
        store.begin(id:id,startedAt:date,dayKey:day)
        store.receive(try event("first","First "),sessionID:id)
        let entered=expectation(description:"upload held")
        var release:CheckedContinuation<Int,Never>?,requests:[TurnCheckpoint]=[]
        let first=Task {await store.sync(owner:"owner") { request in
            requests.append(request)
            if requests.count==1 {return await withCheckedContinuation {release=$0;entered.fulfill()}}
            return request.session_payload.revision
        }}
        await fulfillment(of:[entered],timeout:3)
        store.receive(try event("last","last."),sessionID:id);store.finish(id:id,confirmed:true)
        var finished=0
        let a=Task {await store.sync(owner:"owner",drainClosed:true,waitForCompletion:true) {_ in XCTFail("No parallel uploader");return -1};finished += 1}
        let b=Task {await store.sync(owner:"owner",drainClosed:true,waitForCompletion:true) {_ in XCTFail("No parallel uploader");return -1};finished += 1}
        for _ in 0..<30 {await Task.yield()}
        XCTAssertEqual(finished,0)
        release?.resume(returning:requests[0].session_payload.revision);release=nil
        await first.value;await a.value;await b.value
        XCTAssertEqual(finished,2);XCTAssertEqual(requests.count,2)
        XCTAssertEqual(requests.last?.session_payload.state,"ended")
        XCTAssertEqual(requests.last?.session_payload.turns.first?.text,"First last.")
        XCTAssertFalse(store.hasPending)
    }
    func testCancelledJoinReturnsWithoutCancellingSharedUploader() async throws {
        let store=ConversationTurnCapture(enabled:true,directory:directory()),id=UUID()
        store.begin(id:id,startedAt:date,dayKey:day);store.receive(try event("one","Saved words."),sessionID:id)
        var release:CheckedContinuation<Int,Never>?,revision=0
        let entered=expectation(description:"upload held")
        let first=Task {await store.sync(owner:"owner") {request in
            revision=request.session_payload.revision
            return await withCheckedContinuation {release=$0;entered.fulfill()}
        }}
        await fulfillment(of:[entered],timeout:3)
        let cancelled=Task {await store.sync(owner:"owner",waitForCompletion:true) {_ in XCTFail("No parallel uploader");return -1}}
        for _ in 0..<20 {await Task.yield()}
        cancelled.cancel();await cancelled.value
        XCTAssertTrue(store.syncing);XCTAssertNotNil(release)
        release?.resume(returning:revision);release=nil;await first.value
        XCTAssertFalse(store.syncing);XCTAssertFalse(store.hasPending)
    }
    func testFailedJoinedUploadReleasesWaiterAndRetainsReplayAcrossRestart() async throws {
        let folder=directory(),store=ConversationTurnCapture(enabled:true,directory:folder),id=UUID()
        store.begin(id:id,startedAt:date,dayKey:day);store.receive(try event("one","Retained words."),sessionID:id);store.finish(id:id,confirmed:true)
        let entered=expectation(description:"upload held")
        var release:CheckedContinuation<Int,Error>?
        let first=Task {await store.sync(owner:"owner") {_ in
            try await withCheckedThrowingContinuation {release=$0;entered.fulfill()}
        }}
        await fulfillment(of:[entered],timeout:3)
        let join=Task {await store.sync(owner:"owner",drainClosed:true,waitForCompletion:true) {_ in XCTFail("No second sender");return -1}}
        for _ in 0..<20 {await Task.yield()}
        release?.resume(throwing:URLError(.notConnectedToInternet));release=nil
        await first.value;await join.value
        XCTAssertTrue(store.hasPending);XCTAssertNotNil(store.syncError)
        let reopened=ConversationTurnCapture(enabled:true,directory:folder)
        XCTAssertEqual(reopened.retainedPieces(for:id)?.first?.text,"Retained words.")
        await reopened.sync(owner:"owner",drainClosed:true,waitForCompletion:true) {$0.session_payload.revision}
        XCTAssertFalse(reopened.hasPending)
    }
    func testWrongOwnerCannotJoinOrExpandCurrentUpload() async throws {
        let store=ConversationTurnCapture(enabled:true,directory:directory()),id=UUID()
        store.begin(id:id,startedAt:date,dayKey:day);store.receive(try event("one","Private owner words."),sessionID:id)
        let entered=expectation(description:"upload held")
        var release:CheckedContinuation<Int,Never>?,revision=0
        let first=Task {await store.sync(owner:"owner") {request in
            revision=request.session_payload.revision
            return await withCheckedContinuation {release=$0;entered.fulfill()}
        }}
        await fulfillment(of:[entered],timeout:3)
        await store.sync(owner:"another-owner",drainClosed:true,waitForCompletion:true) {_ in XCTFail("Foreign owner must not upload");return -1}
        XCTAssertTrue(store.syncing)
        release?.resume(returning:revision);release=nil;await first.value
        XCTAssertFalse(store.hasPending)
    }

    func testRetiredCloudSourceNeverUploadsOrCreatesMissingHoldAndKeepsLocalTextAcrossReopen() async throws {
        let folder=directory(), old=UUID(), current=UUID()
        let store=ConversationTurnCapture(enabled:true,directory:folder)
        for (id,text) in [(old,"Historical test."),(current,"Current conversation.")] {
            store.begin(id:id,startedAt:date,dayKey:day)
            store.receive(try event(id.uuidString,text),sessionID:id)
            store.finish(id:id,confirmed:true)
        }
        await store.sync(owner:"owner") { _ in throw URLError(.notConnectedToInternet) }
        let reopened=ConversationTurnCapture(enabled:true,directory:folder)
        try reopened.setUploadsPaused(true)
        await reopened.sync(owner:"owner",retiredSessionIDs:[old.uuidString]) { _ in XCTFail("Paused sources must not upload");return -1 }
        XCTAssertEqual(reopened.pendingCheckpointCount,1) // retirement status updates even while uploads are paused
        XCTAssertTrue(reopened.rows.contains {$0.status=="Historical cloud test retired · local copy kept"})
        try reopened.setUploadsPaused(false)
        var sent:[String]=[], inspected:[String]=[]
        await reopened.sync(owner:"owner",drainClosed:true,immutableSessionStorage:true,storageVersion:4,retiredSessionIDs:[old.uuidString.lowercased()],inspect:{ targets in
            inspected += targets.map(\.sessionID);return []
        }) { request in sent.append(request.session_payload.conversationID);return request.session_payload.revision }
        XCTAssertEqual(sent,[current.uuidString]);XCTAssertFalse(inspected.contains(old.uuidString))
        XCTAssertFalse(reopened.hasPending);XCTAssertNil(reopened.syncError)
        XCTAssertEqual(reopened.retainedPieces(for:old)?.first?.text,"Historical test.")
        XCTAssertTrue(reopened.rows.contains {$0.status=="Historical cloud test retired · local copy kept"})
        let again=ConversationTurnCapture(enabled:true,directory:folder)
        await again.sync(owner:"owner",drainClosed:true,immutableSessionStorage:true,storageVersion:4,retiredSessionIDs:[old.uuidString]) { _ in XCTFail("No source needs upload");return -1 }
        XCTAssertFalse(again.hasPending);XCTAssertEqual(again.retainedPieces(for:old)?.first?.text,"Historical test.")
        await again.sync(owner:"other",retiredSessionIDs:[]) { _ in XCTFail("Owner mismatch");return -1 }
        XCTAssertNotNil(again.syncError)
    }

    func testSessionCaptureDefaultsOnAndExplicitRollbackSurvivesOrdinaryLaunch() throws {
        let folder=directory(), store=ConversationTurnCapture(directory:folder)
        XCTAssertTrue(store.enabled); XCTAssertFalse(store.uploadsPaused)
        try store.setCanaryEnabled(true)
        let enabled=ConversationTurnCapture(directory:folder)
        XCTAssertTrue(enabled.enabled); XCTAssertFalse(enabled.uploadsPaused)
        try enabled.setCanaryEnabled(false)
        let off=ConversationTurnCapture(enabled:true,directory:folder)
        XCTAssertFalse(off.enabled); XCTAssertTrue(off.uploadsPaused) // durable off outranks even a launch hint
        try off.setCanaryEnabled(true)
        XCTAssertTrue(off.uploadsPaused) // switching capture back on does not silently resume uploads
    }
    func testDisabledCanaryLoadsPendingSourcesAllowsLocalRecoveryAndExplicitUploadResume() async throws {
        let folder=directory(), store=ConversationTurnCapture(enabled:true,directory:folder), id=UUID()
        store.begin(id:id,startedAt:date,dayKey:day); store.receive(try event("kept","Kept source."),sessionID:id)
        store.finish(id:id,confirmed:true)
        try store.setCanaryEnabled(false)
        let off=ConversationTurnCapture(directory:folder)
        XCTAssertFalse(off.enabled); XCTAssertTrue(off.hasRetainedData); XCTAssertTrue(off.canRetryLocalSave)
        XCTAssertEqual(off.retainedPieces(for:id)?.first?.text,"Kept source.")
        XCTAssertEqual(off.rows.first?.status,"Saved on phone · uploads paused")
        let legacy=UUID(); off.begin(id:legacy,startedAt:date,dayKey:day); XCTAssertFalse(off.hasSession(legacy))
        await off.sync(owner:"owner") { _ in XCTFail("Paused old sources must not upload"); return -1 }
        try off.setUploadsPaused(false)
        await off.sync(owner:"owner",drainClosed:true) { $0.session_payload.revision }
        XCTAssertFalse(off.enabled); XCTAssertFalse(off.hasPending)
        XCTAssertEqual(off.snapshots.first?.turns.first?.text,"Kept source.")
    }
    func testOffRestartRecoversCapturingSourceAndOwnerGateStillApplies() async throws {
        let folder=directory(), store=ConversationTurnCapture(enabled:true,directory:folder), id=UUID()
        store.begin(id:id,startedAt:date,dayKey:day); store.receive(try event("crash","Before restart."),sessionID:id)
        await store.sync(owner:"first") { $0.session_payload.revision }
        // Legacy archives have no durable control yet; missing launch hint defaults off, never hides them.
        let off=ConversationTurnCapture(enabled:false,directory:folder)
        XCTAssertFalse(off.enabled); XCTAssertEqual(off.snapshots.first?.state,"interrupted")
        XCTAssertEqual(off.retainedPieces(for:id)?.first?.text,"Before restart.")
        try off.setUploadsPaused(false)
        await off.sync(owner:"second") { _ in XCTFail("Different owner must not upload retained sources"); return -1 }
        XCTAssertNotNil(off.syncError); XCTAssertTrue(off.hasPending)
    }
    func testPauseDuringSuspendedUploadRecordsAckButDoesNotDrainLaterSpeechOrSession() async throws {
        let folder=directory(), store=ConversationTurnCapture(enabled:true,directory:folder), a=UUID(),b=UUID()
        store.begin(id:a,startedAt:date,dayKey:day); store.receive(try event("a","First "),sessionID:a)
        var pending:CheckedContinuation<Int,Error>?, requests:[TurnCheckpoint]=[]
        let task=Task { await store.sync(owner:"owner",drainClosed:true) { request in
            requests.append(request)
            return try await withCheckedThrowingContinuation { pending=$0 }
        } }
        for _ in 0..<100 where pending == nil { await Task.yield() }
        let continuation=try XCTUnwrap(pending)
        try store.setUploadsPaused(true)
        XCTAssertThrowsError(try store.setCanaryEnabled(false)) // live source/sync cannot change routing
        store.receive(try event("later","later."),sessionID:a); store.finish(id:a,confirmed:true)
        store.begin(id:b,startedAt:date.addingTimeInterval(5),dayKey:day)
        store.receive(try event("b","Second session."),sessionID:b); store.finish(id:b,confirmed:true)
        continuation.resume(returning:requests[0].session_payload.revision); await task.value
        XCTAssertEqual(requests.count,1); XCTAssertTrue(store.hasPending)
        let reopened=ConversationTurnCapture(enabled:true,directory:folder)
        XCTAssertTrue(reopened.uploadsPaused); XCTAssertEqual(reopened.pendingSourceEventCount,2)
        await reopened.sync(owner:"owner",drainClosed:true) { _ in XCTFail("Pause survives reopen"); return -1 }
        try reopened.setUploadsPaused(false)
        var sent:[TurnCheckpoint]=[]
        await reopened.sync(owner:"owner",drainClosed:true) { sent.append($0); return $0.session_payload.revision }
        XCTAssertEqual(sent.count,2); XCTAssertEqual(sent.map { $0.session_payload.conversationID },[a.uuidString,b.uuidString])
        XCTAssertEqual(sent[0].session_payload.turns.first?.text,"First later."); XCTAssertFalse(reopened.hasPending)
    }
    func testPauseLostReceiptRetainsExactFrozenRequestAcrossRelaunch() async throws {
        let folder=directory(), store=ConversationTurnCapture(enabled:true,directory:folder), id=UUID()
        store.begin(id:id,startedAt:date,dayKey:day); store.receive(try event("lost","Exact request."),sessionID:id)
        store.finish(id:id,confirmed:true)
        var frozen:TurnCheckpoint?
        await store.sync(owner:"owner") { request in
            frozen=request; try store.setUploadsPaused(true); throw URLError(.networkConnectionLost)
        }
        let reopened=ConversationTurnCapture(enabled:true,directory:folder)
        XCTAssertTrue(reopened.uploadsPaused); XCTAssertTrue(reopened.hasPending)
        try reopened.setUploadsPaused(false)
        await reopened.sync(owner:"owner",drainClosed:true) { XCTAssertEqual($0,frozen); return $0.session_payload.revision }
        XCTAssertFalse(reopened.hasPending)
    }
    func testFailedControlWritePreservesPreviousControlsAndCorruptOffArchiveIsVisible() throws {
        let folder=directory(); var fail=false
        let store=ConversationTurnCapture(enabled:false,directory:folder,write:{ data,url in
            if fail { throw CocoaError(.fileWriteOutOfSpace) }; try data.write(to:url,options:.atomic)
        })
        try store.setCanaryEnabled(true); fail=true
        XCTAssertThrowsError(try store.setCanaryEnabled(false)); XCTAssertTrue(store.enabled); XCTAssertFalse(store.uploadsPaused)
        XCTAssertThrowsError(try store.setUploadsPaused(true)); XCTAssertFalse(store.uploadsPaused)
        let url=folder.appending(path:"outbox.json");try Data("preserved corrupt source".utf8).write(to:url)
        let off=ConversationTurnCapture(enabled:false,directory:folder)
        XCTAssertTrue(off.hasRetainedData); XCTAssertNotNil(off.localError); XCTAssertFalse(off.canChangeCanary)
        XCTAssertThrowsError(try off.setCanaryEnabled(true))
        XCTAssertEqual(try Data(contentsOf:url),Data("preserved corrupt source".utf8))
    }
    func testDisabledCanaryCoordinatorUsesLegacyForNewSessionAndProjectsRetainedOldSource() throws {
        let folder=directory(), store=ConversationTurnCapture(enabled:true,directory:folder)
        let db=try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        let old=VoiceConversation(date:date), new=VoiceConversation(date:date)
        old.isJournalSession=true;new.isJournalSession=true;db.mainContext.insert(old);db.mainContext.insert(new);try db.mainContext.save()
        store.begin(id:old.id,startedAt:old.startedAt,dayKey:day)
        store.receive(try event("old","Retained old words."),sessionID:old.id);store.finish(id:old.id,confirmed:true)
        try store.setCanaryEnabled(false)
        let voice=VoiceJournalCoordinator(recoveryDirectory:directory(),turnCapture:store)
        voice.configure(context:db.mainContext,cloud:CloudSyncCoordinator(configuration:{nil}),persistence:JournalPersistence())
        try voice.captureCaption(event("legacy-new","New legacy words."),conversation:new)
        XCTAssertEqual(try VoiceConversationStore.userWords(for:new,context:db.mainContext),"New legacy words.")
        XCTAssertFalse(store.hasSession(new.id));XCTAssertEqual(store.snapshots.count,1)
        // Organization/recovery sees the retained source even though new capture is disabled.
        try VoiceConversationStore.materialize(try XCTUnwrap(store.retainedPieces(for:old.id)),conversation:old,context:db.mainContext)
        XCTAssertEqual(try VoiceConversationStore.userWords(for:old,context:db.mainContext),"Retained old words.")
        let records=try SupabaseSnapshots.capture(db.mainContext,includeLocalOnly:true)
        XCTAssertEqual(records.filter { $0.table == "transcript_fragments" }.count,2) // independent legacy backup remains
    }

    func testSpeakerCheckpointRequestDuringSuspendedUploadDrainsNewOpenSpeech() async throws {
        let store = ConversationTurnCapture(enabled: true, directory: directory()), id = UUID()
        store.begin(id: id, startedAt: date, dayKey: day)
        store.receive(try event("a", "User words."), sessionID: id)
        var waiting: CheckedContinuation<Int, Error>?, requests: [TurnCheckpoint] = []
        let task = Task { await store.sync(owner: "owner") { request in
            requests.append(request)
            if requests.count == 1 { return try await withCheckedThrowingContinuation { waiting = $0 } }
            return request.session_payload.revision
        } }
        while waiting == nil { await Task.yield() }
        store.receive(try event("b", "Agent words.", "assistant", 200, 300), sessionID: id)
        await store.sync(owner: "owner") { _ in XCTFail("Second uploader must not dispatch"); return -1 }
        waiting?.resume(returning: requests[0].session_payload.revision)
        await task.value
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.last?.session_payload.turns.map(\.text), ["User words.", "Agent words."])
        XCTAssertFalse(store.hasPending)
        XCTAssertEqual(store.snapshots.first?.state, "capturing")
    }

    func testCompactCloudPayloadKeepsPiecesLocalAndCanProveEarlierAcknowledgedOpenSnapshot() async throws {
        let store = ConversationTurnCapture(enabled: true, directory: directory()), id = UUID()
        store.begin(id: id, startedAt: date, dayKey: day)
        store.receive(try event("first", "Very "), sessionID: id)
        store.receive(try event("second", "very good.", "user", 200, 300), sessionID: id)
        let earlier = try XCTUnwrap(store.snapshots.first)
        await store.sync(owner: "owner") { $0.session_payload.revision }
        store.receive(try event("agent", "Okay.", "assistant", 400, 500), sessionID: id)
        store.finish(id: id, confirmed: true)
        let compact = StoredConversation(earlier)
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(compact)) as! [String: Any]
        XCTAssertNil(encoded["sourcePieces"]); XCTAssertNil(encoded["sourceHashes"])
        let turns = try XCTUnwrap(encoded["turns"] as? [[String: Any]])
        XCTAssertEqual(turns.count, 1); XCTAssertEqual(turns[0]["text"] as? String, "Very very good.")
        XCTAssertNil(turns[0]["sourceEventIDs"])
        let proof = try store.locallyProvenSnapshot(compact)
        XCTAssertEqual(proof.sourceHashes, earlier.sourceHashes)
        XCTAssertEqual(StoredConversation(proof), compact)
        var changed = compact; changed.turns[0].text += " Unproven."
        XCTAssertThrowsError(try store.locallyProvenSnapshot(changed))
    }

    func testOneUnavailableClosedInspectionDoesNotBlockAnotherSessionUpload() async throws {
        let store = ConversationTurnCapture(enabled: true, directory: directory()), a = UUID(), b = UUID()
        for id in [a, b] {
            store.begin(id: id, startedAt: date, dayKey: day)
            store.receive(try event(id.uuidString, "Preserved."), sessionID: id)
            store.finish(id: id, confirmed: true)
        }
        var uploaded: [String] = []
        await store.sync(owner: "owner", drainClosed: true, inspect: { targets in
            if targets.contains(where: { $0.sessionID == a.uuidString }) { throw URLError(.cannotDecodeContentData) }
            return []
        }) { request in uploaded.append(request.session_payload.conversationID); return request.session_payload.revision }
        XCTAssertEqual(uploaded, [b.uuidString])
        XCTAssertTrue(store.hasPending); XCTAssertNotNil(store.syncError)
        XCTAssertEqual(store.snapshots.count, 2)
    }

    func testReceiptReadinessRequiresPersistedAcknowledgementAndCorrectOwner() async throws {
        let folder = directory(); var fail = false
        let capture = ConversationTurnCapture(enabled: true, directory: folder, write: { data, url in
            if fail { throw CocoaError(.fileWriteOutOfSpace) }; try data.write(to: url, options: .atomic)
        }), id = UUID()
        capture.begin(id: id, startedAt: date, dayKey: day); capture.receive(try event("u", "Kept."), sessionID: id)
        XCTAssertFalse(try capture.prepareContributionUpload(sessionID: id, owner: "owner"))
        capture.finish(id: id, confirmed: true)
        var requests = 0
        await capture.sync(owner: "owner", immutableSessionStorage: true) { request in requests += 1; fail = true; return request.session_payload.revision }
        XCTAssertEqual(requests, 1)
        XCTAssertFalse(try capture.prepareContributionUpload(sessionID: id, owner: "owner"))
        fail = false; capture.retryLocalSave()
        XCTAssertTrue(try capture.prepareContributionUpload(sessionID: id, owner: "owner"))
        XCTAssertFalse(try capture.prepareContributionUpload(sessionID: id, owner: "other"))
        let reopened = ConversationTurnCapture(enabled: true, directory: folder)
        XCTAssertTrue(try reopened.prepareContributionUpload(sessionID: id, owner: "owner"))
    }

    func testOlderDailyAcknowledgementQueuesIdempotentCompactParentBeforeReceipt() async throws {
        let capture = ConversationTurnCapture(enabled: true, directory: directory()), id = UUID()
        capture.begin(id: id, startedAt: date, dayKey: day); capture.receive(try event("old", "Original."), sessionID: id); capture.finish(id: id, confirmed: true)
        await capture.sync(owner: "owner") { $0.session_payload.revision } // Existing v2 acknowledgement, no schema-3 marker.
        XCTAssertFalse(capture.hasPending)
        XCTAssertFalse(try capture.prepareContributionUpload(sessionID: id, owner: "owner"))
        XCTAssertTrue(capture.hasPending)
        await capture.sync(owner: "owner", drainClosed: true, immutableSessionStorage: true) { request in
            XCTAssertEqual(request.expected_revision, request.session_payload.revision)
            return request.session_payload.revision
        }
        XCTAssertTrue(try capture.prepareContributionUpload(sessionID: id, owner: "owner"))
        XCTAssertEqual(capture.snapshots.first?.turns.first?.text, "Original.")
    }

    func testLongPauseDoesNotEraseOrFinalizeAndIntentionalRepeatsRemain() throws {
        let store=ConversationTurnCapture(enabled:true,directory:directory()), id=UUID()
        store.begin(id:id,startedAt:date,dayKey:day)
        let first=try event("first","Very ")
        store.receive(first,sessionID:id)
        let turnID=store.snapshots[0].turns[0].id
        store.receive(first,sessionID:id)
        store.receive(try event("repeat","very ","user",9000,9100),sessionID:id)
        store.receive(try event("last","good.","user",12000,12500),sessionID:id)
        let session=store.snapshots[0]
        XCTAssertEqual(session.turns.count,1)
        XCTAssertEqual(session.turns[0].id,turnID)
        XCTAssertEqual(session.turns[0].text,"Very very good.")
        XCTAssertEqual(session.turns[0].completion,"provisional")
        XCTAssertEqual(session.sourceHashes.count,3)
        XCTAssertEqual(store.rows[0].status,"Saved on phone · waiting")
    }

    func testLateOverlappingCaptionsPreserveEveryCharacterAndStableTurnIDs() throws {
        let store=ConversationTurnCapture(enabled:true,directory:directory()), id=UUID()
        store.begin(id:id,startedAt:date,dayKey:day)
        store.receive(try event("a","I ","user",0,100),sessionID:id)
        store.receive(try event("b","finished.","user",200,400),sessionID:id)
        let original=store.snapshots[0].turns[0].id
        store.receive(try event("c","Mhm.","assistant",50,250),sessionID:id)
        let turns=store.snapshots[0].turns
        XCTAssertEqual(turns.map(\.speaker),["user","assistant","user"])
        XCTAssertTrue(turns.contains {$0.id==original})
        XCTAssertEqual(turns.filter {$0.speaker=="user"}.map(\.text).joined(),"I finished.")
        XCTAssertEqual(turns[1].boundary,"overlap_inferred")
        XCTAssertEqual(Set(turns.flatMap(\.sourceEventIDs)),["a","b","c"])
        XCTAssertTrue(turns.allSatisfy {$0.sessionID==id.uuidString && $0.heard=="unverified"})
    }

    func testInterruptedAssistantKeepsAllReceivedTextAndNeverClaimsItWasHeard() throws {
        let store=ConversationTurnCapture(enabled:true,directory:directory()), id=UUID()
        store.begin(id:id,startedAt:date,dayKey:day)
        store.receive(try event("bot","Received words, including unheard words.","assistant"),sessionID:id)
        store.observePlayback(.init(playedFrames:2400,queuedFrames:4800,stopped:true,interrupted:true),sessionID:id)
        store.finish(id:id,confirmed:false,at:date.addingTimeInterval(10))
        let turn=store.snapshots[0].turns[0]
        XCTAssertTrue(turn.interrupted)
        XCTAssertEqual(turn.completion,"interrupted")
        XCTAssertEqual(turn.heard,"unverified")
        XCTAssertEqual(turn.text,"Received words, including unheard words.")
        XCTAssertEqual(store.snapshots[0].playback.playedFrames,2400)
    }

    func testSeveralSessionsOnePinnedDayAndNoChangesToEarlierSession() throws {
        let store=ConversationTurnCapture(enabled:true,directory:directory()), first=UUID(), second=UUID()
        store.begin(id:first,startedAt:date,dayKey:day)
        store.receive(try event("a","First talk."),sessionID:first)
        store.finish(id:first,confirmed:true,at:date.addingTimeInterval(20))
        let saved=store.snapshots[0]
        store.begin(id:second,startedAt:date.addingTimeInterval(60),dayKey:day)
        store.receive(try event("b","After midnight, still pinned.","user",86_400_000,86_400_100),sessionID:second)
        XCTAssertEqual(store.snapshots[0],saved)
        XCTAssertEqual(store.snapshots.map(\.dayKey),[day,day])
        store.receive(try event("late","Must not rewrite."),sessionID:first)
        XCTAssertEqual(store.snapshots[0],saved)
    }

    func testCrashRecoveryKeepsCheckpointAndMarksProvisionalAssistantInterrupted() throws {
        let folder=directory(), id=UUID()
        var store:ConversationTurnCapture?=ConversationTurnCapture(enabled:true,directory:folder)
        store!.begin(id:id,startedAt:date,dayKey:day)
        store!.receive(try event("u","My day."),sessionID:id)
        store!.receive(try event("g","Tell me more.","assistant",200,500),sessionID:id)
        store=nil
        let recovered=ConversationTurnCapture(enabled:true,directory:folder)
        XCTAssertNil(recovered.localError)
        XCTAssertEqual(recovered.snapshots[0].state,"interrupted")
        XCTAssertEqual(recovered.snapshots[0].turns.map(\.text),["My day.","Tell me more."])
        XCTAssertNil(recovered.snapshots[0].endedAt)
        XCTAssertNotNil(recovered.snapshots[0].recoveryObservedAt)
        XCTAssertFalse(recovered.snapshots[0].turns[1].interrupted)
        XCTAssertEqual(recovered.snapshots[0].turns[1].interruptionStatus,"possible_session_interruption")
        XCTAssertTrue(recovered.hasPending)
    }

    func testLostAcknowledgementReplaysSameSnapshotBeforeNewSpeech() async throws {
        let store=ConversationTurnCapture(enabled:true,directory:directory()), id=UUID()
        store.begin(id:id,startedAt:date,dayKey:day)
        store.receive(try event("a","First "),sessionID:id)
        var sent:[TurnCheckpoint]=[]
        await store.sync(owner:"owner") { request in sent.append(request); throw URLError(.networkConnectionLost) }
        XCTAssertNotNil(store.syncError)
        XCTAssertEqual(store.rows[0].status,"Saved on phone · sync failed")
        store.receive(try event("b","second.","user",500,600),sessionID:id)
        await store.sync(owner:"owner") { request in sent.append(request); return request.session_payload.revision }
        XCTAssertEqual(sent[0],sent[1])
        XCTAssertTrue(store.hasPending)
        XCTAssertNotEqual(store.rows[0].status,"Synced")
        await store.sync(owner:"owner") { request in
            sent.append(request)
            XCTAssertEqual(request.expected_revision,sent[0].session_payload.revision)
            return request.session_payload.revision
        }
        XCTAssertEqual(sent.last?.session_payload.turns[0].text,"First second.")
        XCTAssertFalse(store.hasPending)
        XCTAssertEqual(store.rows[0].status,"Synced")
    }

    func testSpeechDuringUploadAndOverlappingSyncReceivesSeparateMatchingAcknowledgements() async throws {
        let store=ConversationTurnCapture(enabled:true,directory:directory()), id=UUID()
        store.begin(id:id,startedAt:date,dayKey:day)
        store.receive(try event("a","One "),sessionID:id)
        var requests=0
        await store.sync(owner:"owner") { request in
            requests += 1
            store.receive(try self.event("b","two.","user",500,600),sessionID:id)
            await store.sync(owner:"owner") { _ in XCTFail("Overlapping sync must wait"); return 0 }
            return request.session_payload.revision
        }
        XCTAssertEqual(requests,2)
        XCTAssertFalse(store.hasPending)
        XCTAssertEqual(store.snapshots[0].turns[0].text,"One two.")
    }

    func testOfflineOutboxSurvivesRelaunchIncludingLostReceipt() async throws {
        let folder=directory(), id=UUID()
        var store:ConversationTurnCapture?=ConversationTurnCapture(enabled:true,directory:folder)
        store!.begin(id:id,startedAt:date,dayKey:day)
        store!.receive(try event("a","Durable"),sessionID:id)
        var original:TurnCheckpoint?
        await store!.sync(owner:"owner") { request in original=request; throw URLError(.notConnectedToInternet) }
        store=nil
        let recovered=ConversationTurnCapture(enabled:true,directory:folder)
        await recovered.sync(owner:"owner") { request in XCTAssertEqual(request,original); return request.session_payload.revision }
        XCTAssertTrue(recovered.hasPending) // Crash/interrupted marker itself still needs a receipt.
        await recovered.sync(owner:"owner") { $0.session_payload.revision }
        XCTAssertFalse(recovered.hasPending)
        XCTAssertEqual(recovered.snapshots[0].turns[0].text,"Durable")
    }

    func testLocalWriteFailureIsVisibleAndPreventsUploadingUnsavedMemory() async throws {
        let folder=directory(), id=UUID()
        var fail=false
        let store=ConversationTurnCapture(enabled:true,directory:folder,write:{ data,url in
            if fail { throw CocoaError(.fileWriteOutOfSpace) }; try data.write(to:url,options:.atomic)
        })
        store.begin(id:id,startedAt:date,dayKey:day)
        let old=try Data(contentsOf:folder.appending(path:"outbox.json"))
        fail=true
        store.receive(try event("a","Keep it"),sessionID:id)
        XCTAssertNotNil(store.localError)
        XCTAssertEqual(try Data(contentsOf:folder.appending(path:"outbox.json")),old)
        XCTAssertEqual(store.rows[0].status,"Not saved · retry")
        await store.sync(owner:"owner") { _ in XCTFail("Unsaved words cannot be acknowledged"); return 0 }
        fail=false;store.retryLocalSave()
        XCTAssertNil(store.localError)
        XCTAssertEqual(store.rows[0].status,"Saved on phone · waiting")
    }

    func testCorruptFileAndStaleSecondWriterNeverOverwriteExistingCheckpoint() throws {
        let folder=directory(), id=UUID(), url=folder.appending(path:"outbox.json")
        let first=ConversationTurnCapture(enabled:true,directory:folder)
        first.begin(id:id,startedAt:date,dayKey:day)
        first.receive(try event("a","Saved first"),sessionID:id)
        let second=ConversationTurnCapture(enabled:true,directory:folder)
        let latest=try Data(contentsOf:url)
        first.receive(try event("b"," stale"),sessionID:id)
        XCTAssertNotNil(first.localError)
        XCTAssertFalse(first.canRetryLocalSave)
        XCTAssertEqual(try Data(contentsOf:url),latest)
        XCTAssertEqual(second.snapshots[0].turns[0].text,"Saved first")
        try Data("corrupt-but-kept".utf8).write(to:url)
        let broken=ConversationTurnCapture(enabled:true,directory:folder)
        broken.begin(id:UUID(),startedAt:date,dayKey:day)
        broken.retryLocalSave()
        XCTAssertNotNil(broken.localError)
        XCTAssertFalse(broken.canRetryLocalSave)
        XCTAssertEqual(try Data(contentsOf:url),Data("corrupt-but-kept".utf8))
    }

    func testStageOffDoesNothingAndOwnerCannotBeSwitched() async throws {
        let folder=directory(), off=ConversationTurnCapture(enabled:false,directory:folder), id=UUID()
        off.begin(id:id,startedAt:date,dayKey:day)
        XCTAssertTrue(off.snapshots.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath:folder.path))
        let store=ConversationTurnCapture(enabled:true,directory:directory())
        store.begin(id:id,startedAt:date,dayKey:day)
        await store.sync(owner:"first") { $0.session_payload.revision }
        await store.sync(owner:"second") { _ in XCTFail("Owner switch must not upload"); return 0 }
        XCTAssertNotNil(store.syncError)
    }

    func testUnidentifiedOrConflictingCaptionsAreKeptAndFlaggedForReview() async throws {
        let folder=directory(), store=ConversationTurnCapture(enabled:true,directory:folder), id=UUID()
        store.begin(id:id,startedAt:date,dayKey:day)
        store.receive(try event("same","Original wording"),sessionID:id)
        store.receive(try event("same","Conflicting wording"),sessionID:id)
        XCTAssertEqual(store.snapshots[0].turns[0].text,"Original wording")
        XCTAssertNotNil(store.snapshots[0].integrityWarning)
        let disk=try String(contentsOf:folder.appending(path:"outbox.json"),encoding:.utf8)
        XCTAssertTrue(disk.contains("Original wording"))
        XCTAssertTrue(disk.contains("Conflicting wording"))
        XCTAssertEqual(store.rows[0].status,"Saved on phone · caption needs review")
        await store.sync(owner:"owner") { _ in XCTFail("Conflicting source must not silently replace the cloud copy"); return 0 }
        let missing=try LiveVoiceEvent(data:Data(#"{"type":"session.input_transcript.delta","delta":"Missing identity"}"#.utf8))
        store.receive(missing,sessionID:id)
        XCTAssertTrue(store.snapshots[0].turns.map(\.text).joined().contains("Missing identity"))
    }

    func testStaleCloudCopyExplainsReviewRatherThanClaimingASuccessfulSync() async throws {
        let store=ConversationTurnCapture(enabled:true,directory:directory()), id=UUID()
        store.begin(id:id,startedAt:date,dayKey:day)
        store.receive(try event("a","Keep my words."),sessionID:id)
        await store.sync(owner:"owner") { _ in throw ConversationTurnCapture.CaptureError.conflict }
        XCTAssertTrue(store.syncError?.contains("newer checkpoint") == true)
        XCTAssertEqual(store.rows[0].status,"Saved on phone · sync failed")
        XCTAssertEqual(store.snapshots[0].turns[0].text,"Keep my words.")
    }

    func testRealSDKEncoderPreservesNumericDatesAndCheckpointRPCKeys() throws {
        let store=ConversationTurnCapture(enabled:true,directory:directory()), id=UUID()
        store.begin(id:id,startedAt:date,dayKey:day)
        store.receive(try event("a","Exact received words."),sessionID:id)
        let snapshot=store.snapshots[0]
        let upload=try SupabaseBackup.TurnUpload(.init(session_payload:snapshot,expected_revision:0,storageVersion:4))
        let bytes=try PostgrestClient.Configuration.jsonEncoder.encode(upload)
        let body=try XCTUnwrap(JSONSerialization.jsonObject(with:bytes) as? [String:Any])
        let session=try XCTUnwrap(body["session_payload"] as? [String:Any])
        XCTAssertEqual((session["startedAt"] as? NSNumber)?.doubleValue,date.timeIntervalSinceReferenceDate)
        XCTAssertEqual(body["expected_revision"] as? Int,0)
        XCTAssertEqual(session["schemaVersion"] as? Int,4)
        XCTAssertNil(session["sourcePieces"]); XCTAssertNil(session["sourceHashes"])
        XCTAssertNil(session["turns"])
        XCTAssertEqual(session["transcript"] as? String,"User: Exact received words.")
    }
    func testFailedSessionDoesNotBlockLaterSessionAndRetainsItsRetry() async throws {
        let folder = directory(), store = ConversationTurnCapture(enabled: true, directory: folder)
        let first = UUID(), second = UUID()
        store.begin(id: first, startedAt: date, dayKey: day)
        store.receive(try event("first", "Keep the failed session."), sessionID: first)
        store.finish(id: first, confirmed: true)
        store.begin(id: second, startedAt: date.addingTimeInterval(60), dayKey: day)
        store.receive(try event("second", "Save this independently."), sessionID: second)
        var attempted: [String] = [], failedRequest: TurnCheckpoint?
        await store.sync(owner: "owner") { request in
            attempted.append(request.session_payload.conversationID)
            if request.session_payload.conversationID == first.uuidString {
                failedRequest = request
                throw ConversationTurnCapture.CaptureError.conflict
            }
            return request.session_payload.revision
        }
        XCTAssertEqual(attempted, [first.uuidString, second.uuidString])
        XCTAssertEqual(store.rows[0].status, "Saved on phone · sync failed")
        XCTAssertEqual(store.rows[1].status, "Synced")
        XCTAssertTrue(store.hasPending)
        await store.sync(owner: "owner") { request in
            XCTAssertEqual(request, failedRequest)
            return request.session_payload.revision
        }
        XCTAssertFalse(store.hasPending)
    }

    func testSerializedSourceProofPreservesExactTextSpeakerAndHash() throws {
        let store = ConversationTurnCapture(enabled: true, directory: directory()), id = UUID()
        store.begin(id: id, startedAt: date, dayKey: day)
        store.receive(try event("proof", "Exact / words — repeated repeated.", "assistant", 30, 60), sessionID: id)
        let snapshot = store.snapshots[0]
        let raw = try XCTUnwrap(snapshot.sourcePieces?["proof"])
        let data = Data(raw.utf8)
        let piece = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(piece["speaker"] as? String, "assistant")
        XCTAssertEqual(piece["text"] as? String, snapshot.turns[0].text)
        XCTAssertEqual(piece["id"] as? String, "proof")
        XCTAssertEqual(snapshot.sourceHashes["proof"], SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }

    func testAcknowledgementRetiresOnlySentSourcesAndPreservesNewerSpeechAfterRestart() async throws {
        let folder = directory(), id = UUID()
        var store: ConversationTurnCapture? = ConversationTurnCapture(enabled: true, directory: folder)
        store!.begin(id: id, startedAt: date, dayKey: day)
        store!.receive(try event("ack-first", "First "), sessionID: id)
        await store!.sync(owner: "owner") { request in
            store!.receive(try self.event("ack-newer", "newer.", "user", 200, 300), sessionID: id)
            return request.session_payload.revision
        }
        XCTAssertEqual(store!.pendingSourceEventCount, 1)
        XCTAssertEqual(store!.pendingCheckpointCount, 1)
        store = nil
        let reopened = ConversationTurnCapture(enabled: true, directory: folder)
        XCTAssertEqual(reopened.pendingSourceEventCount, 1)
        XCTAssertEqual(reopened.snapshots[0].turns.map(\.text).joined(), "First newer.")
        await reopened.sync(owner: "owner", drainClosed: true) { $0.session_payload.revision }
        XCTAssertEqual(reopened.pendingSourceEventCount, 0)
        XCTAssertFalse(reopened.hasPending)
        XCTAssertEqual(reopened.snapshots[0].turns.map(\.text).joined(), "First newer.")
    }

    func testEndDrainsLostAcknowledgementBeforeSendingFinalClosedSnapshot() async throws {
        let store = ConversationTurnCapture(enabled: true, directory: directory()), id = UUID()
        store.begin(id: id, startedAt: date, dayKey: day)
        store.receive(try event("lost-first", "First "), sessionID: id)
        var original: TurnCheckpoint?
        await store.sync(owner: "owner") { request in original = request; throw URLError(.networkConnectionLost) }
        store.receive(try event("lost-final", "final words.", "user", 400, 500), sessionID: id)
        store.finish(id: id, confirmed: true)
        var delivered: [TurnCheckpoint] = []
        await store.sync(owner: "owner", drainClosed: true) { request in
            delivered.append(request)
            return request.session_payload.revision
        }
        XCTAssertEqual(delivered.count, 2)
        XCTAssertEqual(delivered[0], original)
        XCTAssertEqual(delivered[1].expected_revision, delivered[0].session_payload.revision)
        XCTAssertEqual(delivered[1].session_payload.state, "ended")
        XCTAssertEqual(delivered[1].session_payload.turns[0].text, "First final words.")
        XCTAssertFalse(store.hasPending)
        XCTAssertEqual(store.pendingSourceEventCount, 0)
    }

    func testWrongAcknowledgementDoesNotPrunePendingSourceOrFrozenEnvelope() async throws {
        let store = ConversationTurnCapture(enabled: true, directory: directory()), id = UUID()
        store.begin(id: id, startedAt: date, dayKey: day)
        store.receive(try event("wrong-ack", "Keep this exact source."), sessionID: id)
        var original: TurnCheckpoint?
        await store.sync(owner: "owner") { request in original = request; return request.session_payload.revision + 1 }
        XCTAssertEqual(store.pendingSourceEventCount, 1)
        XCTAssertTrue(store.hasPending)
        await store.sync(owner: "owner") { request in
            XCTAssertEqual(request, original)
            return request.session_payload.revision
        }
        XCTAssertEqual(store.pendingSourceEventCount, 0)
        XCTAssertEqual(store.snapshots[0].turns[0].text, "Keep this exact source.")
    }

    func testDualCaptureUsesOneReceivedTimestampAndExactLegacyFields() throws {
        let container = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let conversation = VoiceConversation(date: date)
        context.insert(conversation)
        let store = ConversationTurnCapture(enabled: true, directory: directory())
        store.begin(id: conversation.id, startedAt: date, dayKey: day)
        let received = date.addingTimeInterval(1.125)
        let data = try JSONSerialization.data(withJSONObject: ["type":"session.input_transcript.delta", "event_id":"dual-proof", "delta":"Original / words.", "start_ms":10.5, "end_ms":25.5])
        let item = try LiveVoiceEvent(data: data, receivedAt: received)
        store.receive(item, sessionID: conversation.id)
        let fragment = VoiceTranscriptFragment(conversation: conversation, eventID: item.id, speaker: "user", text: item.text!, startMS: item.startMS, endMS: item.endMS, receivedAt: item.receivedAt)
        try VoiceConversationStore.receive(fragment, conversation: conversation, context: context)
        let proof = try XCTUnwrap(store.snapshots[0].sourcePieces?[item.id])
        let source = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(proof.utf8)) as? [String: Any])
        let legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(FragmentBackup(fragment))) as? [String: Any])
        for key in ["speaker", "text", "sequence", "startMS", "endMS", "receivedAt"] {
            XCTAssertEqual(source[key] as? NSObject, legacy[key] as? NSObject, key)
        }
        XCTAssertEqual(fragment.receivedAt, received)
    }

    func testOrdinaryPlaybackDoesNotRewriteArchiveForEveryAudioBuffer() throws {
        var writes = 0
        let folder = directory(), id = UUID()
        let store = ConversationTurnCapture(enabled: true, directory: folder) { data, url in
            writes += 1; try data.write(to: url, options: .atomic)
        }
        store.begin(id: id, startedAt: date, dayKey: day)
        store.receive(try event("playback-source", "Spoken reply.", "assistant"), sessionID: id)
        let baseline = writes
        for index in 1...1000 {
            store.observePlayback(.init(playedFrames: Int64(index * 100), queuedFrames: 500), sessionID: id)
        }
        XCTAssertEqual(writes, baseline)
        store.observePlayback(.init(playedFrames: 100000, queuedFrames: 500, stopped: true, interrupted: true), sessionID: id)
        XCTAssertEqual(writes, baseline + 1)
        XCTAssertEqual(store.snapshots[0].turns[0].interruptionStatus, "output_stopped_with_audio_queued")
        let reopened = ConversationTurnCapture(enabled: true, directory: folder)
        XCTAssertEqual(reopened.snapshots[0].playback.playedFrames, 100000)
        XCTAssertEqual(reopened.snapshots[0].turns[0].text, "Spoken reply.")
        XCTAssertEqual(VoiceJournalCoordinator.turnCheckpointIntervalSeconds, 30)
    }

    func testEndRequestedDuringSuspendedUploadDrainsClosedSnapshotWithoutAnotherTimer() async throws {
        let store = ConversationTurnCapture(enabled: true, directory: directory()), id = UUID()
        store.begin(id: id, startedAt: date, dayKey: day)
        store.receive(try event("suspended-first", "First "), sessionID: id)
        var suspended: CheckedContinuation<Int, Error>?
        var delivered: [TurnCheckpoint] = []
        let task = Task {
            await store.sync(owner: "owner") { request in
                delivered.append(request)
                if delivered.count == 1 { return try await withCheckedThrowingContinuation { suspended = $0 } }
                return request.session_payload.revision
            }
        }
        for _ in 0..<1000 { if suspended != nil { break }; await Task.yield() }
        let continuation = try XCTUnwrap(suspended)
        store.receive(try event("suspended-final", "final.", "user", 200, 300), sessionID: id)
        store.finish(id: id, confirmed: true)
        await store.sync(owner: "owner", drainClosed: true) { _ in XCTFail("Concurrent uploader must not start"); return -1 }
        continuation.resume(returning: delivered[0].session_payload.revision)
        await task.value
        XCTAssertEqual(delivered.count, 2)
        XCTAssertEqual(delivered.last?.session_payload.state, "ended")
        XCTAssertEqual(delivered.last?.session_payload.turns[0].text, "First final.")
        XCTAssertFalse(store.hasPending)
    }
    func testEndDuringSuspendedLostReceiptReplaysFrozenRequestAfterRelaunch() async throws {
        let folder = directory(), id = UUID()
        var store: ConversationTurnCapture? = ConversationTurnCapture(enabled: true, directory: folder)
        store!.begin(id: id, startedAt: date, dayKey: day)
        store!.receive(try event("restart-first", "First "), sessionID: id)
        var suspended: CheckedContinuation<Int, Error>?, original: TurnCheckpoint?
        let task = Task { [store] in
            await store!.sync(owner: "owner") { request in
                original = request
                return try await withCheckedThrowingContinuation { suspended = $0 }
            }
        }
        for _ in 0..<1000 { if suspended != nil { break }; await Task.yield() }
        let continuation = try XCTUnwrap(suspended)
        store!.receive(try event("restart-final", "final.", "user", 200, 300), sessionID: id)
        store!.finish(id: id, confirmed: true)
        await store!.sync(owner: "owner", drainClosed: true) { _ in XCTFail("Concurrent uploader"); return -1 }
        continuation.resume(throwing: URLError(.networkConnectionLost))
        await task.value
        store = nil
        let reopened = ConversationTurnCapture(enabled: true, directory: folder)
        var replay: [TurnCheckpoint] = []
        await reopened.sync(owner: "owner", drainClosed: true) { request in replay.append(request); return request.session_payload.revision }
        XCTAssertEqual(replay.count, 2)
        XCTAssertEqual(replay.first, original)
        XCTAssertEqual(replay.last?.session_payload.state, "ended")
        XCTAssertEqual(replay.last?.session_payload.turns[0].text, "First final.")
        XCTAssertFalse(reopened.hasPending)
    }

    func testNewSessionClosedWhileOlderUploadIsSuspendedIsDrainedWithoutAnotherTimer() async throws {
        let store = ConversationTurnCapture(enabled: true, directory: directory()), first = UUID(), second = UUID()
        store.begin(id: first, startedAt: date, dayKey: day)
        store.receive(try event("A", "Session A."), sessionID: first)
        var suspended: CheckedContinuation<Int, Error>?
        var delivered: [TurnCheckpoint] = []
        let task = Task {
            await store.sync(owner: "owner") { request in
                delivered.append(request)
                if delivered.count == 1 { return try await withCheckedThrowingContinuation { suspended = $0 } }
                return request.session_payload.revision
            }
        }
        for _ in 0..<1000 { if suspended != nil { break }; await Task.yield() }
        let continuation = try XCTUnwrap(suspended)
        store.finish(id: first, confirmed: true)
        await store.sync(owner: "owner", drainClosed: true) { _ in XCTFail("No second uploader"); return -1 }
        store.begin(id: second, startedAt: date.addingTimeInterval(30), dayKey: day)
        store.receive(try event("B", "Session B."), sessionID: second)
        store.finish(id: second, confirmed: true)
        await store.sync(owner: "owner", drainClosed: true) { _ in XCTFail("No second uploader"); return -1 }
        continuation.resume(returning: delivered[0].session_payload.revision)
        await task.value
        let b = delivered.filter { $0.session_payload.conversationID == second.uuidString }
        XCTAssertEqual(b.count, 1)
        XCTAssertEqual(b.first?.session_payload.state, "ended")
        XCTAssertEqual(b.first?.session_payload.turns.first?.text, "Session B.")
        XCTAssertFalse(store.hasPending)
    }

    func testNewClosedSessionStillUploadsWhenOlderSuspendedUploadLosesReceipt() async throws {
        let folder = directory(), first = UUID(), second = UUID()
        let store = ConversationTurnCapture(enabled: true, directory: folder)
        store.begin(id: first, startedAt: date, dayKey: day)
        store.receive(try event("A", "Session A."), sessionID: first)
        var suspended: CheckedContinuation<Int, Error>?
        var aRequest: TurnCheckpoint?, sent: [TurnCheckpoint] = []
        let task = Task {
            await store.sync(owner: "owner") { request in
                sent.append(request)
                if request.session_payload.conversationID == first.uuidString {
                    aRequest = request
                    return try await withCheckedThrowingContinuation { suspended = $0 }
                }
                return request.session_payload.revision
            }
        }
        for _ in 0..<1000 { if suspended != nil { break }; await Task.yield() }
        let continuation = try XCTUnwrap(suspended)
        store.finish(id: first, confirmed: true)
        store.begin(id: second, startedAt: date.addingTimeInterval(30), dayKey: day)
        store.receive(try event("B", "Session B."), sessionID: second)
        store.finish(id: second, confirmed: true)
        await store.sync(owner: "owner", drainClosed: true) { _ in XCTFail("No concurrent uploader"); return -1 }
        continuation.resume(throwing: URLError(.networkConnectionLost))
        await task.value
        XCTAssertEqual(sent.filter { $0.session_payload.conversationID == first.uuidString }.count, 1)
        XCTAssertEqual(sent.filter { $0.session_payload.conversationID == second.uuidString }.count, 1)
        XCTAssertTrue(store.hasPending)
        let reopened = ConversationTurnCapture(enabled: true, directory: folder)
        var replay: [TurnCheckpoint] = []
        await reopened.sync(owner: "owner", drainClosed: true) { request in replay.append(request); return request.session_payload.revision }
        XCTAssertEqual(replay.first, aRequest)
        XCTAssertEqual(replay.count, 2)
        XCTAssertTrue(replay.allSatisfy { $0.session_payload.conversationID == first.uuidString })
        XCTAssertFalse(reopened.hasPending)
    }

    private func diskRecord(_ folder: URL, id: UUID) throws -> [String: Any] {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "outbox.json"))) as? [String: Any])
        let records = try XCTUnwrap(object["records"] as? [[String: Any]])
        return try XCTUnwrap(records.first { ($0["session"] as? [String: Any])?["conversationID"] as? String == id.uuidString })
    }
    func testSuccessfulClosedReceiptPersistsAndRelaunchDoesNotResend() async throws {
        let folder = directory(), id = UUID()
        var store: ConversationTurnCapture? = ConversationTurnCapture(enabled: true, directory: folder)
        store!.begin(id: id, startedAt: date, dayKey: day)
        store!.receive(try event("persisted-success", "Saved once, exact words."), sessionID: id)
        store!.finish(id: id, confirmed: true, at: date.addingTimeInterval(5))
        var acknowledged: TurnCheckpoint?
        await store!.sync(owner: "owner", drainClosed: true) { request in
            acknowledged = request; return request.session_payload.revision
        }
        let request = try XCTUnwrap(acknowledged)
        let disk = try diskRecord(folder, id: id)
        XCTAssertEqual(disk["acknowledgedRevision"] as? Int, request.session_payload.revision)
        XCTAssertEqual(Set(try XCTUnwrap(disk["acknowledgedSourceIDs"] as? [String])), ["persisted-success"])
        XCTAssertNil(disk["inFlight"])
        XCTAssertFalse(store!.hasPending)
        store = nil
        let reopened = ConversationTurnCapture(enabled: true, directory: folder)
        XCTAssertNil(reopened.localError); XCTAssertFalse(reopened.hasPending)
        XCTAssertEqual(reopened.pendingSourceEventCount, 0)
        XCTAssertEqual(reopened.snapshots[0], request.session_payload)
        await reopened.sync(owner: "owner", drainClosed: true) { _ in
            XCTFail("A durable closed receipt must not upload again after relaunch"); return -1
        }
        XCTAssertEqual(reopened.rows[0].status, "Synced")
    }
    func testServerAcceptedLostReceiptAndNewerSpeechSurviveTwoRelaunches() async throws {
        let folder = directory(), id = UUID()
        var store: ConversationTurnCapture? = ConversationTurnCapture(enabled: true, directory: folder)
        store!.begin(id: id, startedAt: date, dayKey: day)
        store!.receive(try event("accepted-first", "I tried. "), sessionID: id)
        var server: TurnCheckpoint?, lost: TurnCheckpoint?
        await store!.sync(owner: "owner") { request in
            server = request; lost = request // Synthetic server commits, but the response never reaches this client.
            throw URLError(.networkConnectionLost)
        }
        store!.receive(try event("unsent-final", "I tried.", "user", 200, 300), sessionID: id)
        store!.finish(id: id, confirmed: true, at: date.addingTimeInterval(5))
        XCTAssertEqual(store!.pendingSourceEventCount, 2)
        store = nil
        var reopened: ConversationTurnCapture? = ConversationTurnCapture(enabled: true, directory: folder)
        var requests: [TurnCheckpoint] = []
        await reopened!.sync(owner: "owner", drainClosed: true) { request in
            requests.append(request)
            if request.session_payload.revision == server?.session_payload.revision {
                XCTAssertEqual(request, server, "Lost receipt must replay the exact committed request")
            } else {
                XCTAssertEqual(request.expected_revision, server?.session_payload.revision)
                XCTAssertEqual(reopened!.pendingSourceEventCount, 1, "The replay receipt only retires the first caption")
                server = request
            }
            return request.session_payload.revision
        }
        XCTAssertEqual(requests.count, 2); XCTAssertEqual(requests.first, lost)
        XCTAssertEqual(requests.last?.session_payload.turns.map(\.text).joined(), "I tried. I tried.")
        XCTAssertFalse(reopened!.hasPending); XCTAssertEqual(reopened!.pendingSourceEventCount, 0)
        let disk = try diskRecord(folder, id: id)
        XCTAssertEqual(disk["acknowledgedRevision"] as? Int, server?.session_payload.revision)
        XCTAssertEqual(Set(try XCTUnwrap(disk["acknowledgedSourceIDs"] as? [String])), ["accepted-first", "unsent-final"])
        XCTAssertNil(disk["inFlight"])
        reopened = nil
        let secondLaunch = ConversationTurnCapture(enabled: true, directory: folder)
        XCTAssertFalse(secondLaunch.hasPending)
        XCTAssertEqual(secondLaunch.snapshots.first, server?.session_payload)
        await secondLaunch.sync(owner: "owner", drainClosed: true) { _ in XCTFail("Final acknowledged state must remain acknowledged"); return -1 }
    }
    func testAcknowledgedOpenRelaunchUploadsOnlyNewInterruptionRevisionUsingPersistedReceipt() async throws {
        let folder = directory(), id = UUID()
        var store: ConversationTurnCapture? = ConversationTurnCapture(enabled: true, directory: folder)
        store!.begin(id: id, startedAt: date, dayKey: day)
        store!.receive(try event("open-acked", "Already acknowledged caption."), sessionID: id)
        var first: TurnCheckpoint?
        await store!.sync(owner: "owner") { request in first = request; return request.session_payload.revision }
        XCTAssertFalse(store!.hasPending)
        store = nil
        var reopened: ConversationTurnCapture? = ConversationTurnCapture(enabled: true, directory: folder)
        XCTAssertEqual(reopened!.pendingSourceEventCount, 0, "No caption was made unsent by reopening")
        XCTAssertTrue(reopened!.hasPending, "The newly observed interrupted state needs its own receipt")
        var sent: [TurnCheckpoint] = []
        await reopened!.sync(owner: "owner", drainClosed: true) { request in
            sent.append(request)
            XCTAssertEqual(request.expected_revision, first?.session_payload.revision)
            XCTAssertEqual(request.session_payload.revision, (first?.session_payload.revision ?? 0) + 1)
            XCTAssertEqual(request.session_payload.state, "interrupted")
            XCTAssertNotNil(request.session_payload.recoveryObservedAt)
            XCTAssertEqual(request.session_payload.sourcePieces, first?.session_payload.sourcePieces)
            return request.session_payload.revision
        }
        XCTAssertEqual(sent.count, 1)
        reopened = nil
        let secondLaunch = ConversationTurnCapture(enabled: true, directory: folder)
        XCTAssertFalse(secondLaunch.hasPending)
        await secondLaunch.sync(owner: "owner", drainClosed: true) { _ in XCTFail("Recovery receipt must persist too"); return -1 }
    }
    func testReceiptDiskFailureRetainsFrozenRequestAndRelaunchReplaysSafely() async throws {
        let folder = directory(), id = UUID(), url = folder.appending(path: "outbox.json")
        var failReceiptWrites = false
        var receiptObservations:[Bool]=[]
        var store: ConversationTurnCapture? = ConversationTurnCapture(enabled: true, directory: folder) { data, path in
            if failReceiptWrites { throw CocoaError(.fileWriteOutOfSpace) }
            try data.write(to: path, options: .atomic)
        }
        store!.begin(id: id, startedAt: date, dayKey: day)
        store!.receive(try event("receipt-disk-failure", "Keep exact durable words."), sessionID: id)
        store!.finish(id: id, confirmed: true, at: date.addingTimeInterval(5))
        var committed: TurnCheckpoint?, frozenBytes: Data?
        await store!.sync(owner: "owner", drainClosed: true,receiptObserved:{_,_,saved in receiptObservations.append(saved)}) { request in
            committed = request; frozenBytes = try Data(contentsOf: url)
            failReceiptWrites = true
            return request.session_payload.revision
        }
        XCTAssertEqual(receiptObservations,[false])
        XCTAssertNotNil(store!.localError)
        XCTAssertEqual(store!.rows[0].status, "Not saved · retry")
        XCTAssertEqual(try Data(contentsOf: url), frozenBytes)
        let disk = try diskRecord(folder, id: id)
        XCTAssertEqual(disk["acknowledgedRevision"] as? Int, 0)
        let frozen = try XCTUnwrap(disk["inFlight"] as? [String: Any])
        XCTAssertEqual(try JSONDecoder().decode(TurnCheckpoint.self, from: JSONSerialization.data(withJSONObject: frozen)), committed)
        await store!.sync(owner: "owner") { _ in XCTFail("Do not upload while receipt persistence is failing"); return -1 }
        store = nil
        var reopened: ConversationTurnCapture? = ConversationTurnCapture(enabled: true, directory: folder)
        XCTAssertTrue(reopened!.hasPending)
        var replayCount = 0
        await reopened!.sync(owner: "owner", drainClosed: true,receiptObserved:{_,_,saved in receiptObservations.append(saved)}) { request in
            replayCount += 1; XCTAssertEqual(request, committed)
            return request.session_payload.revision
        }
        XCTAssertEqual(receiptObservations,[false,true])
        XCTAssertEqual(replayCount, 1); XCTAssertFalse(reopened!.hasPending)
        let durable = try diskRecord(folder, id: id)
        XCTAssertEqual(durable["acknowledgedRevision"] as? Int, committed?.session_payload.revision)
        XCTAssertNil(durable["inFlight"])
        reopened = nil
        let secondLaunch = ConversationTurnCapture(enabled: true, directory: folder)
        XCTAssertFalse(secondLaunch.hasPending)
        await secondLaunch.sync(owner: "owner", drainClosed: true) { _ in XCTFail("The retried durable receipt must suppress resend"); return -1 }
    }

}
