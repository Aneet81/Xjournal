import ActivityKit
import Foundation

@MainActor
final class JournalVoiceActivity {
    private var activity: Activity<JournalVoiceAttributes>?
    private var updateTask: Task<Void, Never>?
    private var phase = "Connecting"

    func start(sessionID: String) -> String? {
        end()
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            return "Enable Live Activities for Journal Voice in iPhone Settings to see the Lock Screen panel."
        }
        do {
            phase = "Connecting"
            let new = try Activity.request(
                attributes: JournalVoiceAttributes(sessionID: sessionID, startedAt: .now),
                content: ActivityContent(state: .init(phase: phase), staleDate: nil), pushType: nil)
            activity = new
            let stale = Activity<JournalVoiceAttributes>.activities.filter { $0.id != new.id }
            Task {
                for old in stale {
                    await old.end(nil, dismissalPolicy: .immediate)
                }
            }
            return nil
        } catch { return "Lock Screen panel couldn't start. End the talk and try again." }
    }

    func update(_ value: String) {
        guard value != phase, let activity else { return }
        phase = value
        updateTask?.cancel()
        updateTask = Task {
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            await activity.update(ActivityContent(state: .init(phase: value), staleDate: nil))
        }
    }

    func end() {
        updateTask?.cancel()
        updateTask = nil
        guard let previous = activity else { return }
        activity = nil
        Task { await previous.end(nil, dismissalPolicy: .immediate) }
    }

    static func removeStale() {
        let stale = Activity<JournalVoiceAttributes>.activities
        Task {
            for activity in stale { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }
}
