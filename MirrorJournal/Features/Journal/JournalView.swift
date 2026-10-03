import SwiftData
import SwiftUI

struct JournalView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(JournalPersistence.self) private var persistence
    @Environment(CloudSyncCoordinator.self) private var cloud
    @Query(sort: \DailyEntry.date) private var entries: [DailyEntry]
    @State private var selectedDate: Date? = DateKeys.startOfDay(for: .now)
    @State private var displayedMonth = DateKeys.startOfMonth(for: .now)
    @State private var selectedEntry: DailyEntry?
    @State private var presentedHistoricalEntry: DailyEntry?
    @State private var isEditorVisible = true
    @State private var centeredCard: Int?
    @State private var showsCloudSettings = false

    var body: some View {
        VStack(spacing: 12) {
            CalendarMonthView(
                month: displayedMonth,
                selectedDate: selectedDate,
                ratings: Dictionary(uniqueKeysWithValues: entries.compactMap { entry in
                    entry.rating.map { (entry.dayKey, $0) }
                }),
                entryKeys: Set(entries.compactMap { entry in
                    entry.labeledText.isEmpty ? nil : entry.dayKey
                }),
                isDateEnabled: { !DateEditPolicy.isFuture($0) },
                canShowNextMonth: displayedMonth < DateKeys.startOfMonth(for: .now),
                onSelect: select,
                onPreviousMonth: { changeMonth(-1) },
                onNextMonth: { changeMonth(1) },
                onToday: { select(.now) }
            )
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Label(cloud.status, systemImage: cloud.isSyncing ? "arrow.triangle.2.circlepath" : "icloud")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if cloud.canRetry && !cloud.isSyncing {
                    Button("Sync now") { retryPendingSyncs() }
                        .font(.caption.bold())
                }
            }

            if historicalEntryCount > 0 {
                Text("\(historicalEntryCount) historical dates available · tap a dotted date to read")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let selectedEntry, canEditSelectedDate, isEditorVisible {
                DailyEntryView(entry: selectedEntry, centeredCard: $centeredCard) {
                    entry in
                    withAnimation { isEditorVisible = false }
                    sync(entry)
                }
                .id(selectedEntry.dayKey)
                .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    if let selectedEntry, canEditSelectedDate {
                        Button {
                            withAnimation {
                                isEditorVisible = true
                                centeredCard = Calendar.current.isDateInToday(selectedEntry.date)
                                    ? EntryField.rating.rawValue
                                    : EntryField.wakeUp.rawValue
                            }
                        } label: {
                            Label("Open \(selectedEntry.date.formatted(date: .abbreviated, time: .omitted)) entry", systemImage: "square.and.pencil")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        historicalView
                    }
                }
            }
        }
        .padding()
        .navigationTitle("Journal Voice")
        .toolbar {
            Button("Cloud backup", systemImage: "icloud") { showsCloudSettings = true }
        }
        .task {
            ensureSelectedEntry()
            cloud.refresh(modelContext)
        }
        .onChange(of: entries.count) {
            ensureSelectedEntry()
        }
        .sheet(item: $presentedHistoricalEntry) { entry in
            HistoricalEntrySheet(entry: entry)
        }
        .sheet(isPresented: $showsCloudSettings, onDismiss: { cloud.refresh(modelContext) }) {
            CloudSettingsView()
        }
    }

    private func select(_ date: Date) {
        guard !DateEditPolicy.isFuture(date) else { return }
        selectedDate = DateKeys.startOfDay(for: date)
        displayedMonth = DateKeys.startOfMonth(for: date)
        ensureSelectedEntry()
        if canEditSelectedDate {
            isEditorVisible = true
        } else {
            isEditorVisible = false
            presentedHistoricalEntry = selectedEntry
        }
        centeredCard = Calendar.current.isDateInToday(date)
            ? EntryField.rating.rawValue
            : EntryField.wakeUp.rawValue
    }

    private func changeMonth(_ amount: Int) {
        guard let month = Calendar.current.date(byAdding: .month, value: amount, to: displayedMonth) else { return }
        guard month <= DateKeys.startOfMonth(for: .now) else { return }
        displayedMonth = DateKeys.startOfMonth(for: month)
        selectedDate = nil
        selectedEntry = nil
        isEditorVisible = false
        centeredCard = nil
    }

    private func ensureSelectedEntry() {
        guard let selectedDate else {
            selectedEntry = nil
            return
        }
        let key = DateKeys.dayKey(for: selectedDate)
        if let existing = entries.first(where: { $0.dayKey == key }) {
            selectedEntry = existing
            return
        }
        guard canEditSelectedDate else {
            selectedEntry = nil
            return
        }
        let entry = DailyEntry(date: selectedDate)
        modelContext.insert(entry)
        persistence.save(modelContext)
        selectedEntry = entry
    }

    private var canEditSelectedDate: Bool {
        selectedDate.map { DateEditPolicy.isEditable($0) } ?? false
    }

    private var historicalEntryCount: Int {
        let yesterday = Calendar.current.date(
            byAdding: .day,
            value: -1,
            to: DateKeys.startOfDay(for: .now)
        ) ?? .now
        return entries.count { $0.date < yesterday && !$0.labeledText.isEmpty }
    }

    @ViewBuilder
    private var historicalView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(selectedDate == nil ? "Choose a date" : "Read-only history", systemImage: selectedDate == nil ? "calendar" : "lock.fill")
                .font(.headline)
            Text(selectedDate == nil ? "Tap a date to read its saved entry." : "Only today and yesterday can be edited.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if let selectedEntry, !selectedEntry.labeledText.isEmpty {
                Text(selectedEntry.labeledText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            } else {
                Text("No journal was saved for this date.")
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private func sync(_ entry: DailyEntry) {
        entry.needsCloudSync = true
        guard persistence.save(modelContext) else { return }
        retryPendingSyncs()
    }

    private func retryPendingSyncs() {
        Task { @MainActor in
            await cloud.syncPending(modelContext, persistence: persistence)
        }
    }
}
