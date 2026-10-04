import Testing
import AVFoundation
@testable import MirrorJournal

struct RealtimeTranscriptTests {
    @Test func deltaDuplicatesAndShortFinalCannotEraseWords() {
        var transcript = RealtimeTranscript()
        let first: [String: Any] = ["type": "conversation.item.input_audio_transcription.delta", "event_id": "1", "delta": "First thought. "]
        transcript.receive(first)
        transcript.receive(first)
        transcript.receive(["type": "conversation.item.input_audio_transcription.delta", "event_id": "2", "delta": "After a pause."])
        transcript.receive(["type": "conversation.item.input_audio_transcription.completed", "transcript": "First thought."])
        #expect(transcript.text == "First thought. After a pause.")
        #expect(transcript.completed)
    }

    @Test func finalAddsLastWordsAndIgnoresLateDelta() {
        var transcript = RealtimeTranscript()
        transcript.receive(["type": "conversation.item.input_audio_transcription.delta", "delta": "Keep"])
        transcript.receive(["type": "conversation.item.input_audio_transcription.completed", "transcript": "Keep every word."])
        transcript.receive(["type": "conversation.item.input_audio_transcription.delta", "delta": " every word."])
        #expect(transcript.text == "Keep every word.")
    }

    @Test func audioConverts48kStereoTo24kMonoPCM() throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: false))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
        buffer.frameLength = 4800
        for channel in 0..<2 {
            for frame in 0..<4800 { buffer.floatChannelData![channel][frame] = 0.1 }
        }
        let converter = try VoicePCMConverter(format: format)
        let bytes = try converter.convert(buffer)
        #expect(bytes.count > 4000 && bytes.count <= 4864)
        #expect(bytes.count.isMultiple(of: 2))
    }

    @Test func silenceDoesNotConfigureAutomaticStop() throws {
        let message = try RealtimeVoiceProtocol.message(RealtimeVoiceProtocol.configuration)
        let event = try RealtimeVoiceProtocol.event(message)
        let session = try #require(event["session"] as? [String: Any])
        let audio = try #require(session["audio"] as? [String: Any])
        let input = try #require(audio["input"] as? [String: Any])
        #expect(input["turn_detection"] is NSNull)
    }
}
