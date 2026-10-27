import AVFoundation
import Foundation
import Observation
import Speech

/// Replace only overlapping hypotheses; finalized earlier phrases survive silence.
struct JournalTranscriptSegments {
    private var segments: [(start: Double, end: Double, text: String)] = []
    mutating func receive(start: Double, end: Double, text: String) -> String {
        segments.removeAll { $0.start < end && $0.end > start || $0.start == start }
        segments.append((start, end, text))
        return segments.sorted { $0.start < $1.start }.map(\.text).joined(separator: " ")
    }
}

@available(iOS 26.0, *)
@MainActor @Observable
final class NativeJournalRecorder {
    var isRecording = false
    var isPaused = false
    var isBusy = false
    var status = "On-device English transcription"
    var error: String?
    private var engine: AVAudioEngine?
    private var analyzer: SpeechAnalyzer?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var onText: ((String) -> Void)?
    private var segments = JournalTranscriptSegments()
    private var generation: UUID?

    static var audioDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "JournalRecordings", directoryHint: .isDirectory)
    }

    func start(audioName: String, onText: @escaping (String) -> Void) async {
        guard !isBusy, !isRecording else { return }
        isBusy = true
        let generation = UUID()
        self.generation = generation
        error = nil
        defer { isBusy = false }
        do {
            guard SpeechTranscriber.isAvailable,
                  let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else {
                throw JournalRecordingError.message("On-device transcription isn't available. The original card recorder is still available.")
            }
            let module = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
            if await AssetInventory.status(forModules: [module]) != .installed {
                status = "Downloading Apple's speech model…"
                guard let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) else {
                    throw JournalRecordingError.message("The speech model isn't ready. Try again on Wi-Fi.")
                }
                try await request.downloadAndInstall()
            }
            guard self.generation == generation else { throw CancellationError() }
            guard await AVAudioApplication.requestRecordPermission() else {
                throw JournalRecordingError.message("Allow Journal Voice microphone access in Settings.")
            }
            guard self.generation == generation else { throw CancellationError() }
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: [])
            try session.setActive(true)
            let engine = AVAudioEngine()
            let hardware = engine.inputNode.outputFormat(forBus: 0)
            guard hardware.sampleRate > 0, hardware.channelCount > 0,
                  let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module], considering: hardware) else {
                throw JournalRecordingError.message("The microphone audio format isn't available. Check the audio route and retry.")
            }
            try FileManager.default.createDirectory(at: Self.audioDirectory, withIntermediateDirectories: true)
            let file = try AVAudioFile(forWriting: Self.audioDirectory.appending(path: audioName), settings: hardware.settings)
            let pipe = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(200))
            let writer = try JournalAudioWriter(file: file, input: hardware, output: format, continuation: pipe.continuation)
            let analyzer = SpeechAnalyzer(modules: [module])
            try await analyzer.prepareToAnalyze(in: format)
            guard self.generation == generation else {
                await analyzer.cancelAndFinishNow()
                throw CancellationError()
            }
            self.analyzer = analyzer
            self.engine = engine
            self.continuation = pipe.continuation
            self.onText = onText
            segments = JournalTranscriptSegments()
            resultsTask = Task { [weak self] in
                do {
                    for try await result in module.results {
                        guard let self else { return }
                        let text = segments.receive(start: result.range.start.seconds, end: result.range.end.seconds, text: String(result.text.characters))
                        self.onText?(text)
                    }
                } catch {
                    self?.error = "Transcription stopped: \(error.localizedDescription). Your audio and captured words are kept."
                    self?.resultsTask = nil
                    await self?.cancel()
                }
            }
            try await analyzer.start(inputSequence: pipe.stream)
            guard self.generation == generation else { throw CancellationError() }
            engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: hardware) { [weak self] buffer, _ in
                do { try writer.accept(buffer) }
                catch {
                    let message = error.localizedDescription
                    Task { @MainActor [weak self] in
                        self?.error = "Recording interrupted: \(message). Your existing audio and text are kept."
                        await self?.stop()
                    }
                }
            }
            engine.prepare()
            try engine.start()
            isRecording = true
            isPaused = false
            status = "Listening — pauses won't stop recording"
        } catch {
            self.error = error.localizedDescription
            await cancel()
        }
    }

    func pauseOrResume() {
        guard isRecording, !isBusy, let engine else { return }
        if isPaused {
            do { try engine.start(); isPaused = false; status = "Listening" }
            catch { self.error = error.localizedDescription }
        } else {
            engine.pause()
            isPaused = true
            status = "Paused — your words are kept"
        }
    }

    func stop() async {
        guard !isBusy, let analyzer else { return }
        isBusy = true
        isRecording = false
        status = "Finishing the last words…"
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        continuation?.finish()
        continuation = nil
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(20)) }
            catch { return }
            self.error = "The final words timed out. Captured text and the local audio backup are kept."
            await analyzer.cancelAndFinishNow()
        }
        do { try await analyzer.finalizeAndFinishThroughEndOfInput() }
        catch { self.error = "Couldn't finish transcription. Captured text and audio are kept. \(error.localizedDescription)" }
        // Results task must not await itself on its own failure path.
        let task = resultsTask
        resultsTask = nil
        await task?.value
        deadline.cancel()
        self.analyzer = nil
        onText = nil
        isPaused = false
        isBusy = false
        status = "Recording saved locally"
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func cancel() async {
        generation = nil
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        continuation?.finish()
        continuation = nil
        resultsTask?.cancel()
        resultsTask = nil
        await analyzer?.cancelAndFinishNow()
        analyzer = nil
        onText = nil
        isRecording = false
        isPaused = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// Used only by the serial audio tap. Keeps raw audio before feeding the recognizer.
@available(iOS 26.0, *)
private final class JournalAudioWriter: @unchecked Sendable {
    private let file: AVAudioFile
    private let converter: AVAudioConverter
    private let output: AVAudioFormat
    private let continuation: AsyncStream<AnalyzerInput>.Continuation

    init(file: AVAudioFile, input: AVAudioFormat, output: AVAudioFormat, continuation: AsyncStream<AnalyzerInput>.Continuation) throws {
        guard let converter = AVAudioConverter(from: input, to: output) else { throw OpenAIError.invalidResponse }
        self.file = file
        self.converter = converter
        self.output = output
        self.continuation = continuation
    }

    func accept(_ buffer: AVAudioPCMBuffer) throws {
        try file.write(from: buffer)
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * output.sampleRate / buffer.format.sampleRate)) + 64
        guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { throw OpenAIError.invalidResponse }
        var used = false
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, state in
            if used { state.pointee = .noDataNow; return nil }
            used = true
            state.pointee = .haveData
            return buffer
        }
        if let error { throw error }
        guard status != .error else { throw OpenAIError.invalidResponse }
        guard converted.frameLength > 0 else { return }
        if case .dropped = continuation.yield(AnalyzerInput(buffer: converted)) {
            throw JournalRecordingError.message("Transcription fell behind. Audio remains saved locally.")
        }
    }
}
