import Foundation

/// A soft elapsed-time breadth cue, delivered only between exchanges.
/// The live model still decides whether the user has already moved on or wants to stay deeper.
struct ConversationGuideController {
    static let direction = "Several minutes have passed. If useful, make room for another meaningful, uncovered part of today; follow the person's direction and do not interrupt historical recall. This is a private timing signal, not a required topic switch."
    private var lastCheck: TimeInterval?
    private var lastSpeaker: String?
    private var speakerStartMS: Double?
    private var hasUserReport = false
    private var lastTranscriptAt: TimeInterval = 0
    private var eventIDs = Set<String>()

    mutating func receive(_ event: LiveVoiceEvent, now: TimeInterval) {
        guard let speaker = event.speaker, let text = event.text,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            eventIDs.insert(event.id).inserted else { return }
        // Caption streams can arrive out of order; a late fragment isn't another turn.
        if let end = event.endMS, let boundary = speakerStartMS, end < boundary { return }
        if lastCheck == nil { lastCheck = now }
        lastTranscriptAt = now
        guard speaker != lastSpeaker else { return }
        lastSpeaker = speaker
        speakerStartMS = event.startMS
        if speaker == "user" { hasUserReport = true }
        else if hasUserReport {
            hasUserReport = false
        }
    }

    mutating func guidance(now: TimeInterval, microphoneActivity: TimeInterval, outputActive: Bool) -> String? {
        // Instructions may interrupt speech. Send only between exchanges, never into active playback/input.
        guard let previous = lastCheck, now - previous >= 210, !outputActive, !hasUserReport,
            now - max(lastTranscriptAt, microphoneActivity) >= 2 else { return nil }
        lastCheck = now
        return Self.direction
    }
}

/// Captions are streaming fragments, not completed turns. This policy only reacts
/// to fresh observed user text while output is pending; it never edits the source.
struct VoiceInterruptionPolicy {
    struct Decision { let clearPlayback: Bool; let sendInstruction: Bool }
    static let direction = "Stop speaking and yield to the person now. Do not continue the interrupted answer or old reading. Listen until they finish; follow their latest request, correction or request to wait. Answer a direct question briefly unless they request a full reading. Do not add an unsolicited journal question."
    private var seen = Set<String>()
    private var order: [String] = []
    private var userEnd: Double?
    private var lastUserAt: TimeInterval?
    private var steered = false
    private var clearedPlayback = false

    mutating func receive(_ event: LiveVoiceEvent, now: TimeInterval, outputPending: Bool, lookupPending: Bool = false) -> Decision? {
        guard event.speaker != nil, let text = event.text,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              seen.insert(event.id).inserted else { return nil }
        order.append(event.id)
        if order.count > 1024 { seen.remove(order.removeFirst()) }
        guard event.speaker == "user" else { return nil }
        if let end = event.endMS, end.isFinite {
            if let userEnd, end < userEnd { return nil }
            userEnd = end
            // Cross-speaker fragment order cannot establish a completed answer.
            // Reject only demonstrably reordered user input, not real overlap.
        }
        // Coalesce a continuous caption burst. This is a local debounce, not a
        // provider turn-completion signal or an instruction-ack playback gate.
        if let lastUserAt, now - lastUserAt >= 1 { steered = false; clearedPlayback = false }
        lastUserAt = now
        guard outputPending || lookupPending else { return nil }
        let redirect = !steered
        let clear = outputPending && !clearedPlayback
        steered = true
        if clear { clearedPlayback = true }
        return Decision(clearPlayback: clear, sendInstruction: redirect)
    }
}
