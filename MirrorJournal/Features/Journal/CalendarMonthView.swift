import SwiftUI

struct CalendarMonthView: View {
    @Environment(PersonalLayoutStore.self) private var layout
    let month: Date
    let selectedDate: Date?
    let ratings: [String: Int]
    let entryKeys: Set<String>
    let isDateEnabled: (Date) -> Bool
    let canShowNextMonth: Bool
    let onSelect: (Date) -> Void
    let onPreviousMonth: () -> Void
    let onNextMonth: () -> Void
    let onToday: () -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)
    private let calendar = Calendar.current

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button(action: onPreviousMonth) { Image(systemName: "chevron.left") }
                    .accessibilityLabel(layout.displayed.option("calendar.mode") == "week" ? "Previous week" : "Previous month")
                Spacer()
                Text(month.formatted(.dateTime.month(.wide).year()))
                    .font(.headline)
                Spacer()
                Button(action: onToday) { Text("Today").font(.subheadline) }
                Button(action: onNextMonth) { Image(systemName: "chevron.right") }
                    .accessibilityLabel(layout.displayed.option("calendar.mode") == "week" ? "Next week" : "Next month")
                    .disabled(!canShowNextMonth)
            }

            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                    Text(symbol)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }

                ForEach(Array(dateSlots.enumerated()), id: \.offset) { _, date in
                    if let date {
                        dayButton(date)
                    } else {
                        Color.clear.frame(height: 36)
                    }
                }
            }
        }
        .padding(14)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 20))
    }

    private func dayButton(_ date: Date) -> some View {
        let key = DateKeys.dayKey(for: date, calendar: calendar)
        let storedRating = ratings[key]
        let rating = storedRating.flatMap(RatingLevel.storedLevel(for:))
        let selected = selectedDate.map { calendar.isDate(date, inSameDayAs: $0) } ?? false
        let hasEntry = entryKeys.contains(key)

        return Button { onSelect(date) } label: {
            ZStack(alignment: .bottom) {
                Text(date.formatted(.dateTime.day()))
                    .font(.subheadline.weight(selected ? .bold : .regular))
                    .foregroundStyle(rating == .three ? Color.black : Color.primary)
                    .frame(maxWidth: .infinity, minHeight: layout.displayed.option("calendar.size") == "large" ? 52 : 36)
                    .background(rating?.color.opacity(0.9) ?? Color.clear, in: RoundedRectangle(cornerRadius: 9))
                    .overlay {
                        if selected && rating == nil {
                            RoundedRectangle(cornerRadius: 9)
                                .stroke(.primary, lineWidth: 2)
                        }
                    }

                if hasEntry && rating == nil {
                    Circle()
                        .fill(.secondary)
                        .frame(width: 4, height: 4)
                        .padding(.bottom, 3)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("day-\(key)")
        .disabled(!isDateEnabled(date))
        .opacity(isDateEnabled(date) ? 1 : 0.28)
        .accessibilityLabel(
            "\(date.formatted(date: .complete, time: .omitted))"
                + (storedRating.map { ", rating \($0)" } ?? ", unrated")
                + (hasEntry ? ", journal saved" : "")
        )
    }

    private var weekdaySymbols: [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let offset = max(0, calendar.firstWeekday - 1)
        return Array(symbols[offset...] + symbols[..<offset])
    }

    private var dateSlots: [Date?] {
        if layout.displayed.option("calendar.mode") == "week",
           let week = calendar.dateInterval(of: .weekOfYear, for: selectedDate ?? month) {
            return (0..<7).map { calendar.date(byAdding: .day, value: $0, to: week.start) }
        }
        let start = DateKeys.startOfMonth(for: month, calendar: calendar)
        guard let dayRange = calendar.range(of: .day, in: .month, for: start) else { return [] }
        let weekday = calendar.component(.weekday, from: start)
        let leading = (weekday - calendar.firstWeekday + 7) % 7
        var slots = Array<Date?>(repeating: nil, count: leading)
        slots.append(contentsOf: dayRange.compactMap { day in
            calendar.date(byAdding: .day, value: day - 1, to: start)
        })
        while slots.count % 7 != 0 { slots.append(nil) }
        return slots
    }
}
