import SwiftUI

struct AIUsageSettingsView: View {
    @Environment(VoiceJournalCoordinator.self) private var voice
    @AppStorage(HWMTAnalysis.thresholdKey) private var hwmtThreshold = 1200
    @AppStorage(HWMTAnalysis.enabledKey) private var hwmtEnabled = true
    @Environment(AppFeedback.self) private var feedback
    @Environment(SupabaseBackup.self) private var backup
    @State private var analysisTime = Calendar.current.date(bySettingHour: 23, minute: 59, second: 0, of: .now)!
    @State private var serverEnabled = true
    @State private var savesSchedule = false
    @State private var reviewServerConsent = false
    @State private var snapshot: AIUsageLedger.Snapshot?
    var body: some View {
        Form {
            Section("Conversation HWMT") {
                if backup.hwmtSchedule?.managed != true { Toggle("Analyze new conversation evidence", isOn: $hwmtEnabled) }
                Stepper("Minimum: \(hwmtThreshold) user words", value: $hwmtThreshold, in: 1200...20000, step: 100)
                Text("Only new user speech counts. Analysis waits for the actual End, then uses both speakers’ complete dialogue when it fits the model. Save a server schedule below to process shorter saved conversations automatically at your chosen time. Each batch uses OpenAI; retries can incur another charge.")
                    .font(.caption).foregroundStyle(.secondary)
                Text(voice.hwmt.status).font(.caption)
                if backup.hwmtSchedule?.managed != true { Button("Retry pending HWMT · uses OpenAI") { Task { await voice.hwmt.pump(explicitRetry: true) } }
                    .disabled(voice.hwmt.isRunning || !hwmtEnabled) }
            }
            Section("Automatic HWMT time") {
                Toggle("Run on server", isOn: $serverEnabled)
                Text("Server permission is separate from this phone. Disabling and saving withdraws it only after the server confirms; offline changes cannot stop an existing server job.").font(.caption).foregroundStyle(.secondary)
                DatePicker("Daily analysis", selection: $analysisTime, displayedComponents: .hourAndMinute)
                    .accessibilityIdentifier("hwmt-server-time")
                Text("Runs automatically using conversations saved to your account, even with the app closed. After End, the word threshold still applies; at this time, shorter saved conversations are included. Network or server delays may shift completion. Uses OpenAI API credits.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Time zone: " + (backup.hwmtSchedule?.time_zone ?? TimeZone.current.identifier)).font(.caption).foregroundStyle(.secondary)
                Text(backup.hwmtScheduleStatus).font(.caption).foregroundStyle(.secondary)
                Button(savesSchedule ? "Saving…" : "Save schedule") {
                    if serverEnabled && backup.hwmtSchedule?.hasAIConsent != true { reviewServerConsent = true }
                    else { saveSchedule(allow: serverEnabled) }
                }.disabled(savesSchedule || (serverEnabled && (voice.hwmt.isRunning || voice.isActive || voice.isProcessing)))
                .accessibilityIdentifier("save-hwmt-server-schedule")
            }
            if let snapshot {
                if let warning = snapshot.warning { Text(warning).foregroundStyle(.red) }
                Section("Recorded on this phone") {
                    LabeledContent("Attempts") { Text("\(snapshot.records.count)").accessibilityIdentifier("usage-attempt-count") }
                    LabeledContent("Reported voice minutes", value: String(format: "%.2f", snapshot.reportedVoiceSeconds / 60))
                    LabeledContent("Reported input tokens", value: "\(snapshot.inputTokens)")
                    LabeledContent("Reported output tokens", value: "\(snapshot.outputTokens)")
                    LabeledContent("Cached input subset", value: "\(snapshot.cachedInputTokens)")
                    LabeledContent("Reasoning output subset", value: "\(snapshot.reasoningOutputTokens)")
                    if snapshot.conflictingReceipts > 0 {
                        LabeledContent("Conflicting usage receipts", value: "\(snapshot.conflictingReceipts)")
                        Text("Conflicting provider counts are excluded from token totals; inspect the provider dashboard.").foregroundStyle(.red)
                    }
                    LabeledContent("Incomplete usage", value: "\(snapshot.incompleteCount) attempts")
                    Text("Only usage reported to this app is counted. Repeated provider receipts count once when their counts agree. Cached tokens are part of input; reasoning tokens are part of output. Missing usage is unknown, not zero.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Recent attempts") {
                    if snapshot.records.isEmpty { Text("No usage recorded yet.").foregroundStyle(.secondary) }
                    ForEach(Array(snapshot.records.suffix(20).reversed())) { row in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(title(row.operation)).font(.headline)
                            Text(row.model.rawValue + " · " + outcome(row)).font(.subheadline)
                            Text(row.startedAt.formatted(date: .abbreviated, time: .shortened) + " · " + String(row.id.uuidString.prefix(8))).font(.caption)
                            Text(String(format: "Observed elapsed: %.1f s", row.observedDuration) + (row.durationIsFinal ? "" : " (partial)"))
                            if row.operation == .voice {
                                Text(row.reportedVoiceSeconds.map { String(format: "Provider: %.1f s", $0) + (row.voiceUsageIsFinal ? " (final)" : " (partial)") } ?? "Provider voice usage unknown")
                            } else {
                                Text("Input: " + (row.tokens?.input.map(String.init) ?? "unknown") + " · Output: " + (row.tokens?.output.map(String.init) ?? "unknown"))
                            }
                        }.font(.caption).padding(.vertical, 3)
                    }
                }
            } else { ProgressView() }
            Section {
                Text("Local elapsed time is not billable voice duration. API completion does not mean journal saving succeeded. This history starts with this build and does not include other devices, apps or unreported provider usage. It is not an invoice or spending limit.")
                Link("OpenAI usage dashboard", destination: URL(string: "https://platform.openai.com/usage")!)
                Link("Current OpenAI pricing", destination: URL(string: "https://developers.openai.com/api/docs/pricing")!)
            }.font(.footnote)
        }
        .alert("Allow scheduled OpenAI sharing?", isPresented: $reviewServerConsent) {
            Button("Allow OpenAI and save") { saveSchedule(allow: true) }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Supabase will send your saved User/Assistant dialogue and prior HWMT findings to OpenAI for Health, Wealth, Mood and Time analysis, even with this phone closed. This can include sensitive personal information. No audio is sent by this runner. Disable and save to stop future server sharing; this cannot recall already-sent data. Uses paid API credits. OpenAI may retain data under its API data policies.")
        }
        .modifier(FeedbackToast())
        .navigationTitle("AI usage").navigationBarTitleDisplayMode(.inline)
        .task {
            await refresh(); await backup.refreshHWMTBackend()
            if let schedule = backup.hwmtSchedule {
                serverEnabled = schedule.enabled
                analysisTime = Calendar.current.date(bySettingHour: schedule.minute_of_day / 60, minute: schedule.minute_of_day % 60, second: 0, of: .now) ?? .now
            }
        }
        .toolbar { Button("Refresh") { Task { await refresh() } } }
    }
    private func saveSchedule(allow: Bool) {
        savesSchedule = true
        Task {
            let parts = Calendar.current.dateComponents([.hour, .minute], from: analysisTime)
            let saved = await backup.saveHWMTSchedule(enabled: allow, minute: (parts.hour ?? 23) * 60 + (parts.minute ?? 59), threshold: hwmtThreshold, consentVersion: allow ? AISharingConsent.version : nil)
            feedback.show(saved ? .scheduleSaved : .scheduleFailed)
            savesSchedule = false
        }
    }
    private func refresh() async { snapshot = await AIUsageLedger.shared.snapshot() }
    private func outcome(_ row: AIUsageLedger.Record) -> String {
        switch row.outcome {
        case .inFlight: "In progress"
        case .completed: row.operation == .voice ? "Session ended" : "API completed"
        case .incomplete: "Provider response incomplete"
        case .refused: "Provider declined"
        case .failed: "Request failed"
        case .httpError: "Provider request error"
        case .transportError: "Connection error"
        case .invalidResponse: "Unreadable provider response"
        case .cancelled: "Cancelled"
        case .interrupted: "Interrupted; end unknown"
        }
    }
    private func title(_ operation: AIUsageLedger.Operation) -> String {
        switch operation {
        case .voice: "Voice talk"
        case .organization: "Journal organization"
        case .reflection: "Daily reflection"
        case .dayMemoryEvidence: "Day-memory evidence"
        case .legacyOrganization: "Legacy organization"
        }
    }
}
