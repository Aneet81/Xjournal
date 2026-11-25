import AppIntents
import SwiftUI
import WidgetKit

@available(iOS 18.0, *)
struct WakeUpControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: WakeUpControlReceipt.kind, provider: WakeUpValueProvider()) { saved in
            ControlWidgetButton(action: LogWakeUpIntent(editDay: saved ? Date.now.ISO8601Format(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()) : nil)) {
                Label(saved ? "Edit time" : "I’m up", systemImage: saved ? "checkmark.circle.fill" : "sunrise.fill")
            }
        }
        .displayName("I’m up")
        .description("Save today’s first wake-up time to your journal.")
    }
}


@available(iOS 18.0, *)
private struct WakeUpValueProvider: ControlValueProvider {
    let previewValue = false

    func currentValue() async throws -> Bool {
        WakeUpControlReceipt.quietFocus && WakeUpControlReceipt.isSavedToday()
    }
}
