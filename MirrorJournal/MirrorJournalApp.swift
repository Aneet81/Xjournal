import SwiftData
import SwiftUI

@main
struct MirrorJournalApp: App {
    @State private var persistence = JournalPersistence()
    @State private var runtime = JournalAppRuntime()
    @State private var container: ModelContainer?
    @State private var storageError: String?
    @State private var documentImportError: String?

    init() {
        WakeEditor.shared.register()
        let accountAccess = runtime.supabase
        do {
#if DEBUG && targetEnvironment(simulator)
            if let testID = ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"] {
                let url = URL.documentsDirectory.appending(path: "ui-test-\(testID).store")
                let loaded = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(url: url))
                WakeUpLogging.install(container: loaded, canAccess: { !AccountUITestFixture.enabled || accountAccess.localJournalReady }, scope: { accountAccess.offlineRecordingScope })
                _container = State(initialValue: loaded)
                if AccountUITestFixture.enabled { return }
                let context = loaded.mainContext
                if try context.fetchCount(FetchDescriptor<DailyEntry>()) == 0 {
                    let old = DailyEntry(date: Calendar.current.date(byAdding: .day, value: -3, to: .now)!)
                    old.journal = "Historical journal fixture: every saved section can be read."
                    old.didRight = "Historical success fixture"
                    old.archiveImportVersion = 2
                    if ProcessInfo.processInfo.environment["JOURNAL_CANARY_PAUSED_PREVIEW"] == "1" {
                        let capture = ConversationTurnCapture(enabled: true)
                        let id = UUID(), date = Date.now.addingTimeInterval(-300)
                        capture.begin(id: id, startedAt: date, dayKey: DateKeys.dayKey(for: date))
                        capture.receive(try LiveVoiceEvent(data: Data(#"{"type":"session.input_transcript.delta","event_id":"canary-preview","delta":"Synthetic retained source.","start_ms":0,"end_ms":100}"#.utf8)), sessionID: id)
                        capture.finish(id: id, confirmed: true)
                        try capture.setCanaryEnabled(false)
                    }
                    if ProcessInfo.processInfo.environment["JOURNAL_PROFILE_PARTIAL_PREVIEW"] == "1" {
                        old.archiveImportVersion = 0
                        old.journal = String(repeating: "An ordinary synthetic saved sentence. ", count: 4000) + "I prefer quiet mornings."
                        old.learned = "My goal is to learn Swift."
                    }
                    if ProcessInfo.processInfo.environment["JOURNAL_PINNED_DAY_PREVIEW"] == "1" {
                        // Synthetic travel fixture: source midnight belongs to another receiving-calendar day.
                        var sourceCalendar = Calendar(identifier: .gregorian)
                        let offset = Calendar.current.timeZone.secondsFromGMT(for: old.date) < 14 * 3600 ? 14 * 3600 : -12 * 3600
                        sourceCalendar.timeZone = TimeZone(secondsFromGMT: offset)!
                        old.date = DateKeys.date(forDayKey: old.dayKey, calendar: sourceCalendar)!
                    }
                    context.insert(old)
                    if ProcessInfo.processInfo.environment["JOURNAL_STALE_REFLECTION_PREVIEW"] == "1" {
                        old.journal = String(repeating: "A synthetic historical day with enough detail for reflection. ", count: 8)
                        let payload = FindingPayload(health: "", wealth: "", mood: "", time: "", pattern: "Synthetic reflection", helped: "", hurt: "", nextAction: "Synthetic next step")
                        let finding = AIFinding(dayKey: old.dayKey, date: old.date, payload: payload)
                        finding.sourceUpdatedAt = old.updatedAt.addingTimeInterval(-1)
                        context.insert(finding)
                    }
                    if ProcessInfo.processInfo.environment["JOURNAL_TYPED_ORGANIZATION_PREVIEW"] == "1" {
                        context.insert(DailyEntry(date:Calendar.current.date(byAdding:.day,value:-1,to:.now)!))
                    }
                    let today = DailyEntry(date: .now)
                    today.journal = String(repeating: "A synthetic day for testing journal storage and reflection. ", count: 8)
                    // Explicit listing capture only: fictional content inside the existing isolated UI-test store.
                    if ProcessInfo.processInfo.environment["JOURNAL_LISTING_PREVIEW"] == "1" {
                        old.journal = "I took a long walk after work and called a friend. It was good to slow down."
                        old.didRight = "Made time for a friend."; old.learned = "A short walk helps me reset."; old.rating = 4
                        today.wakeUp = "7:30 AM"; today.studyHours = "1"; today.workHours = "6"; today.rating = 4
                        today.journal = "I walked through the park this morning. The air was cool and I felt more settled afterwards. I spent the afternoon learning something new, then cooked dinner at home."
                        today.didRight = "Took a break outside instead of staying at my desk."
                        today.learned = "I understand things better when I try one small step at a time."
                        today.forTomorrow = "Go for another walk and finish the chapter I started."
                        today.didWrong = "Kept checking my phone while I was studying."
                    }
                    context.insert(today)
                    try context.save()
                    if ProcessInfo.processInfo.environment["JOURNAL_RECOVERY_CHOICE_PREVIEW"] == "1" || ProcessInfo.processInfo.environment["JOURNAL_FULL_TRANSCRIPT_RECOVERY_PREVIEW"] == "1" {
                        let talk = VoiceConversation(); talk.isJournalSession = true
                        talk.recoveredUserWords = "A separate recovered candidate."
                        talk.failure = AudioRecoveryLedger.choiceHoldMessage
                        talk.closeConfirmed = true; talk.endedAt = .now; talk.state = "interrupted"
                        context.insert(talk)
                        try VoiceConversationStore.receive(.init(conversation: talk, eventID: "synthetic-user", speaker: "user", text: "Original saved caption."), conversation: talk, context: context)
                        let ledger = AudioRecoveryLedger()
                        try ledger.stopped(id: talk.id, audioName: "", at: .now, interrupted: true)
                        try ledger.update(talk.id) {
                            $0.attempts = [.init(at: .now, text: talk.recoveredUserWords, outcome: "synthetic")]
                            $0.pendingChoice = .init(previousRecovered: nil, selectedRecovered: talk.recoveredUserWords, previousFailure: nil, useRecovered: true)
                            $0.phase = "choiceConfirmed"
                        }
                        if ProcessInfo.processInfo.environment["JOURNAL_FULL_TRANSCRIPT_RECOVERY_PREVIEW"] == "1",
                           let operation = try ledger.beginTranscriptRecovery(id: talk.id) {
                            try ledger.finishTranscriptRecovery(id: talk.id, operation: operation, text: "A separate recovered candidate.")
                        }
                    }
                    if ProcessInfo.processInfo.environment["JOURNAL_PROFILE_HELD_PREVIEW"] == "1" {
                        let profile = PersonalProfileStore()
                        profile.configure(container: loaded, scope: { "device" })
                        for offset in (8...14).reversed() {
                            let date = Calendar.current.date(byAdding: .day, value: -offset, to: .now)!
                            let source = DailyEntry(date: date)
                            source.journal = "I prefer retained item \(offset). " + String(repeating: "An ordinary synthetic sentence. ", count: 650)
                            context.insert(source); try context.save()
                            profile.refresh(now: Calendar.current.date(byAdding: .day, value: 1, to: date)!)
                            let unfinished = VoiceConversation(date: date)
                            unfinished.isJournalSession = true
                            context.insert(unfinished); try context.save()
                        }
                    }
                }
                return
            }
#endif
            let loaded = try ModelContainer(for: VoiceDatabase.schema)
            #if DEBUG
                do { try HistoricalJournalImporter.importTransferIfPresent(container: loaded) }
                catch { _documentImportError = State(initialValue: error.localizedDescription) }
            #endif
            WakeUpLogging.install(container: loaded, canAccess: { accountAccess.localJournalReady }, scope: { accountAccess.offlineRecordingScope })
            _container = State(initialValue: loaded)
        } catch {
            _storageError = State(initialValue: error.localizedDescription)
        }
    }

    var body: some Scene {
        WindowGroup {
            if let container {
                AppRootView(runtime: runtime, importError: documentImportError)
                    .environment(persistence)
                    .modelContainer(container)
            } else {
                VStack(spacing: 16) {
                    ContentUnavailableView("Journal storage could not open", systemImage: "externaldrive.badge.exclamationmark", description: Text("Your existing journal has not been deleted. \(storageError ?? "")"))
                    Button("Retry opening journal") {
                        do {
                            let loaded = try ModelContainer(for: VoiceDatabase.schema)
                            WakeUpLogging.install(container: loaded, canAccess: { runtime.supabase.localJournalReady }, scope: { runtime.supabase.offlineRecordingScope })
                            container = loaded
                            storageError = nil
                        } catch { storageError = error.localizedDescription }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()
            }
        }
        .backgroundTask(.appRefresh(JournalAppRuntime.layoutRefreshID)) {
            await runtime.retryLayoutInBackground()
        }
        .backgroundTask(.appRefresh(NightlyBackup.identifier)) {
            await performNightlyBackup()
        }
    }

    @MainActor
    private func performNightlyBackup() async {
        guard let container else { return }
        await runtime.runBackground(container: container, persistence: persistence)
    }
}
