import BackgroundTasks
import Foundation

enum SheetsSyncPolicy {
    static let pauseKey = "google-sheets-sync-paused"
    // Owner requested a pause; only an explicit resume may enable future transfers.
    static var isPaused: Bool { UserDefaults.standard.object(forKey: pauseKey) as? Bool ?? true }
}

enum NightlyBackup {
    static let identifier = "com.aneet.mirrorjournal.nightly-backup"
    static let statusKey = "nightly-backup-status"

    static func nextDate(after now: Date, calendar: Calendar = .current) -> Date? {
        calendar.nextDate(after: now, matching: DateComponents(hour: 23, minute: 59), matchingPolicy: .nextTime)
    }

    static func nextHWMTDate(after now: Date, calendar: Calendar = .current) -> Date? {
        calendar.nextDate(after: now, matching: DateComponents(hour: 0, minute: 1), matchingPolicy: .nextTime)
    }

    static func schedule() {
        let hwmtEnabled = UserDefaults.standard.object(forKey: "hwmt-analysis-enabled") as? Bool ?? true
        guard !SheetsSyncPolicy.isPaused || hwmtEnabled else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            UserDefaults.standard.set("Google Sheets sync paused.", forKey: statusKey)
            return
        }
        guard hwmtEnabled || (try? KeychainStore.readCloudSync()) != nil else { return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = hwmtEnabled ? nextHWMTDate(after: .now) : nextDate(after: .now)
        do {
            try BGTaskScheduler.shared.submit(request)
            UserDefaults.standard.set("Day-end work requested; iOS chooses the run time.", forKey: statusKey)
        } catch {
            UserDefaults.standard.set("Background backup unavailable. Done and reopening the app still sync pending entries. \(error.localizedDescription)", forKey: statusKey)
        }
    }
}
