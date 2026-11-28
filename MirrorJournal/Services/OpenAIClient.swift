import Foundation

struct FindingPayload: Codable, Equatable {
    let health: String
    let wealth: String
    let mood: String
    let time: String
    var connection: String? = nil
    var pattern: String = ""
    var helped: String = ""
    var hurt: String = ""
    var nextAction: String = ""

    enum CodingKeys: String, CodingKey { case health, wealth, mood, time, connection }

}

enum OpenAIClient {
    static func analyze(
        today: DailyEntry,
        history: [DailyEntry],
        apiKey: String,
        session: URLSession = .shared
    ) async throws -> FindingPayload {
        guard !today.documentImportCloudHold else { throw JournalDocumentError.message("Imported entries stay on this phone until cloud processing is connected.") }
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let priorContext = history
            .filter { !$0.documentImportCloudHold && $0.date < today.date && !$0.labeledText.isEmpty }
            .suffix(7)
            .map { "Date \($0.dayKey), rating \($0.hasRating ? $0.ratingText : "unrated"):\n\($0.labeledText)" }
            .joined(separator: "\n\n")

        let input = """
        Analyze today's lived-day journal using only evidence in the entries.

        TODAY (\(today.dayKey), overall rating \(today.hasRating ? today.ratingText : "unrated")):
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
                "time": stringSchema("Where time appears to have gone, without inventing hours.")
            ],
            "required": ["health", "wealth", "mood", "time"]
        ]

        let payload: [String: Any] = [
            "model": HWMTRequest.model.rawValue,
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

        let data = try await send(request, session: session)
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

    private static func send(_ request: URLRequest, session: URLSession) async throws -> Data {
        let (data, response) = try await AIUsageTransport.data(for: request, operation: .reflection, model: HWMTRequest.model, session: session)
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
