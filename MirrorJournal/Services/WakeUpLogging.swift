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
    struct Saved: Equatable { let day: String; let displayTime: String; let timestamp: Date? }

    static func install(container: ModelContainer, canAccess: @escaping @MainActor () -> Bool = { false }) {
        WakeUpBridge.edit = { intent, day in
            guard canAccess() else { throw WakeUpUnavailable() }
            try await intent.requestToContinueInForeground()
            guard canAccess() else { throw WakeUpUnavailable() }
            WakeEditor.shared.day = day
        }
        WakeUpBridge.save = { date, calendar in
            guard canAccess() else { throw WakeUpUnavailable() }
            try await record(date: date, calendar: calendar, context: container.mainContext) { saved in
                if WakeUpControlReceipt.quietFocus, #available(iOS 18.0, *) {
                    do {
                        try WakeUpControlReceipt.publish(date: date, calendar: calendar)
                        ControlCenter.shared.reloadControls(ofKind: WakeUpControlReceipt.kind)
                        Task {
                            do { try await Task.sleep(for: .seconds(WakeUpControlReceipt.confirmationSeconds)) } catch { return }
                            ControlCenter.shared.reloadControls(ofKind: WakeUpControlReceipt.kind)
                        }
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
                content.title = "Woke-up at \(saved.displayTime)"
                content.categoryIdentifier = WakeEditor.category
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

struct WakeConfirmationFocusFilter: SetFocusFilterIntent {
    static var title: LocalizedStringResource = "Wake-up confirmation"
    @Parameter(title: "Show a checkmark instead of a notification")
    var quiet: Bool?

    var displayRepresentation: DisplayRepresentation { "Wake-up confirmation" }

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
        await MainActor.run { day = key }
    }
}

struct WakeTimeEditorView: View {
    let day: String
    let backup: SupabaseBackup
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var time = Date.now
    @State private var ready = false
    @State private var error: String?

    var body: some View {
        VStack {
            Text("Edit wake-up time").font(.headline)
            Text(day)
            DatePicker("Wake-up time", selection: $time, displayedComponents: .hourAndMinute)
            if let error { Text(error) }
            Button("Save") { update(save: true) }.disabled(!ready)
            Button("Cancel") { dismiss() }
        }
        .padding()
        .task(id: day) { update(save: false) }
    }

    private func update(save: Bool) {
        do {
            let key = day
            let transaction = context
            let query = FetchDescriptor<DailyEntry>(predicate: #Predicate { $0.dayKey == key })
            guard let entry = try transaction.fetch(query).first,
                  let date = DateKeys.date(forDayKey: key) else { throw WakeUpUnavailable() }
            guard DateEditPolicy.isEditable(dayKey: key), entry.wakeEditedAt == nil else {
                error = "This day’s wake-up time is locked."
                ready = false
                return
            }
            if save {
                let value = EntryValueFormatter.timeString(from: time)
                guard ManualJournalEdit.saveTime(value, wake: true, entry: entry, save: {
                    do { try transaction.save(); return true } catch { return false }
                }) else { throw WakeUpUnavailable() }
                Task { await backup.sync() }
                dismiss()
            } else {
                time = EntryValueFormatter.time(from: entry.wakeUp, relativeTo: date)
                ready = true
            }
        } catch { self.error = "Couldn’t access this wake-up time. Try again." }
    }
}
