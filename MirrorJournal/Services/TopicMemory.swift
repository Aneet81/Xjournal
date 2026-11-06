import Foundation
import Supabase

struct TopicMemoryQuery: Equatable {
    let terms: [String]
    let refresh: Bool
    enum Parse: Equatable { case notTopic, clarify, query(TopicMemoryQuery) }
    static let fields = ["journal", "learned", "forTomorrow", "didRight", "didWrong"]
    static func parse(_ question: String) -> Parse {
        let patterns = [
            #"\b(?:search|find|look up)\b.*?\b(?:about|for|on)\s+(.+)"#,
            #"\bwhen (?:did|have) i (?:mention|discuss|talk about|write about)\s+(.+)"#,
            #"\bwhat (?:have|did) i (?:say|said|write|written|mention|mentioned|record|recorded) about\s+(.+)"#,
            #"\b(?:remember|recall)\b.*?\b(?:about|on)\s+(.+)"#]
        var topic: String?
        for pattern in patterns {
            let regex = try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
            if let match = regex.firstMatch(in: question, range: NSRange(question.startIndex..., in: question)),
               let range = Range(match.range(at: 1), in: question) { topic = String(question[range]); break }
        }
        guard let topic else { return .notTopic }
        guard question.utf8.count <= 300 else { return .clarify }
        let stop: Set<String> = ["a", "an", "the", "my", "our", "me", "i", "and", "or", "with", "about", "please", "again", "refresh", "that", "it", "thing", "things", "something", "anything", "notes", "entries", "journal"]
        let words = topic.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty && !stop.contains($0) }
        var terms: [String] = []
        for word in words where !terms.contains(word) { terms.append(word) }
        guard !terms.isEmpty, terms.count <= 3, terms.allSatisfy({ (2...40).contains($0.count) }) else { return .clarify }
        return .query(.init(terms: terms, refresh: question.range(of: #"\b(refresh|again)\b"#, options: [.regularExpression, .caseInsensitive]) != nil))
    }
    var filter: String {
        // Terms contain only letters/numbers; no raw punctuation or PostgREST syntax from speech.
        "and(" + terms.map { term in
            "or(" + Self.fields.map { "payload->>\($0).ilike.*\(term)*" }.joined(separator: ",") + ")"
        }.joined(separator: ",") + ")"
    }
    func matches(_ text: String) -> Bool { terms.allSatisfy { text.range(of: $0, options: .caseInsensitive) != nil } }
}

/// SDK transport shared by the authenticated adapter and URLProtocol contract tests. No payload download.
enum TopicMemoryCandidates {
    struct Row: Decodable { let record_key: String; let day_key: String? }
    static func read(client: SupabaseClient, owner: UUID, query: TopicMemoryQuery, beforeDay: String = DateKeys.dayKey(for: .now)) async throws -> [String] {
        guard DateKeys.isValidDayKey(beforeDay), !query.terms.isEmpty, query.terms.count <= 3,
              query.terms.allSatisfy({ (2...40).contains($0.count) && $0.unicodeScalars.allSatisfy(CharacterSet.alphanumerics.contains) }) else { throw SupabaseBackupError.invalidRecord }
        let rows: [Row] = try await client.from("journal_entries").select("record_key,day_key")
            .eq("user_id", value: owner.uuidString).lt("day_key", value: beforeDay).or(query.filter)
            .order("day_key", ascending: false).limit(3).execute().value
        guard rows.count <= 3, rows.allSatisfy({ $0.day_key == $0.record_key && DateKeys.isValidDayKey($0.record_key) && $0.record_key < beforeDay }),
              Set(rows.map(\.record_key)).count == rows.count else { throw SupabaseBackupError.invalidRecord }
        return rows.map(\.record_key).sorted(by: >)
    }
}

/// One bounded topic result in RAM for this conversation; no index/profile/history writes.
@MainActor final class TopicMemory {
    private let candidates: (TopicMemoryQuery) async throws -> [String]
    private let read: (String) async throws -> DayMemory
    private let scope: () -> String?
    private var requestID = UUID()
    private var owner: String?
    private var cachedTerms: [String]?
    private var cachedReply: String?
    init(candidates: @escaping (TopicMemoryQuery) async throws -> [String],
         read: @escaping (String) async throws -> DayMemory, scope: @escaping () -> String?) {
        self.candidates = candidates; self.read = read; self.scope = scope
    }
    func cancel() { requestID = UUID() }
    func reply(_ query: TopicMemoryQuery) async throws -> String {
        let request = UUID(); requestID = request
        guard let identity = scope() else { throw JournalRecordingError.message("Sign in to Supabase to search saved notes.") }
        if let owner, owner != identity { cachedTerms = nil; cachedReply = nil; throw SupabaseBackupError.differentOwner }
        owner = identity
        @MainActor func check() throws {
            try Task.checkCancellation()
            guard self.requestID == request else { throw CancellationError() }
            guard self.scope() == identity else { throw SupabaseBackupError.differentOwner }
        }
        try check()
        if !query.refresh, cachedTerms == query.terms, let cachedReply { return cachedReply }
        let days = try await candidates(query)
        try check()
        guard days.count <= 3, Set(days).count == days.count, days.allSatisfy(DateKeys.isValidDayKey) else { throw SupabaseBackupError.invalidRecord }
        var sources: [DayMemorySource] = [], citations: [DayMemoryAnswerer.Citation] = []
        var selectedDays: [String] = []
        for day in days.sorted(by: >).prefix(2) {
            try check()
            let memory = try await read(day)
            try check()
            guard memory.day == day, memory.records.allSatisfy({ $0.table == "journal_entries" && $0.day_key == day && $0.record_key == day }) else { throw SupabaseBackupError.invalidRecord }
            let (all, _) = memory.sources()
            let fields = all.filter { source in TopicMemoryQuery.fields.contains { source.id == "journal_entries:\(day):\($0)" } }
            // A row may change between candidate selection and read. Never manufacture its old match.
            guard query.matches(fields.map(\.text).joined(separator: "\n")) else { continue }
            var count = 0
            for source in fields {
                guard let range = query.terms.compactMap({ source.text.range(of: $0, options: .caseInsensitive) }).first else { continue }
                let start = source.text.index(range.lowerBound, offsetBy: -60, limitedBy: source.text.startIndex) ?? source.text.startIndex
                var quote = "", bytes = 0
                for scalar in source.text[start...].unicodeScalars {
                    guard bytes + scalar.utf8.count <= 400 else { break }
                    quote.unicodeScalars.append(scalar); bytes += scalar.utf8.count
                }
                guard !quote.isEmpty else { continue }
                let attributed = DayMemorySource(id: day + ":" + source.id, kind: "user journal field dated " + day + " (partial excerpt)", text: source.text)
                sources.append(attributed); citations.append(.init(sourceID: attributed.id, quote: quote))
                count += 1
                if count == 2 { break }
            }
            if count > 0 { selectedDays.append(day) }
        }
        try check()
        let coverage = "Limited keyword search of saved structured journal notes only; no transcript search, synonym matching, complete archive review, trend or comparison. At most two newest matching dates are inspected. Missing matches do not establish that an event never happened."
        let result: String
        if citations.isEmpty {
            result = "No matching readable notes were found in this bounded search. " + coverage + " Ask for another keyword or an exact date."
        } else {
            // Reuse the exact quote/source validator and renderer; no additional model call.
            let evidence = try DayMemoryAnswerer.render(.init(citations: citations), sources: sources,
                question: query.terms.joined(separator: " "), issues: [coverage])
            result = "Topic search dates: " + selectedDays.joined(separator: ", ") + ". Name dates when speaking; distinguish separate dated reports. Do not treat historical facts as today's new journal evidence. "
                + (days.count > 2 ? "Additional matching dates were not inspected. " : "") + "For further detail ask which exact date, or a new explicit topic query.\n" + evidence
        }
        guard result.utf8.count <= 6000 else { throw JournalRecordingError.message("Search evidence is too large. Ask a narrower topic or exact date.") }
        try check()
        cachedTerms = query.terms; cachedReply = result
        return result
    }
}
