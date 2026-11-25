import SwiftData
import SwiftUI

struct LiveVoiceView: View {
    @Environment(VoiceJournalCoordinator.self) private var voice
    @Environment(AISharingConsent.self) private var consent
    @Environment(JournalAppRuntime.self) private var runtime
    @Environment(\.modelContext) private var context
    @State private var showAISharing = false
    #if DEBUG
    @State private var showDemoCleanup = false
    #endif
    @Environment(AppFeedback.self) private var feedback

    static func usesLocalMicrophone(sharingAllowed: Bool, connected: Bool?) -> Bool {
        !sharingAllowed || connected != true
    }

    private var localMode: Bool {
        Self.usesLocalMicrophone(sharingAllowed: consent.allowed, connected: voice.offline.connectionAvailable)
    }
    private var canRecordLocally: Bool { voice.savesTalks && runtime.supabase.offlineRecordingScope != nil }
    private var buttonLabel: String {
        if voice.offline.active { return "Stop recording" }
        if voice.isActive { return "End conversation" }
        return localMode ? "Record on this phone" : "Start conversation"
    }

    private var microphoneStatus: String {
        if voice.isProcessing { return voice.status }
        if voice.isActive { return voice.live.message }
        if !localMode { return voice.idleMessage }
        return canRecordLocally ? "Record on this phone" : "Sign in to record for your journal."
    }

    private func recordLocally() {
        Task {
            guard canRecordLocally, !voice.isActive, !voice.isProcessing else { return }
            await voice.offline.start(context: context, scope: { runtime.supabase.offlineRecordingScope })
        }
    }

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            DayRatingControl()
            JournalRecordButton(isRecording: voice.isActive, isBusy: voice.live.state == .closing || voice.isProcessing || voice.isFinalizing)
            {
                if voice.isActive { Task { await voice.end() } }
                else if localMode { recordLocally() }
                else { Task { await voice.start() } }
            }
            .disabled(!voice.isActive && localMode && !canRecordLocally)
            .accessibilityLabel(buttonLabel)
            .accessibilityIdentifier("live-voice-toggle")
            if !voice.offline.active {
                Text(microphoneStatus)
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if !voice.isActive && !voice.isProcessing {
                if !localMode && canRecordLocally {
                    Button("Record on this phone", action: recordLocally)
                }
                if !consent.allowed && consent.owner != nil && voice.offline.connectionAvailable != false {
                    Button("Enable AI conversations") { showAISharing = true }
                }
            }
            if let message = voice.offline.message {
                Text(message).font(.caption)
            }
            if voice.offline.held && !voice.isActive {
                Button("Retry offline transcription") {
                    Task { await runtime.processOfflineRecordings(retry: true) }
                }
            }
            if voice.turnCapture.enabled || voice.turnCapture.hasRetainedData, let error = voice.turnCapture.localError {
                Text(error).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center)
                if voice.turnCapture.canRetryLocalSave {
                    Button("Retry saving on phone") { voice.turnCapture.retryLocalSave() }.font(.caption)
                }
            }
            if let error = voice.conversationError {
                Text(error).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center)
                if voice.savesTalks { Button("Retry saved conversation") { Task { await voice.recoverPending(explicitRetry: true) } }
                    .font(.caption).disabled(voice.isActive || voice.isProcessing)
                }
            }
            if !voice.recoveryItems.isEmpty {
                DisclosureGroup("Saved audio recovery") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Live captions keep their original speaker labels. Microphone recovery may include speaker echo or misheard words; it cannot guarantee every missing word.").font(.caption)
                            ForEach(voice.recoveryItems) { record in
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(record.stoppedAt ?? .now, style: .date).font(.caption)
                                    Text(record.transcriptWorkflow == true ? record.transcriptStatus : record.pendingChoice != nil ? "Source choice not finished · review and retry" : record.phase == "review" ? "Different transcripts · review needed" : record.phase == "failed" ? "Recovery failed · audio kept" : record.phase == "queued" ? "Recovery queued" : "Audio retained for two-day recovery fallback").font(.caption)
                                    if let text = record.latestText {
                                        DisclosureGroup("Recovered microphone text (speaker uncertain)") { Text(text).textSelection(.enabled) }
                                        DisclosureGroup("Original live captions") { Text(voice.recoveryCaptions(record.id)).textSelection(.enabled) }
                                    }
                                    if record.transcriptWorkflow != true && (record.needsReview || record.phase == "failed") {
                                        DisclosureGroup("Text that Keep existing will retain") { Text(voice.recoveryExistingText(record.id)).textSelection(.enabled) }
                                        Button(record.phase == "failed" ? "Use saved text · missing speech may remain" : "Keep existing text") { Task { await voice.chooseRecovery(record.id, useRecovered: false) } }
                                        if record.needsReview && record.latestText != nil && voice.canChooseRecovered(record.id) {
                                            Button("Use recovered text as my words for this journal") { Task { await voice.chooseRecovery(record.id, useRecovered: true) } }
                                        } else if !voice.canChooseRecovered(record.id) {
                                            Text("Journal already saved. Rerun evidence is retained without changing it.").font(.caption)
                                        }
                                    }
                                    if record.transcriptWorkflow == true {
                                        if record.confirmedOrganizationRevision == nil {
                                            Button("Retry saved conversation") { Task { await voice.recoverPending(explicitRetry: true) } }
                                        }
                                    } else {
                                        Button("Rerun audio recovery") { Task { await voice.retryAudioRecovery(record.id) } }
                                    }
                                }
                                Divider()
                            }
                        }
                    }.frame(maxHeight: 240)
                }
                .font(.caption).disabled(voice.isActive || voice.isProcessing)
            }
            #if DEBUG
            Button("Review demo recordings for deletion") { showDemoCleanup = true }
                .font(.caption).disabled(voice.isActive || voice.isProcessing)
                .sheet(isPresented: $showDemoCleanup) { DemoAudioCleanupView(voice: voice) }
            #endif
            if let warning = voice.audioRetentionWarning { Text(warning).font(.caption).foregroundStyle(.secondary) }
            if let warning = voice.live.lockScreenWarning {
                Text(warning).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            Spacer()
        }
        .padding(24).frame(maxWidth: .infinity)
        .onChange(of: voice.sourceReviewNoticeKey, initial: true) { _, key in
            feedback.showSourceReviewIfNeeded(key: key)
        }
        .sheet(isPresented: $showAISharing) {
            NavigationStack { AISharingConsentView() }
        }
        .navigationTitle("SELF TALK").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            NavigationLink(value: JournalSettingsRoute.settings) {
                Image(systemName: "gearshape")
            }
            .accessibilityLabel("Settings")
        }
    }
}
