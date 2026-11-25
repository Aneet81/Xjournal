import UserNotifications

enum NotificationScheduler {
    static func disableReminders() {
        let center = UNUserNotificationCenter.current()
        // Remove reminders left by previously installed versions, too.
        Task {
            let pending = await center.pendingNotificationRequests()
            center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { !$0.hasPrefix("wake-up.") })
            let delivered = await center.deliveredNotifications()
            center.removeDeliveredNotifications(withIdentifiers: delivered.map { $0.request.identifier }.filter { !$0.hasPrefix("wake-up.") })
        }
    }
}
