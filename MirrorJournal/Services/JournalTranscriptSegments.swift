import Foundation

struct JournalTranscriptSegments {
    private var segments: [(start: Double, end: Double, text: String)] = []
    mutating func receive(start: Double, end: Double, text: String) -> String {
        segments.removeAll { $0.start < end && $0.end > start || $0.start == start }
        segments.append((start, end, text))
        return segments.sorted { $0.start < $1.start }.map(\.text).joined(separator: " ")
    }
}
