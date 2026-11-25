import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct JournalVoiceWidgetBundle: WidgetBundle {
    var body: some Widget {
        JournalVoiceWidget()
        if #available(iOS 18.0, *) { WakeUpControl() }
    }
}

struct JournalVoiceWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: JournalVoiceAttributes.self) { context in
            HStack(spacing: 14) {
                Image(systemName: "waveform")
                    .font(.title2.weight(.semibold)).foregroundStyle(.cyan)
                    .frame(width: 42, height: 42)
                    .background(.cyan.opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text("SELF TALK").font(.headline)
                    HStack(spacing: 8) {
                        Text(context.state.phase)
                        Text(context.attributes.startedAt, style: .timer).monospacedDigit()
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button(intent: EndJournalConversationIntent(sessionID: context.attributes.sessionID)) {
                    Label("End", systemImage: "stop.fill")
                        .font(.subheadline.weight(.semibold)).padding(.vertical, 5)
                }
                .buttonStyle(.borderedProminent).tint(.red)
                .accessibilityLabel("End journal conversation")
            }
            .padding(16)
            .activityBackgroundTint(Color(white: 0.08))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: "waveform").foregroundStyle(.cyan) }
                DynamicIslandExpandedRegion(.center) { Text("SELF TALK").font(.headline) }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text(context.state.phase)
                        Text(context.attributes.startedAt, style: .timer).monospacedDigit()
                        Spacer()
                        Button("End", intent: EndJournalConversationIntent(sessionID: context.attributes.sessionID))
                            .tint(.red)
                    }
                }
            } compactLeading: {
                Image(systemName: "waveform").foregroundStyle(.cyan)
            } compactTrailing: {
                Text(context.attributes.startedAt, style: .timer).monospacedDigit().frame(maxWidth: 44)
            } minimal: {
                Image(systemName: "waveform").foregroundStyle(.cyan)
            }
        }
    }
}
