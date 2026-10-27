import Foundation

struct FindingPayload: Codable, Equatable {
    let health: String
    let wealth: String
    let mood: String
    let time: String
    let pattern: String
    let helped: String
    let hurt: String
    let nextAction: String

    enum CodingKeys: String, CodingKey {
        case health, wealth, mood, time, pattern, helped, hurt
        case nextAction = "next_action"
    }
}

enum OpenAIClient {
    private static let analysisModel = "gpt-5-mini"
    static func analyze(
        today: DailyEntry,
        history: [DailyEntry],
        apiKey: String
    ) async throws -> FindingPayload {
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let priorContext = history
            .filter { $0.date < today.date && !$0.labeledText.isEmpty }
            .suffix(7)
            .map { "Date \($0.dayKey), rating \($0.rating.map(String.init) ?? "unrated"):\n\($0.labeledText)" }
            .joined(separator: "\n\n")

        let input = """
        Analyze today's lived-day journal using only evidence in the entries.

        TODAY (\(today.dayKey), overall rating \(today.rating.map(String.init) ?? "unrated")):
        \(today.labeledText)

        PRIOR LOCAL ENTRIES (context only; may be empty):
        \(priorContext)
        """

        let schema: [String: Any] = [
            "type": "object",
            "additionalProperties": false,
            "properties": [
                "health": stringSchema("How sleep, body, energy, or physical state appears in today's evidence."),
                "wealth": stringSchema("How actions built, protected, or eroded future value, skills, work, or resources."),
                "mood": stringSchema("The evidenced emotional or mental experience of the day."),
                "time": stringSchema("Where time appears to have gone, without inventing hours."),
                "pattern": stringSchema("One careful pattern, explicitly saying when evidence is limited."),
                "helped": stringSchema("What helped today, or 'No clear evidence yet'."),
                "hurt": stringSchema("What hurt today, or 'No clear evidence yet'."),
                "next_action": stringSchema("One small, practical next action grounded in the journal.")
            ],
            "required": ["health", "wealth", "mood", "time", "pattern", "helped", "hurt", "next_action"]
        ]

        let payload: [String: Any] = [
            "model": analysisModel,
            "store": false,
            "instructions": "You are Mirror, a private reflection aid. Be specific, concise, non-clinical, and evidence-bound. Do not diagnose, moralize, or assign separate scores to Health, Wealth, Mood, or Time.",
            "input": input,
            "text": [
                "format": [
                    "type": "json_schema",
                    "name": "mirror_daily_finding",
                    "strict": true,
                    "schema": schema
                ]
            ]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let data = try await send(request)
        let envelope = try JSONDecoder().decode(ResponsesEnvelope.self, from: data)
        guard let text = envelope.output
            .compactMap(\.content)
            .flatMap({ $0 })
            .first(where: { $0.type == "output_text" })?.text,
              let json = text.data(using: .utf8)
        else {
            throw OpenAIError.missingOutput
        }
        return try JSONDecoder().decode(FindingPayload.self, from: json)
    }

    private static func stringSchema(_ description: String) -> [String: Any] {
        ["type": "string", "description": description]
    }

    private static func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw OpenAIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let message = (try? JSONDecoder().decode(APIErrorEnvelope.self, from: data).error.message)
                ?? "OpenAI request failed (\(http.statusCode))."
            throw OpenAIError.server(message)
        }
        return data
    }
}

private struct APIErrorEnvelope: Decodable { struct Detail: Decodable { let message: String }; let error: Detail }
private struct ResponsesEnvelope: Decodable { let output: [ResponseOutput] }
private struct ResponseOutput: Decodable { let content: [ResponseContent]? }
private struct ResponseContent: Decodable { let type: String; let text: String? }

enum OpenAIError: LocalizedError {
    case invalidResponse
    case missingOutput
    case server(String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            "OpenAI returned an invalid response."
        case .missingOutput:
            "OpenAI did not return a usable finding."
        case .server(let message):
            message
        }
    }
}
