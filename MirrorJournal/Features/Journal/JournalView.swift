import SwiftData
import SwiftUI

struct JournalView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \DailyEntry.date) private var entries: [DailyEntry]
    @State private var selectedDate = DateKeys.startOfDay(for: .now)
    @State private var displayedMonth = DateKeys.startOfMonth(for: .now)
    @State private var selectedEntry: DailyEntry?
    @State private var isEditorVisible = true
    @State private var centeredCard: Int?
    @State private var cloudStatus = "Cloud backup ready"
    @State private var isSyncing = false

    var body: some View {
        VStack(spacing: 12) {
            CalendarMonthView(
                month: displayedMonth,
                selectedDate: selectedDate,
                ratings: Dictionary(uniqueKeysWithValues: entries.compactMap { entry in
                    entry.rating.map { (entry.dayKey, $0) }
                }),
                isDateEnabled: { !DateEditPolicy.isFuture($0) },
                canShowNextMonth: displayedMonth < DateKeys.startOfMonth(for: .now),
                onSelect: select,
                onPreviousMonth: { changeMonth(-1) },
                onNextMonth: { changeMonth(1) },
                onToday: { select(.now) }
            )
            .fixedSize(horizontal: false, vertical: true)

            Label(cloudStatus, systemImage: isSyncing ? "arrow.triangle.2.circlepath" : "checkmark.icloud")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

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
        .task {
            ensureSelectedEntry()
            retryPendingSyncs()
        }
    }

    private func select(_ date: Date) {
        guard !DateEditPolicy.isFuture(date) else { return }
        selectedDate = DateKeys.startOfDay(for: date)
        displayedMonth = DateKeys.startOfMonth(for: date)
        ensureSelectedEntry()
        isEditorVisible = canEditSelectedDate
        centeredCard = Calendar.current.isDateInToday(date)
            ? EntryField.rating.rawValue
            : EntryField.wakeUp.rawValue
    }

    private func changeMonth(_ amount: Int) {
        guard let month = Calendar.current.date(byAdding: .month, value: amount, to: displayedMonth) else { return }
        guard month <= DateKeys.startOfMonth(for: .now) else { return }
        displayedMonth = DateKeys.startOfMonth(for: month)
    }

    private func ensureSelectedEntry() {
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
        try? modelContext.save()
        selectedEntry = entry
    }

    private var canEditSelectedDate: Bool {
        DateEditPolicy.isEditable(selectedDate)
    }

    @ViewBuilder
    private var historicalView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Read-only history", systemImage: "lock.fill")
                .font(.headline)
            Text("Only today and yesterday can be edited.")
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
        try? modelContext.save()
        isSyncing = true
        cloudStatus = "Syncing to Google Sheet…"

        Task { @MainActor in
            do {
                try await CloudSyncService.sync(entry)
                entry.lastCloudSyncAt = .now
                entry.needsCloudSync = false
                try modelContext.save()
                cloudStatus = "Saved locally and in Google Sheet"
            } catch {
                cloudStatus = "Saved locally · cloud sync will retry"
            }
            isSyncing = false
        }
    }

    private func retryPendingSyncs() {
        guard let entry = entries.last(where: \.needsCloudSync) else { return }
        sync(entry)
    }
}
