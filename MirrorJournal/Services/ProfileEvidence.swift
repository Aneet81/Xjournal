import Foundation
import CryptoKit
import SwiftData

enum ProfileField: String, Codable, CaseIterable { case journal, learned, didRight }
enum ProfileKind: String, Codable { case preference, routine, goal }
enum ProfileDigest {
    static func make(_ values: [String]) -> String {
        let data = (try? JSONEncoder().encode(values)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static func canonical(_ text: String) -> String {
        text.lowercased().components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ").trimmingCharacters(in: .punctuationCharacters)
    }
}
struct ProfileDayEvidence {
    let day: String
    let fields: [ProfileField: String]
    let receiptProofs: [String: String]
    let quotesByReceipt: [String: [String]]
    let eligible: Bool
    let imported: Bool
    var fingerprint: String {
        ProfileDigest.make([day, String(eligible), String(imported)] + ProfileField.allCases.map { fields[$0] ?? "" } + receiptProofs.sorted { $0.key < $1.key }.flatMap { [$0.key, $0.value] })
    }
}
@MainActor enum ProfileEvidenceReader {
    static func read(container: ModelContainer, days: [String], today: String) throws -> [String: ProfileDayEvidence] {
        let db = ModelContext(container); db.autosaveEnabled = false
        let keys = Array(Set(days))
        guard keys.count <= 67 else { throw PersonalProfileError.boundedRead }
        let entries = try db.fetch(FetchDescriptor<DailyEntry>(predicate: #Predicate { keys.contains($0.dayKey) }))
        guard !keys.isEmpty else { return [:] }
        var unknownRequest = FetchDescriptor<VoiceConversation>(predicate: #Predicate { $0.isJournalSession && $0.journalDayKey == nil })
        unknownRequest.fetchLimit = 201
        var talks = try db.fetch(unknownRequest)
        for day in keys {
            var request = FetchDescriptor<VoiceConversation>(predicate: #Predicate { $0.isJournalSession && $0.journalDayKey == day })
            request.fetchLimit = max(1, 201 - talks.count)
            talks += try db.fetch(request)
            guard talks.count <= 200 else { throw PersonalProfileError.boundedRead }
        }
        var receiptRequest = FetchDescriptor<VoiceJournalContribution>(predicate: #Predicate { keys.contains($0.dayKey) })
        receiptRequest.fetchLimit = 201
        let receipts = try db.fetch(receiptRequest)
        guard talks.count <= 200, receipts.count <= 200 else { throw PersonalProfileError.boundedRead }
        let unknown = talks.contains { $0.journalDayKey == nil && $0.state != "empty" }
        var result: [String: ProfileDayEvidence] = [:]
        for entry in entries {
            let dailyTalks = talks.filter { $0.journalDayKey == entry.dayKey }
            let completed = Set(dailyTalks.filter(\.applied).map(\.id))
            var proof: [String: String] = [:], quotes: [String: [String]] = [:]
            for receipt in receipts where receipt.dayKey == entry.dayKey && completed.contains(receipt.conversationID) {
                guard receipt.sections.count <= 128_000, receipt.userWords.utf8.count <= 256_000,
                      let sections = try? JSONDecoder().decode(VoiceJournalSections.self, from: receipt.sections),
                      (try? sections.validate(userWords: receipt.userWords)) != nil else { continue }
                let id = receipt.conversationID.uuidString
                proof[id] = ProfileDigest.make([receipt.userWords, receipt.sections.base64EncodedString()])
                quotes[id] = sections.items.values.map(\.value).filter { receipt.userWords.contains($0) }
            }
            let pending = dailyTalks.contains { !$0.applied && $0.state != "empty" }
            let completeReceipts = completed.allSatisfy { proof[$0.uuidString] != nil }
            let eligible = entry.dayKey < today && !unknown && !pending && completeReceipts && (entry.archiveImportVersion == 0 || !completed.isEmpty)
            result[entry.dayKey] = .init(day: entry.dayKey, fields: [.journal: entry.journal, .learned: entry.learned, .didRight: entry.didRight], receiptProofs: proof, quotesByReceipt: quotes, eligible: eligible, imported: entry.archiveImportVersion != 0)
        }
        return result
    }
}

enum ProfileSuggestionRules {
    static func kind(_ sentence: String) -> ProfileKind? {
        guard sentence.utf8.count <= 400, !sentence.contains(where: { "\"“”?!".contains($0) }),
              sentence.range(of: #"\b(diagnos\w*|adhd|autis\w*|depress\w*|bipolar|personality|introvert\w*|extrovert\w*|ocd)\b"#, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        let patterns: [(ProfileKind, String)] = [
            (.preference, #"^I (?:prefer|enjoy|like|love|dislike|don't like|do not like)\s+"#),
            (.routine, #"^I (?:usually|regularly|often) (?:walk|run|study|work|read|sleep|wake|exercise|practice|cook|meditate|write|cycle|swim)\b"#),
            (.goal, #"^(?:My goal is|I am trying to|I want to learn)\s+"#)]
        return patterns.first { sentence.range(of: $0.1, options: [.regularExpression, .caseInsensitive]) != nil }?.0
    }
    static func sentences(_ text: String, bytes: Int) -> ([String], Int) {
        var prefix = "", count = 0
        for character in text {
            let value = String(character)
            guard count + value.utf8.count <= bytes else { break }
            prefix += value; count += value.utf8.count
        }
        var sentences = JournalSentencePlacement.sentences(prefix)
        if prefix != text && !sentences.isEmpty { sentences.removeLast() } // A clipped suffix is never treated as a completed statement.
        return (sentences, count)
    }
}
