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
