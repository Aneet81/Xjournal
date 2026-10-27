import UserNotifications

enum NotificationScheduler {
    static func disableReminders() {
        let center = UNUserNotificationCenter.current()
        // Remove reminders left by previously installed versions, too.
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }
}
