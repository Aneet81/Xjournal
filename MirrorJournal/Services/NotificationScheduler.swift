import UserNotifications

enum NotificationScheduler {
    private static let reminderIDs = ["mirror-journal-midday", "mirror-journal-evening"]

    static func requestAndScheduleIfPossible() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        var isAllowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional

        if settings.authorizationStatus == .notDetermined {
            isAllowed = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        }

        guard isAllowed else { return }
        center.removePendingNotificationRequests(withIdentifiers: reminderIDs)

        await schedule(
            id: reminderIDs[0],
            hour: 12,
            minute: 0,
            body: "Pause for a moment and record how your day is actually going.",
            center: center
        )
        await schedule(
            id: reminderIDs[1],
            hour: 22,
            minute: 30,
            body: "Close the day with an honest journal and one overall rating.",
            center: center
        )
    }

    private static func schedule(
        id: String,
        hour: Int,
        minute: Int,
        body: String,
        center: UNUserNotificationCenter
    ) async {
        let content = UNMutableNotificationContent()
        content.title = "Journal Voice"
        content.body = body
        content.sound = .default
        let trigger = UNCalendarNotificationTrigger(
            dateMatching: DateComponents(hour: hour, minute: minute),
            repeats: true
        )
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}
