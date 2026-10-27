import AVFoundation
import Foundation
import Observation

enum JournalVoicePrompt {
    static let greeting = "Greet me now in English and ask how my day has been. Keep it to one short question, then pause and listen."
    static let instructions = """
        You are my personal voice journal companion. Help me describe my actual day.
        Start with one simple question about my day. Listen and ask one short, relevant follow-up at a time.
        Keep your replies brief; let me do most of the talking. Explore what happened, where time went,
        energy and mood, people or circumstances that affected decisions, what triggered distractions,
        what helped me start, and what I want tomorrow. Follow the topic rather than interviewing by checklist.
        Internally keep these optional journal sections in mind: wake-up time, study hours, work hours,
        things I did well, things learned, tomorrow's plans, journal, things I did poorly, bedtime,
        and my own 1–5 day rating. Ask for numbers or times when unclear; never invent them or assign my rating.
        Do not repeat questions I already answered today or pressure me to fill every section. Respect skips.
        Do not lecture, moralize, diagnose, or turn guesses into causes. Suggestions are not facts about my day.
        Earlier entries are style/context only. Today's saved notes are context, not new statements to record again.
        I may repeat myself; allow that. Only my statements will be used as journal evidence.
        The application saves the transcript and organizes it after I press End. Do not claim a save succeeded.
        No backend tools are available or needed during our conversation. Handle the conversation directly.
        """

    static func configuration(today: String) -> [String: Any] {
        [
            "type": "session.start", "event_id": UUID().uuidString,
            "session": [
                "model": "gpt-live-1", "store": false,
                "input": [["role": "developer", "content": [["type": "input_text", "text": greeting]]]],
                "instructions": instructions + "\nExisting notes for today (context only):\n"
                    + String(today.suffix(12000)),
                "audio": ["format": ["type": "audio/pcm", "rate": 24000], "output": ["voice": "marin"]],
                "delegation": ["type": "client"],
            ],
        ]
    }
}

struct LiveVoiceEvent {
    let type: String
    let id: String
    let text: String?
    let startMS: Double?
    let endMS: Double?
    let object: [String: Any]

    init(data: Data) throws {
        let value = try JSONSerialization.jsonObject(with: data)
        guard let object = value as? [String: Any], let type = object["type"] as? String else {
            throw VoiceInputError.message("An unreadable voice event was received. Your captured conversation is kept.")
        }
        self.object = object
        self.type = type
        id = object["event_id"] as? String ?? UUID().uuidString
        text = object["delta"] as? String
        startMS = (object["start_ms"] as? NSNumber)?.doubleValue
        endMS = (object["end_ms"] as? NSNumber)?.doubleValue
    }

    var speaker: String? {
        switch type {
        case "session.input_transcript.delta": "user"
        case "session.output_transcript.delta": "assistant"
        default: nil
        }
    }
}

@MainActor @Observable
final class LiveVoiceSession {
    enum State { case idle, connecting, listening, closing, ended, failed }
    private(set) var state: State = .idle
    private(set) var message = ""
    private(set) var seconds: Double = 0
    var onEvent: ((LiveVoiceEvent) throws -> Void)?
    var onClosed: ((Bool) -> Void)?
    private var socket: URLSessionWebSocketTask?
    private var receiver: Task<Void, Never>?
    private var sender: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var audio: LiveVoiceAudio?
    private var didClose = false
    private var generation = UUID()

    func start(key: String, today: String, audioURL: URL) async {
        guard state == .idle || state == .ended || state == .failed else { return }
        state = .connecting
        message = "Connecting…"
        seconds = 0
        didClose = false
        let token = UUID()
        generation = token
        do {
            guard await AVAudioApplication.requestRecordPermission() else {
                throw VoiceInputError.message("Allow microphone access in iPhone Settings.")
            }
            guard state == .connecting, !didClose, generation == token else { return }
            let audio = try LiveVoiceAudio(audioURL: audioURL)
            self.audio = audio
            var request = URLRequest(url: URL(string: "wss://api.openai.com/v1/live/sessions")!)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.timeoutInterval = 25
            let socket = URLSession.shared.webSocketTask(with: request)
            self.socket = socket
            socket.resume()
            receiver = Task { [weak self] in await self?.receive(generation: token) }
            try await send(JournalVoicePrompt.configuration(today: today))
            deadline = Task { [weak self] in
                try? await Task.sleep(for: .seconds(25))
                guard !Task.isCancelled, self?.state == .connecting, self?.generation == token else { return }
                self?.fail("Voice couldn't connect. Check your key, credit, and connection.")
            }
        } catch { fail(error.localizedDescription) }
    }

    func end() async {
        guard state == .listening else { return }
        state = .closing
        message = "Saving conversation…"
        audio?.stopCapture()
        // Drain already captured chunks before closing the server session.
        await sender?.value
        do { try await send(["type": "session.close"]) } catch {
            fail("Connection ended before final words were confirmed. Your captured words and audio are kept.")
            return
        }
        let token = generation
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, self?.state == .closing, self?.generation == token else { return }
            self?.fail(
                "Final words weren't confirmed. Your captured words and audio are kept; retry the saved conversation.")
        }
    }

    func cancelConnecting() {
        guard state == .connecting else { return }
        fail("Connection cancelled. Any captured conversation is kept.")
    }

    private func send(_ event: [String: Any]) async throws {
        guard let socket else { throw URLError(.notConnectedToInternet) }
        let data = try JSONSerialization.data(withJSONObject: event)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }

    private func receive(generation token: UUID) async {
        do {
            while let socket, !Task.isCancelled, generation == token {
                let incoming = try await socket.receive()
                let data: Data
                switch incoming {
                case .string(let text): data = Data(text.utf8)
                case .data(let bytes): data = bytes
                @unknown default: continue
                }
                let event = try LiveVoiceEvent(data: data)
                guard generation == token else { return }
                do { try onEvent?(event) } catch {
                    fail("The latest words couldn't be saved. Keep the app open and retry saving; your audio is kept.")
                    return
                }
                switch event.type {
                case "session.started":
                    deadline?.cancel()
                    guard let audio, state == .connecting else { continue }
                    let stream = try audio.startCapture()
                    state = .listening
                    message = "Listening"
                    sender = Task { [weak self] in
                        do {
                            for try await data in stream {
                                try await self?.send([
                                    "type": "session.input_audio.append", "audio": data.base64EncodedString(),
                                ])
                            }
                        } catch {
                            if self?.generation == token {
                                self?.fail("Audio couldn't be sent. Your local recording and captured words are kept.")
                            }
                        }
                    }
                    try await send(["type": "session.commentary.append", "event_id": UUID().uuidString,
                                    "delegation_id": NSNull(), "content": JournalVoicePrompt.greeting])
                case "session.output_audio.delta":
                    if let delta = event.text, let data = Data(base64Encoded: delta) { try audio?.play(data) }
                case "session.usage.updated":
                    seconds = (event.object["usage"] as? [String: Any])?["seconds"] as? Double ?? seconds
                case "session.closed":
                    seconds = (event.object["usage"] as? [String: Any])?["seconds"] as? Double ?? seconds
                    finish(confirmed: true)
                case "session.delegation.created":
                    // Conversation-only session: explicitly return control without any tool or paid backend call.
                    let id = (event.object["delegation"] as? [String: Any])?["id"] as? String
                    try await send([
                        "type": "session.commentary.append", "delegation_id": id.map { $0 as Any } ?? NSNull(),
                        "content":
                            "No tools are available. Continue the journal conversation naturally; the app will save it after End.",
                    ])
                case "error":
                    let code = (event.object["error"] as? [String: Any])?["code"] as? String ?? "voice_error"
                    fail("Voice error (\(code)). Your captured conversation is kept.")
                default: break
                }
                if didClose { return }
            }
        } catch {
            if !didClose, generation == token {
                fail("Voice disconnected. Your captured conversation is kept. Check the key, credit, and connection.")
            }
        }
    }

    private func fail(_ message: String) {
        guard !didClose else { return }
        self.message = message
        state = .failed
        finish(confirmed: false)
    }

    private func finish(confirmed: Bool) {
        guard !didClose else { return }
        didClose = true
        deadline?.cancel()
        audio?.stop()
        audio = nil
        sender?.cancel()
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        if confirmed {
            state = .ended
            message = "Conversation saved"
        }
        onClosed?(confirmed)
    }
}

/// Owns echo-cancelled input and ordered speaker playback; no third-party audio library.
@MainActor
private final class LiveVoiceAudio {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
    private let audioURL: URL
    private var continuation: AsyncThrowingStream<Data, Error>.Continuation?
    private var hasTap = false
    private var pendingBuffers = 0

    init(audioURL: URL) throws {
        self.audioURL = audioURL
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
        try engine.inputNode.setVoiceProcessingEnabled(true)
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    func startCapture() throws -> AsyncThrowingStream<Data, Error> {
        let pipe = AsyncThrowingStream<Data, Error>.makeStream(bufferingPolicy: .bufferingOldest(150))
        continuation = pipe.continuation
        let hardware = engine.inputNode.outputFormat(forBus: 0)
        let converter = try VoicePCMConverter(format: hardware)
        try FileManager.default.createDirectory(
            at: audioURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let writer = try VoiceAudioCapture(
            file: AVAudioFile(forWriting: audioURL, settings: hardware.settings), converter: converter)
        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: hardware) { buffer, _ in
            do {
                let data = try writer.accept(buffer)
                if case .dropped = pipe.continuation.yield(data) {
                    pipe.continuation.finish(throwing: VoiceInputError.message("Audio upload fell behind."))
                }
            } catch { pipe.continuation.finish(throwing: error) }
        }
        hasTap = true
        engine.prepare()
        try engine.start()
        player.play()
        return pipe.stream
    }

    func play(_ data: Data) throws {
        guard data.count % 2 == 0, pendingBuffers < 250,
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(data.count / 2)),
            let channel = buffer.floatChannelData?[0]
        else {
            throw VoiceInputError.message("Voice playback fell behind. Your conversation is kept.")
        }
        buffer.frameLength = buffer.frameCapacity
        data.withUnsafeBytes { bytes in
            for index in 0..<Int(buffer.frameLength) {
                let low = UInt16(bytes[index * 2])
                let high = UInt16(bytes[index * 2 + 1]) << 8
                channel[index] = Float(Int16(bitPattern: low | high)) / 32768
            }
        }
        pendingBuffers += 1
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in self?.pendingBuffers -= 1 }
        }
    }

    func stopCapture() {
        if hasTap {
            engine.inputNode.removeTap(onBus: 0)
            hasTap = false
        }
        continuation?.finish()
        continuation = nil
    }

    func stop() {
        stopCapture()
        player.stop()
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

private final class VoiceAudioCapture: @unchecked Sendable {
    let file: AVAudioFile
    let converter: VoicePCMConverter
    init(file: AVAudioFile, converter: VoicePCMConverter) {
        self.file = file
        self.converter = converter
    }
    func accept(_ buffer: AVAudioPCMBuffer) throws -> Data {
        try file.write(from: buffer)
        return try converter.convert(buffer)
    }
}
