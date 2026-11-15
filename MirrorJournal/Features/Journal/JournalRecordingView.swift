import SwiftData
import SwiftUI

@available(iOS 26.0, *)
struct JournalRecordingView: View {
    let entry: DailyEntry
    @Bindable var draft: JournalRecordingDraft
    let onClose: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Environment(JournalPersistence.self) private var persistence
    @Environment(CloudSyncCoordinator.self) private var cloud
    @State private var recorder = NativeJournalRecorder()
    @State private var organization: JournalOrganization?
    @State private var isOrganizing = false
    @State private var error: String?
    @State private var isApplying = false
    @State private var didAutoStart = false
    @State private var isRecovering = false
    @State private var recoveredWords: String?
    @State private var recoveryTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 12) {
                JournalRecordButton(isRecording: recorder.isRecording, isBusy: recorder.isBusy || isOrganizing || isRecovering) {
                    Task {
                        if recorder.isRecording {
                            await recorder.stop()
                            if recorder.error == nil, !draft.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                await organize()
                            }
                        } else { await record() }
                    }
                }
                .disabled(draft.applied)
                .accessibilityIdentifier("recording-toggle")
                if recorder.isRecording {
                    Button(recorder.isPaused ? "Resume" : "Pause") { recorder.pauseOrResume() }
                        .font(.caption).frame(minHeight: 44).disabled(recorder.isBusy)
                } else {
                    Text(isOrganizing ? "Organizing…" : recorder.isBusy ? recorder.status : "")
                        .font(.caption).foregroundStyle(.secondary).frame(minHeight: 44)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity).frame(minHeight: 200)

            if recorder.isRecording {
                Text(draft.transcript.isEmpty ? "Listening…" : draft.transcript)
                    .foregroundStyle(draft.transcript.isEmpty ? Color.secondary : Color.primary)
                    .frame(maxWidth: .infinity, minHeight: 220, alignment: .topLeading)
                    .padding(5)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityIdentifier("live-transcript")
            } else {
                TextEditor(text: $draft.transcript)
                    .frame(height: 300)
                    .scrollContentBackground(.hidden)
                    .padding(5)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    .disabled(recorder.isBusy || isOrganizing || isRecovering || draft.applied)
                    .accessibilityIdentifier("recording-transcript")
                if organization == nil, !draft.transcript.isEmpty {
                  HStack {
                    Button("Organize") { Task { await organize() } }
                        .disabled(recorder.isBusy || isOrganizing || isRecovering || draft.applied)
                    Spacer()
                    Button("Keep as journal") { organization = .empty; saveProposal() }
                        .accessibilityIdentifier("keep-as-journal")
                        .disabled(recorder.isBusy || isOrganizing || isRecovering || draft.applied)
                  }.font(.caption)
                }
                if organization != nil {
                    DisclosureGroup("Review") {
                        ForEach(OrganizationField.allCases) { field in
                            VStack(alignment: .leading) {
                                Text(field.title).font(.headline)
                                TextField("Not mentioned", text: binding(field), axis: .vertical)
                                    .lineLimit(1...5)
                                if field.isScalar, !field.current(entry).isEmpty {
                                    Text("Replaces: \(field.current(entry))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                if entry.updatedAt != draft.baselineUpdatedAt {
                    Section("The saved day changed") {
                        Text(entry.labeledText).textSelection(.enabled)
                        Button("Use latest version") {
                            draft.baselineUpdatedAt = entry.updatedAt
                            persistence.save(context)
                        }
                    }
                }
                if !entry.labeledText.isEmpty {
                    Section {
                        DisclosureGroup("Saved today") { Text(entry.labeledText).textSelection(.enabled) }
                    }
                }
                if !draft.audioNames.isEmpty {
                    Section {
                      DisclosureGroup("Audio backup") {
                        Button("Recover words", systemImage: "arrow.clockwise") {
                            recoveryTask = Task { await recoverAudio() }
                        }
                        .disabled(recorder.isRecording || recorder.isBusy || isOrganizing || isRecovering || draft.applied)
                        if isRecovering {
                            ProgressView("Recovering…")
                            Button("Cancel recovery") { recoveryTask?.cancel() }
                        }
                        ForEach(draft.audioNames, id: \.self) { name in
                            ShareLink("Export recording", item: NativeJournalRecorder.audioDirectory.appending(path: name))
                        }
                      }
                    }
                }
                if let recoveredWords {
                    Section("Review recovered words") {
                        Text(recoveredWords).textSelection(.enabled)
                        Text("Replaces draft edits. Saved entries stay unchanged until Done.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Replace draft") {
                            draft.transcript = recoveredWords
                            organization = nil
                            draft.proposal = nil
                            if persistence.save(context) { self.recoveredWords = nil }
                        }
                        Button("Keep original words") { self.recoveredWords = nil }
                    }
                }
                HStack {
                    Button("Keep draft") { if persistence.save(context) { onClose() } }
                        .disabled(recorder.isRecording || recorder.isBusy || isOrganizing || isRecovering)
                    Spacer()
                    Button("Done") { apply() }
                        .buttonStyle(.borderedProminent)
                        .disabled(organization == nil || recorder.isRecording || recorder.isBusy || isOrganizing || isRecovering || isApplying || draft.applied)
                }
            }
            if let message = error ?? recorder.error { Text(message).font(.caption).foregroundStyle(.red) }
        }
            .accessibilityIdentifier("recording-workflow")
            .task {
                organization = draft.proposal.flatMap { try? JSONDecoder().decode(JournalOrganization.self, from: $0) }
                guard !didAutoStart else { return }
                didAutoStart = true
#if DEBUG && targetEnvironment(simulator)
                // Isolated offline UI tests do not activate a real microphone.
                if ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"] != nil { return }
#endif
                await record()
            }
            .onChange(of: draft.transcript) { _, _ in
                // Invalidate cached AI output whenever words change; never silently reuse it.
                organization = nil
                draft.proposal = nil
                persistence.save(context)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    recoveryTask?.cancel()
                    Task {
                        if recorder.isRecording { await recorder.stop() }
                        else if recorder.isBusy { await recorder.cancel() }
                        persistence.save(context)
                    }
                }
            }
            .onDisappear {
                recoveryTask?.cancel()
                Task {
                    if recorder.isRecording { await recorder.stop() }
                    else { await recorder.cancel() }
                }
            }
    }

    private func binding(_ field: OrganizationField) -> Binding<String> {
        Binding(get: { organization?[keyPath: field.path]?.value ?? "" }, set: { value in
            organization?[keyPath: field.path] = value.isEmpty ? nil : .init(value: value, evidence: organization?[keyPath: field.path]?.evidence ?? "")
            saveProposal()
        })
    }

    private func record() async {
        recoveredWords = nil
        let name = "\(draft.id.uuidString)-\(UUID().uuidString).caf"
        draft.audioNames.append(name)
        guard persistence.save(context) else { return }
        let baseline = draft.transcript
        await recorder.start(audioName: name) { text in
            draft.transcript = baseline.isEmpty ? text : baseline + "\n" + text
            persistence.save(context)
        }
        // Failed startup must not leave a nonexistent backup blocking recovery.
        if !FileManager.default.fileExists(atPath: NativeJournalRecorder.audioDirectory.appending(path: name).path) {
            draft.audioNames.removeAll { $0 == name }
            persistence.save(context)
        }
    }

    private func recoverAudio() async {
        guard !isRecovering, !recorder.isRecording, !recorder.isBusy, !isOrganizing, !draft.applied else { return }
        isRecovering = true
        error = nil
        recoveredWords = nil
        defer { isRecovering = false }
        do {
            let text = try await SavedAudioTranscriber.recover(names: draft.audioNames, directory: NativeJournalRecorder.audioDirectory)
            try Task.checkCancellation()
            recoveredWords = text
        } catch is CancellationError {
            // Cancellation is not a failed save; the original draft is untouched.
        } catch { self.error = "\(error.localizedDescription) Your original words and audio are kept." }
    }

    private func organize() async {
        guard !isOrganizing, !recorder.isRecording, !recorder.isBusy, !draft.applied else { return }
        guard persistence.save(context) else { return }
        isOrganizing = true
        error = nil
        defer { isOrganizing = false }
        do {
            guard let key = try AIRequestGateway.credential(), !key.isEmpty else {
                throw JournalRecordingError.message("Add your OpenAI key in AI Findings. Your draft is kept.")
            }
            let original = draft.transcript
            let result = try await JournalCategorizer.organize(original, apiKey: key)
            guard draft.transcript == original, !draft.applied else { return }
            organization = result
            saveProposal()
        } catch { self.error = error.localizedDescription }
    }

    private func saveProposal() {
        draft.proposal = organization.flatMap { try? JSONEncoder().encode($0) }
        persistence.save(context)
    }

    private func apply() {
        guard !isApplying, let organization else { return }
        isApplying = true
        defer { isApplying = false }
        do {
            try JournalRecordingCommit.apply(draft, organization: organization, to: entry, context: context)
            Task { await cloud.syncPending(context, persistence: persistence) }
            onClose()
        } catch { self.error = error.localizedDescription }
    }
}

private enum OrganizationField: String, CaseIterable, Identifiable {
    case wakeUp, studyHours, workHours, didRight, learned, forTomorrow, didWrong, bedtime
    var id: String { rawValue }
    var title: String {
        switch self {
        case .wakeUp: "Wake-up time"
        case .studyHours: "Study hours"
        case .workHours: "Work hours"
        case .didRight: "Things I did right"
        case .learned: "What I learned"
        case .forTomorrow: "For tomorrow"
        case .didWrong: "Things I did wrong"
        case .bedtime: "Bedtime"
        }
    }
    var isScalar: Bool { [.wakeUp, .studyHours, .workHours, .bedtime].contains(self) }
    var path: WritableKeyPath<JournalOrganization, JournalOrganization.Item?> {
        switch self {
        case .wakeUp: \.wakeUp
        case .studyHours: \.studyHours
        case .workHours: \.workHours
        case .didRight: \.didRight
        case .learned: \.learned
        case .forTomorrow: \.forTomorrow
        case .didWrong: \.didWrong
        case .bedtime: \.bedtime
        }
    }
    func current(_ entry: DailyEntry) -> String {
        switch self {
        case .wakeUp: entry.wakeUp
        case .studyHours: entry.studyHours
        case .workHours: entry.workHours
        case .bedtime: entry.bedtime
        default: ""
        }
    }
}
