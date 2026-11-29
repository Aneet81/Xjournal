import AVFoundation
import Foundation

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
