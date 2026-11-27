import Foundation
import AppIntents
import SwiftData
import UserNotifications
import os

import WidgetKit
import SwiftUI

// Older iOS releases use this app-target conformance for background execution.
extension LogWakeUpIntent: ForegroundContinuableIntent {}

@MainActor enum WakeUpLogging {
    static let notificationPrefix = "wake-up."
    struct Saved: Equatable {
        let day: String
        let displayTime: String
        let timestamp: Date?
        let alreadySaved: Bool
        let kind: SleepWakeSchedule.Kind

        var confirmationTitle: String {
            if kind == .sleep { return alreadySaved ? "Sleep time already saved at " + displayTime : "Bedtime saved at " + displayTime }
            return alreadySaved ? "Wake time already saved at " + displayTime : "Woke-up at " + displayTime
        }
    }

    static func install(container: ModelContainer, canAccess: @escaping @MainActor () -> Bool = { false },
                        scope: @escaping @MainActor () -> String? = { nil }) {
        WakeUpBridge.save = { date, calendar in
            guard canAccess() else { throw WakeUpUnavailable() }
            let scope = try captureScope(scope)
            SleepWakeSchedule.activeScope = scope
            let schedule = SleepWakeSchedule.load(scope: scope, defaults: SleepWakeSchedule.sharedDefaults)
            try await record(date: date, calendar: calendar, context: container.mainContext, schedule: schedule) { saved in
                if #available(iOS 18.0, *) {
                    do {
                        try WakeUpControlReceipt.publish(date: date, calendar: calendar, scope: scope, schedule: schedule, alreadySaved: saved.alreadySaved)
                        ControlCenter.shared.reloadControls(ofKind: WakeUpControlReceipt.kind)
                    } catch {
                        WakeUpDiagnostics.log.error("Wake-up control receipt unavailable")
                    }
                }
                guard !WakeUpControlReceipt.quietFocus else { return }
                let center = UNUserNotificationCenter.current()
                let settings = await center.notificationSettings()
                guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                    WakeUpDiagnostics.log.notice("Wake-up confirmation skipped: notifications unauthorized")
                    return
                }
                let content = UNMutableNotificationContent()
                content.title = saved.confirmationTitle
                content.categoryIdentifier = WakeEditor.category
                content.userInfo = ["journalDay": saved.day, "timeKind": saved.kind.rawValue]
                content.sound = .default
                content.interruptionLevel = .active
                try await center.add(UNNotificationRequest(identifier: notificationPrefix + (saved.kind == .sleep ? "sleep." : "") + saved.day, content: content, trigger: nil))
                WakeUpDiagnostics.log.notice("Wake-up confirmation submitted")
            }
        }
    }

    static func captureScope(_ current: () -> String?) throws -> String {
        guard let scope = current() else { throw WakeUpUnavailable() }
        if scope == "device" { return scope }
        guard scope.hasPrefix("account:"), let id = UUID(uuidString: String(scope.dropFirst(8))) else { throw WakeUpUnavailable() }
        return "account:" + id.uuidString
    }

    // The notification dependency is invoked only after the production save returns successfully.
    static func record(date: Date, calendar: Calendar, context: ModelContext,
                       persist: (() throws -> Void)? = nil, schedule: SleepWakeSchedule = .standard,
                       notify: (Saved) async throws -> Void) async throws {
        let saved: Saved
        do {
            saved = try save(date: date, calendar: calendar, context: context, persist: persist, schedule: schedule)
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
                     persist: (() throws -> Void)? = nil, schedule: SleepWakeSchedule = .standard) throws -> Saved {
        guard schedule.isValid else { throw WakeUpUnavailable() }
        let kind = schedule.kind(at: date, calendar: calendar)
        let journalDate = schedule.journalDate(at: date, calendar: calendar)
        let day = DateKeys.dayKey(for: journalDate, calendar: calendar)
        var query = FetchDescriptor<DailyEntry>(predicate: #Predicate { $0.dayKey == day })
        query.fetchLimit = 1
        let existing = try context.fetch(query).first
        let entry = existing ?? DailyEntry(date: journalDate, calendar: calendar)
        let field: ReferenceWritableKeyPath<DailyEntry, String> = kind == .wake ? \.wakeUp : \.bedtime
        let captured: ReferenceWritableKeyPath<DailyEntry, Date?> = kind == .wake ? \.wakeCapturedAt : \.sleepCapturedAt
        if !entry[keyPath: field].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try (persist ?? { try context.save() })()
            return Saved(day: day, displayTime: entry[keyPath: field], timestamp: entry[keyPath: captured], alreadySaved: true, kind: kind)
        }
        let old = (entry[keyPath: field], entry[keyPath: captured], entry.updatedAt, entry.needsCloudSync, entry.manualEditVersionsData)
        if existing == nil { context.insert(entry) }
        let formatter = DateFormatter()
        formatter.calendar = calendar; formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "h:mm a"
        guard ManualJournalEdit.recordEdit(kind == .wake ? "wakeUp" : "bedtime", entry: entry) else {
            if existing == nil { context.delete(entry) }
            throw WakeUpUnavailable()
        }
        entry[keyPath: field] = formatter.string(from: entry[keyPath: captured] ?? date)
        entry[keyPath: captured] = entry[keyPath: captured] ?? date
        entry.updatedAt = date; entry.needsCloudSync = true
        do { try (persist ?? { try context.save() })() }
        catch {
            entry[keyPath: field] = old.0; entry[keyPath: captured] = old.1; entry.updatedAt = old.2
            entry.needsCloudSync = old.3; entry.manualEditVersionsData = old.4
            if existing == nil { context.delete(entry) }
            throw error
        }
        return Saved(day: day, displayTime: entry[keyPath: field], timestamp: entry[keyPath: captured], alreadySaved: false, kind: kind)
    }

}

struct WakeConfirmationFocusFilter: SetFocusFilterIntent {
    static var title: LocalizedStringResource = "Sleep / Wake confirmation"
    @Parameter(title: "Show a checkmark instead of a notification")
    var quiet: Bool?

    var displayRepresentation: DisplayRepresentation { "Sleep / Wake confirmation" }

    func perform() async throws -> some IntentResult {
        WakeUpControlReceipt.quietFocus = quiet == true
        if #available(iOS 18.0, *) {
            ControlCenter.shared.reloadControls(ofKind: WakeUpControlReceipt.kind)
        }
        return .result()
    }
}

@Observable final class WakeEditor: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = WakeEditor()
    static let category = "wake-time"
    var day: String?
    var kind: SleepWakeSchedule.Kind = .wake
    func register() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let edit = UNNotificationAction(identifier: "edit-wake", title: "Edit time", options: [.foreground, .authenticationRequired])
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: [edit], intentIdentifiers: [])])
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let request = response.notification.request
        guard response.actionIdentifier == "edit-wake", request.content.categoryIdentifier == Self.category,
              request.identifier.hasPrefix("wake-up.") else { return }
        let key = String(request.identifier.dropFirst("wake-up.".count))
        await MainActor.run {
            kind = (request.content.userInfo["timeKind"] as? String).flatMap(SleepWakeSchedule.Kind.init(rawValue:)) ?? .wake
            day = request.content.userInfo["journalDay"] as? String ?? key
        }
    }
}

struct WakeTimeEditorView: View {
    let day: String
    let backup: SupabaseBackup
    var kind: SleepWakeSchedule.Kind = .wake
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var time = Date.now
    @State private var ready = false
    @State private var error: String?

    var body: some View {
        VStack {
            Text(kind == .wake ? "Edit wake-up time" : "Edit bedtime").font(.headline)
            Text(day)
            DatePicker(kind == .wake ? "Wake-up time" : "Bedtime", selection: $time, displayedComponents: .hourAndMinute)
            if let error { Text(error) }
            Button("Save") { update(save: true) }.disabled(!ready)
            Button("Cancel") { dismiss() }
        }
        .padding()
        .task(id: day + "." + kind.rawValue) { ready = false; update(save: false) }
    }

    private func update(save: Bool) {
        do {
            let key = day
            let transaction = context
            let query = FetchDescriptor<DailyEntry>(predicate: #Predicate { $0.dayKey == key })
            guard let entry = try transaction.fetch(query).first,
                  let date = DateKeys.date(forDayKey: key) else { throw WakeUpUnavailable() }
            guard DateEditPolicy.isEditable(dayKey: key), (kind == .wake ? entry.wakeEditedAt : entry.sleepEditedAt) == nil else {
                error = "This day’s time is locked."
                ready = false
                return
            }
            if save {
                let value = EntryValueFormatter.timeString(from: time)
                guard ManualJournalEdit.saveTime(value, wake: kind == .wake, entry: entry, save: {
                    do { try transaction.save(); return true } catch { return false }
                }) else { throw WakeUpUnavailable() }
                Task { await backup.sync() }
                dismiss()
            } else {
                time = EntryValueFormatter.time(from: kind == .wake ? entry.wakeUp : entry.bedtime, relativeTo: date)
                ready = true
            }
        } catch { self.error = "Couldn’t access this saved time. Try again." }
    }
}
