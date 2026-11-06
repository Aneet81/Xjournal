import Foundation
import NaturalLanguage

/// Durable position in one exact saved-day snapshot. No clipped sentence becomes evidence.
struct ProfileScanCursor: Codable, Equatable {
    let fingerprint: String
    let totalBytes: Int
    var fieldIndex = 0
    var byteOffset = 0
    var carry = ""
    var skippingLongSentence = false
    var bytesRead = 0
    var complete: Bool { fieldIndex == ProfileField.allCases.count }

    init(day: ProfileDayEvidence) {
        fingerprint = day.fingerprint
        totalBytes = ProfileField.allCases.reduce(0) { $0 + (day.fields[$1]?.utf8.count ?? 0) }
    }

    /// At most 8,000 new source bytes plus a <=400-byte sentence carry are tokenized per pass.
    /// Returning false holds the exact unhandled sentence for a later pass (e.g. proposal capacity).
    mutating func advance(fields: [ProfileField: String], inspect: (ProfileField, String) -> Bool) throws {
        var budget = 8000
        let names = ProfileField.allCases
        guard fieldIndex >= 0, fieldIndex <= names.count, carry.utf8.count <= 400,
              byteOffset >= carry.utf8.count else { throw PersonalProfileError.storage }
        while fieldIndex < names.count {
            let field = names[fieldIndex], text = fields[field] ?? ""
            let raw = text.utf8
            guard byteOffset <= raw.count else { throw PersonalProfileError.storage }
            if byteOffset == raw.count && carry.isEmpty && !skippingLongSentence {
                fieldIndex += 1; byteOffset = 0
                updateProgress(fields)
                continue
            }
            guard budget > 0 else { return }
            let start = raw.index(raw.startIndex, offsetBy: byteOffset)
            var end = raw.index(start, offsetBy: min(budget, raw.count - byteOffset))
            var slice = String(bytes: raw[start..<end], encoding: .utf8)
            // The budget may land inside a UTF-8 scalar. Leave it for the next pass.
            while slice == nil && end > start {
                end = raw.index(before: end); slice = String(bytes: raw[start..<end], encoding: .utf8)
            }
            guard let slice, !slice.isEmpty else { return }
            let window = carry + slice, base = byteOffset - carry.utf8.count
            let atEnd = end == raw.endIndex
            let tokenizer = NLTokenizer(unit: .sentence); tokenizer.string = window
            var ranges: [Range<String.Index>] = []
            tokenizer.enumerateTokens(in: window.startIndex..<window.endIndex) { range, _ in ranges.append(range); return true }
            let skipFirst = skippingLongSentence
            var nextCarry = "", nextSkip = false
            for (index, range) in ranges.enumerated() {
                let last = index == ranges.count - 1
                if skipFirst && (index == 0 || window[..<range.lowerBound].utf8.count < carry.utf8.count) {
                    // We discarded an oversized prefix, so this continuation can never become a new statement.
                    if last && !atEnd { nextSkip = true; nextCarry = Self.longTail(String(window[range.lowerBound...])) }
                    continue
                }
                if last && !atEnd {
                    let suffix = String(window[range.lowerBound...])
                    if suffix.utf8.count <= 400 { nextCarry = suffix } else { nextSkip = true; nextCarry = Self.longTail(suffix) }
                    continue
                }
                let quote = String(window[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !quote.isEmpty else { continue }
                if !inspect(field, quote) {
                    byteOffset = base + window[..<range.lowerBound].utf8.count
                    carry = ""; skippingLongSentence = false
                    updateProgress(fields)
                    return
                }
            }
            if ranges.isEmpty && skipFirst { nextSkip = true }
            budget -= slice.utf8.count
            byteOffset += slice.utf8.count
            carry = nextCarry; skippingLongSentence = nextSkip
            if atEnd { fieldIndex += 1; byteOffset = 0; carry = ""; skippingLongSentence = false }
            updateProgress(fields)
        }
    }

    /// Only used for an already oversized, ineligible sentence. Keep its boundary context;
    /// compress trailing whitespace so a period cannot fall out of the overlap indefinitely.
    private static func longTail(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = "", count = 0
        for scalar in trimmed.unicodeScalars.reversed() {
            let part = String(scalar)
            guard count + part.utf8.count <= 399 else { break }
            result = part + result; count += part.utf8.count
        }
        if text.last?.isWhitespace == true { result += " " }
        return result
    }

    private mutating func updateProgress(_ fields: [ProfileField: String]) {
        bytesRead = ProfileField.allCases.prefix(fieldIndex).reduce(0) { $0 + (fields[$1]?.utf8.count ?? 0) } + byteOffset
    }
}
