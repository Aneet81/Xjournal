import Foundation
import AppIntents
import SwiftData
import UserNotifications
import os

import WidgetKit

// Older iOS releases use this app-target conformance for background execution.
extension LogWakeUpIntent: ForegroundContinuableIntent {}

@MainActor enum WakeUpLogging {
    static let notificationPrefix = "wake-up."
    struct Saved: Equatable { let day: String; let displayTime: String; let timestamp: Date? }

    static func install(container: ModelContainer) {
        WakeUpBridge.save = { date, calendar in
            try await record(date: date, calendar: calendar, context: container.mainContext) { saved in
                if #available(iOS 18.0, *) {
                    do {
                        try WakeUpControlReceipt.publish(date: date, calendar: calendar)
                        ControlCenter.shared.reloadControls(ofKind: WakeUpControlReceipt.kind)
                    } catch {
                        WakeUpDiagnostics.log.error("Wake-up control receipt unavailable")
                    }
                }
                let center = UNUserNotificationCenter.current()
                let settings = await center.notificationSettings()
                guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                    WakeUpDiagnostics.log.notice("Wake-up confirmation skipped: notifications unauthorized")
                    return
                }
                let content = UNMutableNotificationContent()
                content.title = "Woke-up at \(saved.displayTime)"
                content.sound = .default
                content.interruptionLevel = .active
                try await center.add(UNNotificationRequest(identifier: notificationPrefix + saved.day, content: content, trigger: nil))
                WakeUpDiagnostics.log.notice("Wake-up confirmation submitted")
            }
        }
    }

    // The notification dependency is invoked only after the production save returns successfully.
    static func record(date: Date, calendar: Calendar, context: ModelContext,
                       persist: (() throws -> Void)? = nil,
                       notify: (Saved) async throws -> Void) async throws {
        let saved: Saved
        do {
            saved = try save(date: date, calendar: calendar, context: context, persist: persist)
        } catch {
            WakeUpDiagnostics.log.error("Wake-up journal save failed")
            throw WakeUpUnavailable()
        }
        WakeUpDiagnostics.log.notice("Wake-up journal save confirmed")
        do {
            try await notify(saved)
        } catch {
            // A notification failure cannot undo an already committed journal save.
            WakeUpDiagnostics.log.error("Wake-up confirmation submission failed")
        }
    }

    // Synchronous MainActor transaction: concurrent intent invocations cannot interleave saves.
    static func save(date: Date, calendar: Calendar, context: ModelContext,
                     persist: (() throws -> Void)? = nil) throws -> Saved {
        let day = DateKeys.dayKey(for: date, calendar: calendar)
        var query = FetchDescriptor<DailyEntry>(predicate: #Predicate { $0.dayKey == day })
        query.fetchLimit = 1
        let existing = try context.fetch(query).first
        let entry = existing ?? DailyEntry(date: date, calendar: calendar)
        if !entry.wakeUp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Ensure an unsaved foreground edit is durable before confirming it.
            try (persist ?? { try context.save() })()
            return Saved(day: day, displayTime: entry.wakeUp, timestamp: entry.wakeCapturedAt)
        }
        let old = (entry.wakeUp, entry.wakeCapturedAt, entry.updatedAt, entry.needsCloudSync, entry.manualEditVersionsData)
        if existing == nil { context.insert(entry) }
        let formatter = DateFormatter()
        formatter.calendar = calendar; formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "h:mm a"
        guard ManualJournalEdit.recordEdit("wakeUp", entry: entry) else {
            if existing == nil { context.delete(entry) }
            throw WakeUpUnavailable()
        }
        entry.wakeUp = formatter.string(from: entry.wakeCapturedAt ?? date)
        entry.wakeCapturedAt = entry.wakeCapturedAt ?? date
        entry.updatedAt = date; entry.needsCloudSync = true
        do { try (persist ?? { try context.save() })() }
        catch {
            entry.wakeUp = old.0; entry.wakeCapturedAt = old.1; entry.updatedAt = old.2
            entry.needsCloudSync = old.3; entry.manualEditVersionsData = old.4
            if existing == nil { context.delete(entry) }
            throw error
        }
        return Saved(day: day, displayTime: entry.wakeUp, timestamp: entry.wakeCapturedAt)
    }
}
