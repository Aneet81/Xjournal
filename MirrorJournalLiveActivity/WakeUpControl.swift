import AppIntents
import SwiftUI
import WidgetKit

@available(iOS 18.0, *)
struct WakeUpControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: WakeUpControlReceipt.kind, provider: WakeUpValueProvider()) { state in
            ControlWidgetButton(action: LogWakeUpIntent()) {
                switch state {
                case .ready: Label("I’m up", systemImage: "sunrise.fill")
                case .saved: Label("Wake time saved", systemImage: "checkmark.circle.fill")
                case .alreadySaved: Label("Already saved", systemImage: "checkmark.circle")
                }
            }
        }
        .displayName("I’m up")
        .description("Save today’s first wake-up time to your journal.")
    }
}


@available(iOS 18.0, *)
private struct WakeUpValueProvider: ControlValueProvider {
    let previewValue = WakeUpControlReceipt.State.ready

    func currentValue() async throws -> WakeUpControlReceipt.State {
        WakeUpControlReceipt.currentState()
    }
}
