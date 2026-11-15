import SwiftData
import SwiftUI

/// Manual ratings share the existing journal snapshot writer; no model request.
struct DayRatingControl: View {
    let dayKey: String?
    init(dayKey:String? = nil) {
        self.dayKey=dayKey
        self._selectionData=AppStorage(wrappedValue:Data(),dayKey == nil ? "journal.manualRatingSelection" : "journal.manualRatingSelection.yesterday")
    }
    private var targetDay:String {dayKey ?? today}

    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(JournalPersistence.self) private var persistence
    @Environment(SupabaseBackup.self) private var backup
    @Query private var entries: [DailyEntry]
    @State private var today = DateKeys.dayKey(for: .now)
    @AppStorage("journal.manualRatingSelection") private var selectionData = Data()
    @State private var localSaveFailed = false
    @State private var fill: CGFloat = 0

    struct Selection: Codable {
        let scope: String?
        let day: String
        let rating: Int
        let updatedAt: Date
    }

    private var entry: DailyEntry? { entries.first { $0.dayKey == targetDay } }
    private var acknowledged: Bool { entry.map { backup.journalIsAcknowledged($0) } ?? false }
    private var pending: Bool {
        guard let entry, let selection = try? JSONDecoder().decode(Selection.self, from: selectionData) else { return false }
        return selection.scope == backup.profileScope && selection.day == entry.dayKey
            && selection.rating == entry.rating && selection.updatedAt == entry.updatedAt
    }

    var body: some View {
        Group {
        if dayKey == nil || TypedJournalOrganization.showsYesterdayRating(day:targetDay,hasRating:entry?.hasRating ?? false,now:DateKeys.date(forDayKey:today) ?? .now) {
        VStack(spacing: 10) {
            Text(dayKey == nil ? "Rate Your Day" : "Rate yesterday").font(.subheadline)
            HStack(spacing: 12) {
                ForEach(RatingLevel.allCases) { level in
                    let selected = entry?.rating == level.rawValue
                    Button { select(level.rawValue) } label: {
                        Text(String(level.rawValue))
                            .font(.headline).foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .background(alignment: .bottom) {
                                Rectangle().fill(level.color.opacity(0.8))
                                    .frame(height: selected ? 44 * (pending || localSaveFailed ? fill : 1) : 0)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(selected ? level.color : Color.secondary.opacity(0.3), lineWidth: selected ? 2 : 1)
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Rate \(dayKey == nil ? "today" : "yesterday") \(level.rawValue) out of 5")
                    .accessibilityValue(selected ? (pending && !acknowledged ? "Selected, waiting to save online" : "Selected") : "")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("\(dayKey == nil ? "home" : "yesterday")-rating-\(level.rawValue)")
                }
            }
            if localSaveFailed {
                Text("Rating could not be saved on this phone.").font(.caption).foregroundStyle(.red)
            } else if pending && !acknowledged {
                Text(backup.enabled ? "Saving when connected…" : "Saved on phone · cloud backup unavailable")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { if acknowledged { fill = 1 } }
        .onChange(of: acknowledged) { _, saved in
            guard saved, pending else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.9)) { fill = 1 }
        }
        }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { today = DateKeys.dayKey(for: .now) }
        }
        .task {
            while !Task.isCancelled {
                today = DateKeys.dayKey(for: .now)
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }

    private func select(_ rating: Int) {
        today = DateKeys.dayKey(for: .now)
        guard let date=DateKeys.date(forDayKey:targetDay), dayKey == nil || TypedJournalOrganization.showsYesterdayRating(day:targetDay,hasRating:entry?.hasRating ?? false) else {return}
        let value = entries.first { $0.dayKey == targetDay } ?? DailyEntry(date: date)
        let oldRating=value.rating,oldNumber=value.ratingNumber,oldUpdated=value.updatedAt,oldPending=value.needsCloudSync
        if value.modelContext == nil { context.insert(value) }
        let oldVersions=value.manualEditVersionsData
        guard ManualJournalEdit.recordEdit("rating",entry:value) else {localSaveFailed=true;return}
        value.rating = rating
        value.ratingNumber = nil
        value.updatedAt = .now
        value.needsCloudSync = true
        fill = 0
        localSaveFailed = !persistence.save(context)
        guard !localSaveFailed else {
            value.rating=oldRating;value.ratingNumber=oldNumber;value.updatedAt=oldUpdated;value.needsCloudSync=oldPending
            value.manualEditVersionsData=oldVersions
            return
        }
        let selection = Selection(scope: backup.profileScope, day: targetDay, rating: rating, updatedAt: value.updatedAt)
        if let data = try? JSONEncoder().encode(selection) { selectionData = data }
        Task { await backup.sync() }
    }
}
