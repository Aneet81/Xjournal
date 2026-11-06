import Foundation

/// Evidence availability, never a claim about the person's identity or first-ever use.
enum VoiceOpening {
    static func prompt(today: String, priorEvidence: Bool? = nil, now: Date = .now,
                       calendar: Calendar = .current, variation: Int = 0) -> String {
        let hour = calendar.component(.hour, from: now)
        let period = (5..<12).contains(hour) ? "morning" : (12..<17).contains(hour) ? "afternoon" : (17..<22).contains(hour) ? "evening" : "night"
        let formatter = DateFormatter(); formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let evidence: String
        if !today.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            evidence = "Saved notes exist for today's local journal day. Welcome them lightly and leave room to continue or start something new. Notes do not prove an earlier conversation today."
        } else if priorEvidence == true {
            evidence = "Prior local journal or completed-session evidence exists. A warm returning welcome is appropriate, but do not invent a shared event, say we spoke today, or assume older facts still apply."
        } else {
            evidence = "No usable prior context is established here. Use a simple friendly hello, with a brief introduction only if useful. Missing local history does not prove first-ever use; do not say this is their first time or that you remember them."
        }
        let angles = ["Invite whatever is on their mind.", "Leave an easy opening to share how things are going.",
                      "Offer space to pick where to begin.", "Make a small, relaxed check-in about this part of their day."]
        return """
        Opening policy: phone-local time at Talk start: \(formatter.string(from: now)) \(calendar.timeZone.identifier) (\(period)). This clock is not a journal fact. Match the time naturally; do not imply the day is over in the morning or afternoon.
        \(evidence)
        \(angles[((variation % angles.count) + angles.count) % angles.count]) Use fresh wording rather than a fixed welcome or a quoted script. One short hello and at most one invitation, then listen. Greet only once; if the person is already speaking, follow them instead of restarting a welcome. Late historical context must not trigger another greeting. Never invent past facts or repeat saved private details in the opening.
        """
    }
}
