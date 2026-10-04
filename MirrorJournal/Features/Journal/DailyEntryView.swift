import SwiftData
import SwiftUI

struct DailyEntryView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(JournalPersistence.self) private var persistence
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var entry: DailyEntry
    @Binding var centeredCard: Int?
    let onDone: (DailyEntry) -> Void

    @State private var speechRecognizer = OpenAIVoiceInput()
    @State private var voiceField: EntryField?
    @State private var voiceError: String?
    @State private var saveTask: Task<Void, Never>?
    @FocusState private var focusedField: EntryField?

    private let cards = EntryField.allCases

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text(entry.date.formatted(date: .abbreviated, time: .omitted))
                    .font(.headline)
                Spacer()
                Text("\((centeredCard ?? 0) + 1) of \(cards.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 18) {
                        ForEach(Array(cards.enumerated()), id: \.element.id) { index, field in
                            Group {
                                if field == .rating {
                                    ratingCard
                                } else if field.isTimeInput {
                                    timeCard(for: field)
                                } else if field.isHoursInput {
                                    hoursCard(for: field)
                                } else {
                                    textCard(for: field)
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .padding(20)
                            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))
                            .padding(.horizontal, 2)
                            .frame(height: cardHeight(for: field))
                            .id(index)
                            .scrollTransition(.interactive, axis: .vertical) { content, phase in
                                content
                                    .scaleEffect(phase.isIdentity ? 1 : 0.88)
                                    .opacity(phase.isIdentity ? 1 : 0.30)
                            }
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.vertical, 72, for: .scrollContent)
                .scrollPosition(id: $centeredCard, anchor: .center)
                .scrollTargetBehavior(.viewAligned)
                .accessibilityIdentifier("entry-carousel")
                .frame(minHeight: 260, maxHeight: .infinity)
                .clipped()
                .onAppear { scrollToCenteredCard(using: proxy, animated: false) }
                .onChange(of: entry.dayKey) {
                    scrollToCenteredCard(using: proxy, animated: false)
                }
            }

            HStack {
                Spacer()

                Button("Done") { Task { await finishEditing() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(speechRecognizer.isConnecting || speechRecognizer.isFinishing)
            }

        }
        .padding(.top, 4)
        .onAppear {
            if centeredCard == nil { centeredCard = 0 }
        }
        .onChange(of: centeredCard) {
            // Layout changes while dismissing the keyboard can move the scroll
            // position. They must never cancel microphone startup or recording.
            focusedField = nil
        }
        .onChange(of: speechRecognizer.lastError) { _, error in
            if let error { voiceError = error }
        }
        .onDisappear {
            stopListening()
            saveTask?.cancel()
            persistence.save(modelContext)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                stopListening()
                saveTask?.cancel()
                persistence.save(modelContext)
            }
        }
        .alert("Voice input", isPresented: Binding(
            get: { voiceError != nil },
            set: { if !$0 { voiceError = nil } }
        )) {
            Button("OK", role: .cancel) { voiceError = nil }
        } message: {
            Text(voiceError ?? "")
        }
    }

    private func textCard(for field: EntryField) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(field.title).font(.title2.bold())
            Text(field.prompt).font(.subheadline).foregroundStyle(.secondary)

            if field.isLongForm {
                TextEditor(text: binding(for: field))
                    .frame(minHeight: field == .journal ? 165 : 92)
                    .padding(8)
                    .background(.background, in: RoundedRectangle(cornerRadius: 12))
                    .focused($focusedField, equals: field)
            } else {
                TextField(field.prompt, text: binding(for: field), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: field)
            }

            if field.supportsVoice {
                Button {
                    Task { await toggleLiveSpeech(for: field) }
                } label: {
                    Label(
                        speechRecognizer.isListening ? "Stop" : "Record",
                        systemImage: speechRecognizer.isListening ? "stop.circle.fill" : "mic.fill"
                    )
                }
                .buttonStyle(.bordered)
                .tint(speechRecognizer.isListening ? .red : .accentColor)
                .disabled(speechRecognizer.isConnecting || speechRecognizer.isFinishing)

                Text(speechRecognizer.isConnecting ? "Connecting…" : speechRecognizer.isFinishing ? "Finishing…" : speechRecognizer.isListening ? "Listening · pause whenever" : "OpenAI voice · uses API credit")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func timeCard(for field: EntryField) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(field.title).font(.title2.bold())
            Text(field.prompt).font(.subheadline).foregroundStyle(.secondary)

            DatePicker("", selection: timeBinding(for: field), displayedComponents: .hourAndMinute)
                .datePickerStyle(.wheel)
                .labelsHidden()
                .frame(maxWidth: .infinity, maxHeight: 150)
                .clipped()

            HStack {
                let value = value(for: field)
                Text(value.isEmpty ? "Not set" : "Saved: \(value)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if !value.isEmpty {
                    Button("Clear", role: .destructive) { setValue("", for: field) }
                        .font(.caption)
                }
            }
        }
    }

    private func hoursCard(for field: EntryField) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(field.title).font(.title2.bold())
            Text(field.prompt).font(.subheadline).foregroundStyle(.secondary)

            Picker(field.title, selection: binding(for: field)) {
                Text("Not set").tag("")
                if let current = legacyHoursValue(for: field) {
                    Text(current).tag(current)
                }
                ForEach(EntryValueFormatter.hourValues, id: \.self) { value in
                    Text(EntryValueFormatter.hoursLabel(for: value)).tag(value)
                }
            }
            .pickerStyle(.wheel)
            .frame(maxWidth: .infinity, maxHeight: 140)
            .clipped()
        }
    }

    private var ratingCard: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(EntryField.rating.title).font(.title2.bold())
            Text(EntryField.rating.prompt).font(.subheadline).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                ForEach(RatingLevel.allCases) { level in
                    Button {
                        entry.rating = level.rawValue
                        markChanged(saveImmediately: true)
                    } label: {
                        Text("\(level.rawValue)")
                            .font(.title3.bold())
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(level.color, in: RoundedRectangle(cornerRadius: 12))
                            .overlay {
                                if entry.rating == level.rawValue {
                                    RoundedRectangle(cornerRadius: 12).stroke(.primary, lineWidth: 3)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Rate day \(level.rawValue) out of 5")
                }
            }
            if entry.rating != nil {
                Button("Clear rating", role: .destructive) {
                    entry.rating = nil
                    markChanged(saveImmediately: true)
                }
            }
        }
    }

    private func binding(for field: EntryField) -> Binding<String> {
        guard let keyPath = field.keyPath else { return .constant("") }
        return Binding(
            get: { entry[keyPath: keyPath] },
            set: {
                // Commit dictation before a manual edit so later callbacks cannot
                // overwrite the user's correction with the original voice base.
                if voiceField == field { speechRecognizer.cancel(); voiceField = nil }
                entry[keyPath: keyPath] = $0
                markChanged()
            }
        )
    }

    private func timeBinding(for field: EntryField) -> Binding<Date> {
        guard let keyPath = field.keyPath else { return .constant(entry.date) }
        return Binding(
            get: { EntryValueFormatter.time(from: entry[keyPath: keyPath], relativeTo: entry.date) },
            set: {
                entry[keyPath: keyPath] = EntryValueFormatter.timeString(from: $0)
                markChanged()
            }
        )
    }

    private func value(for field: EntryField) -> String {
        guard let keyPath = field.keyPath else { return "" }
        return entry[keyPath: keyPath]
    }

    private func setValue(_ value: String, for field: EntryField) {
        guard let keyPath = field.keyPath else { return }
        entry[keyPath: keyPath] = value
        markChanged()
    }

    private func legacyHoursValue(for field: EntryField) -> String? {
        let current = value(for: field)
        guard !current.isEmpty, !EntryValueFormatter.hourValues.contains(current) else { return nil }
        return current
    }

    private func cardHeight(for field: EntryField) -> CGFloat {
        if field.isHoursInput { return 210 }
        if field.isTimeInput { return 260 }
        if field == .rating { return 210 }
        if field == .journal { return 380 }
        return 305
    }

    private func scrollToCenteredCard(using proxy: ScrollViewProxy, animated: Bool) {
        guard let centeredCard else { return }
        Task { @MainActor in
            await Task.yield()
            if animated {
                withAnimation { proxy.scrollTo(centeredCard, anchor: .center) }
            } else {
                proxy.scrollTo(centeredCard, anchor: .center)
            }
        }
    }

    private func markChanged(saveImmediately: Bool = false) {
        entry.updatedAt = .now
        entry.needsCloudSync = true
        saveTask?.cancel()
        if saveImmediately {
            persistence.save(modelContext)
            return
        }
        saveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            persistence.save(modelContext)
        }
    }

    private func toggleLiveSpeech(for field: EntryField) async {
        do {
            guard let keyPath = field.keyPath else { return }
            if speechRecognizer.isListening {
                stopListening()
            } else {
                guard !speechRecognizer.isBusy else { return }
                focusedField = nil
                voiceField = field
                let base = entry[keyPath: keyPath]
                try await speechRecognizer.start { [entry, modelContext, persistence] text in
                    // Final words stay tied to the recording's original section/date.
                    entry[keyPath: keyPath] = base.isEmpty ? text : "\(base)\n\(text)"
                    entry.updatedAt = .now
                    entry.needsCloudSync = true
                    persistence.save(modelContext)
                }
            }
        } catch {
            if error is CancellationError { return }
            stopListening()
            voiceError = error.localizedDescription
        }
    }

    private func stopListening() {
        speechRecognizer.stop()
        persistence.save(modelContext)
    }

    private func finishEditing() async {
        await speechRecognizer.finish()
        voiceField = nil
        focusedField = nil
        saveTask?.cancel()
        markChanged(saveImmediately: true)
        guard persistence.save(modelContext) else { return }
        centeredCard = nil
        onDone(entry)
    }
}
