import BackgroundTasks
import Foundation

enum NightlyBackup {
    static let identifier = "com.aneet.mirrorjournal.nightly-backup"
    static let statusKey = "nightly-backup-status"

    static func nextDate(after now: Date, calendar: Calendar = .current) -> Date? {
        calendar.nextDate(after: now, matching: DateComponents(hour: 23, minute: 59), matchingPolicy: .nextTime)
    }

    static func nextHWMTDate(after now: Date, calendar: Calendar = .current) -> Date? {
        calendar.nextDate(after: now, matching: DateComponents(hour: 0, minute: 1), matchingPolicy: .nextTime)
    }

    static func requestedDate(after now: Date, hwmtEnabled: Bool, calendar: Calendar = .current) -> Date? {
        hwmtEnabled ? nextHWMTDate(after: now, calendar: calendar) : nil
    }

    static func schedule() {
        let hwmtEnabled = UserDefaults.standard.object(forKey: "hwmt-analysis-enabled") as? Bool ?? true
        guard let next = requestedDate(after: .now, hwmtEnabled: hwmtEnabled) else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            UserDefaults.standard.set("Day-end analysis disabled.", forKey: statusKey)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = next
        do {
            try BGTaskScheduler.shared.submit(request)
            UserDefaults.standard.set("Day-end work requested; iOS chooses the run time.", forKey: statusKey)
        } catch {
            UserDefaults.standard.set("Background refresh unavailable. Reopening the app retries day-end work. \(error.localizedDescription)", forKey: statusKey)
        }
    }
}
