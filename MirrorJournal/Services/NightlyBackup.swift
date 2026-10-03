import BackgroundTasks
import Foundation

enum NightlyBackup {
    static let identifier = "com.aneet.mirrorjournal.nightly-backup"
    static let statusKey = "nightly-backup-status"

    static func nextDate(after now: Date, calendar: Calendar = .current) -> Date? {
        calendar.nextDate(after: now, matching: DateComponents(hour: 23, minute: 59), matchingPolicy: .nextTime)
    }

    static func schedule() {
        guard (try? KeychainStore.readCloudSync()) != nil else { return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = nextDate(after: .now)
        do {
            try BGTaskScheduler.shared.submit(request)
            UserDefaults.standard.set("Nightly backup requested; iOS chooses the run time.", forKey: statusKey)
        } catch {
            UserDefaults.standard.set("Background backup unavailable. Done and reopening the app still sync pending entries. \(error.localizedDescription)", forKey: statusKey)
        }
    }
}
