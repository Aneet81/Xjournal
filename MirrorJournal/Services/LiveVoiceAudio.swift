import AVFoundation
import Foundation

/// All session and graph mutations, including teardown of a previous Talk, share one
/// serial executor. Never synchronously wait for it from the main actor or an audio tap.
final class VoiceAudioExecutor: @unchecked Sendable {
    static let shared = VoiceAudioExecutor()
    let queue = DispatchQueue(label: "com.aneet.mirrorjournal.audio-hardware", qos: .userInitiated)
    func submit(_ action: @escaping @Sendable () -> Void) { queue.async(execute: action) }
    func after(_ milliseconds: Int, _ action: @escaping @Sendable () -> Void) {
        queue.asyncAfter(deadline: .now() + .milliseconds(milliseconds), execute: action)
    }
}

/// Narrow hardware boundary also permits deterministic tests without opening a microphone.
protocol VoiceAudioHardware: AnyObject {
    var inputFormat: AVAudioFormat { get }
    var routeSignature: String { get }
    var isRunning: Bool { get }
    var isPlaying: Bool { get }
    func rebuild(voiceProcessing: Bool, output: AVAudioFormat) throws
    func installTap(_ format: AVAudioFormat, receive: @escaping @Sendable (AVAudioPCMBuffer) -> Void)
    func removeTap()
    func start() throws
    func schedule(_ buffer: AVAudioPCMBuffer, completion: @escaping @Sendable () -> Void)
    func play()
    func stopPlayer()
    func stopEngine()
    func deactivate()
}

private final class SystemVoiceAudioHardware: VoiceAudioHardware {
    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private var mixer = AVAudioMixerNode()
    var inputFormat: AVAudioFormat { engine.inputNode.outputFormat(forBus: 0) }
    var isRunning: Bool { engine.isRunning }
    var isPlaying: Bool { player.isPlaying }
    var routeSignature: String {
        let session = AVAudioSession.sharedInstance()
        let input = inputFormat
        return ([String(input.sampleRate), String(input.channelCount)] + session.currentRoute.inputs.map { $0.portType.rawValue } + session.currentRoute.outputs.map { $0.portType.rawValue }).joined(separator: ":")
    }
    func rebuild(voiceProcessing: Bool, output: AVAudioFormat) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: voiceProcessing ? .voiceChat : .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
        engine = AVAudioEngine(); player = AVAudioPlayerNode(); mixer = AVAudioMixerNode()
        engine.isAutoShutdownEnabled = false
        if voiceProcessing { try engine.inputNode.setVoiceProcessingEnabled(true) }
        engine.attach(player); engine.attach(mixer)
        mixer.outputVolume = 0
        let input = inputFormat
        guard input.sampleRate > 0, input.channelCount > 0 else { throw VoiceInputError.message("Audio input unavailable.") }
        engine.connect(player, to: engine.mainMixerNode, fromBus: 0, toBus: 0, format: output)
        engine.connect(engine.inputNode, to: mixer, format: input)
        engine.connect(mixer, to: engine.mainMixerNode, fromBus: 0, toBus: 1, format: input)
    }
    func installTap(_ format: AVAudioFormat, receive: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in receive(buffer) }
    }
    func removeTap() { engine.inputNode.removeTap(onBus: 0) }
    func start() throws { engine.prepare(); try engine.start() }
    func schedule(_ buffer: AVAudioPCMBuffer, completion: @escaping @Sendable () -> Void) {
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in completion() }
    }
    func play() { player.play() }
    func stopPlayer() { player.stop() }
    func stopEngine() { engine.stop() }
    func deactivate() { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
}

/// UI-facing methods only enqueue work or read a short-lock snapshot. The lock is
/// never held across AVFoundation, conversion, file writes or main-actor callbacks.
final class LiveVoiceAudio: @unchecked Sendable {
    struct Snapshot {
        var playedFrames: Int64 = 0
        var queuedFrames: Int64 = 0
        var capturedFrames: Int64 = 0
        var lastActivity: TimeInterval = 0
        var running = false
        var pending = false
        var playback: TurnPlayback { .init(playedFrames: playedFrames, queuedFrames: queuedFrames) }
    }
    private let lock = NSLock()
    private var snapshot = Snapshot()
    private var captureEnded = false
    private var stopped = false
    private var started = false
    private var submissions = 0
    private var outputGeneration = UUID()
    private let executor: VoiceAudioExecutor
    private let worker: VoiceAudioWorker
    private let stream: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation

    init(audioURL: URL?, voiceProcessing: Bool = false, diagnosticContext: AppDiagnostics.Context? = nil,
         executor: VoiceAudioExecutor = .shared,
         hardware: @escaping @Sendable () -> any VoiceAudioHardware = { SystemVoiceAudioHardware() },
         observeNotifications: Bool = true,
         onPlaybackChanged: @escaping @MainActor @Sendable (Bool, TurnPlayback) -> Void = { _, _ in },
         onFailure: @escaping @MainActor @Sendable () -> Void = {},
         onRouteGap: @escaping @MainActor @Sendable (TurnPlayback) -> Void = { _ in }) {
        self.executor = executor
        let pipe = AsyncThrowingStream<Data, Error>.makeStream(bufferingPolicy: .bufferingOldest(150))
        stream = pipe.stream; continuation = pipe.continuation
        worker = VoiceAudioWorker(executor: executor, hardware: hardware, audioURL: audioURL,
                                  voiceProcessing: voiceProcessing, diagnosticContext: diagnosticContext,
                                  continuation: pipe.continuation, observeNotifications: observeNotifications,
                                  onPlaybackChanged: onPlaybackChanged, onFailure: onFailure, onRouteGap: onRouteGap)
        worker.owner = self
    }
    private func read<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
    fileprivate var mayCapture: Bool { read { !captureEnded && !stopped } }
    fileprivate var mayPlay: Bool { read { !stopped } }
    fileprivate var currentOutputGeneration: UUID { read { outputGeneration } }
    fileprivate func acceptsOutput(_ generation: UUID) -> Bool { read { !stopped && outputGeneration == generation } }
    fileprivate func publish(_ value: Snapshot) { lock.lock(); snapshot = value; lock.unlock() }
    var playedFrames: Int64 { read { snapshot.playedFrames } }
    var capturedFrames: Int64 { read { snapshot.capturedFrames } }
    var isRunning: Bool { read { snapshot.running } }
    var lastMicrophoneActivity: TimeInterval { read { snapshot.lastActivity } }
    var hasPendingPlayback: Bool { read { snapshot.pending || submissions > 0 } }
    var playbackSnapshot: TurnPlayback { read { snapshot.playback } }
    func startCapture() -> AsyncThrowingStream<Data, Error> {
        let first = read { () -> Bool in
            guard !started else { return false }; started = true; return true
        }
        if first { executor.submit { [self] in worker.start() } }
        return stream
    }
    func play(_ data: Data) throws {
        guard data.count % 2 == 0 else { throw VoiceInputError.message("Voice playback fell behind. Try again.") }
        let generation = read { () -> UUID? in
            guard !stopped, submissions < 250 else { return nil }; submissions += 1; return outputGeneration
        }
        guard let generation else { throw VoiceInputError.message("Voice playback fell behind. Try again.") }
        executor.submit { [self] in
            defer { lock.lock(); submissions -= 1; lock.unlock() }
            do { try worker.play(data, generation: generation) } catch { worker.fail(error) }
        }
    }
    /// Invalidate accepted output immediately; hardware flushing never waits on MainActor.
    /// Capture, the microphone stream and the session remain open.
    func interruptPlayback() {
        let active = read { () -> Bool in
            guard !stopped else { return false }
            outputGeneration = UUID(); return true
        }
        if active { executor.submit { [self] in worker.interruptPlayback() } }
    }
    func stopCapture() {
        lock.lock(); captureEnded = true; lock.unlock()
        executor.submit { [self] in worker.stopCapture() }
    }
    func stop(completion: (@MainActor @Sendable (TurnPlayback) -> Void)? = nil) {
        let first = read { () -> Bool in
            guard !stopped else { return false }; stopped = true; captureEnded = true; return true
        }
        if first || completion != nil {
            executor.submit { [self] in
                let final = worker.stop()
                if let completion { Task { @MainActor in completion(final) } }
            }
        }
    }
    // Same entry points as OS observers, usable with a fake hardware graph.
    func routeChanged() { executor.submit { [self] in worker.routeChanged(reason: 0) } }
    func interruption(began: Bool, shouldResume: Bool = true) {
        executor.submit { [self] in worker.interruption(began: began, shouldResume: shouldResume) }
    }
}

/// Mutable graph policy is confined to VoiceAudioExecutor. Tap callbacks only use
/// the independently locked capture writer and the fast owner cancellation flag.
private final class VoiceAudioWorker: @unchecked Sendable {
    weak var owner: LiveVoiceAudio?
    private let executor: VoiceAudioExecutor
    private let factory: @Sendable () -> any VoiceAudioHardware
    private var hardware: (any VoiceAudioHardware)?
    private let audioURL: URL?
    private let voiceProcessing: Bool
    private let diagnosticContext: AppDiagnostics.Context?
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private let observeNotifications: Bool
    private let onPlaybackChanged: @MainActor @Sendable (Bool, TurnPlayback) -> Void
    private let onFailure: @MainActor @Sendable () -> Void
    private let onRouteGap: @MainActor @Sendable (TurnPlayback) -> Void
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
    private var writer: VoiceAudioCapture?
    private var observers: [NSObjectProtocol] = []
    private var hasTap = false
    private var recovering = false
    private var interrupted = false
    private var recoveryEpoch = UUID()
    private var recoveryPending = false
    private var playbackEpoch = UUID()
    private var warmupEpoch = UUID()
    private var warmupPending = false
    private var activeRoute = ""
    private var waiting: [(data: Data, generation: UUID)] = []
    private var pending = 0
    private var queued: Int64 = 0
    private var played: Int64 = 0
    private var discardedDispatchFrames: Int64 = 0
    private var discardedInterruptionFrames: Int64 = 0
    private var starvationCount = 0
    private var finalPlayback: TurnPlayback?

    init(executor: VoiceAudioExecutor, hardware: @escaping @Sendable () -> any VoiceAudioHardware,
         audioURL: URL?, voiceProcessing: Bool, diagnosticContext: AppDiagnostics.Context?,
         continuation: AsyncThrowingStream<Data, Error>.Continuation, observeNotifications: Bool,
         onPlaybackChanged: @escaping @MainActor @Sendable (Bool, TurnPlayback) -> Void,
         onFailure: @escaping @MainActor @Sendable () -> Void,
         onRouteGap: @escaping @MainActor @Sendable (TurnPlayback) -> Void) {
        self.executor = executor; factory = hardware; self.audioURL = audioURL; self.voiceProcessing = voiceProcessing
        self.diagnosticContext = diagnosticContext; self.continuation = continuation; self.observeNotifications = observeNotifications
        self.onPlaybackChanged = onPlaybackChanged; self.onFailure = onFailure; self.onRouteGap = onRouteGap
    }
    private var mayCapture: Bool { owner?.mayCapture == true }
    private var mayPlay: Bool { owner?.mayPlay == true }
    private func publish() {
        owner?.publish(.init(playedFrames: played, queuedFrames: queued, capturedFrames: writer?.frames ?? 0,
                             lastActivity: writer?.lastActivity ?? 0, running: hardware?.isRunning == true, pending: pending > 0 || !waiting.isEmpty))
    }
    private func playbackChanged(_ speaking: Bool, generation: UUID? = nil) {
        publish()
        let token = generation ?? owner?.currentOutputGeneration
        let value = TurnPlayback(playedFrames: played, queuedFrames: queued)
        Task { @MainActor [weak owner, onPlaybackChanged] in
            guard let token, owner?.acceptsOutput(token) == true else { return }; onPlaybackChanged(speaking, value)
        }
    }
    func fail(_ error: Error) {
        continuation.finish(throwing: error)
        Task { @MainActor [weak owner, onFailure] in
            guard owner?.mayPlay == true else { return }; onFailure()
        }
    }
    func start() {
        guard mayCapture else { continuation.finish(); return }
        do {
            let graph = factory(); hardware = graph
            try graph.rebuild(voiceProcessing: voiceProcessing, output: format)
            guard mayCapture else { graph.stopEngine(); return }
            let file = try audioURL.map { try ProtectedAudioFile.create(at: $0, settings: format.settings) }
            writer = VoiceAudioCapture(file: file, converter: try VoicePCMConverter(format: graph.inputFormat))
            installTap()
            guard mayCapture else { stopCapture(); return }
            try graph.start()
            guard mayCapture else { stopCapture(); graph.stopEngine(); publish(); return }
            activeRoute = graph.routeSignature
            if observeNotifications { observeRoutes() }
            publish()
        } catch { fail(error) }
    }
    private func installTap() {
        guard let hardware, let writer else { return }
        hardware.installTap(hardware.inputFormat) { [weak owner, continuation, weak self] buffer in
            guard owner?.mayCapture == true else { return }
            do {
                let data = try writer.accept(buffer)
                if case .dropped = continuation.yield(data) {
                    continuation.finish(throwing: VoiceInputError.message("Audio upload fell behind."))
                }
                // Do not move buffers between queues; publish counters after conversion.
                if let self { self.executor.submit { [weak self] in self?.publish() } }
            } catch { continuation.finish(throwing: error) }
        }
        hasTap = true
    }
    private func observeRoutes() {
        let center = NotificationCenter.default
        for name in [AVAudioSession.routeChangeNotification, .AVAudioEngineConfigurationChange, AVAudioSession.mediaServicesWereResetNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) ?? 0
                guard let self else { return }
                self.executor.submit { [weak self] in self?.routeChanged(reason: Int(reason)) }
            })
        }
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] note in
            let kind = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) ?? 0
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0
            guard let self else { return }
            self.executor.submit { [weak self] in
                self?.interruption(began: kind == AVAudioSession.InterruptionType.began.rawValue,
                                   shouldResume: AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume))
            }
        })
    }
    func routeChanged(reason: Int) {
        guard mayCapture else { return }
        AppDiagnostics.shared.record(.audioRouteObserved, context: diagnosticContext, count: reason)
        requestRecovery()
    }
    func interruption(began: Bool, shouldResume: Bool) {
        guard mayCapture else { return }
        recoveryEpoch = UUID(); recoveryPending = false
        interrupted = began
        if began {
            suspend()
            let epoch = recoveryEpoch
            executor.after(10_000) { [weak self] in
                guard let self, self.mayCapture, self.interrupted, self.recoveryEpoch == epoch else { return }
                self.fail(VoiceInputError.message("Audio interruption did not resume."))
            }
        } else if shouldResume { requestRecovery() }
        else { fail(VoiceInputError.message("Audio interruption could not resume.")) }
    }
    private func suspend() {
        guard !recovering else { return }
        recovering = true
        var gap = TurnPlayback(playedFrames: played, queuedFrames: queued); gap.interrupted = true
        Task { @MainActor [weak owner, onRouteGap, gap] in
            guard owner?.mayPlay == true else { return }; onRouteGap(gap)
        }
        playbackEpoch = UUID(); warmupEpoch = UUID(); warmupPending = false
        removeTap(); hardware?.stopPlayer(); hardware?.stopEngine()
        pending = 0; queued = 0
        playbackChanged(false)
        AppDiagnostics.shared.record(.audioRouteChanged, context: diagnosticContext)
    }
    private func requestRecovery() {
        guard mayCapture, !interrupted, !recoveryPending, let hardware else { return }
        if hardware.isRunning, !recovering, activeRoute == hardware.routeSignature { return }
        suspend()
        recoveryPending = true; recoveryEpoch = UUID()
        scheduleRecovery(attempt: 0, epoch: recoveryEpoch)
    }
    private func scheduleRecovery(attempt: Int, epoch: UUID) {
        executor.after([100, 200, 400, 800, 1600][attempt]) { [weak self] in self?.recover(attempt: attempt, epoch: epoch) }
    }
    private func recover(attempt: Int, epoch: UUID) {
        guard mayCapture, !interrupted, recoveryEpoch == epoch, let hardware else { return }
        do {
            try hardware.rebuild(voiceProcessing: voiceProcessing, output: format)
            guard mayCapture else { hardware.stopEngine(); return }
            installTap()
            guard mayCapture else { stopCapture(); return }
            try hardware.start()
            guard mayCapture else { stopCapture(); hardware.stopEngine(); publish(); return }
            activeRoute = hardware.routeSignature; recovering = false; recoveryPending = false
            let saved = waiting; waiting = []
            for packet in saved { try play(packet.data, generation: packet.generation) }
            publish()
            AppDiagnostics.shared.record(.audioRouteChannels, context: diagnosticContext, count: Int(hardware.inputFormat.channelCount))
            AppDiagnostics.shared.record(.audioRouteRecovered, context: diagnosticContext, count: Int(hardware.inputFormat.sampleRate))
        } catch {
            recovering = true; removeTap(); hardware.stopEngine(); publish()
            guard mayCapture else { return }
            if attempt < 4 { scheduleRecovery(attempt: attempt + 1, epoch: epoch) }
            else {
                recoveryPending = false
                AppDiagnostics.shared.record(.audioRouteFailed, context: diagnosticContext, failure: .audio)
                fail(error)
            }
        }
    }
    func play(_ data: Data, generation: UUID) throws {
        guard owner?.acceptsOutput(generation) == true else {
            // Accepted mailbox bytes can be cancelled before scheduling. They were
            // received, but must never be reported as heard at confirmed close.
            if mayPlay { discardedInterruptionFrames += Int64(data.count / 2) }
            else { discardedDispatchFrames += Int64(data.count / 2) }
            return
        }
        guard let hardware else { return }
        if interrupted { return }
        if recovering || !hardware.isRunning {
            guard waiting.count < 250 else { throw VoiceInputError.message("Audio route recovery fell behind.") }
            waiting.append((data, generation)); requestRecovery(); publish(); return
        }
        guard pending < 250, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(data.count / 2)),
              let channel = buffer.floatChannelData?[0] else { throw VoiceInputError.message("Voice playback fell behind. Try again.") }
        buffer.frameLength = buffer.frameCapacity
        data.withUnsafeBytes { bytes in
            for index in 0..<Int(buffer.frameLength) {
                let value = UInt16(bytes[index * 2]) | UInt16(bytes[index * 2 + 1]) << 8
                channel[index] = Float(Int16(bitPattern: value)) / 32768
            }
        }
        guard owner?.acceptsOutput(generation) == true else {
            if mayPlay { discardedInterruptionFrames += Int64(buffer.frameLength) }
            else { discardedDispatchFrames += Int64(buffer.frameLength) }
            return
        }
        pending += 1; let frames = Int64(buffer.frameLength); queued += frames
        let epoch = playbackEpoch
        hardware.schedule(buffer) { [weak self] in
            guard let self else { return }
            self.executor.submit { [weak self] in self?.completed(frames: frames, epoch: epoch, generation: generation) }
        }
        publish()
        if hardware.isPlaying, pending == 1 { playbackChanged(true, generation: generation) }
        if !hardware.isPlaying {
            if queued >= 4800 { beginPlayback(generation: generation) }
            else if !warmupPending {
                warmupPending = true; let epoch = UUID(); warmupEpoch = epoch
                executor.after(250) { [weak self] in
                    guard let self, self.warmupEpoch == epoch else { return }; self.beginPlayback(generation: generation)
                }
            }
        }
    }
    private func completed(frames: Int64, epoch: UUID, generation: UUID) {
        guard owner?.acceptsOutput(generation) == true, playbackEpoch == epoch else { return }
        pending -= 1; queued -= frames; played += frames
        if pending == 0 {
            starvationCount += 1
            if starvationCount <= 20 { AppDiagnostics.shared.record(.playbackQueueEmpty, context: diagnosticContext, count: starvationCount) }
            playbackChanged(false)
        } else { publish() }
    }
    private func beginPlayback(generation: UUID) {
        warmupEpoch = UUID(); warmupPending = false
        guard owner?.acceptsOutput(generation) == true, pending > 0, let hardware else { return }
        if !hardware.isPlaying { hardware.play() }
        guard owner?.acceptsOutput(generation) == true else { return }
        AppDiagnostics.shared.record(.playbackStarted, context: diagnosticContext, count: Int(queued))
        playbackChanged(true, generation: generation)
    }
    func interruptPlayback() {
        guard mayPlay else { return }
        let unscheduled = waiting.reduce(Int64(0)) { $0 + Int64($1.data.count / 2) }
        let discarded = queued + unscheduled + discardedInterruptionFrames
        discardedInterruptionFrames = 0
        var gap = TurnPlayback(playedFrames: played, queuedFrames: discarded)
        gap.interrupted = true
        playbackEpoch = UUID(); warmupEpoch = UUID(); warmupPending = false
        waiting = []; pending = 0; queued = 0
        hardware?.stopPlayer()
        playbackChanged(false)
        AppDiagnostics.shared.record(.playbackInterrupted, context: diagnosticContext,
                                     count: Int(min(Int64(Int.max), gap.queuedFrames)))
        Task { @MainActor [weak owner, onRouteGap, gap] in
            guard owner?.mayPlay == true else { return }; onRouteGap(gap)
        }
    }
    private func removeTap() { if hasTap { hardware?.removeTap(); hasTap = false } }
    func stopCapture() {
        recoveryEpoch = UUID(); recoveryPending = false
        observers.forEach { NotificationCenter.default.removeObserver($0) }; observers = []
        removeTap()
        // Wait off-main for an in-flight conversion/write, close the CAF and reject
        // late tap callbacks before the sender drain or recovery can finish.
        writer?.finish()
        publish(); continuation.finish()
    }
    func stop() -> TurnPlayback {
        if let finalPlayback { return finalPlayback }
        let unscheduled = waiting.reduce(Int64(0)) { $0 + Int64($1.data.count / 2) }
        let final = TurnPlayback(playedFrames: played, queuedFrames: queued + discardedDispatchFrames + unscheduled)
        finalPlayback = final
        playbackEpoch = UUID(); warmupEpoch = UUID(); warmupPending = false
        waiting = []; stopCapture()
        hardware?.stopPlayer(); hardware?.stopEngine(); hardware?.deactivate()
        pending = 0; queued = 0; publish()
        return final
    }
}
