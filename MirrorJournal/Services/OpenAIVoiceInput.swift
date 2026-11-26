import AVFoundation
import Observation

/// Dormant legacy voice-input client; reads a development key directly from Keychain.
/// This is not the authenticated customer AI route.
/// Silence does not end a recording. Stop drains queued audio and awaits its final.
@MainActor @Observable
final class OpenAIVoiceInput {
    private(set) var isListening = false
    private(set) var isConnecting = false
    private(set) var isFinishing = false
    private(set) var lastError: String?
    var isBusy: Bool { isListening || isConnecting || isFinishing }
    private let engine = AVAudioEngine()
    private var socket: URLSessionWebSocketTask?
    private var receiver: Task<Void, Never>?
    private var sender: Task<Void, Never>?
    private var finishTask: Task<Void, Never>?
    private var audio: AsyncStream<Data>.Continuation?
    private var onText: ((String) -> Void)?
    private var transcript = RealtimeTranscript()
    private var ready = false
    private var sentBytes = 0
    private var hasTap = false
    private var generation = UUID()
    private var consent: AISharingConsent?
    private var permission: AISharingConsent.Lease?
    private func checkSharing() throws {
        guard let consent, let permission else { throw AISharingConsent.Failure.permission }; try consent.validate(permission)
    }
    private var interruptionObserver: NSObjectProtocol?

    func start(onText: @escaping (String) -> Void) async throws {
        guard !isBusy else { return }
        #if DEBUG
        guard AIRequestGateway.configuredURL?.isEmpty != false else { throw AIRequestGateway.Failure.unavailable }
        let consent = AISharingContext.consent ?? AISharingConsent.shared
        let permission = try consent.requirePermission()
        self.consent = consent; self.permission = permission
        guard let key = try KeychainStore.readAPIKey(), !key.isEmpty else {
            throw VoiceInputError.message("Add my OpenAI key in AI Findings first.")
        }
        isConnecting = true
        lastError = nil
        transcript = RealtimeTranscript()
        ready = false
        sentBytes = 0
        self.onText = onText
        let id = UUID()
        generation = id
        do {
            let microphoneAllowed = await AVAudioApplication.requestRecordPermission()
            guard generation == id else { throw CancellationError() }
            guard microphoneAllowed else { throw VoiceInputError.message("Allow the microphone in iPhone Settings → SELF TALK.") }
            var request = URLRequest(url: RealtimeVoiceProtocol.url)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            try consent.validate(permission)
            let socket = URLSession.shared.webSocketTask(with: request)
            self.socket = socket
            socket.resume()
            receiver = Task { [weak self] in
                do {
                    while !Task.isCancelled {
                        let event = try RealtimeVoiceProtocol.event(await socket.receive())
                        guard let self, self.generation == id else { return }
                        try self.receive(event)
                    }
                } catch {
                    guard let self, self.generation == id, !Task.isCancelled else { return }
                    self.fail(error)
                }
            }
            try self.checkSharing()
            try await socket.send(RealtimeVoiceProtocol.message(RealtimeVoiceProtocol.configuration))
            for _ in 0..<100 {
                if ready || lastError != nil { break }
                try await Task.sleep(for: .milliseconds(100))
                guard generation == id else { throw CancellationError() }
            }
            guard ready else { throw VoiceInputError.message(lastError ?? "OpenAI did not connect. Try again.") }
            let session = AVAudioSession.sharedInstance()
            // duckOthers is unsupported with the record category and can cause
            // OSStatus -50 before microphone capture ever starts.
            try session.setCategory(.record, mode: .measurement, options: [])
            try session.setActive(true)
            let format = engine.inputNode.outputFormat(forBus: 0)
            let converter = try VoicePCMConverter(format: format)
            let (stream, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(256))
            audio = continuation
            sender = Task { [weak self] in
                do {
                    for await bytes in stream {
                        try Task.checkCancellation()
                        guard let self else { return }
                        try self.checkSharing()
                        try await socket.send(RealtimeVoiceProtocol.message([
                            "type": "input_audio_buffer.append", "audio": bytes.base64EncodedString()
                        ]))
                        guard self.generation == id else { return }
                        self.sentBytes += bytes.count
                    }
                } catch {
                    guard let self, self.generation == id, !Task.isCancelled else { return }
                    self.fail(error)
                }
            }
            engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
                do {
                    let bytes = try converter.convert(buffer)
                    if case .dropped = continuation.yield(bytes) {
                        throw VoiceInputError.message("Connection too slow. Words already captured are kept; tap Record to continue.")
                    }
                } catch {
                    Task { @MainActor in
                        guard let self, self.generation == id else { return }
                        self.fail(error)
                    }
                }
            }
            hasTap = true
            engine.prepare()
            try engine.start()
            isListening = true
            isConnecting = false
            interruptionObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard self?.generation == id else { return }
                    self?.stop()
                }
            }
        } catch {
            if generation == id { fail(error) }
            throw error
        }
        #else
        throw AIRequestGateway.Failure.unavailable
        #endif
    }

    func stop() {
        guard isBusy, finishTask == nil else { return }
        if isConnecting { cancel(); return }
        stopMicrophone()
        isListening = false
        isFinishing = true
        audio?.finish()
        finishTask = Task { [weak self] in
            guard let self else { return }
            let id = self.generation
            let deadline = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled, let self, self.generation == id else { return }
                self.fail(VoiceInputError.message("Voice took too long to finish. Captured text is kept; check the last sentence."))
            }
            defer { deadline.cancel() }
            await self.sender?.value
            guard self.generation == id else { return }
            do {
                if self.sentBytes > 0, let socket = self.socket {
                    // Ensure even a very short tap meets the 100 ms commit minimum.
                    if self.sentBytes < 4800 {
                        try self.checkSharing()
                        try await socket.send(RealtimeVoiceProtocol.message([
                            "type": "input_audio_buffer.append",
                            "audio": Data(count: 4800 - self.sentBytes).base64EncodedString()
                        ]))
                    }
                    try self.checkSharing()
                    try await socket.send(RealtimeVoiceProtocol.message(["type": "input_audio_buffer.commit"]))
                    for _ in 0..<150 {
                        if self.transcript.completed || self.lastError != nil { break }
                        try await Task.sleep(for: .milliseconds(100))
                        guard self.generation == id else { return }
                    }
                    if !self.transcript.completed && self.lastError == nil {
                        throw VoiceInputError.message("Final words did not arrive. Captured text is kept; check the last sentence.")
                    }
                }
                if self.generation == id { self.cancel() }
            } catch {
                if self.generation == id { self.fail(error) }
            }
        }
    }

    func finish() async {
        stop()
        await finishTask?.value
    }

    /// Called before manual edits, so no delayed event can overwrite them.
    func cancel() {
        generation = UUID()
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        interruptionObserver = nil
        stopMicrophone()
        audio?.finish()
        audio = nil
        sender?.cancel()
        receiver?.cancel()
        finishTask?.cancel()
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        sender = nil
        receiver = nil
        finishTask = nil
        onText = nil
        isListening = false
        isConnecting = false
        isFinishing = false
    }

    private func receive(_ event: [String: Any]) throws {
        let type = event["type"] as? String
        if type == "session.updated" || type == "transcription_session.updated" { ready = true }
        if type == "error" || type == "conversation.item.input_audio_transcription.failed" {
            // Avoid displaying raw server messages, which may contain request details.
            let code = (event["error"] as? [String: Any])?["code"] as? String ?? ""
            let message: String
            switch code {
            case "invalid_api_key": message = "My OpenAI key needs updating in AI Findings."
            case "insufficient_quota": message = "My OpenAI account needs API credit."
            case "model_not_found": message = "This OpenAI key cannot access the voice model."
            default: message = "OpenAI voice could not continue. Captured text is kept."
            }
            throw VoiceInputError.message(message)
        }
        let old = transcript.text
        transcript.receive(event)
        if old != transcript.text { onText?(transcript.text) }
    }

    private func fail(_ error: Error) {
        lastError = (error as? VoiceInputError)?.localizedDescription
            ?? "Voice connection stopped. Captured text is kept; tap Record to continue."
        cancel()
    }

    private func stopMicrophone() {
        engine.stop()
        if hasTap { engine.inputNode.removeTap(onBus: 0); hasTap = false }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

enum VoiceInputError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { text } else { nil } }
}

/// Used only on the audio tap's serial callback, never on the main actor.
final class VoicePCMConverter: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let output: AVAudioFormat
    init(format: AVAudioFormat) throws {
        guard format.sampleRate > 0, format.channelCount > 0,
              let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: format, to: output) else {
            throw VoiceInputError.message("Microphone unavailable. Try reopening SELF TALK.")
        }
        self.output = output
        self.converter = converter
    }
    func convert(_ input: AVAudioPCMBuffer) throws -> Data {
        let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * 24000 / input.format.sampleRate)) + 32
        guard let buffer = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else {
            throw VoiceInputError.message("Could not read the microphone.")
        }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: buffer, error: &error) { _, state in
            if supplied { state.pointee = .noDataNow; return nil }
            supplied = true
            state.pointee = .haveData
            return input
        }
        if let error { throw error }
        guard status != .error, let bytes = buffer.int16ChannelData?[0] else {
            throw VoiceInputError.message("Could not read the microphone.")
        }
        return Data(bytes: bytes, count: Int(buffer.frameLength) * 2)
    }
}
