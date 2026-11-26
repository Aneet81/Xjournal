import AppIntents
import Foundation
import os

enum WakeUpDiagnostics {
    static let log = Logger(subsystem: "com.aneet.mirrorjournal", category: "WakeUpControl")
}

@MainActor enum WakeUpBridge {
    static var scope: (() -> String?)?
    static var save: ((Date, Calendar) async throws -> Void)?
}

struct LogWakeUpIntent: AppIntent {
    static var title: LocalizedStringResource = "Sleep / Wake"
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @MainActor func perform() async throws -> some IntentResult {
        let firedAt = Date()
        let calendar = Calendar.current
        WakeUpDiagnostics.log.notice("Wake-up intent started")
        guard let save = WakeUpBridge.save else {
            WakeUpDiagnostics.log.error("Wake-up storage binding unavailable")
            throw WakeUpUnavailable()
        }
        try await save(firedAt, calendar)
        return .result()
    }
}

struct WakeUpUnavailable: LocalizedError {
    var errorDescription: String? { "Sleep or wake time could not be saved. Open Xjournal when unlocked to check storage." }
}

// Only local schedule preferences and a content-free control receipt are shared with the extension.
struct SleepWakeSchedule: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case wake, sleep }
    var wakeMinute = 180
    var sleepMinute = 1200
    static let standard = SleepWakeSchedule()
    var isValid: Bool { (0..<1440).contains(wakeMinute) && (0..<1440).contains(sleepMinute) && wakeMinute != sleepMinute }
    func kind(at date: Date, calendar: Calendar) -> Kind {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        let wake = wakeMinute < sleepMinute ? (wakeMinute..<sleepMinute).contains(minute)
            : minute >= wakeMinute || minute < sleepMinute
        return wake ? .wake : .sleep
    }
    func journalDate(at date: Date, calendar: Calendar) -> Date {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        if kind(at: date, calendar: calendar) == .sleep, sleepMinute > wakeMinute, minute < wakeMinute {
            return calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: date)) ?? date
        }
        return date
    }
    static var sharedDefaults: UserDefaults? { UserDefaults(suiteName: "group.com.aneet.mirrorjournal.wakeup") }
    static func load(scope: String, defaults: UserDefaults?) -> Self {
        guard let data = defaults?.data(forKey: "sleepWake.schedule." + scope),
              let result = try? JSONDecoder().decode(Self.self, from: data), result.isValid else { return .standard }
        return result
    }
    func save(scope: String, defaults: UserDefaults?) throws {
        guard isValid, let defaults else { throw WakeUpUnavailable() }
        let data = try JSONEncoder().encode(self)
        defaults.set(data, forKey: "sleepWake.schedule." + scope)
        guard defaults.data(forKey: "sleepWake.schedule." + scope) == data else { throw WakeUpUnavailable() }
    }
    static var activeScope: String? {
        get { sharedDefaults?.string(forKey: "sleepWake.activeScope") }
        set { sharedDefaults?.set(newValue, forKey: "sleepWake.activeScope") }
    }
}

enum WakeUpControlReceipt {
    static let kind = "com.aneet.mirrorjournal.wake-up"
    private static let group = "group.com.aneet.mirrorjournal.wakeup"
    static var quietFocus: Bool {
        get { UserDefaults(suiteName: group)?.bool(forKey: "wakeQuietFocus") ?? false }
        set { UserDefaults(suiteName: group)?.set(newValue, forKey: "wakeQuietFocus") }
    }
    static func dayStamp(for date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.era, .year, .month, .day], from: date)
        return [parts.era, parts.year, parts.month, parts.day].map { $0.map(String.init) ?? "-" }.joined(separator: "/")
    }
    enum State: Equatable { case ready, saved, alreadySaved }
    struct Receipt: Codable { let scope: String; let day: String; let kind: SleepWakeSchedule.Kind; let repeated: Bool }
    static func currentState(date: Date = .now, calendar: Calendar = .current) -> State {
        guard let scope = SleepWakeSchedule.activeScope else { return .ready }
        let schedule = SleepWakeSchedule.load(scope: scope, defaults: SleepWakeSchedule.sharedDefaults)
        let kind = schedule.kind(at: date, calendar: calendar)
        let state = url(kind).flatMap { try? Data(contentsOf: $0) }.map {
            state(for: $0, date: date, calendar: calendar, scope: scope, schedule: schedule)
        } ?? .ready
        return state
    }
    static func state(for data: Data, date: Date, calendar: Calendar, scope: String, schedule: SleepWakeSchedule) -> State {
        guard let receipt = try? JSONDecoder().decode(Receipt.self, from: data), receipt.scope == scope,
              receipt.kind == schedule.kind(at: date, calendar: calendar),
              receipt.day == dayStamp(for: schedule.journalDate(at: date, calendar: calendar), calendar: calendar) else { return .ready }
        return receipt.repeated ? .alreadySaved : .saved
    }
    static func publish(date: Date, calendar: Calendar, scope: String, schedule: SleepWakeSchedule, alreadySaved: Bool) throws {
        let kind = schedule.kind(at: date, calendar: calendar)
        guard let url = url(kind) else { throw WakeUpUnavailable() }
        let receipt = Receipt(scope: scope, day: dayStamp(for: schedule.journalDate(at: date, calendar: calendar), calendar: calendar), kind: kind, repeated: alreadySaved)
        try JSONEncoder().encode(receipt).write(to: url, options: .atomic)
    }
    private static func url(_ kind: SleepWakeSchedule.Kind) -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("time-receipt-" + kind.rawValue)
    }
}
