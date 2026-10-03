import SwiftData
import SwiftUI

struct AIView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(JournalPersistence.self) private var persistence
    @Query(sort: \DailyEntry.date) private var entries: [DailyEntry]
    @Query(sort: \AIFinding.createdAt, order: .reverse) private var findings: [AIFinding]
    @State private var isAnalyzing = false
    @State private var statusMessage: String?
    @State private var showsAPIKeySheet = false
    @State private var hasAPIKey = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    Button {
                        Task { await analyzeToday() }
                    } label: {
                        HStack {
                            if isAnalyzing { ProgressView().tint(.white) }
                            Text(isAnalyzing ? "Analyzing…" : "Analyze today")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(isAnalyzing || AnalysisPolicy.hasFindingToday(findings))

                    Text("Analysis can be completed once per day. It needs at least \(AnalysisPolicy.minimumWordCount) words across today's entry.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    LabeledContent("Today's saved words", value: "\(todayWordCount)")
                        .font(.subheadline)
                    LabeledContent("OpenAI key", value: hasAPIKey ? "Stored" : "Missing")
                        .font(.subheadline)
                    LabeledContent("Today's analysis", value: AnalysisPolicy.hasFindingToday(findings) ? "Saved" : "Not created")
                        .font(.subheadline)

                    if let statusMessage {
                        Text(statusMessage)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    Button("Set or replace OpenAI API key") {
                        showsAPIKeySheet = true
                    }
                    .font(.footnote)
                }
                .padding()
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))

                if findings.isEmpty {
                    ContentUnavailableView(
                        "No findings yet",
                        systemImage: "sparkles",
                        description: Text("Record a lived day, then analyze it when enough detail is available.")
                    )
                } else {
                    LazyVStack(spacing: 14) {
                        ForEach(findings) { finding in
                            FindingCard(finding: finding)
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("AI Findings")
        .task { refreshAPIKeyStatus() }
        .sheet(isPresented: $showsAPIKeySheet, onDismiss: refreshAPIKeyStatus) { APIKeySheet() }
    }

    @MainActor
    private func analyzeToday() async {
        let todayKey = DateKeys.dayKey(for: .now)
        guard !AnalysisPolicy.hasFindingToday(findings) else {
            statusMessage = "Today's finding is already saved. Come back tomorrow."
            return
        }
        guard let today = entries.first(where: { $0.dayKey == todayKey }),
              AnalysisPolicy.isReady(text: today.userText)
        else {
            statusMessage = "Data is not ready for analysis yet. Add more detail to today's cards."
            return
        }

        do {
            guard persistence.save(modelContext) else {
                statusMessage = "Save your journal successfully before analyzing it."
                return
            }
            guard let key = try KeychainStore.readAPIKey(), !key.isEmpty else {
                statusMessage = "Add your OpenAI API key to use analysis."
                showsAPIKeySheet = true
                return
            }
            hasAPIKey = true
            isAnalyzing = true
            defer { isAnalyzing = false }
            let payload = try await OpenAIClient.analyze(today: today, history: entries, apiKey: key)
            modelContext.insert(AIFinding(dayKey: todayKey, date: today.date, payload: payload))
            guard persistence.save(modelContext) else {
                statusMessage = "Analysis returned, but has not been saved. Use Retry saving above; no second API request is needed."
                return
            }
            statusMessage = "Today's finding is saved locally."
        } catch {
            statusMessage = "Analysis failed: \(error.localizedDescription)"
        }
    }

    private var todayEntry: DailyEntry? {
        let todayKey = DateKeys.dayKey(for: .now)
        return entries.first { $0.dayKey == todayKey }
    }

    private var todayWordCount: Int {
        AnalysisPolicy.wordCount(in: todayEntry?.userText ?? "")
    }

    private func refreshAPIKeyStatus() {
        hasAPIKey = ((try? KeychainStore.readAPIKey()) ?? nil)?.isEmpty == false
    }
}

private struct FindingCard: View {
    let finding: AIFinding

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(finding.date.formatted(date: .complete, time: .omitted))
                .font(.headline)
            Text(finding.pattern).font(.title3.weight(.semibold))
            insight("Health", finding.health, "heart.fill")
            insight("Wealth", finding.wealth, "chart.line.uptrend.xyaxis")
            insight("Mood", finding.mood, "cloud.sun.fill")
            insight("Time", finding.time, "clock.fill")
            Divider()
            insight("What helped", finding.helped, "plus.circle.fill")
            insight("What hurt", finding.hurt, "minus.circle.fill")
            insight("Next action", finding.nextAction, "arrow.right.circle.fill")
        }
        .padding()
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private func insight(_ title: String, _ text: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: icon).font(.subheadline.bold())
            Text(text).font(.body).foregroundStyle(.secondary)
        }
    }
}
