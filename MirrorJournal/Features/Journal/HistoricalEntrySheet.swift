import SwiftUI

struct HistoricalEntrySheet: View {
    @Environment(\.dismiss) private var dismiss
    let entry: DailyEntry
    var onRate: (() -> Void)? = nil

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if sections.isEmpty {
                        ContentUnavailableView(
                            "No journal saved",
                            systemImage: "book.closed",
                            description: Text("This date has no recorded sections.")
                        )
                    } else {
                        ForEach(sections, id: \.title) { section in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(section.title)
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.secondary)
                                Text(section.value)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .padding(5)
                            .background(
                                Color(uiColor: .secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 16)
                            )
                        }
                    }
                }
                .padding()
            }
            .navigationTitle(entry.date.formatted(date: .complete, time: .omitted))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let onRate {
                    ToolbarItem(placement: .bottomBar) {
                        Button("Rate day") { onRate(); dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var sections: [(title: String, value: String)] {
        [
            ("Wake-up time", entry.wakeUp),
            ("Study hours", entry.studyHours),
            ("Work hours", entry.workHours),
            ("Things I did right", entry.didRight),
            ("What I learned", entry.learned),
            ("For tomorrow", entry.forTomorrow),
            ("Journal", entry.journal),
            ("Things I did wrong", entry.didWrong),
            ("Bedtime", entry.bedtime),
            ("Overall rating", entry.rating.map(String.init) ?? "")
        ]
        .map { ($0.0, $0.1.trimmingCharacters(in: .whitespacesAndNewlines)) }
        .filter { !$0.1.isEmpty }
    }
}
