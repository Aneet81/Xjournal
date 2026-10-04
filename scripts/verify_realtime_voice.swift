import Foundation

/// Explicit paid smoke test; synthetic audio only. No credential or transcript output.
/// Compile alongside RealtimeVoiceProtocol.swift, then pass env-file and PCM WAV paths.
@main struct VerifyRealtimeVoice {
    static func main() async {
        do { try await run() }
        catch { print("Voice test failed: \((error as NSError).domain) / \((error as NSError).code)") }
    }
    static func run() async throws {
        let args = CommandLine.arguments
        let env = try String(contentsOfFile: args[1], encoding: .utf8)
        guard let line = env.split(separator: "\n").first(where: { $0.hasPrefix("OPENAI_API_KEY=") }) else { fatalError("Missing key") }
        let key = String(line.dropFirst("OPENAI_API_KEY=".count)).trimmingCharacters(in: CharacterSet(charactersIn: "\"' \r"))
        var request = URLRequest(url: RealtimeVoiceProtocol.url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let socket = URLSession.shared.webSocketTask(with: request)
        socket.resume()
        let watchdog = Task {
            try await Task.sleep(for: .seconds(50))
            socket.cancel(with: .goingAway, reason: nil)
        }
        defer { watchdog.cancel(); socket.cancel(with: .normalClosure, reason: nil) }
        try await socket.send(RealtimeVoiceProtocol.message(RealtimeVoiceProtocol.configuration))
        while true {
            let event = try RealtimeVoiceProtocol.event(await socket.receive())
            print("Handshake event: \(event["type"] as? String ?? "unknown")")
            if event["type"] as? String == "error" {
                let code = (event["error"] as? [String: Any])?["code"] as? String ?? "unknown"
                print("Session rejected; code: \(code)")
                return
            }
            if ["session.updated", "transcription_session.updated"].contains(event["type"] as? String ?? "") { break }
        }
        print("Transcription session configured")
        func pcm(_ path: String) throws -> Data {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            var index = 12
            while index + 8 <= data.count {
                let length = data[(index + 4)..<(index + 8)].enumerated().reduce(0) { $0 + (Int($1.element) << ($1.offset * 8)) }
                if String(decoding: data[index..<(index + 4)], as: UTF8.self) == "data" {
                    return Data(data[(index + 8)..<(index + 8 + length)])
                }
                index += 8 + length + length % 2
            }
            throw NSError(domain: "Invalid WAV", code: 1)
        }
        let bytes = try pcm(args[2]) + Data(count: 24000 * 2 * 3) + pcm(args[3])
        let send = Task {
            for offset in stride(from: 0, to: bytes.count, by: 4800) {
                let chunk = bytes[offset..<min(offset + 4800, bytes.count)]
                try await socket.send(RealtimeVoiceProtocol.message(["type": "input_audio_buffer.append", "audio": chunk.base64EncodedString()]))
                try await Task.sleep(for: .milliseconds(100))
            }
            try await socket.send(RealtimeVoiceProtocol.message(["type": "input_audio_buffer.commit"]))
        }
        var transcript = RealtimeTranscript()
        var deltas = 0
        while !transcript.completed {
            let event = try RealtimeVoiceProtocol.event(await socket.receive())
            if event["type"] as? String == "error" { print("Audio request failed"); send.cancel(); return }
            if event["type"] as? String == "conversation.item.input_audio_transcription.delta" { deltas += 1 }
            transcript.receive(event)
        }
        try await send.value
        let text = transcript.text.lowercased()
        print("Completed; live deltas: \(deltas); first phrase: \(text.contains("blue notebook")); phrase after 3-second pause: \(text.contains("green bicycle"))")
    }
}
