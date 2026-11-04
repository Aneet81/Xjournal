import SwiftUI

struct LiveVoiceView: View {
    @Environment(VoiceJournalCoordinator.self) private var voice

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            JournalRecordButton(isRecording: voice.isActive, isBusy: voice.live.state == .closing || voice.isProcessing || voice.isFinalizing)
            {
                Task { if voice.isActive { await voice.end() } else { await voice.start() } }
            }
            .accessibilityLabel(voice.isActive ? "End conversation" : "Start conversation")
            .accessibilityIdentifier("live-voice-toggle")
            Text(voice.isProcessing ? voice.status : voice.isActive ? voice.live.message : "Let’s talk")
                .font(.subheadline).foregroundStyle(.secondary)
            if voice.turnCapture.enabled, let error = voice.turnCapture.localError {
                Text(error).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center)
                if voice.turnCapture.canRetryLocalSave {
                    Button("Retry saving on phone") { voice.turnCapture.retryLocalSave() }.font(.caption)
                }
            }
            if let error = voice.error {
                Text(error).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center)
                if voice.savesTalks { Button("Retry saved conversation") { Task { await voice.recoverPending(explicitRetry: true) } }
                    .font(.caption).disabled(voice.isActive || voice.isProcessing)
                }
            }
            if let warning = voice.live.lockScreenWarning {
                Text(warning).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Spacer()
        }
        .padding(24).frame(maxWidth: .infinity)
        .navigationTitle("Journal Voice").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            NavigationLink(value: JournalSettingsRoute.settings) {
                Image(systemName: "gearshape")
            }
            .accessibilityLabel("Settings")
        }
    }
}
