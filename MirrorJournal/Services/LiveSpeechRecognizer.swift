import AVFoundation
import Observation
import Speech

@MainActor
@Observable
final class LiveSpeechRecognizer {
    private let audioEngine = AVAudioEngine()
    private let audioRelay = SpeechAudioRelay()
    private let speechRecognizer = SFSpeechRecognizer(locale: .current)
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var restartTask: Task<Void, Never>?
    private var activeGeneration = UUID()
    private var sessionTranscript = SpeechSessionTranscript()
    private var shouldKeepListening = false
    private var consecutiveRestartFailures = 0

    private(set) var isListening = false
    private(set) var transcript = ""
    private(set) var lastError: String?

    func start() async throws {
        guard !isListening else { return }
        guard await speechAuthorization() == .authorized else {
            throw LiveSpeechError.speechPermissionDenied
        }
        guard await microphonePermission() else {
            throw LiveSpeechError.microphonePermissionDenied
        }
        guard let speechRecognizer, speechRecognizer.isAvailable, speechRecognizer.supportsOnDeviceRecognition else {
            throw LiveSpeechError.recognizerUnavailable
        }

        stopRecognitionSegment()
        sessionTranscript = SpeechSessionTranscript()
        consecutiveRestartFailures = 0
        transcript = ""
        lastError = nil

        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.record, mode: .measurement, options: [])
        try audioSession.setActive(true, options: .notifyOthersOnDeactivation)

        shouldKeepListening = true
        isListening = true
        do {
            try startRecognitionSegment(using: speechRecognizer)
            let inputNode = audioEngine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw LiveSpeechError.invalidAudioFormat
            }
            let relay = audioRelay
            inputNode.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
                relay.append(buffer)
            }
            audioEngine.prepare()
            try audioEngine.start()
        } catch {
            shouldKeepListening = false
            isListening = false
            stopRecognitionSegment()
            stopAudioCapture()
            try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
            throw error
        }
    }

    func stop() {
        guard isListening || recognitionRequest != nil || restartTask != nil else { return }
        shouldKeepListening = false
        restartTask?.cancel()
        restartTask = nil
        commitCurrentPartial()
        stopRecognitionSegment()
        stopAudioCapture()
        isListening = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func startRecognitionSegment(using speechRecognizer: SFSpeechRecognizer) throws {
        stopRecognitionSegment()

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true // No undisclosed Apple server fallback in this retained helper.
        request.taskHint = .dictation
        request.addsPunctuation = true
        recognitionRequest = request

        let generation = UUID()
        activeGeneration = generation
        recognitionTask = speechRecognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self, self.activeGeneration == generation else { return }

                if let result {
                    let candidate = result.bestTranscription.formattedString
                    if !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.consecutiveRestartFailures = 0
                    }
                    self.sessionTranscript.updatePartial(candidate)
                    self.transcript = self.sessionTranscript.text
                }

                if let error {
                    self.commitCurrentPartial()
                    self.consecutiveRestartFailures += 1
                    if self.consecutiveRestartFailures >= 3 {
                        self.finishWithError(error)
                    } else {
                        self.scheduleNextSegment()
                    }
                } else if result?.isFinal == true {
                    self.commitCurrentPartial()
                    self.scheduleNextSegment()
                }
            }
        }
        guard audioRelay.connect({ request.append($0) }) else {
            throw LiveSpeechError.audioBufferOverflow
        }
    }

    private func scheduleNextSegment() {
        guard shouldKeepListening else { return }
        stopRecognitionSegment()
        restartTask?.cancel()
        restartTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, self.shouldKeepListening else { return }
            guard let speechRecognizer = self.speechRecognizer, speechRecognizer.isAvailable else {
                self.finishWithError(LiveSpeechError.recognizerUnavailable)
                return
            }

            do {
                try self.startRecognitionSegment(using: speechRecognizer)
            } catch {
                self.consecutiveRestartFailures += 1
                if self.consecutiveRestartFailures < 3 {
                    self.scheduleNextSegment()
                } else {
                    self.finishWithError(error)
                }
            }
        }
    }

    private func commitCurrentPartial() {
        sessionTranscript.commitPartial()
        transcript = sessionTranscript.text
    }

    private func stopRecognitionSegment() {
        activeGeneration = UUID()
        audioRelay.disconnect()
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil
    }

    private func stopAudioCapture() {
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        audioRelay.reset()
    }

    private func finishWithError(_ error: Error) {
        lastError = error.localizedDescription
        shouldKeepListening = false
        stopRecognitionSegment()
        stopAudioCapture()
        isListening = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func speechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    private func microphonePermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
        }
    }
}

struct SpeechSessionTranscript: Equatable {
    private(set) var committedSegments: [String] = []
    private(set) var partial = ""

    var text: String {
        (committedSegments + [partial].filter { !$0.isEmpty }).joined(separator: " ")
    }

    mutating func updatePartial(_ value: String) {
        partial = TranscriptAccumulator.merge(existing: partial, candidate: value)
    }

    mutating func commitPartial() {
        guard !partial.isEmpty else { return }
        committedSegments.append(partial)
        partial = ""
    }
}

enum TranscriptAccumulator {
    static func merge(existing: String, candidate: String) -> String {
        let existing = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return existing }
        guard !existing.isEmpty else { return candidate }

        if candidate.hasPrefix(existing) { return candidate }
        if existing.hasPrefix(candidate) { return existing }

        let existingWords = existing.split(whereSeparator: \.isWhitespace)
        let candidateWords = candidate.split(whereSeparator: \.isWhitespace)
        guard candidateWords.count > existingWords.count else { return existing }

        let newWords = candidateWords.dropFirst(existingWords.count).joined(separator: " ")
        return newWords.isEmpty ? existing : "\(existing) \(newWords)"
    }
}

enum LiveSpeechError: LocalizedError {
    case speechPermissionDenied
    case microphonePermissionDenied
    case recognizerUnavailable
    case invalidAudioFormat
    case audioBufferOverflow

    var errorDescription: String? {
        switch self {
        case .speechPermissionDenied:
            "Speech Recognition permission is needed for live transcription."
        case .microphonePermissionDenied:
            "Microphone permission is needed for live transcription."
        case .recognizerUnavailable:
            "Live transcription is temporarily unavailable."
        case .invalidAudioFormat:
            "The microphone audio format is unavailable. Try reopening the app."
        case .audioBufferOverflow:
            "Speech recognition could not keep up. Captured text is saved; tap Speak live to continue."
        }
    }
}

/// The microphone keeps running while recognition tasks roll over. Buffers
/// received between tasks are copied because the audio engine reuses its memory.
final class SpeechAudioRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var sink: ((AVAudioPCMBuffer) -> Void)?
    private var pending: [AVAudioPCMBuffer] = []
    private var overflowed = false
    private let maximumBuffers: Int

    init(maximumBuffers: Int = 256) { self.maximumBuffers = maximumBuffers }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        if let sink { sink(buffer); return }
        guard pending.count < maximumBuffers,
              let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else {
            overflowed = true
            return
        }
        copy.frameLength = buffer.frameLength
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let destination = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for index in source.indices {
            if let from = source[index].mData, let to = destination[index].mData {
                memcpy(to, from, Int(source[index].mDataByteSize))
            }
        }
        pending.append(copy)
    }

    func connect(_ sink: @escaping (AVAudioPCMBuffer) -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !overflowed else { return false }
        pending.forEach(sink)
        pending.removeAll(keepingCapacity: true)
        self.sink = sink
        return true
    }

    func disconnect() {
        lock.lock()
        defer { lock.unlock() }
        sink = nil
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        sink = nil
        pending.removeAll()
        overflowed = false
    }
}
