import AppIntents
import SwiftUI
import WidgetKit

@available(iOS 18.0, *)
struct WakeUpControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: WakeUpControlReceipt.kind, provider: WakeUpValueProvider()) { value in
            ControlWidgetButton(action: LogWakeUpIntent()) {
                Label("Sleep / Wake", systemImage: value == .ready ? "clock" : value == .saved ? "checkmark.circle.fill" : "checkmark.circle")
            }
        }
        .displayName("Sleep / Wake")
        .description("Save your first wake or bedtime using your local sleep and wake ranges.")
    }
}

@available(iOS 18.0, *)
private struct WakeUpValueProvider: ControlValueProvider {
    let previewValue = WakeUpControlReceipt.State.ready
    func currentValue() async throws -> WakeUpControlReceipt.State { WakeUpControlReceipt.currentState() }
}
