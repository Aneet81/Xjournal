import Foundation

enum VoiceJournalExtractor {
    static func extract(userWords: String, conversation: String, key: String, session: URLSession = .shared, journalDay: String? = nil) async throws -> VoiceJournalSections {
        guard !userWords.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw JournalRecordingError.message("No spoken words were received. Your conversation is kept.")
        }
        var result = VoiceJournalSections(organization: .empty)
        // Direct callers receive a combined result; normal recovery checkpoints each chunk/section.
        for (index,chunk) in chunks(userWords).enumerated() {
            try Task.checkCancellation()
            let report = try await reportChunk(userWords: chunk, fullSource: userWords, conversation: String(conversation.suffix(6000)), key: key, session: session, journalDay: journalDay, chunk: index, requested: VoiceOrganizationRecovery.names)
            guard report.issues.isEmpty else { throw JournalRecordingError.message("Some sentence placements need retry. Your words are kept.") }
            var addition = VoiceJournalSections(organization: .empty)
            for (name,item) in report.accepted { addition.set(item,for:name) }
            addition.evidenceBySection = report.sentenceIDsBySection.mapValues { ids in ids.map { JournalSentencePlacement.sentences(chunk)[$0] } }
            result = merge(result, addition)
        }
        try result.validate(userWords: userWords)
        return result
    }

    /// Preserve every character, preferring a word boundary without splitting Swift graphemes.
    static func chunks(_ text: String, limit: Int = 3000) -> [String] {
        precondition(limit > 0)
        var remaining = text[...]
        var result: [String] = []
        while remaining.count > limit {
            let prefix = remaining.prefix(limit)
            let end = prefix.lastIndex(where: { $0.isWhitespace }).map { remaining.index(after: $0) }
                ?? prefix.endIndex
            result.append(String(remaining[..<end]))
            remaining = remaining[end...]
        }
        if !remaining.isEmpty { result.append(String(remaining)) }
        return result
    }

    static func merge(_ original: VoiceJournalSections, _ addition: VoiceJournalSections) -> VoiceJournalSections {
        var result = original
        var evidence = original.evidenceBySection ?? original.items.mapValues { [$0.evidence] }
        for (name, item) in addition.items {
            let previous = result.items[name]
            let scalar = ["wakeUp", "studyHours", "workHours", "bedtime", "rating"].contains(name)
            let combined = scalar || previous == nil ? item : JournalOrganization.Item(
                value: previous!.value + "\n" + item.value, evidence: previous!.evidence)
            result.set(combined, for: name)
            evidence[name] = scalar ? [item.evidence] : (evidence[name] ?? []) + [item.evidence]
        }
        result.evidenceBySection = evidence
        return result
    }

    static func reportChunk(userWords: String, fullSource _: String, conversation: String, key: String, session: URLSession = .shared, journalDay: String?, chunk: Int, requested: Set<String>) async throws -> OrganizationChunkReport {
        let data = try await requestChunk(userWords: userWords, conversation: conversation, key: key, session: session, journalDay: journalDay, requested: requested)
        do { return try JournalSentencePlacement.inspect(data, source: userWords, chunk: chunk, requested: requested) }
        catch { return .init(issues: [.init(section: "request", rule: .malformedItem, chunk: chunk, sourceHash: VoiceOrganizationRecovery.hash(userWords), quoteHash: nil, valueHash: nil, quoteCharacters: 0)], privateProposal: data) }
    }

    private static func requestChunk(userWords: String, conversation: String, key: String, session: URLSession, journalDay: String?, requested: Set<String>) async throws -> Data {
        let schema = JournalSentencePlacement.schema(sentences: JournalSentencePlacement.sentences(userWords))
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": "gpt-4o-mini", "store": false, "max_output_tokens": 8000,
            "instructions": JournalSentencePlacement.instructions,
            "input": "Requested sections: " + requested.sorted().joined(separator: ", ")
                + "\nJOURNAL_DATE: \(journalDay ?? "the pinned day")\nUSER_SENTENCES:\n" + (try JournalSentencePlacement.input(userWords))
                + "\nCONVERSATION_FOR_CONTEXT_ONLY:\n" + String(conversation.suffix(6000)),
            "text": ["format": ["type": "json_schema", "name": "voice_journal", "strict": true, "schema": schema]],
        ])
        let (data, response) = try await AIUsageTransport.data(for: request, operation: .organization, model: .mini, session: session)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw JournalRecordingError.message(
                "Journal update failed (OpenAI \(status)). Your conversation is saved. Retry when connected.")
        }
        guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            envelope["status"] as? String == "completed",
            let output = envelope["output"] as? [[String: Any]],
            !output.flatMap({ $0["content"] as? [[String: Any]] ?? [] }).contains(where: { $0["type"] as? String == "refusal" }),
            let text = output.flatMap({ $0["content"] as? [[String: Any]] ?? [] }).first(where: {
                $0["type"] as? String == "output_text"
            })?["text"] as? String
        else {
            throw JournalRecordingError.message("The journal update was incomplete. Your conversation is saved.")
        }
        return Data(text.utf8)
    }
}
