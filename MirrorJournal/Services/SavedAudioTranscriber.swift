import AVFoundation
import Foundation
import Speech

enum AudioRecoveryFiles {
    static func urls(names: [String], directory: URL) throws -> [URL] {
        guard !names.isEmpty else { throw JournalRecordingError.message("No audio backup is available.") }
        return try names.map { name in
            guard name == URL(fileURLWithPath: name).lastPathComponent, name.hasSuffix(".caf") else {
                throw JournalRecordingError.message("Invalid audio backup name. Your draft is unchanged.")
            }
            let url = directory.appending(path: name)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw JournalRecordingError.message("An audio backup is missing. Your existing draft is unchanged.")
            }
            return url
        }
    }
}

@available(iOS 26.0, *)
enum SavedAudioTranscriber {
    /// All files must succeed; partial recovery never replaces the original words.
    static func recover(names: [String], directory: URL) async throws -> String {
        let urls = try AudioRecoveryFiles.urls(names: names, directory: directory)
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else {
            throw JournalRecordingError.message("On-device transcription isn't available. Your audio is kept.")
        }
        var transcripts: [String] = []
        for url in urls {
            try Task.checkCancellation()
            let module = SpeechTranscriber(locale: locale, preset: .transcription)
            if await AssetInventory.status(forModules: [module]) != .installed {
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                    try await request.downloadAndInstall()
                }
            }
            let file = try AVAudioFile(forReading: url)
            guard file.length > 0,
                  let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module], considering: file.processingFormat) else {
                throw JournalRecordingError.message("An audio backup has no readable audio. Your draft is unchanged.")
            }
            let analyzer = SpeechAnalyzer(modules: [module])
            let pipe = AsyncThrowingStream<AnalyzerInput, Error>.makeStream(bufferingPolicy: .bufferingOldest(8))
            let reader = try SavedAudioReader(file: file, output: format)
            let producer = Task.detached {
                do {
                    while let input = try reader.next() {
                        try Task.checkCancellation()
                        while case .dropped = pipe.continuation.yield(input) {
                            // Backpressure: retry the rejected buffer, never drop audio.
                            try await Task.sleep(for: .milliseconds(10))
                        }
                    }
                    pipe.continuation.finish()
                } catch { pipe.continuation.finish(throwing: error) }
            }
            let results = Task {
                var segments = JournalTranscriptSegments()
                var text = ""
                for try await result in module.results {
                    text = segments.receive(start: result.range.start.seconds, end: result.range.end.seconds, text: String(result.text.characters))
                }
                return text
            }
            let seconds = min(900, max(120, Double(file.length) / file.processingFormat.sampleRate * 2 + 60))
            let expires = Date.now.addingTimeInterval(seconds)
            let deadline = Task {
                do { try await Task.sleep(for: .seconds(seconds)) }
                catch { return }
                producer.cancel()
                pipe.continuation.finish(throwing: JournalRecordingError.message("Audio recovery timed out. Your draft is unchanged."))
                results.cancel()
                await analyzer.cancelAndFinishNow()
            }
            defer { deadline.cancel() }
            do {
                let text = try await withTaskCancellationHandler {
                    try await analyzer.prepareToAnalyze(in: format)
                    _ = try await analyzer.analyzeSequence(pipe.stream)
                    try await analyzer.finalizeAndFinishThroughEndOfInput()
                    return try await results.value
                } onCancel: {
                    producer.cancel()
                    pipe.continuation.finish(throwing: CancellationError())
                    results.cancel()
                    Task { await analyzer.cancelAndFinishNow() }
                }
                producer.cancel()
                guard Date.now < expires else { throw JournalRecordingError.message("Audio recovery timed out. Your draft is unchanged.") }
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw JournalRecordingError.message("No speech was recovered from one recording. Your draft is unchanged.")
                }
                transcripts.append(text)
            } catch {
                producer.cancel()
                pipe.continuation.finish()
                results.cancel()
                await analyzer.cancelAndFinishNow()
                throw error
            }
        }
        return transcripts.joined(separator: "\n")
    }
}

/// One detached producer owns the file/converter; no microphone or source writes.
@available(iOS 26.0, *)
final class SavedAudioReader: @unchecked Sendable {
    private let file: AVAudioFile
    private let converter: AVAudioConverter
    private let output: AVAudioFormat
    private var finished = false

    init(file: AVAudioFile, output: AVAudioFormat) throws {
        guard let converter = AVAudioConverter(from: file.processingFormat, to: output) else { throw OpenAIError.invalidResponse }
        self.file = file
        self.converter = converter
        self.output = output
    }

    func next() throws -> AnalyzerInput? {
        while !finished {
            guard let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) else { throw OpenAIError.invalidResponse }
            if file.framePosition < file.length { try file.read(into: input) }
            let eof = input.frameLength == 0
            let capacity = AVAudioFrameCount(ceil(4096 * output.sampleRate / file.processingFormat.sampleRate)) + 64
            guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { throw OpenAIError.invalidResponse }
            var consumed = false
            var conversionError: NSError?
            let status = converter.convert(to: converted, error: &conversionError) { _, state in
                if eof { state.pointee = .endOfStream; return nil }
                if consumed { state.pointee = .noDataNow; return nil }
                consumed = true
                state.pointee = .haveData
                return input
            }
            if let conversionError { throw conversionError }
            if status == .error { throw OpenAIError.invalidResponse }
            if status == .endOfStream { finished = true }
            if converted.frameLength > 0 { return AnalyzerInput(buffer: converted) }
            if eof { finished = true }
        }
        return nil
    }
}
