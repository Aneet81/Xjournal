import AVFoundation
import Observation
import Speech

@MainActor
@Observable
final class LiveSpeechRecognizer {
    private let audioEngine = AVAudioEngine()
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
        guard let speechRecognizer, speechRecognizer.isAvailable else {
            throw LiveSpeechError.recognizerUnavailable
        }

        stopRecognitionSegment()
        sessionTranscript = SpeechSessionTranscript()
        transcript = ""
        lastError = nil

        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.record, mode: .measurement, options: .duckOthers)
        try audioSession.setActive(true, options: .notifyOthersOnDeactivation)

        shouldKeepListening = true
        isListening = true
        do {
            try startRecognitionSegment(using: speechRecognizer)
        } catch {
            shouldKeepListening = false
            isListening = false
            stopRecognitionSegment()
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
        isListening = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func startRecognitionSegment(using speechRecognizer: SFSpeechRecognizer) throws {
        stopRecognitionSegment()

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = speechRecognizer.supportsOnDeviceRecognition
        request.taskHint = .dictation
        request.addsPunctuation = true
        recognitionRequest = request

        let inputNode = audioEngine.inputNode
        inputNode.removeTap(onBus: 0)
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw LiveSpeechError.invalidAudioFormat
        }
        inputNode.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
            request.append(buffer)
        }

        audioEngine.prepare()
        try audioEngine.start()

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
    }

    private func scheduleNextSegment() {
        guard shouldKeepListening else { return }
        stopRecognitionSegment()
        restartTask?.cancel()
        restartTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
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
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil
    }

    private func finishWithError(_ error: Error) {
        lastError = error.localizedDescription
        shouldKeepListening = false
        stopRecognitionSegment()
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
        partial = value.trimmingCharacters(in: .whitespacesAndNewlines)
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
        }
    }
}
