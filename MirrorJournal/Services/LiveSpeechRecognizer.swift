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

    private(set) var isListening = false
    private(set) var transcript = ""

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

        recognitionTask?.cancel()
        recognitionTask = nil
        transcript = ""

        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.record, mode: .measurement, options: .duckOthers)
        try audioSession.setActive(true, options: .notifyOthersOnDeactivation)

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = speechRecognizer.supportsOnDeviceRecognition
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
        isListening = true

        recognitionTask = speechRecognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                if let result {
                    self.transcript = TranscriptAccumulator.merge(
                        existing: self.transcript,
                        candidate: result.bestTranscription.formattedString
                    )
                    if result.isFinal { self.stop() }
                } else if error != nil {
                    self.stop()
                }
            }
        }
    }

    func stop() {
        guard isListening || recognitionRequest != nil else { return }
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionTask?.finish()
        recognitionRequest = nil
        recognitionTask = nil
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
