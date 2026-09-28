import SwiftData
import SwiftUI

struct JournalView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \DailyEntry.date) private var entries: [DailyEntry]
    @State private var selectedDate: Date? = DateKeys.startOfDay(for: .now)
    @State private var displayedMonth = DateKeys.startOfMonth(for: .now)
    @State private var selectedEntry: DailyEntry?
    @State private var presentedHistoricalEntry: DailyEntry?
    @State private var isEditorVisible = true
    @State private var centeredCard: Int?
    @State private var cloudStatus = "Checking cloud backup…"
    @State private var isSyncing = false
    @State private var cloudCanRetry = false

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
                Label(cloudStatus, systemImage: cloudStatusIcon)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if cloudCanRetry && !isSyncing {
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
        .task {
            ensureSelectedEntry()
            refreshCloudStatus()
            retryPendingSyncs()
        }
        .onChange(of: entries.count) {
            ensureSelectedEntry()
        }
        .sheet(item: $presentedHistoricalEntry) { entry in
            HistoricalEntrySheet(entry: entry)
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
        try? modelContext.save()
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
        try? modelContext.save()
        Task { @MainActor in
            await syncEntries([entry])
        }
    }

    private func retryPendingSyncs() {
        let pending = entries.filter(\.needsCloudSync)
        guard !pending.isEmpty else {
            refreshCloudStatus()
            return
        }
        Task { @MainActor in
            await syncEntries(pending)
        }
    }

    @MainActor
    private func syncEntries(_ pending: [DailyEntry]) async {
        guard !isSyncing else { return }
        do {
            guard try KeychainStore.readCloudSync() != nil else {
                cloudStatus = "Cloud backup is not configured"
                cloudCanRetry = true
                return
            }
        } catch {
            cloudStatus = error.localizedDescription
            cloudCanRetry = true
            return
        }

        isSyncing = true
        cloudCanRetry = false
        cloudStatus = pending.count == 1
            ? "Syncing to Google Sheet…"
            : "Syncing \(pending.count) pending dates…"
        var firstError: Error?

        for entry in pending {
            do {
                _ = try await CloudSyncService.sync(entry)
                entry.lastCloudSyncAt = .now
                entry.needsCloudSync = false
            } catch {
                firstError = firstError ?? error
            }
        }
        try? modelContext.save()
        isSyncing = false

        let remaining = entries.filter(\.needsCloudSync).count
        if let firstError {
            cloudStatus = "Sync failed: \(firstError.localizedDescription)"
            cloudCanRetry = remaining > 0
        } else {
            cloudStatus = pending.count == 1
                ? "Saved locally and in Google Sheet"
                : "All pending dates synced to Google Sheet"
            cloudCanRetry = false
        }
    }

    private func refreshCloudStatus() {
        do {
            guard try KeychainStore.readCloudSync() != nil else {
                cloudStatus = "Cloud backup is not configured"
                cloudCanRetry = entries.contains(where: \.needsCloudSync)
                return
            }
            let pendingCount = entries.count(where: \.needsCloudSync)
            if pendingCount > 0 {
                cloudStatus = "\(pendingCount) date\(pendingCount == 1 ? "" : "s") waiting to sync"
                cloudCanRetry = true
            } else if let lastSync = entries.compactMap(\.lastCloudSyncAt).max() {
                cloudStatus = "Last synced \(lastSync.formatted(date: .omitted, time: .shortened))"
                cloudCanRetry = false
            } else {
                cloudStatus = "Cloud backup configured · nothing pending"
                cloudCanRetry = false
            }
        } catch {
            cloudStatus = "Cloud status unavailable: \(error.localizedDescription)"
            cloudCanRetry = true
        }
    }

    private var cloudStatusIcon: String {
        if isSyncing { return "arrow.triangle.2.circlepath" }
        if cloudStatus.contains("failed") || cloudStatus.contains("not configured") {
            return "exclamationmark.icloud"
        }
        if cloudCanRetry { return "icloud.and.arrow.up" }
        return "checkmark.icloud"
    }
}
