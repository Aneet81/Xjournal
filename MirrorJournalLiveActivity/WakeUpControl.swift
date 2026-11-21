import AppIntents
import SwiftUI
import WidgetKit

@available(iOS 18.0, *)
struct WakeUpControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.aneet.mirrorjournal.wake-up") {
            ControlWidgetButton(action: LogWakeUpIntent()) {
                Label("I’m up", systemImage: "sunrise.fill")
            }
        }
        .displayName("I’m up")
        .description("Save today’s first wake-up time to your journal.")
    }
}
