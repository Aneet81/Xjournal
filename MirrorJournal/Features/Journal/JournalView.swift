import SwiftData
import SwiftUI

struct JournalView: View {
    var requestedDay: String? = nil
    @Environment(\.modelContext) private var context
    @Environment(JournalPersistence.self) private var persistence
    @Environment(VoiceJournalCoordinator.self) private var voice
    @Environment(SupabaseBackup.self) private var backend
    @Query(sort: \DailyEntry.date) private var entries: [DailyEntry]
    @Query(sort: \AIFinding.date) private var findings: [AIFinding]
    @Environment(JournalCalendarSelection.self) private var selection
    @Environment(PersonalLayoutStore.self) private var layout
    private var selectedDate: Date? { selection.date }
    @State private var recordingError: String?
    @State private var showsManualInput = false
    @State private var reflectionError: String?

    private var showsDayContent: Bool {
        selectedEntry != nil || showsManualInput || !(selectedEntry?.labeledText.isEmpty ?? true) || selectedEntry?.hasRating == true
    }

    private var selectedEntry: DailyEntry? {
        guard let selectedDate else { return nil }
        return entries.first { $0.dayKey == DateKeys.dayKey(for: selectedDate) }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 12) {
                    if layout.displayed.shows("mic", in: .journal, original: .voice) {
                        TalkMicButton()
                        TalkMicFeedback()
                    }
                    if layout.displayed.shows("rating", in: .journal, original: .voice) { DayRatingControl() }
                    if layout.displayed.shows("calendar", in: .journal, original: .journal) {
                        JournalCalendar()
                    }
                    if let day=selectedDate.map({DateKeys.dayKey(for:$0)}) {
                        DayRatingControl(dayKey:day)
                    }
                    if let entry = selectedEntry, showsDayContent {
                        if entry.documentImportCloudHold {
                            Label("Imported · saved on this phone", systemImage: "iphone")
                                .font(.caption).foregroundStyle(.secondary)
                                .accessibilityIdentifier("import-local-only-status")
                        }
                        InlineDayView(entry: entry, allowsEditing: showsManualInput)
                            .id(entry.dayKey + (showsManualInput ? "-edit" : "-read"))
                    } else if selectedEntry == nil, let selectedDate {
                        Text(selectedDate.formatted(date: .abbreviated, time: .omitted)).font(.headline)
                        Text("No entry").foregroundStyle(.secondary)
                    }
                    if let day = selectedDate.map({ DateKeys.dayKey(for: $0) }), let finding = findings.first(where: { $0.dayKey == day }) {
                        DisclosureGroup("Reflection") {
                            ForEach([("Health",finding.health),("Wealth",finding.wealth),("Mood",finding.mood),("Time",finding.time),("Connection",finding.connection ?? "")],id: \.0) { label,value in
                                VStack(alignment:.leading) { Text(label).font(.headline); Text(value).textSelection(.enabled) }
                            }
                            if let data = finding.hwmtState, let state = try? JSONDecoder().decode(HWMT.State.self, from: data) {
                                Text("\(state.batches.count) evidence-linked batches · AI interpretation, not the raw transcript")
                                    .font(.caption).foregroundStyle(.secondary)
                                if state.batches.contains(where: { !$0.contextComplete }) {
                                    Text("Some analysis used linked context windows; the whole story was not available in every request.")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                if let warning = state.warning { Text(warning).font(.caption).foregroundStyle(.orange) }
                                if state.reviewRequired {
                                    if backend.hwmtSchedule?.managed == true {
                                        Text("Saved conversation changed. Earlier findings are kept; review the status in Settings.").font(.caption).foregroundStyle(.secondary)
                                    } else { Button("Reanalyze changed source · uses OpenAI") {
                                        Task {
                                            do { try voice.hwmt.reviewChangedSource(day: day); await voice.hwmt.pump() }
                                            catch { reflectionError = error.localizedDescription }
                                        }
                                    }.disabled(voice.isActive || voice.hwmt.isRunning) }
                                }
                            }
                            if finding.hwmtState == nil, let entry = selectedEntry, entry.dayKey < DateKeys.dayKey(for: .now), finding.sourceUpdatedAt != entry.updatedAt {
                                Button(voice.isReflecting ? "Reflecting…" : "Refresh · uses OpenAI") {
                                    Task {
                                        let result = await voice.refreshReflection(for: entry)
                                        if selectedEntry?.dayKey == entry.dayKey { reflectionError = result }
                                    }
                                }
                                .font(.caption).disabled(voice.isReflecting || voice.isActive || voice.isProcessing)
                                .accessibilityIdentifier("refresh-reflection")
                            }
                            if let reflectionError { Text(reflectionError).font(.caption).foregroundStyle(.red) }
                        }.padding(5)
                    }
                    journalActions
                    historyTable(proxy: proxy)
                }.id("journal-top")
            }
            .scrollDismissesKeyboard(.interactively)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .navigationTitle("Today’s Journal").navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color(uiColor: .systemBackground), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .task {
                if let requestedDay, entries.contains(where: { $0.dayKey == requestedDay }), let date = DateKeys.date(forDayKey: requestedDay) {
                    select(date)
                }
                ensureEntry()
            }
            .onChange(of: layout.revision) { _, _ in ensureEntry() }
            .onChange(of: selection.selectionRevision) { _, _ in
                showsManualInput = false
                reflectionError = nil
                ensureEntry()
            }
            .onChange(of: requestedDay) { _, key in
                if let key, entries.contains(where: { $0.dayKey == key }), let date = DateKeys.date(forDayKey: key) { select(date) }
            }
        }
    }

    @ViewBuilder
    private var journalActions: some View {
        VStack(spacing: 12) {
            if let recordingError { Text(recordingError).font(.caption).foregroundStyle(.red) }
            if let selectedDate, DateEditPolicy.isEditable(selectedDate) {
                Button(showsManualInput ? "Hide manual" : "Manual") { showsManualInput.toggle() }
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(minHeight: 44).accessibilityIdentifier("manual-input")
            }
        }
    }

    private func historyTable(proxy: ScrollViewProxy) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Date").frame(width: 80, alignment: .leading)
                Text("★").frame(width: 28)
                Text("Journal")
            }.font(.caption).foregroundStyle(.secondary).padding(.vertical, 8)
            ForEach(
                entries.sorted { $0.dayKey > $1.dayKey }.filter {
                    $0.dayKey < DateKeys.dayKey(for: .now) && (!$0.labeledText.isEmpty || $0.hasRating)
                }
            ) { entry in
                Button {
                    select(entry.displayDate())
                    proxy.scrollTo("journal-top", anchor: .top)
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Text(entry.displayDate().formatted(date: .numeric, time: .omitted)).frame(width: 80, alignment: .leading)
                        Text(entry.hasRating ? entry.ratingText : "—").frame(width: 28)
                            .foregroundStyle(entry.hasRating ? (entry.rating.flatMap(RatingLevel.storedLevel(for:))?.color ?? Color.primary) : Color.primary)
                        Text(entry.journal.isEmpty ? entry.labeledText : entry.journal)
                            .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    }.font(.caption).foregroundStyle(Color.primary).padding(.vertical, 10)
                }.buttonStyle(.plain).accessibilityIdentifier("history-\(entry.dayKey)")
                Divider()
            }
        }.padding(5)
    }

    private func select(_ date: Date) {
        guard !DateEditPolicy.isFuture(date) else { return }
        selection.select(date)
        reflectionError = nil
        showsManualInput = false
        ensureEntry()
    }

    @discardableResult
    private func ensureEntry() -> DailyEntry? {
        guard layout.draft == nil else { return nil }
        if let selectedEntry { return selectedEntry }
        guard let selectedDate, DateEditPolicy.isEditable(selectedDate) else { return nil }
        let key = DateKeys.dayKey(for: selectedDate)
        // Query observation can lag during insertion or the midnight rollover.
        // Fetch first rather than upserting a second blank instance of the day.
        do {
            if let existing = try context.fetch(FetchDescriptor<DailyEntry>(predicate: #Predicate { $0.dayKey == key }))
                .first
            {
                return existing
            }
            let entry = DailyEntry(date: selectedDate)
            context.insert(entry)
            return persistence.save(context) ? entry : nil
        } catch {
            recordingError = error.localizedDescription
            return nil
        }
    }

}

@MainActor @Observable final class JournalCalendarSelection {
    private(set) var selectionRevision = 0
    var date: Date? = DateKeys.startOfDay(for: .now)
    var month = DateKeys.startOfMonth(for: .now)
    func select(_ date: Date) {
        guard !DateEditPolicy.isFuture(date) else { return }
        selectionRevision += 1
        self.date = DateKeys.startOfDay(for: date)
        month = DateKeys.startOfMonth(for: date)
    }
    func changeMonth(_ amount: Int) {
        guard let next = Calendar.current.date(byAdding: .month, value: amount, to: month),
              next <= DateKeys.startOfMonth(for: .now) else { return }
        selectionRevision += 1
        month = next
        date = nil
    }
}

struct JournalCalendar: View {
    @Environment(PersonalLayoutStore.self) private var layout
    private var weekly: Bool { layout.displayed.option("calendar.mode") == "week" }
    private func step(_ amount: Int) {
        if weekly {
            let anchor = selection.date ?? selection.month
            if let day = Calendar.current.date(byAdding: .weekOfYear, value: amount, to: anchor) {
                selection.select(min(day, .now))
            }
        } else { selection.changeMonth(amount) }
    }
    private var canAdvance: Bool {
        if weekly {
            return !Calendar.current.isDate(selection.date ?? selection.month, equalTo: .now, toGranularity: .weekOfYear)
        }
        return selection.month < DateKeys.startOfMonth(for: .now)
    }
    @Environment(JournalCalendarSelection.self) private var selection
    @Query(sort: \DailyEntry.date) private var entries: [DailyEntry]
    var body: some View {
                    CalendarMonthView(
                        month: selection.month, selectedDate: selection.date,
                        ratings: Dictionary(
                            uniqueKeysWithValues: entries.compactMap { entry in entry.rating.map { (entry.dayKey, $0) }
                            }),
                        entryKeys: Set(entries.filter { !$0.labeledText.isEmpty || $0.hasRating }.map(\.dayKey)),
                        isDateEnabled: { !DateEditPolicy.isFuture($0) },
                        canShowNextMonth: canAdvance,
                        onSelect: { selection.select($0) }, onPreviousMonth: { step(-1) },
                        onNextMonth: { step(1) }, onToday: { selection.select(.now) }
                    )

    }
}

struct TalkReflectionCards: View {
    @Environment(JournalCalendarSelection.self) private var selection
    @Environment(PersonalLayoutStore.self) private var layout
    @Query private var entries: [DailyEntry]
    @State private var editing = false

    var body: some View {
        let day = DateKeys.dayKey(for: selection.date ?? .now)
        if let entry = entries.first(where: { $0.dayKey == day }) {
            InlineDayView(entry: entry, allowsEditing: editing, tab: .voice)
            if DateEditPolicy.isEditable(dayKey: day) {
                Button(editing ? "Done editing" : "Manual") { editing.toggle() }
            }
        } else {
            ForEach(layout.displayed.cards.filter { layout.displayed.shows($0, in: .voice, original: .journal) }, id: \.self) { id in
                VStack(alignment: .leading) {
                    Text(layout.displayed.cardTitle(id, original: PersonalLayout.reflectionTitles[id] ?? id)).font(.headline)
                    Text("No entry").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding()
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}

private struct InlineDayView: View {
    @Environment(PersonalLayoutStore.self) private var layout
    @Bindable var entry: DailyEntry
    let allowsEditing: Bool
    var tab: LayoutTab = .journal
    @Environment(\.modelContext) private var context
    @Environment(JournalPersistence.self) private var persistence
    @Environment(SupabaseBackup.self) private var backup
    @Environment(AppFeedback.self) private var feedback
    @Environment(AISharingConsent.self) private var consent
    @Environment(JournalAppRuntime.self) private var runtime
    @Environment(VoiceJournalCoordinator.self) private var voice
    @State private var timeDraft = Date()
    @State private var showsAddition = false
    @State private var addition = ""
    @State private var additionSection = ManualJournalEdit.Section.journal
    @State private var saveError: String?
    @State private var expandedTime: String?
    @State private var showsRating = false
    private var editable: Bool { allowsEditing && DateEditPolicy.isEditable(dayKey: entry.dayKey) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(entry.displayDate().formatted(date: .abbreviated, time: .omitted)).font(.headline)
            if tab == .journal {
                HStack(alignment: .top, spacing: 5) {
                    time("Wake", field: "wake", path: \.wakeUp)
                    time("Sleep", field: "sleep", path: \.bedtime)
                    VStack(spacing: 4) {
                        Text("Rating").font(.caption).foregroundStyle(.secondary)
                        if editable {
                            Button {
                                showsRating.toggle()
                                expandedTime = nil
                            } label: {
                                ratingValue
                            }
                            .buttonStyle(.plain).accessibilityIdentifier("inline-rating")
                        } else {
                            ratingValue
                        }
                    }.frame(maxWidth: .infinity)
                }
                if let expandedTime {
                    DatePicker("Time", selection: $timeDraft, displayedComponents: .hourAndMinute)
                        .datePickerStyle(.wheel).labelsHidden().frame(height: 120).clipped()
                    HStack {
                        Button("Cancel") { self.expandedTime = nil; saveError = nil }
                        Spacer()
                        Button("Save") {
                            if ManualJournalEdit.saveTime(EntryValueFormatter.timeString(from: timeDraft),
                                wake: expandedTime == "wake", entry: entry, save: { persistence.save(context) }) {
                                AppDiagnostics.shared.record(expandedTime == "wake" ? .wakeTimeSaved : .sleepTimeSaved, context: AppDiagnostics.shared.context())
                                self.expandedTime = nil; saveError = nil
                                feedback.show(.timeSaved)
                                Task { await backup.sync() }
                            } else { saveError = persistence.errorMessage ?? "This time could not be saved."; feedback.show(.saveFailed) }
                        }.accessibilityIdentifier("save-time")
                    }
                }
                if let saveError { Text(saveError).font(.caption).foregroundStyle(.red) }
                if entry.typedOrganizationData != nil, (try? TypedJournalOrganization.state(entry)) == nil {
                    Text("Organization needs review · your text is saved").font(.caption).foregroundStyle(.secondary)
                }
                if let jobs=try? TypedJournalOrganization.state(entry).jobs, !jobs.isEmpty {
                    Text(jobs.contains(where:{$0.held}) ? "Text changed · organization kept for review" : (!consent.allowed ? "Text saved · allow OpenAI sharing in Settings to organize" : "Text saved · organization pending")).font(.caption).foregroundStyle(.secondary)
                    if jobs.contains(where:{!$0.held && $0.attempts>=3}), let owner=backup.profileScope {
                        Button("Retry organization") {
                            Task {
                                do {try TypedJournalOrganization.retry(entry:entry,owner:owner,context:context);await pumpTypedOrganization()}
                                catch {saveError="Couldn’t resume organization. Your text is saved."}
                            }
                        }.font(.caption).disabled(voice.isActive || voice.isProcessing)
                    }
                }

                if showsRating && editable {
                    Picker(
                        "Rating",
                        selection: Binding(
                            get: { entry.rating ?? 0 },
                            set: {
                                guard DateEditPolicy.isEditable(dayKey: entry.dayKey) else { return }
                                guard ManualJournalEdit.recordEdit("rating",entry:entry) else {return}
                                entry.ratingNumber = nil
                                entry.rating = $0 == 0 ? nil : $0
                                changed()
                            })
                    ) {
                        Text("—").tag(0)
                        ForEach(1...5, id: \.self) { Text("\($0)").tag($0) }
                    }.pickerStyle(.segmented).accessibilityIdentifier("rating-picker")
                }
                HStack(spacing: 5) {
                    hours("Study", path: \.studyHours)
                    hours("Work", path: \.workHours)
                }
                section("Journal", path: \.journal, height: layout.displayed.option("journal.height") == "full" ? nil : 220)
            }
            ForEach(cardRows, id: \.self) { row in
                HStack(alignment: .top, spacing: 5) {
                    ForEach(row, id: \.self) { id in reflectionCard(id) }
                }
            }
        }
        .padding(5)
        .sheet(isPresented: $showsAddition) {
            NavigationStack {
                VStack {
                    Picker("Section", selection: $additionSection) {
                        ForEach(ManualJournalEdit.Section.allCases) { Text($0.rawValue).tag($0) }
                    }
                    TextEditor(text: $addition).accessibilityIdentifier("journal-addition-text")
                    if let saveError { Text(saveError).foregroundStyle(.red).font(.caption) }
                }.padding().navigationTitle("Add to journal")
                .modifier(FeedbackToast())
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showsAddition = false; saveError = nil }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            if TypedJournalOrganization.save(addition,section:additionSection,entry:entry,owner:backup.diagnosticsScope ?? "device",trackJournalVersion:true,persist:{persistence.save(context)}) {
                                showsAddition = false; addition = ""; saveError = nil
                                feedback.show(.journalSaved)
                                Task {
                                    await backup.sync()
                                    await pumpTypedOrganization()
                                }
                            } else { saveError = persistence.errorMessage ?? "This addition could not be saved."; feedback.show(.saveFailed) }
                        }.disabled(addition.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("save-journal-addition")
                    }
                }
            }
        }
    }

    private var ratingValue: some View {
        Text(entry.hasRating ? entry.ratingText : "—")
            .font(.headline.monospacedDigit())
            .foregroundStyle(entry.rating.flatMap(RatingLevel.storedLevel(for:))?.color ?? Color.primary)
            .accessibilityLabel("Rating \(entry.hasRating ? entry.ratingText : "not set")")
    }

    private func pumpTypedOrganization() async {
        await runtime.pumpTypedOrganization()
    }

    private func time(_ title: String, field: String, path: ReferenceWritableKeyPath<DailyEntry, String>) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Button {
                let editableDay = DateEditPolicy.isEditable(dayKey: entry.dayKey)
                let used = (field == "wake" ? entry.wakeEditedAt : entry.sleepEditedAt) != nil
                guard editableDay, !used else {
                    feedback.show(editableDay ? .editUsed : .readOnlyDay)
                    AppDiagnostics.shared.record(field == "wake" ? .wakeTimeEditBlocked : .sleepTimeEditBlocked,
                        context: AppDiagnostics.shared.context(), failure: editableDay ? .validation : .permission)
                    return
                }
                AppDiagnostics.shared.record(field == "wake" ? .wakeTimeEditOpened : .sleepTimeEditOpened, context: AppDiagnostics.shared.context())
                timeDraft = EntryValueFormatter.time(from: entry[keyPath: path], relativeTo: entry.displayDate())
                saveError = nil
                expandedTime = expandedTime == field ? nil : field
                showsRating = false
            } label: {
                Text(entry[keyPath: path].isEmpty ? "—" : entry[keyPath: path]).font(.headline.monospacedDigit())
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(title + " time")
        }.frame(maxWidth: .infinity)
    }

    private var cardRows: [[String]] {
        let visible = layout.displayed.cards.filter { layout.displayed.shows($0, in: tab, original: .journal) }
        return stride(from: 0, to: visible.count, by: 2).map { Array(visible[$0..<min($0 + 2, visible.count)]) }
    }

    @ViewBuilder private func reflectionCard(_ id: String) -> some View {
        switch id {
        case "learned": section(layout.displayed.cardTitle(id, original: "Learned"), path: \.learned, height: 150)
        case "tomorrow": section(layout.displayed.cardTitle(id, original: "Tomorrow"), path: \.forTomorrow, height: 150)
        case "right": section(layout.displayed.cardTitle(id, original: "Things I did right"), path: \.didRight, height: 150)
        case "wrong": section(layout.displayed.cardTitle(id, original: "Things I did wrong"), path: \.didWrong, height: 150)
        default: EmptyView()
        }
    }

    private func hours(_ title: String, path: ReferenceWritableKeyPath<DailyEntry, String>) -> some View {
        HStack {
            Text(title).font(.caption).foregroundStyle(.secondary)
            if editable {
                TextField(
                    "—",
                    text: Binding(
                        get: { entry[keyPath: path] },
                        set: { value in
                            guard EntryValueFormatter.isValidHourInput(value) else { return }
                            binding(path).wrappedValue = value
                        })
                ).keyboardType(.decimalPad).multilineTextAlignment(.trailing).accessibilityLabel(title + " hours")
            } else {
                Spacer()
                Text(entry[keyPath: path].isEmpty ? "—" : entry[keyPath: path])
            }
        }.padding(5).frame(maxWidth: .infinity)
    }

    private func section(_ title: String, path: ReferenceWritableKeyPath<DailyEntry, String>, height: CGFloat?)
        -> some View
    {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if path == \DailyEntry.journal, editable, TypedJournalOrganization.isYesterday(entry.dayKey) {
                    Button("Save") {
                        do {
                            _ = try TypedJournalOrganization.saveYesterdayJournal(entry: entry,
                                owner: backup.diagnosticsScope ?? "device", persist: { persistence.save(context) })
                            feedback.show(.journalSaved)
                            Task { await backup.sync(); await pumpTypedOrganization() }
                        } catch {
                            feedback.show(.saveFailed)
                        }
                    }.buttonStyle(.plain)
                     .disabled(entry.journal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                     .accessibilityIdentifier("save-yesterday-journal")
                }
                if path == \DailyEntry.journal, DateEditPolicy.isEditable(dayKey: entry.dayKey) {
                    Button {
                        addition = ""; additionSection = .journal; saveError = nil; showsAddition = true
                    } label: { Image(systemName: "plus") }
                    .buttonStyle(.plain).accessibilityLabel("Add to journal")
                    .accessibilityIdentifier("add-to-journal")
                }
            }
            if height == nil {
                sectionText(title, path: path).fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView(.vertical) { sectionText(title, path: path) }
                    .scrollIndicators(.visible).scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading).frame(height: height).padding(5)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder private func sectionText(_ title: String, path: ReferenceWritableKeyPath<DailyEntry, String>) -> some View {
                if editable {
                    TextField("—", text: binding(path), axis: .vertical)
                        .accessibilityIdentifier("day-" + title.lowercased())
                } else {
                    Text(entry[keyPath: path].isEmpty ? "—" : entry[keyPath: path])
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        .accessibilityIdentifier("read-\(title.lowercased())-\(entry.dayKey)")
                }
    }

    private func binding(_ path: ReferenceWritableKeyPath<DailyEntry, String>) -> Binding<String> {
        Binding(
            get: { entry[keyPath: path] },
            set: { value in
                guard DateEditPolicy.isEditable(dayKey: entry.dayKey) else { return }
                guard let field=ManualJournalEdit.fieldPaths.first(where:{$0.value==path})?.key,
                      ManualJournalEdit.recordEdit(field,entry:entry) else {saveError="This change could not be saved.";return}
                entry[keyPath: path] = value
                changed()
            })
    }

    private func changed() {
        entry.updatedAt = .now
        entry.needsCloudSync = true
        if persistence.save(context) { Task { await backup.sync() } }
    }
}
