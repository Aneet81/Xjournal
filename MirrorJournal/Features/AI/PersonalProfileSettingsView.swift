import SwiftUI

struct PersonalProfileSettingsView: View {
    @Environment(PersonalProfileStore.self) private var profile
    @Environment(VoiceJournalCoordinator.self) private var voice
    @Environment(SupabaseBackup.self) private var backup
    @State private var error: String?
    @State private var automatic: PersonalProfileStore.AutomaticSnapshot?
    private var busy: Bool { voice.isActive || voice.isProcessing }
    private func perform(_ action: () throws -> Void) { do { try action(); error = nil } catch { self.error = error.localizedDescription } }
    var body: some View {
        Form {
            Section {
                Text("A small sample of past journal reports for Talk, plus optional reviewed preferences, routines and goals. This is incomplete context, not a personality assessment. You can correct, dismiss or disable it.")
                Text("Accepted statements, corrections, dismissals and sharing choices join your approved Supabase backup. Scan and timing caches stay on this phone and can be rebuilt. Different local/cloud choices are held, never silently merged. Google Sheets does not include this profile.").font(.caption)
                Text(backup.status).font(.caption)
                if let warning=backup.profileBackupWarning { Text(warning).font(.caption).foregroundStyle(.orange) }
                Button("Back up profile decisions") { Task { await backup.sync() } }.disabled(busy || backup.isBusy || !backup.enabled)
                Button("Restore profile decisions") { Task { await backup.restoreProfileDecisions() } }.disabled(busy || backup.isBusy || !backup.signedIn)
            }
            if let message = profile.accessMessage {
                Section { Text(message)
                    if profile.canAdoptDeviceProfile { Button("Link local profile to this account") { perform { try profile.adoptDeviceProfile() } }.disabled(busy) }
                }
            } else {
                Section("Sleep and wake context") {
                    Text(profile.timingOverview).font(.caption)
                    if let warning=profile.timingWarning {Text(warning).font(.caption).foregroundStyle(.orange)}
                    Text("Shared only when automatic journal context is enabled. This describes dated reports, not a rule for your life, a diagnosis or an end-of-day schedule. Cached only on this phone.").font(.caption)
                    Button("Check next timing sources") {profile.refreshTiming()}.disabled(busy)
                    ForEach(profile.timingExamples) { report in
                        VStack(alignment:.leading) {
                            Text("\(report.source.day) · \(report.kind.rawValue) · \(report.clock.status.rawValue)").font(.caption)
                            Text(report.source.quote).font(.caption).lineLimit(3)
                            Text(report.source.imported ? "Imported journal report; original zone may be unknown" : "Saved journal report; not acoustic proof").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("Automatic past reports") {
                    Toggle("Use automatic journal context in Talk", isOn: Binding(get: { profile.automaticEnabled }, set: { value in perform { try profile.setAutomaticEnabled(value) } }))
                        .accessibilityIdentifier("profile-automatic-context")
                    Text("After seven eligible saved days within the last 28 days, up to five short dated reports may be sent to OpenAI at the next Talk without approval. This samples journal sentences; it does not infer a personality or fully understand your history. Turning this off stops automatic past-report startup context; today's notes and explicitly requested recall remain separate.").font(.caption)
                    if let automatic {
                        Text("\(automatic.eligibleDays) of 7 eligible days available. " + (automatic.ready ? "Automatic context is ready." : "No automatic reports shared yet.")).font(.caption)
                        ForEach(automatic.reports) { report in
                            NavigationLink { AutomaticReportView(report: report) } label: {
                                VStack(alignment: .leading) {
                                    Text(report.statement)
                                    Text(report.day + " · " + report.field.rawValue + (report.dismissed ? " · dismissed" : report.held ? " · source changed; held" : report.correction != nil ? " · corrected by you" : " · past report")).font(.caption)
                                }
                            }
                        }
                    }
                    Text("Corrections and dismissals retain their original source fingerprints and join approved Supabase backup. Changed sources hold corrected reports for review. Older or unavailable controls are retained; this list shows only the current five sampled reports. No extra AI request is made; context adds voice-session input tokens.").font(.caption)
                }.disabled(busy)
                Section {
                    Toggle("Use accepted items in Talk", isOn: Binding(get: { profile.useInTalk }, set: { value in perform { try profile.setUseInTalk(value) } }))
                        .accessibilityIdentifier("profile-use-in-talk")
                    Text("When enabled, up to five accepted statements and their dates may be sent to OpenAI's GPT voice agent at the next Talk. Items needing review are held. Suggestions and dismissed items are excluded. Automatic past reports above use the same correction and dismissal safeguards for matching original sentences.").font(.caption)
                    Text("\(profile.reviewedDays) day snapshots fully scanned. A new journal grows gradually; a week is a starting window, not a complete understanding.").font(.caption)
                    if let progress = profile.progressSummary { Text(progress).font(.caption) }
                    if let held = profile.heldScanSummary { Text(held).font(.caption).foregroundStyle(.secondary) }
                    if let note = profile.processingNote { Text(note).font(.caption).foregroundStyle(.secondary) }
                    Button("Check next completed day") { profile.refresh(); automatic = try? profile.automaticSnapshot() }
                }.disabled(busy)
                ForEach([PersonalProfileStore.Status.suggested, .accepted, .dismissed], id: \.rawValue) { status in
                    Section(status == .suggested ? "Suggestions · review first" : status == .accepted ? "Accepted by you" : "Dismissed · retained for replay safety") {
                        let items = profile.items.filter { $0.status == status }
                        if items.isEmpty { Text("None yet").foregroundStyle(.secondary) }
                        ForEach(items) { item in
                            NavigationLink { ProfileItemView(id: item.id) } label: {
                                VStack(alignment: .leading) {
                                    Text(item.text)
                                    Text(item.kind.rawValue.capitalized + (profile.needsReview(item) ? " · needs review" : "")).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            if busy { Text("Finish Talk and processing before reviewing the profile.") }
            if let message = error ?? profile.warning { Text(message).foregroundStyle(.red) }
        }
        .navigationTitle("Personal profile").navigationBarTitleDisplayMode(.inline)
        .onAppear { if !busy { profile.refresh(); automatic = try? profile.automaticSnapshot() } }
    }
}

private struct ProfileItemView: View {
    @Environment(PersonalProfileStore.self) private var profile
    @Environment(VoiceJournalCoordinator.self) private var voice
    let id: String
    @State private var text = ""
    @State private var revision: Int?
    @State private var error: String?
    private var item: PersonalProfileStore.Item? { profile.items.first { $0.id == id } }
    private var busy: Bool { voice.isActive || voice.isProcessing }
    private func perform(_ action: () throws -> Void) {
        do { try action(); error = nil; revision = item?.revision } catch { self.error = error.localizedDescription }
    }
    var body: some View {
        Form {
            if let item {
                Section("Your statement") {
                    TextEditor(text: $text).frame(minHeight: 100).disabled(busy)
                    Text("\(item.kind.rawValue.capitalized) · \(item.status.rawValue). Changes here never rewrite the journal.").font(.caption)
                    if profile.needsReview(item) { Text("Review required: a source changed, or another statement in this category may differ. This is a broad review flag, not proof of a contradiction.").foregroundStyle(.orange) }
                    if item.status == .dismissed {
                        Button("Restore as suggestion") { perform { try profile.restoreSuggestion(id, expectedRevision: revision ?? -1) } }
                    } else {
                        Button("Accept / keep alongside other statements") { perform { try profile.confirm(id, expectedRevision: revision ?? -1, text: text) } }
                        Button("Dismiss", role: .destructive) { perform { try profile.dismiss(id, expectedRevision: revision ?? -1) } }
                    }
                    if revision != item.revision {
                        Text("Sources or review state changed. Your draft is preserved. Read the latest evidence below.")
                        Button("I have reviewed the latest sources") { revision = item.revision; error = nil }
                    }
                }.disabled(busy)
                Section("Original evidence · not an automatic truth claim") {
                    ForEach(item.sources) { source in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(source.day) · \(source.field.rawValue) · \(source.status.rawValue)\(source.active ? "" : " · historical link")").font(.caption)
                            Text(source.quote)
                            Text(source.receiptProofs.isEmpty ? "Saved journal field; no matched voice receipt." : "Matched completed user-text receipt. Not proof of acoustic accuracy.").font(.caption).foregroundStyle(.secondary)
                            if source.status != .current, let current = profile.currentField(source) { Text("Current field:").font(.caption); Text(current) }
                        }.padding(.vertical, 4)
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            } else { Text(profile.accessMessage ?? "Item unavailable. Existing profile is preserved.") }
        }
        .navigationTitle("Review statement").navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if !busy { do { try profile.revalidate() } catch { self.error = error.localizedDescription } }
            if revision == nil, let item { text = item.text; revision = item.revision }
        }
    }
}

private struct AutomaticReportView: View {
    @Environment(PersonalProfileStore.self) private var profile
    @Environment(VoiceJournalCoordinator.self) private var voice
    @State var report: PersonalProfileStore.AutomaticReport
    @State private var text = ""
    @State private var error: String?
    private func update(correction: String? = nil, dismissed: Bool = false) {
        do {
            try profile.updateAutomatic(report, correction: correction, dismissed: dismissed)
            if let latest = try profile.automaticSnapshot().reports.first(where: { $0.id == report.id }) { report = latest }
            error = nil
        } catch { self.error = error.localizedDescription }
    }
    var body: some View {
        Form {
            Section("Past report · not an established current fact") {
                Text(report.day + " · " + report.field.rawValue)
                Text(report.quote)
                Text(report.matchedReceipt ? "Matched completed user-text receipt; not proof of acoustic accuracy." : "Saved journal text without a matched voice receipt.").font(.caption)
                if report.held { Text("Source changed. This report is held from Talk until you review and explicitly keep or correct it.").foregroundStyle(.orange) }
            }
            Section("Correct or exclude from startup context") {
                TextEditor(text: $text).frame(minHeight: 100)
                Button("Use my correction") { update(correction: text) }
                Button("Use the current original report") { update() }
                Button("Dismiss this source", role: .destructive) { update(correction: report.correction, dismissed: true) }
                Text("Changes never rewrite your journal. Dismissal applies to this date and field, including later sampled wording. Explicit recall of the journal remains available.").font(.caption)
            }.disabled(voice.isActive || voice.isProcessing)
            if let error { Text(error).foregroundStyle(.red) }
        }.navigationTitle("Automatic context")
        .onAppear { text = report.statement }
    }
}
