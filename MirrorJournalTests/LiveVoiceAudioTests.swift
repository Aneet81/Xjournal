import AVFoundation
import XCTest
import SwiftData
@testable import MirrorJournal

private final class FakeVoiceHardware: VoiceAudioHardware, @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []
    private var running = false
    private var playing = false
    private var route = "speaker"
    private var tap: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private var completions: [@Sendable () -> Void] = []
    var blockPlay: DispatchSemaphore?
    var blockRebuild: DispatchSemaphore?
    var blockDeactivate: DispatchSemaphore?
    var onPlay: (@Sendable () -> Void)?
    var onRebuild: (@Sendable () -> Void)?
    var onDeactivate: (@Sendable () -> Void)?
    let inputFormat = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
    private func access<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
    private func event(_ value: String) { access { events.append(Thread.isMainThread ? "MAIN:" + value : value) } }
    var recorded: [String] { access { events } }
    var routeSignature: String { access { route } }
    var isRunning: Bool { access { running } }
    var isPlaying: Bool { access { playing } }
    func changeRoute() { access { route = "bluetooth"; running = false; playing = false } }
    func rebuild(voiceProcessing: Bool, output: AVAudioFormat) throws {
        event("rebuild"); onRebuild?(); _ = blockRebuild?.wait(timeout: .now() + 5)
        XCTAssertEqual(output.sampleRate, 24000); XCTAssertEqual(output.channelCount, 1)
    }
    func installTap(_ format: AVAudioFormat, receive: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        event("tap"); access { tap = receive }
    }
    func emit() {
        let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: 240)!
        buffer.frameLength = 240
        for i in 0..<240 { buffer.floatChannelData![0][i] = 0.1 }
        let callback = access { tap }; callback?(buffer)
    }
    func retainedTap() -> (@Sendable (AVAudioPCMBuffer) -> Void)? { access { tap } }
    func removeTap() { event("removeTap"); access { tap = nil } }
    func start() throws { event("start"); access { running = true } }
    func schedule(_ buffer: AVAudioPCMBuffer, completion: @escaping @Sendable () -> Void) {
        event("schedule"); access { completions.append(completion) }
    }
    func completion(_ index: Int) -> @Sendable () -> Void { access { completions[index] } }
    func play() { event("play"); onPlay?(); _ = blockPlay?.wait(timeout: .now() + 5); access { playing = true } }
    func stopPlayer() { event("stopPlayer"); access { playing = false } }
    func stopEngine() { event("stopEngine"); access { running = false } }
    func deactivate() { event("deactivate"); onDeactivate?(); _ = blockDeactivate?.wait(timeout: .now() + 5) }
}

final class LiveVoiceAudioTests: XCTestCase {
    private let pcm = Data(repeating: 0, count: 9600)
    private func flush(_ executor: VoiceAudioExecutor) async {
        await withCheckedContinuation { done in executor.submit { done.resume() } }
    }
    private func make(_ graph: FakeVoiceHardware, executor: VoiceAudioExecutor) -> LiveVoiceAudio {
        LiveVoiceAudio(audioURL: nil, executor: executor, hardware: { graph }, observeNotifications: false)
    }
    @MainActor
    func testOfflineEndClosesReadableAudioAndLeavesPendingJob() async throws {
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let graph = FakeVoiceHardware()
        let queue = OfflineRecordingQueue()
        let listening = Task {
            await queue.start(context: db.mainContext, scope: { "device" }, permission: { true }) { url in
                LiveVoiceAudio(audioURL: directory.appending(path: url.lastPathComponent),
                               hardware: { graph }, observeNotifications: false)
            }
        }
        for _ in 0..<200 where !graph.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(graph.isRunning)
        graph.emit()
        await queue.stop()
        await listening.value
        let job = try XCTUnwrap(db.mainContext.fetch(FetchDescriptor<OfflineRecording>()).first)
        let file = try AVAudioFile(forReading: directory.appending(path: job.filename))
        XCTAssertGreaterThan(file.length, 0)
        XCTAssertFalse(job.applied)
    }

    @MainActor
    func testFailedLiveTeardownGatesCoordinatorUntilHardwareStops() async throws {
        let executor = VoiceAudioExecutor(), graph = FakeVoiceHardware()
        let gate = DispatchSemaphore(value: 0), entered = expectation(description: "deactivation blocked")
        graph.blockDeactivate = gate; graph.onDeactivate = { entered.fulfill() }
        let audio = make(graph, executor: executor)
        _ = audio.startCapture(); await flush(executor)
        let folder = FileManager.default.temporaryDirectory.appending(path: "close-gate-" + UUID().uuidString)
        defer { gate.signal(); try? FileManager.default.removeItem(at: folder) }
        let live = LiveVoiceSession(audio: audio)
        let capture = ConversationTurnCapture(enabled: true, directory: folder.appending(path: "capture"))
        let voice = VoiceJournalCoordinator(recoveryDirectory: folder, turnCapture: capture, live: live)
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        voice.configure(context: db.mainContext, persistence: JournalPersistence())
        live.receivedServerClose() // Actual failure -> finish -> hardware-stop callback path; no socket/provider.
        await fulfillment(of: [entered], timeout: 2)
        XCTAssertEqual(live.state, .failed)
        XCTAssertTrue(voice.isFinalizing)
        XCTAssertTrue(voice.isActive)
        guard voice.isActive else { gate.signal(); await flush(executor); return }
        await voice.start() // Must stop at the activity gate, before reading credentials or replacing a Talk.
        XCTAssertNil(voice.error)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceConversation>()), 0)
        gate.signal(); await flush(executor)
        for _ in 0..<100 where voice.isFinalizing { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(voice.isFinalizing)
        XCTAssertFalse(voice.isActive)
    }
    @MainActor
    func testBlockedPlaybackDoesNotBlockMainActorOrEndCapture() async throws {
        let executor = VoiceAudioExecutor(), graph = FakeVoiceHardware()
        let gate = DispatchSemaphore(value: 0), entered = expectation(description: "hardware play waiting")
        graph.blockPlay = gate; graph.onPlay = { entered.fulfill() }
        let audio = make(graph, executor: executor)
        _ = audio.startCapture(); await flush(executor)
        let staleTap = try XCTUnwrap(graph.retainedTap())
        graph.emit(); await flush(executor)
        let captured = audio.capturedFrames
        XCTAssertGreaterThan(captured, 0)
        try audio.play(pcm)
        await fulfillment(of: [entered], timeout: 2)
        // We reached this main-actor continuation while the audio queue is blocked.
        audio.stopCapture()
        let lateBuffer = AVAudioPCMBuffer(pcmFormat: graph.inputFormat, frameCapacity: 240)!
        lateBuffer.frameLength = 240
        staleTap(lateBuffer)
        XCTAssertEqual(audio.capturedFrames, captured)
        gate.signal(); await flush(executor)
        XCTAssertEqual(audio.capturedFrames, captured)
        XCTAssertFalse(graph.recorded.contains { $0.hasPrefix("MAIN:") })
        audio.stop(); await flush(executor)
    }
    @MainActor
    func testBlockedActivationAllowsEndAndDoesNotStartMicrophoneAfterward() async {
        let executor = VoiceAudioExecutor(), graph = FakeVoiceHardware(), gate = DispatchSemaphore(value: 0)
        let entered = expectation(description: "activation waiting")
        graph.blockRebuild = gate; graph.onRebuild = { entered.fulfill() }
        let audio = make(graph, executor: executor)
        let stream = audio.startCapture()
        await fulfillment(of: [entered], timeout: 2)
        audio.stopCapture(); audio.stop()
        gate.signal(); await flush(executor)
        var count = 0
        do { for try await _ in stream { count += 1 } } catch { XCTFail("Unexpected stream failure") }
        XCTAssertEqual(count, 0)
        XCTAssertFalse(graph.recorded.contains("start"))
        XCTAssertFalse(graph.recorded.contains("tap"))
        XCTAssertEqual(graph.recorded.filter { $0 == "deactivate" }.count, 1)
    }
    func testEndDrainsCapturedInputButAllowsFinalAssistantPlayback() async throws {
        let executor = VoiceAudioExecutor(), graph = FakeVoiceHardware(), audio = make(graph, executor: executor)
        let stream = audio.startCapture(); await flush(executor)
        graph.emit(); graph.emit()
        audio.stopCapture(); await flush(executor)
        var received: [Data] = []
        for try await data in stream { received.append(data) }
        XCTAssertEqual(received.count, 2)
        XCTAssertEqual(received.reduce(0) { $0 + $1.count / 2 }, Int(audio.capturedFrames))
        try audio.play(pcm); await flush(executor)
        XCTAssertTrue(graph.recorded.contains("play"))
        graph.completion(0)(); await flush(executor)
        XCTAssertEqual(audio.playedFrames, 4800)
        XCTAssertFalse(audio.hasPendingPlayback)
        audio.stop(); audio.stop(); await flush(executor)
        XCTAssertEqual(graph.recorded.filter { $0 == "deactivate" }.count, 1)
    }
    func testRouteRecoveryIgnoresOldCompletionAndCoalescesNotifications() async throws {
        let executor = VoiceAudioExecutor(), graph = FakeVoiceHardware(), audio = make(graph, executor: executor)
        _ = audio.startCapture(); await flush(executor)
        try audio.play(pcm); await flush(executor)
        let stale = graph.completion(0)
        graph.changeRoute()
        for _ in 0..<10 { audio.routeChanged() }
        try audio.play(pcm)
        try await Task.sleep(for: .milliseconds(180)); await flush(executor)
        XCTAssertEqual(graph.recorded.filter { $0 == "rebuild" }.count, 2)
        stale(); await flush(executor)
        XCTAssertEqual(audio.playedFrames, 0)
        XCTAssertEqual(audio.playbackSnapshot.queuedFrames, 4800)
        graph.completion(1)(); await flush(executor)
        XCTAssertEqual(audio.playedFrames, 4800)
        audio.stop(); await flush(executor)
    }
    func testEndCancelsDelayedRecoveryAndWarmup() async throws {
        let executor = VoiceAudioExecutor(), graph = FakeVoiceHardware(), audio = make(graph, executor: executor)
        _ = audio.startCapture(); await flush(executor)
        try audio.play(Data(repeating: 0, count: 100)); await flush(executor)
        graph.changeRoute(); audio.routeChanged(); await flush(executor)
        audio.stopCapture(); audio.stop()
        try await Task.sleep(for: .milliseconds(350)); await flush(executor)
        XCTAssertEqual(graph.recorded.filter { $0 == "rebuild" }.count, 1)
        XCTAssertFalse(graph.recorded.contains("play"))
    }
    @MainActor
    func testPreviousDeactivationIsSerializedBeforeNextTalkActivation() async {
        let executor = VoiceAudioExecutor(), old = FakeVoiceHardware(), next = FakeVoiceHardware()
        let gate = DispatchSemaphore(value: 0), entered = expectation(description: "old teardown waiting")
        old.blockDeactivate = gate; old.onDeactivate = { entered.fulfill() }
        let first = make(old, executor: executor), second = make(next, executor: executor)
        _ = first.startCapture(); await flush(executor)
        first.stop(); await fulfillment(of: [entered], timeout: 2)
        _ = second.startCapture()
        XCTAssertTrue(next.recorded.isEmpty)
        gate.signal(); await flush(executor)
        XCTAssertTrue(next.isRunning)
        XCTAssertFalse(old.recorded.contains { $0.hasPrefix("MAIN:") })
        second.stop(); await flush(executor)
    }
    func testTrueInterruptionDropsPlaybackUntilResume() async throws {
        let executor = VoiceAudioExecutor(), graph = FakeVoiceHardware(), audio = make(graph, executor: executor)
        _ = audio.startCapture(); await flush(executor)
        audio.interruption(began: true); await flush(executor)
        try audio.play(pcm); await flush(executor)
        XCTAssertFalse(graph.recorded.contains("schedule"))
        audio.interruption(began: false)
        try await Task.sleep(for: .milliseconds(180)); await flush(executor)
        try audio.play(pcm); await flush(executor)
        XCTAssertTrue(graph.recorded.contains("play"))
        audio.stop(); await flush(executor)
    }
    @MainActor
    func testAbruptStopAcknowledgesClosedRecordingOnlyAfterHardwareQuiesces() async throws {
        let executor = VoiceAudioExecutor(), graph = FakeVoiceHardware(), gate = DispatchSemaphore(value: 0)
        let entered = expectation(description: "play blocked"), closed = expectation(description: "safe recovery handoff")
        graph.blockPlay = gate; graph.onPlay = { entered.fulfill() }
        let url = FileManager.default.temporaryDirectory.appending(path: "synthetic-audio-\(UUID()).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let audio = LiveVoiceAudio(audioURL: url, executor: executor, hardware: { graph }, observeNotifications: false)
        _ = audio.startCapture(); await flush(executor)
        graph.emit(); await flush(executor)
        let frames = audio.capturedFrames, oldTap = try XCTUnwrap(graph.retainedTap())
        try audio.play(pcm)
        await fulfillment(of: [entered], timeout: 2)
        var acknowledged = false
        audio.stop { observation in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(observation.queuedFrames, 4800)
            XCTAssertEqual(graph.recorded.last, "deactivate")
            let saved = try? AVAudioFile(forReading: url)
            XCTAssertEqual(saved?.length, frames)
            acknowledged = true; closed.fulfill()
        }
        await Task.yield()
        XCTAssertFalse(acknowledged)
        let late = AVAudioPCMBuffer(pcmFormat: graph.inputFormat, frameCapacity: 240)!
        late.frameLength = 240; oldTap(late)
        gate.signal()
        await fulfillment(of: [closed], timeout: 2)
        XCTAssertEqual(audio.capturedFrames, frames)
        oldTap(late); await flush(executor)
        XCTAssertEqual(audio.capturedFrames, frames)
    }
    func testEndDuringBlockedRecoveryCannotRestartCapture() async throws {
        let executor = VoiceAudioExecutor(), graph = FakeVoiceHardware(), audio = make(graph, executor: executor)
        _ = audio.startCapture(); await flush(executor)
        let entered = expectation(description: "recovery activation blocked"), gate = DispatchSemaphore(value: 0)
        graph.blockRebuild = gate; graph.onRebuild = { entered.fulfill() }
        graph.changeRoute(); audio.routeChanged()
        await fulfillment(of: [entered], timeout: 2)
        audio.stopCapture(); gate.signal(); await flush(executor)
        XCTAssertEqual(graph.recorded.filter { $0 == "start" }.count, 1)
        XCTAssertEqual(graph.recorded.filter { $0 == "tap" }.count, 1)
        audio.stop(); await flush(executor)
    }
    @MainActor
    func testBoundedDispatchBacklogWhileHardwarePlayIsBlocked() async throws {
        let executor = VoiceAudioExecutor(), graph = FakeVoiceHardware(), audio = make(graph, executor: executor)
        let entered = expectation(description: "play blocked"), gate = DispatchSemaphore(value: 0)
        graph.blockPlay = gate; graph.onPlay = { entered.fulfill() }
        _ = audio.startCapture(); await flush(executor)
        try audio.play(pcm); await fulfillment(of: [entered], timeout: 2)
        for _ in 0..<249 { try audio.play(pcm) }
        XCTAssertThrowsError(try audio.play(pcm))
        audio.stop(); gate.signal(); await flush(executor)
        XCTAssertEqual(graph.recorded.filter { $0 == "schedule" }.count, 1)
    }
    @MainActor
    func testCloseCountsAcceptedAudioCancelledBeforeSchedulingAsUnheard() async throws {
        let executor = VoiceAudioExecutor(), graph = FakeVoiceHardware(), audio = make(graph, executor: executor)
        _ = audio.startCapture(); await flush(executor)
        let gate = DispatchSemaphore(value: 0), entered = expectation(description: "worker busy")
        executor.submit { entered.fulfill(); _ = gate.wait(timeout: .now() + 5) }
        await fulfillment(of: [entered], timeout: 2)
        try audio.play(pcm)
        let closed = expectation(description: "closed")
        audio.stop { observation in
            XCTAssertEqual(observation.playedFrames, 0)
            XCTAssertEqual(observation.queuedFrames, 4800)
            XCTAssertFalse(graph.recorded.contains("schedule"))
            closed.fulfill()
        }
        gate.signal(); await fulfillment(of: [closed], timeout: 2)
    }
    func testCaptureWriterCloseRejectsLateCallbacksWithoutChangingSavedAudio() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "synthetic-close-\(UUID()).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1))
        let writer = VoiceAudioCapture(file: try ProtectedAudioFile.create(at: url, settings: format.settings), converter: try VoicePCMConverter(format: format))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 240))
        buffer.frameLength = 240
        XCTAssertEqual(try writer.accept(buffer).count, 480)
        writer.finish(); writer.finish()
        XCTAssertTrue(try writer.accept(buffer).isEmpty)
        XCTAssertEqual(writer.frames, 240)
        XCTAssertEqual(try AVAudioFile(forReading: url).length, 240)
    }
    @MainActor
    func testUserInterruptionFlushesOutputButKeepsCaptureAndLaterReplyWorking() async throws {
        let executor = VoiceAudioExecutor(), graph = FakeVoiceHardware()
        let interrupted = expectation(description: "discarded sound reported at its interruption")
        let audio = LiveVoiceAudio(audioURL: nil, executor: executor, hardware: { graph }, observeNotifications: false,
            onRouteGap: { observation in
                XCTAssertTrue(observation.interrupted)
                XCTAssertEqual(observation.queuedFrames, 4800)
                XCTAssertEqual(observation.playedFrames, 0)
                interrupted.fulfill()
            })
        _ = audio.startCapture(); await flush(executor)
        try audio.play(pcm); await flush(executor)
        let old = graph.completion(0)
        audio.interruptPlayback(); await flush(executor)
        await fulfillment(of: [interrupted], timeout: 2)
        XCTAssertTrue(graph.isRunning)
        XCTAssertFalse(graph.isPlaying)
        XCTAssertFalse(audio.hasPendingPlayback)
        XCTAssertFalse(graph.recorded.contains("removeTap"))
        XCTAssertFalse(graph.recorded.contains("deactivate"))
        graph.emit(); await flush(executor)
        XCTAssertGreaterThan(audio.capturedFrames, 0)
        old(); await flush(executor)
        XCTAssertEqual(audio.playedFrames, 0)
        try audio.play(pcm); await flush(executor)
        graph.completion(1)(); await flush(executor)
        XCTAssertEqual(audio.playedFrames, 4800)
        let closed = expectation(description: "later complete reply is not mislabelled interrupted")
        audio.stop { observation in
            XCTAssertEqual(observation.playedFrames, 4800)
            XCTAssertEqual(observation.queuedFrames, 0)
            closed.fulfill()
        }
        await fulfillment(of: [closed], timeout: 2)
    }
    @MainActor
    func testUserInterruptionInvalidatesAcceptedMailboxBeforeWorkerCanScheduleIt() async throws {
        let executor = VoiceAudioExecutor(), graph = FakeVoiceHardware(), audio = make(graph, executor: executor)
        _ = audio.startCapture(); await flush(executor)
        let gate = DispatchSemaphore(value: 0), entered = expectation(description: "worker held")
        executor.submit { entered.fulfill(); _ = gate.wait(timeout: .now() + 5) }
        await fulfillment(of: [entered], timeout: 2)
        try audio.play(pcm)
        audio.interruptPlayback()
        gate.signal(); await flush(executor)
        XCTAssertFalse(graph.recorded.contains("schedule"))
        XCTAssertTrue(graph.isRunning)
        let closed = expectation(description: "cancelled mailbox accounted")
        audio.stop { observation in
            XCTAssertEqual(observation.queuedFrames, 0)
            XCTAssertEqual(observation.playedFrames, 0)
            closed.fulfill()
        }
        await fulfillment(of: [closed], timeout: 2)
    }
    @MainActor
    func testInterruptionDoesNotWaitForBlockedPlayOrCountItsCompletionAsHeard() async throws {
        let executor = VoiceAudioExecutor(), graph = FakeVoiceHardware(), audio = make(graph, executor: executor)
        let entered = expectation(description: "play waiting"), gate = DispatchSemaphore(value: 0)
        graph.blockPlay = gate; graph.onPlay = { entered.fulfill() }
        _ = audio.startCapture(); await flush(executor)
        try audio.play(pcm); await fulfillment(of: [entered], timeout: 2)
        audio.interruptPlayback()
        graph.completion(0)()
        graph.emit()
        gate.signal(); await flush(executor)
        XCTAssertTrue(graph.isRunning)
        XCTAssertFalse(graph.isPlaying)
        XCTAssertEqual(audio.playedFrames, 0)
        XCTAssertGreaterThan(audio.capturedFrames, 0)
        XCTAssertFalse(graph.recorded.contains { $0.hasPrefix("MAIN:") })
        audio.stop(); await flush(executor)
    }
    func testInterruptionCancelsWarmupAndRouteWaitingOutput() async throws {
        let executor = VoiceAudioExecutor(), graph = FakeVoiceHardware(), audio = make(graph, executor: executor)
        _ = audio.startCapture(); await flush(executor)
        try audio.play(Data(repeating: 0, count: 100)); await flush(executor)
        audio.interruptPlayback(); await flush(executor)
        graph.changeRoute(); audio.routeChanged(); await flush(executor)
        try audio.play(pcm); await flush(executor)
        XCTAssertTrue(audio.hasPendingPlayback)
        audio.interruptPlayback(); await flush(executor)
        XCTAssertFalse(audio.hasPendingPlayback)
        try await Task.sleep(for: .milliseconds(350)); await flush(executor)
        XCTAssertTrue(graph.isRunning)
        XCTAssertFalse(graph.recorded.contains("play"))
        XCTAssertEqual(graph.recorded.filter { $0 == "schedule" }.count, 1)
        let closed = expectation(description: "discarded warmup and route packets accounted")
        audio.stop { observation in
            XCTAssertEqual(observation.queuedFrames, 0)
            closed.fulfill()
        }
        await fulfillment(of: [closed], timeout: 2)
    }
    @MainActor
    func testContinuousDuplexInputAndOutputDoNotRepeatedlyStopThePlayer() async throws {
        let executor = VoiceAudioExecutor(), graph = FakeVoiceHardware(), audio = make(graph, executor: executor)
        let session = LiveVoiceSession()
        _ = audio.startCapture(); await flush(executor)
        try audio.play(pcm); await flush(executor)
        for index in 0..<30 {
            let event = try LiveVoiceEvent(data: JSONSerialization.data(withJSONObject: [
                "type": "session.input_transcript.delta", "event_id": "synthetic-\(index)",
                "delta": "word ", "start_ms": index * 100, "end_ms": index * 100 + 100]))
            session.handleInterruption(event, now: Double(index) * 0.1,
                outputPending: audio.hasPendingPlayback,
                interruptOutput: { audio.interruptPlayback() })
            await flush(executor)
            // Continued provider audio is eligible without waiting for caption
            // silence or an instruction acknowledgment; input stays active too.
            try audio.play(pcm)
            graph.emit(); await flush(executor)
        }
        XCTAssertEqual(graph.recorded.filter { $0 == "stopPlayer" }.count, 1)
        XCTAssertGreaterThan(graph.recorded.filter { $0 == "schedule" }.count, 1)
        XCTAssertTrue(graph.isPlaying)
        XCTAssertTrue(graph.isRunning)
        XCTAssertEqual(audio.capturedFrames, 30 * 240)
        XCTAssertFalse(graph.recorded.contains("removeTap"))
        audio.stop(); await flush(executor)
    }
    func testMalformedPlaybackRejectedAndStoppedAudioCannotQueueMore() async throws {
        let executor = VoiceAudioExecutor(), graph = FakeVoiceHardware(), audio = make(graph, executor: executor)
        _ = audio.startCapture(); await flush(executor)
        XCTAssertThrowsError(try audio.play(Data([0])))
        audio.stop()
        XCTAssertThrowsError(try audio.play(pcm))
        await flush(executor)
        XCTAssertFalse(graph.recorded.contains("schedule"))
    }
}
