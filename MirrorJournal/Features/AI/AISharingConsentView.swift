import SwiftUI

struct AISharingConsentView: View {
    @Environment(AISharingConsent.self) private var consent
    @Environment(SupabaseBackup.self) private var backup
    @Environment(VoiceJournalCoordinator.self) private var voice
    @Environment(\.dismiss) private var dismiss
    @State private var analysisTime = Calendar.current.date(bySettingHour: 23, minute: 59, second: 0, of: .now)!
    @AppStorage(HWMTAnalysis.thresholdKey) private var threshold = 1200
    @State private var email = ""
    @State private var code = ""
    var initialMinute: Int? = nil

    var body: some View {
        Form {
            Section("Voice journaling and cloud saving") {
                Text("Supabase saves your journal, both speakers’ conversation text and findings privately in your account. Audio recordings stay on this phone.")
                Text("OpenAI receives live microphone audio for voice chat and relevant conversation, journal and profile text for organization, recall and Health, Wealth, Mood and Time reflections. Scheduled analysis continues with your phone closed. This may include sensitive information and uses paid API credits.")
                Text("Your approval is remembered for this account on this phone. Data already sent cannot be recalled. OpenAI may retain data under its API policies. Microphone access is an iPhone permission.").font(.footnote)
                Link("OpenAI data policies", destination: URL(string: "https://developers.openai.com/api/docs/guides/your-data")!)
                if !backup.enabled && !backup.preview.isEmpty {
                    DisclosureGroup("Existing records included in cloud saving") {
                        Text("\(backup.preview.count) records")
                        if backup.signedIn {
                            ForEach(Array(backup.preview.filter { $0.table == "journal_entries" }.prefix(3)), id: \.identity) { row in
                                if let entry = try? row.decode(JournalBackup.self) {
                                    Text(entry.dayKey).font(.headline)
                                    Text(entry.journal).lineLimit(4)
                                }
                            }
                        }
                    }
                }
                if backup.signedIn {
                    DatePicker("Daily HWMT time", selection: $analysisTime, displayedComponents: .hourAndMinute)
                    Text(TimeZone.current.identifier).font(.caption)
                    Text("After End, \(threshold) new user words can trigger analysis earlier. At the selected time, shorter uploaded conversations are included.").font(.caption)
                    if !backup.enabled && !backup.journalPreviewReady {
                        Text("Existing records could not be previewed yet. Retry before enabling cloud saving.").font(.caption).foregroundStyle(.orange)
                        Button("Retry preview") { backup.preparePreview() }.disabled(backup.isBusy || backup.journalSetupBusy)
                    }
                    if backup.journalWithdrawalPending {
                        Text("Server stop is pending. Reconnect and retry.").foregroundStyle(.orange)
                        Button("Retry stopping AI") { Task { _ = await backup.stopJournalAI() } }
                    } else {
                        Button(consent.journalServicesAccepted ? "Save and finish setup" : "Agree and enable") {
                            Task {
                                let parts = Calendar.current.dateComponents([.hour, .minute], from: analysisTime)
                                if await backup.enableJournalServices(minute: (parts.hour ?? 23) * 60 + (parts.minute ?? 59), threshold: threshold) { dismiss() }
                            }
                        }.accessibilityIdentifier("allow-ai-sharing")
                        .disabled(backup.journalSetupBusy || voice.isActive || voice.isProcessing || (!backup.enabled && !backup.journalPreviewReady))
                    }
                    if consent.allowed || consent.journalServicesAccepted || backup.hwmtSchedule?.hasAIConsent == true {
                        Button("Stop AI and cloud saving", role: .destructive) { Task { _ = await backup.stopJournalAI() } }
                            .accessibilityIdentifier("stop-ai-sharing")
                    }
                    if let status = backup.journalSetupStatus { Text(status).font(.caption) }
                } else {
                    if let approval = consent.registrationApproval {
                        Text("Check your email: " + approval.owner)
                        TextField("Email code (if provided)", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode)
                        Button("Verify code") { Task { await backup.verifyCode(code, email: approval.owner) } }.disabled(code.isEmpty || backup.isBusy)
                        Button("Resend sign-in email") { Task { await backup.sendCode(approval.owner) } }.disabled(backup.isBusy)
                        Button("Change email") { backup.declineRegistration(); code = "" }.disabled(backup.isBusy)
                    } else {
                        if !backup.registrationPreviewReady {
                            Button("Retry preview") { backup.preparePreview() }.disabled(backup.isBusy)
                        } else if backup.preview.isEmpty { Text("No existing records to upload.").font(.caption) }
                        Text("Agree first, then create or sign into your account. Declining keeps your journal on this phone.")
                        TextField("Email", text: $email).textInputAutocapitalization(.never).keyboardType(.emailAddress).autocorrectionDisabled()
                        DatePicker("Daily HWMT time", selection: $analysisTime, displayedComponents: .hourAndMinute)
                        Text(TimeZone.current.identifier).font(.caption)
                        Button("Agree and continue") {
                            Task {
                                let parts = Calendar.current.dateComponents([.hour, .minute], from: analysisTime)
                                await backup.beginRegistration(email: email, minute: (parts.hour ?? 23) * 60 + (parts.minute ?? 59), threshold: threshold)
                            }
                        }.accessibilityIdentifier("allow-ai-sharing")
                        .disabled(!backup.configured || !backup.registrationPreviewReady || !email.contains("@") || backup.isBusy)
                    }
                    Button("Keep local only") { backup.declineRegistration(); dismiss() }
                    Text(backup.status).font(.caption)
                }
            }
            if backup.signedIn { Button("Not now") { dismiss() } }
        }
        .navigationTitle("Journal setup").navigationBarTitleDisplayMode(.inline)
        .task {
            await backup.refreshHWMTBackend()
            let minute = initialMinute ?? backup.hwmtSchedule?.minute_of_day ?? 1439
            analysisTime = Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: .now) ?? .now
            if !backup.enabled { backup.preparePreview() }
        }
    }
}
