import Foundation

// Shared text splitting for historical recall and merging for legacy journal projections.
// No organization API transport remains here.
enum VoiceJournalExtractor {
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

}
