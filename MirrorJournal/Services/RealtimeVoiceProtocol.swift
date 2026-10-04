import Foundation

enum RealtimeVoiceProtocol {
    static let url = URL(string: "wss://api.openai.com/v1/realtime?intent=transcription")!
    static let configuration: [String: Any] = [
        "type": "session.update",
        "session": ["type": "transcription", "audio": ["input": [
            "format": ["type": "audio/pcm", "rate": 24000],
            "transcription": ["model": "gpt-live-transcribe"],
            "turn_detection": NSNull()
        ]]]
    ]

    static func message(_ object: [String: Any]) throws -> URLSessionWebSocketTask.Message {
        .string(String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self))
    }

    static func event(_ message: URLSessionWebSocketTask.Message) throws -> [String: Any] {
        let data: Data
        switch message {
        case .string(let string): data = Data(string.utf8)
        case .data(let bytes): data = bytes
        @unknown default: return [:]
        }
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}

/// One manually committed turn per recording. Ignore duplicate events and never
/// replace captured words with a shorter final result.
struct RealtimeTranscript {
    private var seen = Set<String>()
    private(set) var text = ""
    private(set) var completed = false

    mutating func receive(_ event: [String: Any]) {
        if let id = event["event_id"] as? String, !seen.insert(id).inserted { return }
        switch event["type"] as? String {
        case "conversation.item.input_audio_transcription.delta":
            guard !completed else { return }
            text += event["delta"] as? String ?? ""
        case "conversation.item.input_audio_transcription.completed":
            let final = event["transcript"] as? String ?? ""
            if text.isEmpty || final.hasPrefix(text) { text = final }
            completed = true
        default: break
        }
    }
}
