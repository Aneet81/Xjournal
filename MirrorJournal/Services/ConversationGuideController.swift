import Foundation

/// A periodic guide check, not a keyword-based topic classifier or a counter of caption deltas.
/// The live model still decides whether the user has already moved on or wants to stay deeper.
struct ConversationGuideController {
    static let direction = """
        Conversation guide check: several back-and-forth exchanges have passed. Look at the conversation, not individual keywords.
        If you are still deepening the same story, acknowledge it briefly and gently open another part of their day instead of asking another detail about that story.
        If they already changed subject, follow that new part. If they explicitly want to stay, respect that.
        If the person is discussing a retrieved historical day, stay with that selected day rather than forcing today’s intake.
        Quietly consider what is already known about the day; choose at most one useful angle, never a checklist or a demand to fill missing fields.
        Do not mention this check, turn counts, or internal sections. Respect wait, goodbye and thinking time.
        """
    private var lastSpeaker: String?
    private var speakerStartMS: Double?
    private var hasUserReport = false
    private var exchanges = 0
    private var nextCheck = 3
    private var lastTranscriptAt: TimeInterval = 0
    private var eventIDs = Set<String>()

    mutating func receive(_ event: LiveVoiceEvent, now: TimeInterval) {
        guard let speaker = event.speaker, let text = event.text,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            eventIDs.insert(event.id).inserted else { return }
        // Caption streams can arrive out of order; a late fragment isn't another turn.
        if let end = event.endMS, let boundary = speakerStartMS, end < boundary { return }
        lastTranscriptAt = now
        guard speaker != lastSpeaker else { return }
        lastSpeaker = speaker
        speakerStartMS = event.startMS
        if speaker == "user" { hasUserReport = true }
        else if hasUserReport {
            exchanges += 1
            hasUserReport = false
        }
    }

    mutating func guidance(now: TimeInterval, microphoneActivity: TimeInterval, outputActive: Bool) -> String? {
        // Instructions may interrupt speech. Send only between exchanges, never into active playback/input.
        guard exchanges >= nextCheck, !outputActive, !hasUserReport,
            now - max(lastTranscriptAt, microphoneActivity) >= 2 else { return nil }
        nextCheck = exchanges + 3
        return Self.direction
    }
}
