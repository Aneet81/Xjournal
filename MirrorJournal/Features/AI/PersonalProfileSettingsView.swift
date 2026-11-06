import SwiftUI

struct PersonalProfileSettingsView: View {
    @Environment(PersonalProfileStore.self) private var profile
    @Environment(VoiceJournalCoordinator.self) private var voice
    @State private var error: String?
    private var busy: Bool { voice.isActive || voice.isProcessing }
    private func perform(_ action: () throws -> Void) { do { try action(); error = nil } catch { self.error = error.localizedDescription } }
    var body: some View {
        Form {
            Section {
                Text("A small, incomplete collection of your preferences, routines and goals. Suggestions come from explicit saved journal statements, not a personality assessment. Review and correct them yourself.")
                Text("Stored only on this phone. This profile is not included in Supabase or Google Sheets backup. Your original journal stays unchanged.").font(.caption)
            }
            if let message = profile.accessMessage {
                Section { Text(message)
                    if profile.canAdoptDeviceProfile { Button("Link local profile to this account") { perform { try profile.adoptDeviceProfile() } }.disabled(busy) }
                }
            } else {
                Section {
                    Toggle("Use accepted items in Talk", isOn: Binding(get: { profile.useInTalk }, set: { value in perform { try profile.setUseInTalk(value) } }))
                        .accessibilityIdentifier("profile-use-in-talk")
                    Text("When enabled, up to five accepted statements and their dates may be sent to OpenAI's GPT voice agent at the next Talk. Items needing review are held. Suggestions and dismissed items are never sent by this feature. Recent journal excerpts are separate and may include the same original words.").font(.caption)
                    Text("\(profile.reviewedDays) day snapshots fully scanned. A new journal grows gradually; a week is a starting window, not a complete understanding.").font(.caption)
                    if let progress = profile.progressSummary { Text(progress).font(.caption) }
                    if let held = profile.heldScanSummary { Text(held).font(.caption).foregroundStyle(.secondary) }
                    if let note = profile.processingNote { Text(note).font(.caption).foregroundStyle(.secondary) }
                    Button("Check next completed day") { profile.refresh() }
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
        .onAppear { if !busy { profile.refresh() } }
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
