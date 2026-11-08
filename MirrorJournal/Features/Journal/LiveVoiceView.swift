import SwiftUI

struct LiveVoiceView: View {
    @Environment(VoiceJournalCoordinator.self) private var voice

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            DayRatingControl()
            JournalRecordButton(isRecording: voice.isActive, isBusy: voice.live.state == .closing || voice.isProcessing || voice.isFinalizing)
            {
                Task { if voice.isActive { await voice.end() } else { await voice.start() } }
            }
            .accessibilityLabel(voice.isActive ? "End conversation" : "Start conversation")
            .accessibilityIdentifier("live-voice-toggle")
            Text(voice.isProcessing ? voice.status : voice.isActive ? voice.live.message : voice.idleMessage)
                .font(.subheadline).foregroundStyle(.secondary)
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
            if voice.captionProjectionIsSourceReview, let review = voice.captionProjectionError {
                Text(review).font(.caption).foregroundStyle(.orange).multilineTextAlignment(.center)
                NavigationLink("Review saved conversation", value: JournalSettingsRoute.supabase).font(.caption)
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
            if let warning = voice.audioRetentionWarning { Text(warning).font(.caption).foregroundStyle(.secondary) }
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
