import Observation
import SwiftUI

/// Short feedback for explicit actions only. Never announces background sync or navigation.
@MainActor @Observable final class AppFeedback {
    enum Message: String {
        case timeSaved = "Time saved on this phone"
        case journalSaved = "Added to your journal on this phone"
        case editUsed = "This time has already been corrected once"
        case readOnlyDay = "Only today and yesterday can be edited"
        case saveFailed = "Couldn’t save. Please try again."
        case scheduleSaved = "Schedule saved"
        case scheduleFailed = "Schedule not saved. Check the status in Settings."
        var success: Bool { self == .timeSaved || self == .journalSaved || self == .scheduleSaved }
    }
    struct Notice: Identifiable { let id = UUID(); let message: Message }
    private(set) var current: Notice?
    func show(_ message: Message) { current = Notice(message: message) }
    func dismiss(id: UUID) { if current?.id == id { current = nil } }
    func clear() { current = nil }
}

struct FeedbackToast: ViewModifier {
    @Environment(AppFeedback.self) private var feedback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let notice = feedback.current {
                HStack(spacing: 8) {
                    Image(systemName: notice.message.success ? "checkmark.circle.fill" : "info.circle")
                        .foregroundStyle(notice.message.success ? Color.green : Color.primary)
                    Text(notice.message.rawValue).font(.callout)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .frame(maxWidth: 350).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 16).padding(.bottom, 72)
                .accessibilityElement(children: .combine).accessibilityIdentifier("action-toast")
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: feedback.current?.id)
        .task(id: feedback.current?.id) {
            guard let notice = feedback.current else { return }
            do { try await Task.sleep(for: .seconds(notice.message.success ? 3 : 6)); try Task.checkCancellation() }
            catch { return }
            feedback.dismiss(id: notice.id)
        }
    }
}
