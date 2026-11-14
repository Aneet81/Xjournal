import Foundation
import AVFoundation
import SwiftData
import XCTest
@testable import MirrorJournal

@MainActor final class VoiceBehaviorTests: XCTestCase {
    private func caption(_ speaker: String, id: String, start: Double = 0, end: Double = 100,
                         text: String = "synthetic") throws -> LiveVoiceEvent {
        try LiveVoiceEvent(data: JSONSerialization.data(withJSONObject: [
            "type": speaker == "user" ? "session.input_transcript.delta" : "session.output_transcript.delta",
            "event_id": id, "delta": text, "start_ms": start, "end_ms": end]))
    }
    func testFreshInterruptionActionsCoalesceUntilNextCaptionBurst() throws {
        var policy = VoiceInterruptionPolicy()
        _ = policy.receive(try caption("assistant", id: "a"), now: 0, outputPending: true)
        XCTAssertTrue(try policy.receive(caption("user", id: "u", start: 100, end: 200), now: 1, outputPending: true)!.sendInstruction)
        XCTAssertFalse(try policy.receive(caption("user", id: "u2", start: 200, end: 300), now: 1.1, outputPending: true)!.sendInstruction)
        XCTAssertTrue(try policy.receive(caption("user", id: "u3", start: 900, end: 1100), now: 3, outputPending: true)!.sendInstruction)
    }
    func testLateEmptyAndDuplicateCaptionsDoNotStopAnAnswer() throws {
        var policy = VoiceInterruptionPolicy()
        _ = policy.receive(try caption("assistant", id: "a", start: 1000, end: 1200), now: 0, outputPending: true)
        XCTAssertNil(try policy.receive(caption("user", id: "empty", end: 1300, text: "  "), now: 1, outputPending: true))
        let fresh = try caption("user", id: "fresh", start: 1100, end: 1400)
        XCTAssertNotNil(policy.receive(fresh, now: 2, outputPending: true))
        XCTAssertNil(policy.receive(fresh, now: 2.1, outputPending: true))
        XCTAssertNil(try policy.receive(caption("user", id: "reordered", end: 1350), now: 2.2, outputPending: true))
    }
    func testNormalUserSpeechAndAssistantCaptionsDoNotTriggerInterruption() throws {
        var policy = VoiceInterruptionPolicy()
        XCTAssertNil(try policy.receive(caption("user", id: "u", end: 200), now: 0, outputPending: false))
        XCTAssertNil(try policy.receive(caption("assistant", id: "a", start: 200, end: 400), now: 1, outputPending: true))
        XCTAssertNil(try policy.receive(caption("user", id: "late", end: 150), now: 2, outputPending: true))
    }
    func testLaterAssistantFragmentsCannotHideARealOverlappingInterruption() throws {
        var policy = VoiceInterruptionPolicy()
        _ = policy.receive(try caption("assistant", id: "a", start: 0, end: 400), now: 0, outputPending: true)
        _ = policy.receive(try caption("assistant", id: "a2", start: 1000, end: 1400), now: 1, outputPending: true)
        XCTAssertNotNil(try policy.receive(caption("user", id: "overlap", start: 500, end: 900), now: 1.1, outputPending: true))
    }
    func testPlaybackYieldDoesNotCancelRecallWorkOwnedByCoordinator() async throws {
        let delivery = VoiceLookupDelivery(), session = LiveVoiceSession(memoryDelivery: delivery)
        var suspended: CheckedContinuation<VoiceLookupReply, Never>?
        var delivered = false, instructions = 0, flushes = 0
        delivery.begin(scope: { "synthetic-owner" }, isActive: { true }, load: { _ in
            await withCheckedContinuation { suspended = $0 }
        }, send: { _, _ in delivered = true })
        await settle()
        XCTAssertNotNil(suspended)
        try await session.handleInterruption(caption("user", id: "new", text: "wait PRIVATE_USER_MARKER"), now: 1,
            outputPending: false, lookupCommitted: true, interruptOutput: { flushes += 1 }, send: { command in
                XCTAssertEqual(command["type"] as? String, "session.instructions.append")
                XCTAssertTrue(command["delegation_id"] is NSNull)
                XCTAssertFalse((command["content"] as? String ?? "").contains("PRIVATE_USER_MARKER"))
                instructions += 1
            })
        XCTAssertTrue(delivery.isLoading, "The request coordinator, not a playback caption, owns replacement/cancellation")
        XCTAssertEqual(instructions, 1)
        XCTAssertEqual(flushes, 0)
        suspended?.resume(returning: .init(text: "superseded answer")); await settle()
        XCTAssertTrue(delivered)
    }
    func testOriginalQuestionCaptionCollectionDoesNotCancelItsOwnLookup() async throws {
        let delivery = VoiceLookupDelivery(), session = LiveVoiceSession(memoryDelivery: delivery)
        var suspended: CheckedContinuation<VoiceLookupReply, Never>?
        delivery.begin(scope: { "synthetic-owner" }, isActive: { true }, load: { _ in
            await withCheckedContinuation { suspended = $0 }
        }, send: { _, _ in })
        await settle()
        try await session.handleInterruption(caption("user", id: "original"), now: 1,
            outputPending: false, lookupCommitted: false,
            interruptOutput: { XCTFail("No output to interrupt") }, send: { _ in XCTFail("Still collecting the original question") })
        XCTAssertTrue(delivery.isLoading)
        delivery.cancel(); suspended?.resume(returning: .init(text: "unused")); await settle()
    }
    func testProgressSpeechCanYieldWithoutCancellingOriginalCaptionCollection() async throws {
        let delivery = VoiceLookupDelivery(), session = LiveVoiceSession(memoryDelivery: delivery)
        var suspended: CheckedContinuation<VoiceLookupReply, Never>?
        var flushes = 0, instructions = 0
        delivery.begin(scope: { "synthetic-owner" }, isActive: { true }, load: { _ in
            await withCheckedContinuation { suspended = $0 }
        }, send: { _, _ in })
        await settle()
        try await session.handleInterruption(caption("user", id: "question-continues"), now: 1,
            outputPending: true, lookupCommitted: false,
            interruptOutput: { flushes += 1 }, send: { _ in instructions += 1 })
        XCTAssertEqual(flushes, 1)
        XCTAssertEqual(instructions, 1)
        XCTAssertTrue(delivery.isLoading)
        delivery.cancel(); suspended?.resume(returning: .init(text: "unused")); await settle()
    }
    func testContinuousUserCaptionsAndStreamingOutputClearPlaybackOnce() async throws {
        let session = LiveVoiceSession()
        var flushes = 0, instructions = 0
        for index in 0..<68 {
            try await session.handleInterruption(caption("user", id: "fragment-\(index)",
                start: Double(index * 200), end: Double(index * 200 + 100)), now: Double(index) * 0.2,
                outputPending: true, lookupCommitted: true,
                interruptOutput: { flushes += 1 }, send: { _ in instructions += 1 })
        }
        XCTAssertEqual(flushes, 1, "Continuous captions must not create a repeated stop/restart loop")
        XCTAssertEqual(instructions, 1)
        // Incoming output remains independently eligible; no acknowledgment or
        // caption-silence wait gate is added to audio playback by this policy.
        try await session.handleInterruption(caption("user", id: "separate-interruption", start: 16000, end: 16200), now: 16,
            outputPending: true, lookupCommitted: true,
            interruptOutput: { flushes += 1 }, send: { _ in instructions += 1 })
        XCTAssertEqual(flushes, 2)
        XCTAssertEqual(instructions, 2)
    }
    func testSilentLookupPlaybackYieldCoalescesWithoutOrphaningWork() async throws {
        let delivery = VoiceLookupDelivery(), session = LiveVoiceSession(memoryDelivery: delivery)
        var suspended: CheckedContinuation<VoiceLookupReply, Never>?
        var flushes = 0, instructions = 0, lateResult = false
        delivery.begin(scope: { "synthetic-owner" }, isActive: { true }, load: { _ in
            await withCheckedContinuation { suspended = $0 }
        }, send: { _, _ in lateResult = true })
        await settle()
        try await session.handleInterruption(caption("user", id: "silent-lookup", end: 100), now: 0,
            outputPending: false, lookupCommitted: true,
            interruptOutput: { flushes += 1 }, send: { _ in instructions += 1 })
        XCTAssertTrue(delivery.isLoading)
        for index in 1...8 {
            try await session.handleInterruption(caption("user", id: "continued-\(index)",
                start: Double(index * 100), end: Double(index * 100 + 100)), now: Double(index) * 0.1,
                outputPending: true, lookupCommitted: true,
                interruptOutput: { flushes += 1 }, send: { _ in instructions += 1 })
        }
        XCTAssertEqual(flushes, 1)
        XCTAssertEqual(instructions, 1)
        suspended?.resume(returning: .init(text: "superseded")); await settle()
        XCTAssertTrue(lateResult)
    }
    func testCaptureAdaptsToMicrophoneRateAndChannelChangesInOneRecording() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let fixed = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
        let file = try ProtectedAudioFile.create(at: url, settings: fixed.settings)
        let initial = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let capture = VoiceAudioCapture(file: file, converter: try VoicePCMConverter(format: initial))
        var samples = 0
        for (rate, channels) in [(48000.0, 2), (16000.0, 1), (44100.0, 1), (48000.0, 2)] {
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(channels))!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate / 10))!
            buffer.frameLength = buffer.frameCapacity
            for channel in 0..<channels {
                for frame in 0..<Int(buffer.frameLength) { buffer.floatChannelData![channel][frame] = 0.1 }
            }
            let bytes = try capture.accept(buffer)
            XCTAssertFalse(bytes.isEmpty); XCTAssertEqual(bytes.count % 2, 0)
            samples += bytes.count / 2
        }
        XCTAssertEqual(capture.frames, Int64(samples))
        XCTAssertEqual(file.length, Int64(samples))
        XCTAssertEqual(file.processingFormat.sampleRate, 24000)
        XCTAssertEqual(file.processingFormat.channelCount, 1)
        XCTAssertGreaterThan(capture.lastActivity, 0)
    }
    func clock(_ zone:String) -> Calendar { var c=Calendar(identifier:.gregorian); c.timeZone=TimeZone(identifier:zone)!; return c }
    let instant=ISO8601DateFormatter().date(from:"2026-04-12T15:30:00Z")!
    func testLocalClockAndUnknownHistoryDoNotInventFirstUseOrPastFacts() {
        let text=VoiceOpening.prompt(today:"",now:instant,calendar:clock("America/Los_Angeles"))
        XCTAssertTrue(text.contains("2026-04-12 08:30")); XCTAssertTrue(text.contains("(morning)"))
        XCTAssertTrue(text.contains("does not prove first-ever use")); XCTAssertTrue(text.contains("do not say this is their first time"))
        let tokyo=VoiceOpening.prompt(today:"",now:instant,calendar:clock("Asia/Tokyo"))
        XCTAssertTrue(tokyo.contains("2026-04-13 00:30")); XCTAssertTrue(tokyo.contains("(night)"))
    }
    func testReturningTodayAndPriorEvidenceHaveDifferentBoundaries() {
        let today=VoiceOpening.prompt(today:"Private sentence",priorEvidence:true)
        XCTAssertTrue(today.contains("today's local journal day")); XCTAssertFalse(today.contains("Private sentence"))
        XCTAssertTrue(today.contains("do not prove an earlier conversation today"))
        let prior=VoiceOpening.prompt(today:"",priorEvidence:true)
        XCTAssertTrue(prior.contains("Prior local journal or completed-session evidence exists"))
        XCTAssertTrue(prior.contains("assume older facts still apply"))
    }
    func testOpeningVariesWithoutFixedScriptAndLateHistoryCannotRestartIt() {
        let values=(0..<4).map {VoiceOpening.prompt(today:"",now:instant,variation:$0)}
        XCTAssertEqual(Set(values).count,4)
        XCTAssertTrue(values.allSatisfy {$0.contains("Late historical context must not trigger another greeting")})
        XCTAssertFalse(values.contains {$0.contains("like 'Hey")})
    }
    func testCoordinatorUsesCommittedEvidenceWithoutClaimingEmptyStoreIsFirstEverUse() throws {
        let db=try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        let coordinator=VoiceJournalCoordinator(savesTalks:false)
        coordinator.configure(context:db.mainContext,cloud:CloudSyncCoordinator(configuration:{nil}),persistence:JournalPersistence())
        XCTAssertTrue(coordinator.openingPrompt(today:"").contains("No usable prior context"))
        let entry=DailyEntry(date:instant);entry.journal="Historical sentence"
        db.mainContext.insert(entry);try db.mainContext.save()
        let prompt=coordinator.openingPrompt(today:"")
        XCTAssertTrue(prompt.contains("Prior local journal"));XCTAssertFalse(prompt.contains("Historical sentence"))
    }
    func testConfigurationUsesPolicyWithoutChangingVoice() throws {
        let opening=VoiceOpening.prompt(today:"",priorEvidence:true,now:instant)
        let session=try XCTUnwrap(JournalVoicePrompt.configuration(today:"",opening:opening)["session"] as? [String:Any])
        let input=try XCTUnwrap(session["input"] as? [[String:Any]])
        let content=try XCTUnwrap(input[0]["content"] as? [[String:String]])
        XCTAssertEqual(content[0]["text"],opening)
        let audio=try XCTUnwrap(session["audio"] as? [String:Any])
        XCTAssertEqual((audio["output"] as? [String:String])?["voice"],"meridian")
    }
    func settle() async { for _ in 0..<20 { await Task.yield() } }
    func testOutOfOrderAppendAcknowledgmentsKeepTheirOriginatingRequestTrace() async throws {
        let delivery=VoiceLookupDelivery(),live=LiveVoiceSession(memoryDelivery:delivery)
        let log=AppDiagnostics.shared
        log.bindOwner("device")
        let first=try XCTUnwrap(log.context()),second=try XCTUnwrap(log.context())
        var aData="",aFinal="",bData="",bFinal=""
        let a=delivery.requestIdentity
        try await live.sendMemoryContext(requestID:a,type:"session.thinking.append",delegation:nil,content:"synthetic A",trace:first) {aData=$0["event_id"] as? String ?? ""}
        try await live.sendMemoryContext(requestID:a,type:"session.commentary.append",delegation:nil,content:"synthetic final A",trace:first,final:true) {aFinal=$0["event_id"] as? String ?? ""}
        delivery.cancel()
        let b=delivery.requestIdentity
        try await live.sendMemoryContext(requestID:b,type:"session.thinking.append",delegation:nil,content:"synthetic B",trace:second) {bData=$0["event_id"] as? String ?? ""}
        try await live.sendMemoryContext(requestID:b,type:"session.commentary.append",delegation:nil,content:"synthetic final B",trace:second,final:true) {bFinal=$0["event_id"] as? String ?? ""}
        live.acknowledgeContext(aFinal);live.acknowledgeContext(bData)
        let pending=await log.snapshot(owner:"device")
        XCTAssertFalse(pending.records.contains {$0.event == .lookupAppendAccepted && [first.traceID,second.traceID].contains($0.traceID)})
        live.acknowledgeContext(aData);live.acknowledgeContext(bFinal)
        let saved=await log.snapshot(owner:"device")
        let records=saved.records.filter {$0.event == .lookupAppendAccepted && [first.traceID,second.traceID].contains($0.traceID)}
        XCTAssertEqual(records.map(\.traceID),[first.traceID,second.traceID])
    }
    func testRejectedAppendCannotLaterBeReportedAsAccepted() async throws {
        let delivery=VoiceLookupDelivery(),live=LiveVoiceSession(memoryDelivery:delivery)
        let log=AppDiagnostics.shared;log.bindOwner("device")
        let trace=try XCTUnwrap(log.context());var piece="",final=""
        try await live.sendMemoryContext(requestID:delivery.requestIdentity,type:"session.thinking.append",delegation:nil,content:"synthetic",trace:trace) {piece=$0["event_id"] as? String ?? ""}
        try await live.sendMemoryContext(requestID:delivery.requestIdentity,type:"session.commentary.append",delegation:nil,content:"synthetic",trace:trace,final:true) {final=$0["event_id"] as? String ?? ""}
        live.handleVoiceError(["code":"invalid_value","client_event_id":piece])
        live.acknowledgeContext(final)
        let saved=await log.snapshot(owner:"device")
        XCTAssertFalse(saved.records.contains {$0.traceID == trace.traceID && $0.event == .lookupAppendAccepted})
    }
    func testLookupTimeoutReleasesSteeringAndRejectsNoncooperativeLateSuccess() async throws {
        let delivery=VoiceLookupDelivery();var continuation:CheckedContinuation<VoiceLookupReply,Never>?
        var results:[String]=[]
        delivery.begin(timeout:.milliseconds(20),scope:{"owner"},isActive:{true},load:{ _ in await withCheckedContinuation {continuation=$0}},send:{reply,current in if current(){results.append(reply.text)}})
        await settle();try await Task.sleep(for:.milliseconds(70))
        XCTAssertFalse(delivery.isLoading);XCTAssertEqual(delivery.outcome,"timedOut")
        XCTAssertEqual(results,[VoiceLookupDelivery.timeoutMessage])
        continuation?.resume(returning:.init(text:"late private result"));await settle()
        XCTAssertEqual(results,[VoiceLookupDelivery.timeoutMessage])
    }
    func testInterruptionOrEndCancelsLookupWithoutAnyLateReply() async {
        let delivery=VoiceLookupDelivery();var continuation:CheckedContinuation<VoiceLookupReply,Never>?
        var replies=0
        delivery.begin(scope:{"owner"},isActive:{true},load:{ _ in await withCheckedContinuation {continuation=$0}},send:{_,_ in replies += 1})
        await settle();delivery.cancel();continuation?.resume(returning:.init(text:"late"));await settle()
        XCTAssertFalse(delivery.isLoading);XCTAssertEqual(replies,0)
    }
    func testSupersedingLookupAndAccountChangeRejectOldResults() async {
        let delivery=VoiceLookupDelivery();var continuation:CheckedContinuation<VoiceLookupReply,Never>?
        var results:[String]=[],owner="a"
        delivery.begin(scope:{owner},isActive:{true},load:{ _ in await withCheckedContinuation {continuation=$0}},send:{r,current in if current(){results.append(r.text)}})
        await settle()
        delivery.begin(scope:{owner},isActive:{true},load:{ _ in .init(text:"new")},send:{r,current in if current(){results.append(r.text)}})
        await settle();continuation?.resume(returning:.init(text:"old"));await settle()
        XCTAssertEqual(results,["new"])
        delivery.begin(scope:{owner},isActive:{true},load:{ _ in await withCheckedContinuation {continuation=$0}},send:{r,current in if current(){results.append(r.text)}})
        await settle();owner="b";continuation?.resume(returning:.init(text:"wrong owner"));await settle()
        XCTAssertEqual(results,["new"]);delivery.cancel()
    }
    func testLookupFailureAndTransportFailureDoNotLeaveLoading() async {
        let delivery=VoiceLookupDelivery();var result=""
        delivery.begin(scope:{"a"},isActive:{true},load:{ _ in throw URLError(.notConnectedToInternet)},send:{r,_ in result=r.text})
        await settle();XCTAssertFalse(delivery.isLoading);XCTAssertTrue(result.contains("failure does not mean no records"))
        delivery.begin(scope:{"a"},isActive:{true},load:{ _ in .init(text:"result")},send:{_,_ in throw URLError(.networkConnectionLost)})
        await settle();XCTAssertFalse(delivery.isLoading);XCTAssertEqual(delivery.outcome,"unavailable")
    }
    func testLiveMemorySendFailureAndRejectionNeverGateGuideOrStopTalk() async throws {
        let memory=VoiceLookupDelivery();let live=LiveVoiceSession(memoryDelivery:memory)
        do {try await live.sendMemoryContext(requestID: memory.requestIdentity, type:"session.thinking.append",delegation:"fixture",content:"") {_ in throw URLError(.networkConnectionLost)}} catch {}
        XCTAssertTrue(live.pendingMemoryContext.isEmpty);XCTAssertFalse(live.isGuideWaitingForContext)
        var id=""
        try await live.sendMemoryContext(requestID: memory.requestIdentity, type:"session.thinking.append",delegation:"fixture",content:"result") {id=$0["event_id"] as? String ?? ""}
        XCTAssertEqual(live.pendingMemoryContext,[id]);XCTAssertFalse(live.isGuideWaitingForContext)
        live.handleVoiceError(["code":"invalid_value","client_event_id":id])
        XCTAssertTrue(live.pendingMemoryContext.isEmpty);XCTAssertEqual(live.state,.idle)
    }
    func testLateOldCompletionCannotClearReplacementLoadingState() async {
        let delivery=VoiceLookupDelivery()
        var a:CheckedContinuation<VoiceLookupReply,Never>?,b:CheckedContinuation<VoiceLookupReply,Never>?
        var results:[String]=[]
        delivery.begin(scope:{"a"},isActive:{true},load:{ _ in await withCheckedContinuation {a=$0}},send:{r,current in if current(){results.append(r.text)}})
        await settle()
        delivery.begin(scope:{"a"},isActive:{true},load:{ _ in await withCheckedContinuation {b=$0}},send:{r,current in if current(){results.append(r.text)}})
        await settle();a?.resume(returning:.init(text:"old"));await settle()
        XCTAssertTrue(delivery.isLoading);XCTAssertTrue(results.isEmpty)
        b?.resume(returning:.init(text:"new"));await settle()
        XCTAssertFalse(delivery.isLoading);XCTAssertEqual(results,["new"])
    }
    func testInactiveSessionAndChangedOwnerReleaseLoadingWithoutReply() async {
        for changeOwner in [false,true] {
            let delivery=VoiceLookupDelivery();var owner="a",active=true,replies=0
            var continuation:CheckedContinuation<VoiceLookupReply,Never>?
            delivery.begin(scope:{owner},isActive:{active},load:{ _ in await withCheckedContinuation {continuation=$0}},send:{_,_ in replies += 1})
            await settle();if changeOwner {owner="b"} else {active=false}
            continuation?.resume(returning:.init(text:"old"));await settle()
            XCTAssertFalse(delivery.isLoading);XCTAssertEqual(replies,0)
        }
    }
    func testMemoryRequestDoesNotHideFatalProviderErrors() async throws {
        let memory=VoiceLookupDelivery();let live=LiveVoiceSession(memoryDelivery:memory);var id=""
        try await live.sendMemoryContext(requestID: memory.requestIdentity, type:"session.thinking.append",delegation:"fixture",content:"") {id=$0["event_id"] as? String ?? ""}
        live.handleVoiceError(["code":"invalid_api_key","client_event_id":id])
        XCTAssertEqual(live.state,.failed)
    }

    func testActiveMemoryRejectionCancelsSuspendedLoaderWithoutCancellingRecentContext() async throws {
        let memory=VoiceLookupDelivery(), recent=RecentJournalContextDelivery()
        let live=LiveVoiceSession(memoryDelivery:memory,recentDelivery:recent)
        var memoryContinuation:CheckedContinuation<VoiceLookupReply,Never>?
        var recentContinuation:CheckedContinuation<String,Never>?
        var id="",appended:[String]=[],recentSent=false
        recent.begin(scope:{"owner"},isActive:{true},load:{await withCheckedContinuation {recentContinuation=$0}},send:{_ in recentSent=true})
        memory.begin(scope:{"owner"},isActive:{true},load:{ request in
            try await live.sendMemoryContext(requestID: memory.requestIdentity, type:"session.thinking.append",delegation:"fixture",content:"") {id=$0["event_id"] as? String ?? ""}
            return await withCheckedContinuation {memoryContinuation=$0}
        },send:{reply,current in
            guard current() else {return}
            try await live.sendMemoryContext(requestID: memory.requestIdentity, type:"session.thinking.append",delegation:"fixture",content:reply.text) {appended.append($0["content"] as? String ?? "")}
        })
        await settle();XCTAssertTrue(memory.isLoading);XCTAssertEqual(recent.outcome,"loading")
        live.handleVoiceError(["code":"invalid_value","client_event_id":id])
        XCTAssertFalse(memory.isLoading);XCTAssertEqual(recent.outcome,"loading")
        XCTAssertFalse(live.isGuideWaitingForContext);XCTAssertEqual(live.state,.idle)
        memoryContinuation?.resume(returning:.init(text:"rejected late private result"))
        recentContinuation?.resume(returning:"unrelated recent context");await settle()
        XCTAssertTrue(appended.isEmpty);XCTAssertTrue(recentSent)
        memory.cancel();recent.cancel()
    }

    func testRecentRejectionDoesNotCancelActiveMemoryLookup() async throws {
        let memory=VoiceLookupDelivery(),recent=RecentJournalContextDelivery()
        let live=LiveVoiceSession(memoryDelivery:memory,recentDelivery:recent)
        var continuation:CheckedContinuation<VoiceLookupReply,Never>?,id="",results:[String]=[]
        memory.begin(scope:{"owner"},isActive:{true},load:{ _ in await withCheckedContinuation {continuation=$0}},send:{r,current in if current(){results.append(r.text)}})
        await settle()
        try await live.sendRecentContext("optional recent") {id=$0["event_id"] as? String ?? ""}
        live.handleVoiceError(["code":"invalid_value","client_event_id":id])
        XCTAssertTrue(memory.isLoading);XCTAssertEqual(recent.outcome,"cancelled")
        continuation?.resume(returning:.init(text:"valid memory"));await settle()
        XCTAssertEqual(results,["valid memory"]);XCTAssertEqual(live.state,.idle)
    }
    func testOldMemoryRejectionCannotCancelReplacementButCurrentRejectionDoes() async {
        let memory=VoiceLookupDelivery();let live=LiveVoiceSession(memoryDelivery:memory)
        var a:CheckedContinuation<VoiceLookupReply,Never>?,b:CheckedContinuation<VoiceLookupReply,Never>?
        var oldID="",newID="",results:[String]=[]
        memory.begin(scope:{"owner"},isActive:{true},load:{ request in
            try await live.sendMemoryContext(requestID: request.id, type:"session.thinking.append",delegation:"a",content:"") {oldID=$0["event_id"] as? String ?? ""}
            return await withCheckedContinuation {a=$0}
        },send:{r,current in if current(){results.append(r.text)}})
        await settle()
        memory.begin(scope:{"owner"},isActive:{true},load:{ request in
            try await live.sendMemoryContext(requestID: request.id, type:"session.thinking.append",delegation:"b",content:"") {newID=$0["event_id"] as? String ?? ""}
            return await withCheckedContinuation {b=$0}
        },send:{r,current in if current(){results.append(r.text)}})
        await settle();live.handleVoiceError(["code":"invalid_value","client_event_id":oldID])
        XCTAssertTrue(memory.isLoading)
        live.handleVoiceError(["code":"invalid_value","client_event_id":newID]);XCTAssertFalse(memory.isLoading)
        a?.resume(returning:.init(text:"old"));b?.resume(returning:.init(text:"new rejected"));await settle()
        XCTAssertTrue(results.isEmpty);XCTAssertEqual(live.state,.idle)
    }

    func testImmediateReplacementNeverStartsCancelledLoaderOrMisattributesProgress() async {
        let memory=VoiceLookupDelivery();let live=LiveVoiceSession(memoryDelivery:memory)
        var oldStarted=false,oldID="",delegations:[String]=[],results:[String]=[]
        var b:CheckedContinuation<VoiceLookupReply,Never>?
        memory.begin(scope:{"owner"},isActive:{true},load:{ request in
            oldStarted=true
            try await live.sendMemoryContext(requestID: request.id, type:"session.thinking.append",delegation:"a",content:"") {
                oldID=$0["event_id"] as? String ?? "";delegations.append("a")
            }
            return .init(text:"old")
        },send:{r,current in if current(){results.append(r.text)}})
        // Deliberately no yield: A's cancelled task has not started yet.
        memory.begin(scope:{"owner"},isActive:{true},load:{ request in
            try await live.sendMemoryContext(requestID: request.id, type:"session.thinking.append",delegation:"b",content:"") {_ in delegations.append("b")}
            return await withCheckedContinuation {b=$0}
        },send:{r,current in if current(){results.append(r.text)}})
        await settle()
        XCTAssertFalse(oldStarted);XCTAssertEqual(delegations,["b"])
        if !oldID.isEmpty {live.handleVoiceError(["code":"invalid_value","client_event_id":oldID])}
        XCTAssertTrue(memory.isLoading)
        b?.resume(returning:.init(text:"replacement"));await settle()
        XCTAssertEqual(results,["replacement"])
    }

    func testCancelledLoaderCannotEmitFromUncancelledChildUnderReplacementIdentity() async {
        let memory=VoiceLookupDelivery();let live=LiveVoiceSession(memoryDelivery:memory)
        var a:CheckedContinuation<Void,Never>?,b:CheckedContinuation<VoiceLookupReply,Never>?
        var emitted=false,rejected=false,results:[String]=[]
        memory.begin(scope:{"owner"},isActive:{true},load:{ request in
            await withCheckedContinuation {a=$0}
            // Unstructured work need not inherit cancellation; the originating ID still must match.
            let child=Task { @MainActor in
                do {try await live.sendMemoryContext(requestID:request.id,type:"session.thinking.append",delegation:"a",content:"stale progress") {_ in emitted=true}}
                catch is CancellationError {rejected=true}
                catch {XCTFail("Unexpected error: \(error)")}
            }
            await child.value
            return .init(text:"stale result")
        },send:{r,current in if current(){results.append(r.text)}})
        await settle()
        memory.begin(scope:{"owner"},isActive:{true},load:{ _ in await withCheckedContinuation {b=$0}},send:{r,current in if current(){results.append(r.text)}})
        await settle();a?.resume();await settle()
        XCTAssertTrue(rejected);XCTAssertFalse(emitted);XCTAssertTrue(memory.isLoading)
        b?.resume(returning:.init(text:"replacement"));await settle()
        XCTAssertEqual(results,["replacement"])
    }

}
