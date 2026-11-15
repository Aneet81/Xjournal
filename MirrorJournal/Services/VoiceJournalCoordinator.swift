import AVFoundation
import Foundation
import Observation
import SwiftData
import UIKit

@MainActor @Observable
final class VoiceJournalCoordinator {
    let live: LiveVoiceSession
    private let diagnostics: AppDiagnostics
    private var diagnosticStart: AppDiagnostics.Context?
    private var diagnosticContexts: [UUID:AppDiagnostics.Context] = [:]
    private var diagnosticCaptionCounts: [UUID:Int] = [:]
    private func diagnosticContext(_ id: UUID?) -> AppDiagnostics.Context? {
        guard let id else {return diagnosticStart ?? diagnostics.context()}
        if let existing=diagnosticContexts[id] {return existing}
        let result=diagnostics.context(sessionID:id)
        if diagnosticContexts.count>=32,let old=diagnosticContexts.keys.first {diagnosticContexts.removeValue(forKey:old);diagnosticCaptionCounts.removeValue(forKey:old)}
        diagnosticContexts[id]=result;return result
    }
    private func diagnosticCaptionSaved(_ id: UUID) {
        let count=min(1_000_000,(diagnosticCaptionCounts[id] ?? 0)+1);diagnosticCaptionCounts[id]=count
        if count==1 || count.isMultiple(of:25) {diagnostics.record(.captionSaved,context:diagnosticContext(id),count:count)}
    }
    let turnCapture: ConversationTurnCapture
    let hwmt = HWMTAnalysis()
    private let saveCaption: (ModelContext) throws -> Void
    private let lookupCaption: (ModelContext, String) throws -> VoiceTranscriptFragment?
    private var captionProjectionFailures = Set<UUID>()
    private let legacyCaptions: LegacyCaptionRecovery
    var captionProjectionNeedsRetry: Bool { savesTalks && (!captionProjectionFailures.isEmpty || legacyCaptions.needsRetry) }
    // A known cloud-source hold is not a failed caption write. Keep it visible, but
    // route it to source review instead of suggesting a storage retry will repair it.
    var captionProjectionIsSourceReview: Bool {
        guard !legacyCaptions.needsRetry, !captionProjectionFailures.isEmpty else { return false }
        let held = Set(turnCapture.recoveryRows.compactMap { row -> UUID? in
            guard let id = UUID(uuidString: row.sessionID), turnCapture.hasServerRecoveryHold(sessionID: id) else { return nil }
            return id
        })
        return captionProjectionFailures.isSubset(of: held)
    }
    private static let sourceReviewHoldMessage = "A changed or unreadable cloud checkpoint needs review. Both source copies are kept."
    var conversationError: String? {
        guard captionProjectionIsSourceReview else { return captionProjectionError ?? error }
        return error == Self.sourceReviewHoldMessage ? nil : error
    }
    /// UI acknowledgment identity only; never clears the underlying source hold.
    var sourceReviewNoticeKey: String? {
        guard captionProjectionIsSourceReview else { return nil }
        let keys = turnCapture.recoveryRows.filter { row in
            UUID(uuidString: row.sessionID).map { captionProjectionFailures.contains($0) } ?? false
        }.map { "\($0.sessionID):\($0.localRevision):\($0.remoteRevision ?? 0)" }.sorted()
        return keys.isEmpty ? nil : keys.joined(separator: "|")
    }
    var idleMessage: String {
        if completedWithoutJournalAddition { return "Conversation saved. No new journal content was added." }
        return savedDay == nil ? "Let’s talk" : "Journal organized and saved on this phone"
    }
    private var completedWithoutJournalAddition = false
    var captionProjectionError: String? {
        guard captionProjectionNeedsRetry else { return nil }
        if legacyCaptions.hasUnconfirmedWrites { return "Some captions may exist only in memory because retry storage failed. Keep the app open and retry; closing may lose unconfirmed words." }
        if legacyCaptions.loadFailed { return "Caption retry storage could not be opened. Existing files are kept for review; do not assume the transcript is complete." }
        if captionProjectionIsSourceReview {
            let dates = Set(turnCapture.recoveryRows.filter {
                UUID(uuidString: $0.sessionID).map { captionProjectionFailures.contains($0) } ?? false
            }.map(\.dayKey)).sorted()
            let days = dates.prefix(3).joined(separator: ", ") + (dates.count > 3 ? " and other dates" : "")
            return "Saved conversation source review needed for \(days). Saved phone text is kept. Review in Settings → Supabase."
        }
        return "Caption storage needs review or retry. Keep the app open and retry the saved conversation."
    }
    private var turnCheckpointTask: Task<Void, Never>?
    private var syncTurns: ((Bool) async -> Void)?
    private var organizationSaved: (() async -> Void)?
    static let turnCheckpointIntervalSeconds: Double = 30
    // Explicit preview instances can opt out; normal app conversations capture a real journal.
    let savesTalks: Bool
    private(set) var status = ""
    private(set) var error: String?
    private(set) var isProcessing = false
    private(set) var isFinalizing = false
    private(set) var savedDay: String?
    private(set) var organizationNeedsRetry = false
    private var current: VoiceConversation?
    private var closingConversation: VoiceConversation?
    private var monthRead: ((String) async throws -> [DayMemory])?
    private var memoryRead: ((String) async throws -> DayMemory)?
    private var topicSearch: ((TopicMemoryQuery) async throws -> [String])?
    private var topicRead: ((String) async throws -> DayMemory)?
    private var profileContext: () -> String = { "" }
    private var journalRead: ((String) throws -> DayMemory?)?
    private var startupContext: ((String, Calendar) -> String)?
    private var memoryScope: () -> String? = { nil }
    private var organizationOwner: () -> String? = { nil }
    private var context: ModelContext?
    private var cloud: CloudSyncCoordinator?
    private var persistence: JournalPersistence?
    private(set) var isReflecting = false

    let audioRecovery: AudioRecoveryLedger
    private let transcribeAudio: (String, URL) async throws -> String
    private var recoveringAudio = false
    private let saveRecoveryChoice: (ModelContext) throws -> Void
    private let organizeTranscript: (String) async throws -> FullJournalFields
    private let organizeOverride: ((VoiceConversation) async throws -> Void)?
    private(set) var recoveryRevision = 0
    private(set) var audioRetentionWarning: String?

    init(savesTalks: Bool = true, recoveryDirectory: URL? = nil,
         transcribeAudio: ((String, URL) async throws -> String)? = nil,
         turnCapture: ConversationTurnCapture? = nil,
         recoveryLedger: AudioRecoveryLedger? = nil,
         saveRecoveryChoice: @escaping (ModelContext) throws -> Void = { try $0.save() },
         organizeOverride: ((VoiceConversation) async throws -> Void)? = nil,
         organizeTranscript: ((String) async throws -> FullJournalFields)? = nil,
         saveCaption: @escaping (ModelContext) throws -> Void = { try $0.save() },
         captionRecovery: LegacyCaptionRecovery? = nil,
         lookupCaption: ((ModelContext, String) throws -> VoiceTranscriptFragment?)? = nil,
         diagnostics: AppDiagnostics = .shared, live: LiveVoiceSession? = nil) {
        self.live = live ?? LiveVoiceSession()
        self.diagnostics=diagnostics
        self.savesTalks = savesTalks
        self.saveRecoveryChoice = saveRecoveryChoice
        self.organizeOverride = organizeOverride
        self.organizeTranscript = organizeTranscript ?? { transcript in
            guard let key = try AIRequestGateway.credential(), !key.isEmpty else { throw KeychainError.emptyValue }
            return try await FullTranscriptOrganizer.organize(transcript, key: key)
        }
        self.turnCapture = turnCapture ?? ConversationTurnCapture()
        self.saveCaption = saveCaption
        self.lookupCaption = lookupCaption ?? { context, key in
            try context.fetch(FetchDescriptor<VoiceTranscriptFragment>(predicate: #Predicate { $0.id == key })).first
        }
        legacyCaptions = captionRecovery ?? recoveryDirectory.map { LegacyCaptionRecovery(directory: $0.appending(path: "CaptionRetry")) } ?? LegacyCaptionRecovery()
        audioRecovery = recoveryLedger ?? recoveryDirectory.map { AudioRecoveryLedger(directory: $0) } ?? AudioRecoveryLedger()
        self.transcribeAudio = transcribeAudio ?? { name, directory in
            if #available(iOS 26.0, *) { return try await SavedAudioTranscriber.recover(names: [name], directory: directory) }
            throw JournalRecordingError.message("Audio recovery requires iOS 26. Captions and audio are kept.")
        }
    }

    var hasQueuedAudioRecovery: Bool { legacyCaptions.needsRetry || audioRecovery.records.contains { $0.phase == "queued" } }

    var recoveryItems: [AudioRecoveryLedger.Record] {
        _ = recoveryRevision
        return audioRecovery.records.filter { $0.phase != "recording" && $0.phase != "expired" && $0.phase != "running" }
    }
    func recoveryCaptions(_ id: UUID) -> String {
        guard let context, let talk = try? context.fetch(FetchDescriptor<VoiceConversation>()).first(where: { $0.id == id }),
              let parts = try? VoiceConversationStore.fragments(for: talk, context: context) else { return "" }
        return parts.map { "\($0.speaker): \($0.text)" }.joined(separator: "\n")
    }
    func canChooseRecovered(_ id: UUID) -> Bool {
        guard let context, let talk = try? context.fetch(FetchDescriptor<VoiceConversation>()).first(where: { $0.id == id }) else { return false }
        return !talk.applied
    }

    var recoveryReviews: [AudioRecoveryLedger.Record] {
        _ = recoveryRevision
        return audioRecovery.records.filter(\.needsReview)
    }

    func recoveryExistingText(_ id: UUID) -> String {
        guard let context, let talk = try? context.fetch(FetchDescriptor<VoiceConversation>()).first(where: { $0.id == id }) else { return "" }
        let previous: String?
        if let pending = audioRecovery.record(id)?.pendingChoice { previous = pending.previousRecovered }
        else { previous = talk.recoveredUserWords }
        return previous ?? ((try? VoiceConversationStore.fragments(for: talk, context: context).filter { $0.speaker == "user" }.map(\.text).joined()) ?? "")
    }

    func chooseRecovery(_ id: UUID, useRecovered: Bool) async {
        guard !isActive, !isProcessing, !recoveringAudio, let context else { return }
        defer { recoveryRevision += 1 }
        do {
            guard let record = audioRecovery.record(id),
                  record.needsReview || (!useRecovered && record.phase == "failed"),
                  let talk = try context.fetch(FetchDescriptor<VoiceConversation>()).first(where: { $0.id == id }) else { return }
            let previous: String?
            if let pending = record.pendingChoice {
                previous = pending.previousRecovered
                guard talk.recoveredUserWords == pending.previousRecovered || talk.recoveredUserWords == pending.selectedRecovered else {
                    throw JournalRecordingError.message("The selected source changed outside this recovery. Both sources stay held for review.")
                }
            } else { previous = talk.recoveredUserWords }
            let selected = useRecovered ? record.latestText : previous
            if useRecovered { guard let selected, !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return } }
            else {
                guard !recoveryExistingText(id).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw JournalRecordingError.message("No saved user words are available. Keep the unresolved recovery for retry.")
                }
            }
            if useRecovered || selected != talk.recoveredUserWords {
                let checkpoint = try VoiceOrganizationRecovery.progress(for: talk, context: context)
                guard !talk.applied, talk.state != "partiallySaved", checkpoint == nil else {
                    throw JournalRecordingError.message("This talk has saved organization. Both transcripts are kept; source replacement needs review.")
                }
            }
            // No projection is needed to confirm the already selected source of an applied/reviewed talk.
            if !useRecovered, record.pendingChoice == nil, talk.failure != AudioRecoveryLedger.choiceHoldMessage {
                let receipt = AudioRecoveryLedger.Choice(previousRecovered: previous, selectedRecovered: selected, previousFailure: talk.failure, useRecovered: false)
                try audioRecovery.update(id) {
                    $0.choiceHistory = ($0.choiceHistory ?? []) + [receipt]
                    $0.phase = "resolved"; $0.choice = "existingText"
                }
            } else {
                let failure: String?
                if let pending = record.pendingChoice { failure = pending.previousFailure }
                else { failure = talk.failure == AudioRecoveryLedger.choiceHoldMessage ? nil : talk.failure }
                let intent = AudioRecoveryLedger.Choice(previousRecovered: previous, selectedRecovered: selected, previousFailure: failure, useRecovered: useRecovered)
                try audioRecovery.update(id) {
                    if let old = $0.pendingChoice { $0.choiceHistory = ($0.choiceHistory ?? []) + [old] }
                    $0.pendingChoice = intent; $0.phase = "choosing"; $0.choice = nil
                }
                let oldValue = talk.recoveredUserWords, oldFailure = talk.failure
                talk.recoveredUserWords = selected; talk.failure = AudioRecoveryLedger.choiceHoldMessage
                do { try saveRecoveryChoice(context) }
                catch { talk.recoveredUserWords = oldValue; talk.failure = oldFailure; throw error }
                // Keep the intent unresolved until the SQL hold has also been cleared successfully.
                try audioRecovery.update(id) { $0.phase = "choiceConfirmed" }
                talk.failure = failure
                do { try saveRecoveryChoice(context) }
                catch { talk.failure = AudioRecoveryLedger.choiceHoldMessage; throw error }
                try audioRecovery.update(id) {
                    $0.choiceHistory = ($0.choiceHistory ?? []) + [intent]
                    $0.pendingChoice = nil; $0.phase = "resolved"; $0.choice = useRecovered ? "recovered" : "existingText"
                }
            }
            error = nil
            await recoverPending()
        } catch { self.error = "Source choice is not finished. Both text sources and any existing audio are kept; review and retry. " + error.localizedDescription }
    }

    private func choiceProjectionMatches(_ talk: VoiceConversation) -> Bool {
        guard let confirmed = audioRecovery.record(talk.id)?.choiceHistory?.last else { return talk.recoveredUserWords == nil }
        return confirmed.selectedRecovered == talk.recoveredUserWords
    }
    private func requireNoPendingChoice(_ talk: VoiceConversation) throws {
        guard !audioRecovery.loadFailed, talk.failure != AudioRecoveryLedger.choiceHoldMessage,
              audioRecovery.record(talk.id)?.pendingChoice == nil else {
            throw JournalRecordingError.message("The audio source choice needs review/retry. Both text sources and any existing audio are kept.")
        }
    }
    private func requireConfirmedRecovery(_ talk: VoiceConversation) throws {
        try requireNoPendingChoice(talk)
        guard choiceProjectionMatches(talk), audioRecovery.record(talk.id).map({ $0.resolved }) ?? (talk.recoveredUserWords == nil) else {
            throw JournalRecordingError.message("Interrupted audio or its source choice needs recovery/review. Both text sources and any existing audio are kept.")
        }
    }

    func retryAudioRecovery(_ id: UUID) async {
        guard !isActive, !isProcessing, !recoveringAudio else { return }
        do {
            if turnCapture.hasSession(id), organizeOverride == nil {
                await recoverPending(explicitRetry: true)
                return
            }
            guard let record = audioRecovery.record(id), record.phase != "expired" else { return }
            let heldMarker = (try? context?.fetch(FetchDescriptor<VoiceConversation>()).first(where: { $0.id == id })?.failure) == AudioRecoveryLedger.choiceHoldMessage
            guard record.pendingChoice == nil, !heldMarker else { throw JournalRecordingError.message("Finish the pending source choice before rerunning recognition. Both sources are kept.") }
            try audioRecovery.update(id) { $0.phase = "queued"; $0.choice = "rerunRequested" }
            recoveryRevision += 1
            error = nil
            await recoverPending(explicitRetry: true)
        } catch { self.error = error.localizedDescription }
    }


    var isActive: Bool { isFinalizing || live.state == .connecting || live.state == .listening || live.state == .closing }

    func configure(context: ModelContext, cloud: CloudSyncCoordinator, persistence: JournalPersistence, memoryRead: ((String) async throws -> DayMemory)? = nil, memoryScope: @escaping () -> String? = { nil }, profileContext: @escaping () -> String = { "" }, startupContext: ((String, Calendar) -> String)? = nil, journalRead: ((String) throws -> DayMemory?)? = nil, monthRead: ((String) async throws -> [DayMemory])? = nil, topicSearch: ((TopicMemoryQuery) async throws -> [String])? = nil, topicRead: ((String) async throws -> DayMemory)? = nil, syncTurns: ((Bool) async -> Void)? = nil, organizationSaved: (() async -> Void)? = nil, reflectionScope: @escaping () -> String? = { nil }) {
        hwmt.configure(container: context.container, scope: reflectionScope, permit: { [weak self] in self?.memoryScope() ?? reflectionScope() }, sources: { [weak self] in
            guard let self else { throw HWMT.Failure.held }; return try self.hwmtSources(owner: reflectionScope())
        }, activity: { [weak self] in self?.isActive ?? true })
        self.profileContext = profileContext
        self.startupContext = startupContext
        self.journalRead = journalRead
        self.monthRead = monthRead
        self.syncTurns = syncTurns
        self.organizationSaved = organizationSaved
        if savesTalks && legacyCaptions.needsRetry {
            captionProjectionFailures.formUnion(legacyCaptions.sessionIDs)
            error = "Saved caption retry storage needs review or retry. Existing words are kept."
        }
        self.memoryRead = memoryRead.map { reader in
            { [weak self] day in
                let began = ProcessInfo.processInfo.systemUptime
                do {
                    let result = try await reader(day)
                    AppDiagnostics.shared.record(.lookupReadCompleted, context: self?.diagnosticContext(self?.current?.id), elapsed: ProcessInfo.processInfo.systemUptime - began, count: result.records.count)
                    return result
                } catch {
                    AppDiagnostics.shared.record(.lookupReadFailed, context: self?.diagnosticContext(self?.current?.id), failure: .category(error), elapsed: ProcessInfo.processInfo.systemUptime - began)
                    throw error
                }
            }
        }
        self.topicSearch=topicSearch; self.topicRead=topicRead
        self.organizationOwner = {
            guard let scope=reflectionScope(),scope.hasPrefix("account:"),
                  let id=UUID(uuidString:String(scope.dropFirst(8))) else {return nil}
            return id.uuidString
        }
        self.memoryScope=memoryScope
        self.context = context
        self.cloud = cloud
        self.persistence = persistence
        live.onStateChanged = { [weak self] state in
            guard let self else {return}
            self.diagnostics.record(.voiceState,context:self.diagnosticContext(self.current?.id),
                state:AppDiagnostics.State(rawValue:String(describing:state)) ?? .unknown,failure:state == .failed ? .operation:nil)
        }
        live.onEvent = { [weak self] event in try self?.receive(event) }
        live.onPlaybackObservation = { [weak self] observation in
            guard let self, let id = (self.closingConversation ?? self.current)?.id else { return }
            self.turnCapture.observePlayback(observation, sessionID: id)
        }
        live.onClosing = { [weak self] in
            guard let self else { return }
            self.closingConversation = self.current
            self.isFinalizing = true
        }
        live.onClosed = { [weak self] confirmed in
            guard let self else { return }
            let conversation = self.closingConversation
            self.closingConversation = nil
            Task { await self.closed(confirmed: confirmed, conversation: conversation) }
        }
        if !isActive { JournalVoiceActivity.removeStale() }
    }

    func start() async {
        let attempt=diagnostics.context()
        diagnostics.record(.talkTapped,context:attempt)
        guard !isActive, !isProcessing, !recoveringAudio, let context else {diagnostics.record(.startBlocked,context:attempt);return}
        diagnosticStart=attempt
        let began=ProcessInfo.processInfo.systemUptime
        error = nil
        savedDay = nil
        completedWithoutJournalAddition = false
        organizationNeedsRetry = false
        do {
            _ = try (AISharingContext.consent ?? AISharingConsent.shared).requirePermission()
            // Full session capture is now the only new-talk workflow; retain an existing upload pause.
            if savesTalks && !turnCapture.enabled { try turnCapture.setCanaryEnabled(true) }
            if savesTalks && legacyCaptions.needsRetry { error = "Older captions remain in local retry storage; retry them before relying on complete cloud/journal text." }
            guard let key = try AIRequestGateway.credential(), !key.isEmpty else {
                throw JournalRecordingError.message("Add your OpenAI key in Settings.")
            }
            if let memoryRead {
                live.memory=SingleDayMemory(read:memoryRead,scope:memoryScope,journalRead:journalRead,monthRead:monthRead) { question,sources,issues,previous in
                    try await DayMemoryAnswerer.answer(question:question,sources:sources,issues:issues,previous:previous,key:key)
                }
                if let topicSearch, let topicRead {
                    live.memory?.topic = TopicMemory(candidates: topicSearch, read: topicRead, scope: memoryScope)
                }
            } else { live.memory=nil }
            current = nil
            var audioURL: URL?
            if savesTalks {
                let conversation = VoiceConversation()
                conversation.isJournalSession = true
                conversation.audioName = "live-\(conversation.id.uuidString).caf"
                context.insert(conversation)
                try context.save()
                current = conversation
                diagnosticStart=attempt?.linked(to:conversation.id);diagnosticContexts[conversation.id]=diagnosticStart
                diagnostics.record(.sessionCreated,context:diagnosticStart,elapsed:ProcessInfo.processInfo.systemUptime-began)
                try audioRecovery.register(id: conversation.id, audioName: conversation.audioName)
                turnCapture.begin(id: conversation.id, startedAt: conversation.startedAt, dayKey: try VoiceConversationStore.resolveDayKey(for: conversation, context: context))
                guard turnCapture.hasSession(conversation.id), turnCapture.localError == nil else {
                    throw JournalRecordingError.message("Session storage could not be saved. Retry before starting voice.")
                }
                if turnCapture.enabled {
                    turnCheckpointTask?.cancel()
                    turnCheckpointTask = Task { [weak self] in
                        while !Task.isCancelled {
                            do { try await Task.sleep(for: .seconds(Self.turnCheckpointIntervalSeconds)) } catch { return }
                            guard !Task.isCancelled else { return }
                            await self?.syncTurns?(false)
                        }
                    }
                }
                audioURL = Self.audioDirectory.appending(path: conversation.audioName)
            }
            let dayKey = try current.map { try VoiceConversationStore.resolveDayKey(for: $0, context: context) } ?? DateKeys.dayKey(for: .now)
            let today = try context.fetch(FetchDescriptor<DailyEntry>(predicate: #Predicate { $0.dayKey == dayKey }))
                .first
            let calendar = Calendar.current
            live.diagnosticSessionID = current?.id
            await live.start(
                key: key, today: today?.labeledText ?? "",
                audioURL: audioURL, contextScope: memoryScope,
                recentContext: { [weak self] in
                    self?.startupJournalContext(today: dayKey, calendar: calendar) ?? ""
                }, opening: openingPrompt(today: today?.labeledText ?? "", calendar: calendar))
        } catch {diagnostics.record(.startFailed,context:diagnosticStart,failure:.category(error),elapsed:ProcessInfo.processInfo.systemUptime-began);self.error = error.localizedDescription}
    }

    /// Bounded committed-local existence check; no history text enters the opening policy.
    func openingPrompt(today: String, now: Date = .now, calendar: Calendar = .current, variation: Int = Int.random(in: 0..<4)) -> String {
        var prior: Bool?
        if let context {
            let read = ModelContext(context.container); read.autosaveEnabled = false
            var request = FetchDescriptor<VoiceConversation>(predicate: #Predicate { $0.closeConfirmed && $0.isJournalSession })
            request.fetchLimit = 1
            prior = (try? read.fetch(request)).map { !$0.isEmpty }
            if prior == false {
                var notes = FetchDescriptor<DailyEntry>(sortBy: [SortDescriptor(\.dayKey, order: .reverse)])
                notes.fetchLimit = 7
                prior = (try? read.fetch(notes)).map { entries in
                    entries.contains { !$0.userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || $0.hasRating }
                }
            }
        }
        return VoiceOpening.prompt(today: today, priorEvidence: prior, now: now, calendar: calendar, variation: variation)
    }

    func startupJournalContext(today: String, calendar: Calendar) -> String {
        if let startupContext { return startupContext(today, calendar) }
        let recent = (try? recentJournalContext(today: today, calendar: calendar)) ?? ""
        return [recent, profileContext()].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Read committed local notes without saving, rolling back or exposing in-progress editor changes.
    func recentJournalContext(today dayKey: String, calendar: Calendar) throws -> String {
        guard let context else { return "" }
        let days = RecentJournalContext.window(today: dayKey, calendar: calendar)
        guard let oldest = days.last else { return "" }
        var request = FetchDescriptor<DailyEntry>(
            predicate: #Predicate { $0.dayKey >= oldest && $0.dayKey < dayKey },
            sortBy: [SortDescriptor(\.dayKey, order: .reverse)])
        request.fetchLimit = 7
        let readContext = ModelContext(context.container)
        readContext.autosaveEnabled = false
        let entries = try readContext.fetch(request).map { entry in
            RecentJournalContext.Entry(dayKey: entry.dayKey, fields: [
                ("Journal", entry.journal), ("For tomorrow", entry.forTomorrow),
                ("Learned", entry.learned), ("Things I did right", entry.didRight),
                ("Things I did wrong", entry.didWrong), ("Wake up", entry.wakeUp),
                ("Study hours", entry.studyHours), ("Work hours", entry.workHours),
                ("Bedtime", entry.bedtime), ("Rating", entry.ratingText)])
        }
        return RecentJournalContext.select(entries, today: dayKey, calendar: calendar)
    }

    func organizeTypedTranscript(_ text:String) async throws -> FullJournalFields {
        guard !isActive,!isProcessing,!recoveringAudio else {throw TypedJournalOrganization.Failure.unavailable}
        let prior=status
        isProcessing=true;status="Organizing typed entry…"
        defer {isProcessing=false;status=prior}
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"] != nil {
            let preview=ProcessInfo.processInfo.environment["JOURNAL_TYPED_ORGANIZATION_PREVIEW"] == "1"
            return FullJournalFields(wakeUp:"",studyHours:"",workHours:"",didRight:preview ? "Sorted synthetic progress.":"",learned:preview ? "Sorted synthetic lesson.":"",forTomorrow:"",journal:"",didWrong:"",bedtime:"",rating:nil)
        }
        #endif
        return try await organizeTranscript(text)
    }

    func end() async {
        diagnostics.record(.endRequested,context:diagnosticContext(current?.id))
        if live.state == .connecting { live.cancelConnecting() } else { await live.end() }
    }

    func recoverPending(now: Date = .now, explicitRetry: Bool = false) async {
        guard savesTalks, !isActive, !isProcessing, !recoveringAudio, let context else { return }
        recoveringAudio = true
        defer { recoveringAudio = false; recoveryRevision += 1 }
        do {
            try await recoverStoppedAudio(context: context, now: now, explicitRetry: explicitRetry)
            let pending = try context.fetch(
                FetchDescriptor<VoiceConversation>(
                    predicate: #Predicate { !$0.applied && $0.isJournalSession && $0.state != "empty" && $0.state != "readOnly" }, sortBy: [SortDescriptor(\.startedAt)]))
            for conversation in pending {
                do {
                    try VoiceOrganizationRecovery.requireKnownOrganization(conversation)
                    try reconcileStagedCaptions(for: conversation)
                    if turnCapture.hasSession(conversation.id), organizeOverride == nil {
                        // Checkpoint sync owns automatic retries while this exact source waits
                        // for acknowledgment. Re-entering preparation here cycles the saving UI.
                        // Source checks above still expose a newly discovered recovery hold.
                        if conversation.state == "awaitingTranscriptAck", !explicitRetry { continue }
                        try await process(conversation)
                        continue
                    }
                    try requireNoPendingChoice(conversation)
                    let journalDay = try VoiceConversationStore.resolveDayKey(for: conversation, context: context)
                    guard DateEditPolicy.isEditable(dayKey: journalDay, now: now) else {
                        conversation.state = "readOnly"
                        conversation.failure = "Talk kept locally; its journal date is now read-only."
                        try context.save()
                        continue
                    }
                    if !explicitRetry, let checkpoint = try VoiceOrganizationRecovery.progress(for: conversation, context: context),
                       !checkpoint.issues.isEmpty { continue }
                    if conversation.endedAt == nil {
                        conversation.endedAt = .now
                        conversation.state = "interrupted"
                        try context.save()
                    }
                    let originalWords = try VoiceConversationStore.userWords(for: conversation, context: context)
                    let audioURL = Self.audioDirectory.appending(path: conversation.audioName)
                    if originalWords.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let hasAudio = FileManager.default.fileExists(atPath: audioURL.path)
                            && ((try? AVAudioFile(forReading: audioURL).length) ?? 0) > 0
                        if !hasAudio {
                            // Retain the diagnostic session, but do not retry an empty recording forever.
                            conversation.state = "empty"
                            try context.save()
                            continue
                        }
                    }
                    try requireConfirmedRecovery(conversation)
                    let words = try VoiceConversationStore.userWords(for: conversation, context: context)
                    guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    try await process(conversation)
                } catch { self.error = error.localizedDescription; continue }
            }
            if let message = try VoiceOrganizationRecovery.pendingMessage(context: context, now: now) {
                error = message; organizationNeedsRetry = true
            }
        } catch { self.error = error.localizedDescription }
    }

    /// A normal End can wait for backup without having any queued audio recovery.
    /// The existing local conversation state is the durable, session-scoped retry marker.
    func resumeAcknowledgedOrganization() async {
        guard savesTalks, !isActive, !isProcessing, !recoveringAudio, let context,
              let scope=memoryScope(),let owner=organizationOwner() else { return }
        do {
            let pending = try context.fetch(FetchDescriptor<VoiceConversation>(
                predicate: #Predicate { !$0.applied && $0.isJournalSession && $0.state == "awaitingTranscriptAck" },
                sortBy: [SortDescriptor(\.startedAt)]))
            for conversation in pending {
                guard !isActive, !isProcessing, !recoveringAudio,
                      memoryScope() == scope,organizationOwner() == owner else { return }
                guard let package = try? turnCapture.transcriptPackage(sessionID: conversation.id),
                      turnCapture.transcriptAcknowledged(sessionID: conversation.id, revision: package.revision),
                      (try? turnCapture.prepareContributionUpload(sessionID: conversation.id, owner:owner)) == true else { continue }
                do { try await process(conversation) }
                catch { self.error = error.localizedDescription }
            }
        } catch { self.error = error.localizedDescription }
    }

    /// Foreground/day-rollover fallback; the persisted HWMT queue owns retries and coverage.
    func reflectCompletedDay() async {
        guard savesTalks else { return }
        await hwmt.pump()
    }

    func hwmtSources(owner: String?) throws -> [TurnSession] {
        guard let context else { throw HWMT.Failure.held }
        let account = owner?.hasPrefix("account:") == true ? String(owner!.dropFirst(8)) : nil
        var sessions = try turnCapture.hwmtSnapshots(owner: account)
        let talks = try context.fetch(FetchDescriptor<VoiceConversation>()).filter { $0.isJournalSession }
        for talk in talks where !sessions.contains(where: { $0.conversationID == talk.id.uuidString }) {
            guard let data = talk.hwmtRestoredSession else { continue }
            let stored = try JSONDecoder().decode(StoredConversation.self, from: data); try stored.validate()
            sessions.append(TurnSession(conversationID: stored.conversationID, dayKey: stored.dayKey, timeZone: stored.timeZone,
                startedAt: stored.startedAt, endedAt: stored.endedAt, state: stored.state, revision: stored.revision,
                turns: stored.turns.map { .init(id: $0.id, sessionID: stored.conversationID, speaker: $0.speaker, startMS: $0.startMS,
                    endMS: $0.endMS, receivedAt: $0.receivedAt, text: $0.text, sourceEventIDs: [], interrupted: $0.interrupted,
                    interruptionStatus: $0.interruptionStatus, completion: $0.completion, boundary: $0.boundary, heard: $0.heard, changedAtRevision: stored.revision) }))
        }
        return sessions.map { original in
            var session = original
            guard let talk = talks.first(where: { $0.id.uuidString == session.conversationID }) else {
                session.integrityWarning = "Local session metadata unavailable"; return session
            }
            do {
                guard !legacyCaptions.loadFailed, legacyCaptions.pending(talk.id).isEmpty else { throw HWMT.Failure.held }
                if audioRecovery.record(talk.id)?.transcriptWorkflow == true {
                    guard session.transcriptFinalized == true else { throw HWMT.Failure.held }
                    if let append = session.recoveryAppend, !append.text.isEmpty {
                        session.turns.append(.init(id: "hwmt-recovery:" + append.operationID.uuidString, sessionID: session.conversationID,
                            speaker: "user", receivedAt: session.endedAt ?? session.startedAt, text: append.text, sourceEventIDs: [], interrupted: true,
                            interruptionStatus: "recovery_not_time_aligned", completion: "session_closed", boundary: "hwmt_confirmed_recovery", changedAtRevision: session.revision))
                        session.state = "interrupted"
                    }
                    return session
                }
                if talk.state == "capturing", isActive, talk.recoveredUserWords == nil, audioRecovery.record(talk.id)?.phase == "recording" {
                    try requireNoPendingChoice(talk)
                } else { try requireConfirmedRecovery(talk) }
                // A completed recovered-audio contribution independently retains the selected source.
                // Candidate/unconfirmed recovery never becomes analysis evidence.
                let receipt = try context.fetch(FetchDescriptor<VoiceJournalContribution>()).first { $0.conversationID == talk.id }
                let sections = try receipt.map { try JSONDecoder().decode(VoiceJournalSections.self,from:$0.sections) }
                if talk.recoveredUserWords != nil || sections?.sourceKind == "recoveredAudio" {
                    guard talk.applied, let receipt, sections?.sourceKind == "recoveredAudio",
                          talk.recoveredUserWords == nil || talk.recoveredUserWords == receipt.userWords else { throw HWMT.Failure.held }
                    try sections?.validate(userWords:receipt.userWords)
                    session.turns = session.turns.map { turn in
                        var alternative=turn;alternative.boundary="hwmt_alternative_caption_context";return alternative
                    }
                    session.turns.append(.init(id:"hwmt-confirmed-recovery:"+HWMT.hash(receipt.userWords),sessionID:session.conversationID,
                        speaker:"user",receivedAt:session.endedAt ?? session.startedAt,text:receipt.userWords,sourceEventIDs:[],interrupted:true,
                        interruptionStatus:"confirmed_recovery_not_time_aligned",completion:"session_closed",boundary:"hwmt_confirmed_recovery",changedAtRevision:session.revision))
                    session.state="interrupted" // An alternative recovery is never presented as a complete acoustically aligned story.
                }
            } catch { session.integrityWarning = "Recovery/caption source review needed" }
            return session
        }
    }

    /// Explicit paid refresh only; late edits must not silently cause repeated reflection charges.
    func refreshReflection(for entry: DailyEntry) async -> String? {
        guard savesTalks, !isActive, !isProcessing, !isReflecting, let context else { return "Finish the talk first." }
        isReflecting = true
        defer { isReflecting = false }
        do {
            guard persistence?.save(context) == true else { return "Save the journal before refreshing." }
            let findings = try context.fetch(FetchDescriptor<AIFinding>())
            let conversations = try context.fetch(FetchDescriptor<VoiceConversation>(predicate: #Predicate { $0.isJournalSession }))
            for talk in conversations { _ = try? VoiceConversationStore.resolveDayKey(for: talk, context: context) }
            try context.save()
            guard let finding = findings.first(where: { $0.dayKey == entry.dayKey }), finding.hwmtState == nil,
                VoiceReflectionPolicy.canRefresh(entry, finding: finding, conversations: conversations) else {
                return "Reflection is up to date or waiting for a saved talk."
            }
            guard let key = try AIRequestGateway.credential(), !key.isEmpty else { return "Add your OpenAI key in Settings." }
            let revision = entry.updatedAt
            let entries = try context.fetch(FetchDescriptor<DailyEntry>(sortBy: [SortDescriptor(\.date)]))
            let payload = try await OpenAIClient.analyze(today: entry, history: entries, apiKey: key)
            try VoiceReflectionPolicy.save(payload, entry: entry, sourceUpdatedAt: revision, context: context)
            return nil
        } catch { return "Reflection unchanged. \(error.localizedDescription)" }
    }

    private func receive(_ event: LiveVoiceEvent) throws {
        guard savesTalks, let current, let context else { return }
        if event.type == "session.started" {
            current.remoteID = (event.object["session"] as? [String: Any])?["id"] as? String
            try context.save()
        }
        try captureCaption(event, conversation: current)
    }

    func captureCaption(_ event: LiveVoiceEvent, conversation: VoiceConversation) throws {
        guard savesTalks, let context, let speaker = event.speaker, let text = event.text else { return }
        if !turnCapture.hasSession(conversation.id) {
            try captureLegacyCaption(event, conversation: conversation, speaker: speaker, text: text)
            if !captionProjectionFailures.contains(conversation.id) {diagnosticCaptionSaved(conversation.id)}
            return
        }
        let priorSpeaker = turnCapture.retainedPieces(for: conversation.id)?.last?.speaker
        turnCapture.receive(event, sessionID: conversation.id)
        if turnCapture.localError != nil {diagnostics.record(.outboxSaveFailed,context:diagnosticContext(conversation.id),failure:.operation)}
        if let priorSpeaker, priorSpeaker != speaker {
            // A speaker transition requests a checkpoint, never proves turn completion.
            Task { await syncTurns?(false) }
        }
        do {
            if let pieces = turnCapture.retainedPieces(for: conversation.id) {
                try VoiceConversationStore.materialize(pieces, conversation: conversation, context: context, save: saveCaption)
            } else {
                try VoiceConversationStore.receive(
                    .init(conversation: conversation, eventID: event.id, speaker: speaker, text: text,
                          startMS: event.startMS, endMS: event.endMS, receivedAt: event.receivedAt),
                    conversation: conversation, context: context, save: saveCaption)
            }
            diagnosticCaptionSaved(conversation.id)
            let repaired = captionProjectionFailures.remove(conversation.id) != nil
            if repaired && captionProjectionFailures.isEmpty { error = nil }
        } catch {
            diagnostics.record(.captionSaveFailed,context:diagnosticContext(conversation.id),failure:.category(error))
            captionProjectionFailures.insert(conversation.id)
            self.error = "Caption storage needs retry. Keep the app open; retry the saved conversation before organizing it."
            throw error
        }
    }

    private func captureLegacyCaption(_ event: LiveVoiceEvent, conversation: VoiceConversation, speaker: String, text: String) throws {
        guard let context else { return }
        do {
            try legacyCaptions.requireReadable()
            let retained = legacyCaptions.pending(conversation.id)
            let sequence = retained.first(where: { $0.piece.id == event.id })?.piece.sequence
                ?? max(conversation.nextSequence, (retained.map { $0.piece.sequence }.max() ?? -1) + 1)
            let piece = TurnPiece(id: event.id, speaker: speaker, text: text, startMS: event.startMS,
                                  endMS: event.endMS, sequence: sequence, receivedAt: event.receivedAt)
            let entry = LegacyCaptionRecovery.Entry(sessionID: conversation.id,
                dayKey: try VoiceConversationStore.resolveDayKey(for: conversation, context: context), startedAt: conversation.startedAt, piece: piece)
            if !retained.isEmpty {
                let key = conversation.id.uuidString + ":" + event.id
                let existing: VoiceTranscriptFragment?
                do { existing = try lookupCaption(context, key) }
                catch {
                    // Do not lose the incoming words if the saved-prefix lookup itself is unavailable.
                    var uncertain = entry; uncertain.unresolvedSequenceBase = conversation.nextSequence
                    try legacyCaptions.retain(uncertain); markLegacyCaptionRetry(conversation.id); return
                }
                var queued = entry
                if retained.contains(where: { $0.unresolvedSequenceBase != nil }) {
                    queued.unresolvedSequenceBase = conversation.nextSequence
                }
                if let existing {
                    let prior = TurnPiece(id: event.id, speaker: existing.speaker, text: existing.text,
                        startMS: existing.startMS, endMS: existing.endMS, sequence: existing.sequence, receivedAt: existing.receivedAt)
                    if LegacyCaptionRecovery.sameEvent(prior, piece) {
                        // A transport replay is already in the prefix. Preserve its first receipt/order;
                        // it must not reserve a new slot ahead of the still-pending words.
                        do { try replayLegacyCaptions(for: conversation) }
                        catch { markLegacyCaptionRetry(conversation.id) }
                        return
                    }
                    queued.piece.sequence = existing.sequence // Changed source, same identity: hold, never append it as a new event.
                }
                try legacyCaptions.retain(queued) // Genuinely later words remain durable before projection retry.
                do { try replayLegacyCaptions(for: conversation) }
                catch { markLegacyCaptionRetry(conversation.id) } // Capture can continue from the journal.
                return
            }
            var lookupCompleted = false
            do {
                let key = conversation.id.uuidString + ":" + event.id
                let existing = try lookupCaption(context, key)
                lookupCompleted = true
                if let existing {
                    let prior = TurnPiece(id: event.id, speaker: existing.speaker, text: existing.text, startMS: existing.startMS,
                                          endMS: existing.endMS, sequence: existing.sequence, receivedAt: existing.receivedAt)
                    guard LegacyCaptionRecovery.sameEvent(prior, piece) else {
                        throw JournalRecordingError.message("A caption retry changed its original source; review is needed.")
                    }
                } else {
                    try VoiceConversationStore.receive(.init(conversation: conversation, eventID: event.id, speaker: speaker,
                        text: text, startMS: event.startMS, endMS: event.endMS, receivedAt: event.receivedAt),
                        conversation: conversation, context: context, save: saveCaption)
                }
                captionProjectionFailures.remove(conversation.id)
                if !captionProjectionNeedsRetry { error = nil }
            } catch {
                // The immutable entry was built before rollback. Never retry an empty rolled-back context.
                var failed = entry
                if !lookupCompleted { failed.unresolvedSequenceBase = conversation.nextSequence }
                try legacyCaptions.retain(failed)
                markLegacyCaptionRetry(conversation.id)
            }
        } catch {
            markLegacyCaptionRetry(conversation.id)
            self.error = "Talk must stop: " + (captionProjectionError ?? "caption retry storage/source needs review.")
            throw error
        }
    }

    private func markLegacyCaptionRetry(_ id: UUID) {
        diagnostics.record(.captionSaveFailed,context:diagnosticContext(id),failure:.operation)
        captionProjectionFailures.insert(id)
        error = "Some captions are kept in local retry storage. Journal/cloud text may be incomplete until storage recovers; retry the saved conversation."
    }

    private func replayLegacyCaptions(for conversation: VoiceConversation) throws {
        guard let context else { return }
        try legacyCaptions.flushVolatile()
        let pending = legacyCaptions.pending(conversation.id)
        guard !pending.isEmpty else { return }
        let day = try VoiceConversationStore.resolveDayKey(for: conversation, context: context)
        guard pending.allSatisfy({ $0.dayKey == day && $0.startedAt == conversation.startedAt && $0.alternatives.isEmpty }) else {
            throw JournalRecordingError.message("Caption retry identity/source conflict needs review; both copies are kept.")
        }
        let prefix = conversation.id.uuidString + ":"
        let fragments = try VoiceConversationStore.fragments(for: conversation, context: context)
        var pieces = try fragments.map { fragment -> TurnPiece in
            guard fragment.id.hasPrefix(prefix) else { throw JournalRecordingError.message("Original caption identity needs review.") }
            return TurnPiece(id: String(fragment.id.dropFirst(prefix.count)), speaker: fragment.speaker, text: fragment.text,
                startMS: fragment.startMS, endMS: fragment.endMS, sequence: fragment.sequence, receivedAt: fragment.receivedAt)
        }
        let missing = pending.filter { entry in !pieces.contains(where: { $0.id == entry.piece.id }) }
        if !missing.isEmpty {
            guard conversation.recoveredUserWords == nil, !conversation.applied, conversation.state != "partiallySaved",
                  try VoiceOrganizationRecovery.progress(for: conversation, context: context) == nil else {
                throw JournalRecordingError.message("An organized or selected source needs review before adding queued captions. Both sources are kept.")
            }
        }
        guard pieces.map(\.sequence).sorted() == Array(0..<pieces.count) else {
            throw JournalRecordingError.message("The saved caption prefix has a gap; retry sources need review.")
        }
        var next = pieces.count
        for entry in pending.sorted(by: { $0.piece.sequence == $1.piece.sequence ? $0.key < $1.key : $0.piece.sequence < $1.piece.sequence }) {
            if let old = pieces.first(where: { $0.id == entry.piece.id }) {
                guard LegacyCaptionRecovery.sameEvent(old, entry.piece) else {
                    throw JournalRecordingError.message("Caption retry disagrees with saved words/timing/speaker. Both sources are kept.")
                }
                // A proved transport replay uses the immutable saved prefix's sequence and receipt.
            } else {
                var resolved = entry.piece
                if let base = entry.unresolvedSequenceBase {
                    guard base <= next else { throw JournalRecordingError.message("Uncertain caption ordering has an unexplained gap; all sources are kept.") }
                    resolved.sequence = next // Only a flagged provisional suffix can close a duplicate-prefix slot.
                } else {
                    guard resolved.sequence == next else { throw JournalRecordingError.message("Recorded caption ordering needs review. All sources are kept.") }
                }
                pieces.append(resolved); next += 1
            }
        }
        try VoiceConversationStore.materialize(pieces, conversation: conversation, context: context, save: saveCaption)
        if context.hasChanges { try saveCaption(context) }
        // A cached/in-memory match is not a durable acknowledgment. Read a separate store context.
        let verified = ModelContext(context.container); verified.autosaveEnabled = false
        let id = conversation.id
        guard let saved = try verified.fetch(FetchDescriptor<VoiceConversation>(predicate: #Predicate { $0.id == id })).first,
              saved.nextSequence == pieces.count, saved.journalDayKey == day, saved.startedAt == conversation.startedAt else {
            throw JournalRecordingError.message("Caption projection is not yet confirmed on disk; retry evidence is kept.")
        }
        let committed = try VoiceConversationStore.fragments(for: saved, context: verified)
        let expected = Dictionary(uniqueKeysWithValues: pieces.map { (prefix + $0.id, $0) })
        guard committed.count == expected.count, committed.allSatisfy({ f in
            guard let p = expected[f.id] else { return false }
            return f.sequence == p.sequence && f.speaker == p.speaker && f.text == p.text && f.startMS == p.startMS && f.endMS == p.endMS && f.receivedAt == p.receivedAt
        }) else { throw JournalRecordingError.message("Saved captions do not yet match retry evidence. Both copies are kept.") }
        try legacyCaptions.acknowledge(pending)
        captionProjectionFailures.remove(conversation.id)
        if !captionProjectionNeedsRetry { error = nil }
    }

    /// Recheck previously failed projections after background sync without rerunning organization or audio.
    func refreshCaptionSaveStatus() {
        guard !isActive, !isProcessing, !isFinalizing, !recoveringAudio, let context,
              !captionProjectionFailures.isEmpty else { return }
        do {
            let talks = try context.fetch(FetchDescriptor<VoiceConversation>())
            for talk in talks where captionProjectionFailures.contains(talk.id) {
                try? reconcileStagedCaptions(for: talk)
            }
        } catch { /* A failed read cannot prove a previous failure resolved. */ }
    }

    func reconcileStagedCaptions(for conversation: VoiceConversation) throws {
        guard let context else { return }
        do {
            guard !turnCapture.hasServerRecoveryHold(sessionID: conversation.id) else {
                throw JournalRecordingError.message(Self.sourceReviewHoldMessage)
            }
            try replayLegacyCaptions(for: conversation)
            guard let pieces = turnCapture.retainedPieces(for: conversation.id) else { return }
            let recovery = turnCapture.recoveryRows.first { $0.sessionID == conversation.id.uuidString && $0.accepted }
            if recovery != nil {
                let existing = try VoiceConversationStore.fragments(for: conversation, context: context)
                let ids = Set(existing.map(\.id))
                let addsCaptions = pieces.contains { !ids.contains(conversation.id.uuidString + ":" + $0.id) }
                if addsCaptions {
                    let progress = try VoiceOrganizationRecovery.progress(for: conversation, context: context)
                    guard conversation.recoveredUserWords == nil, !conversation.applied,
                          conversation.state != "partiallySaved", progress == nil else {
                        throw JournalRecordingError.message("This talk already has a selected or organized source. Both copies need source review before adding captions.")
                    }
                }
            }
            if let session = turnCapture.snapshots.first(where: { $0.conversationID == conversation.id.uuidString }) {
                try VoiceConversationStore.pinDayKey(session.dayKey, for: conversation, context: context)
            }
            try VoiceConversationStore.materialize(pieces, conversation: conversation, context: context, save: saveCaption)
            if recovery?.needsProjection == true {
                try turnCapture.markRecoveryProjection(sessionID: conversation.id, message: nil)
            }
            let repaired = captionProjectionFailures.remove(conversation.id) != nil
            if repaired && captionProjectionFailures.isEmpty { error = nil }
        } catch {
            captionProjectionFailures.insert(conversation.id)
            self.error = captionProjectionIsSourceReview ? Self.sourceReviewHoldMessage
                : legacyCaptions.hasUnconfirmedWrites || legacyCaptions.loadFailed
                    ? captionProjectionError : "Saved caption storage needs review or retry. The original text and phone checkpoint are kept."
            throw error
        }
    }

    /// Explicit recovery imports only validated missing raw captions; it never reruns journal organization.
    func saveAcceptedCloudRecovery(sessionID: UUID) {
        guard !isActive, !isProcessing, !recoveringAudio, let context else { return }
        do {
            guard let conversation = try context.fetch(FetchDescriptor<VoiceConversation>()).first(where: { $0.id == sessionID }) else {
                throw JournalRecordingError.message("Original phone session is missing. The verified cloud recovery copy is kept for review.")
            }
            try reconcileStagedCaptions(for: conversation)
        } catch {
            try? turnCapture.markRecoveryProjection(sessionID: sessionID,
                message: "Cloud recovery is saved separately. This phone's selected or organized source needs review or storage retry.")
            self.error = "Cloud recovery is kept. Original phone captions and journal are unchanged where source review is required."
        }
    }

    func closed(confirmed: Bool, conversation: VoiceConversation?) async {
        diagnostics.record(.captureClosed,context:diagnosticContext(conversation?.id),confirmed:confirmed)
        defer { isFinalizing = false; Task { await hwmt.pump() } }
        turnCheckpointTask?.cancel(); turnCheckpointTask = nil
        if let conversation {
            turnCapture.finish(id: conversation.id, confirmed: confirmed)
            // Raw checkpoint backup must not depend on a successful AI organization.
            Task { await syncTurns?(true) }
        }
        guard savesTalks else {
            current = nil
            status = "Talk ended"
            error = confirmed ? nil : live.message
            return
        }
        guard let current = conversation, let context else { return }
        do {
            try reconcileStagedCaptions(for: current)
            current.endedAt = .now
            current.closeConfirmed = confirmed
            current.durationSeconds = live.seconds
            current.state = confirmed ? "pending" : "interrupted"
            current.failure = confirmed ? nil : live.message
            try context.save()
            diagnostics.record(.captureCloseSaved,context:diagnosticContext(current.id),count:diagnosticCaptionCounts[current.id],confirmed:confirmed)
            try audioRecovery.stopped(id: current.id, audioName: current.audioName, at: current.endedAt!, interrupted: !confirmed)
            recoveryRevision += 1
            if !confirmed {
                error = live.message
                isFinalizing = false // Audio has already stopped before onClosed fires.
                await recoverPending()
                return
            }
            if turnCapture.hasSession(current.id), organizeOverride == nil {
                try await process(current)
                return
            }
            let words = try VoiceConversationStore.userWords(for: current, context: context)
            guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                error = "No words were transcribed. Your audio is kept. Try again."
                return
            }
            try await process(current)
        } catch {diagnostics.record(.finalizationFailed,context:diagnosticContext(conversation?.id),failure:.category(error));self.error = error.localizedDescription}
    }

    private func recoverStoppedAudio(context: ModelContext, now: Date, explicitRetry: Bool) async throws {
        let allTalks = try context.fetch(FetchDescriptor<VoiceConversation>()).filter { $0.isJournalSession }
        if organizeOverride == nil {
            for talk in allTalks where !talk.applied && !turnCapture.hasSession(talk.id) && talk.state != VoiceOrganizationRecovery.restoredHoldState {
                guard let day = try? VoiceConversationStore.resolveDayKey(for: talk, context: context), DateEditPolicy.isEditable(dayKey: day, now: now) else { continue }
                do {
                    if talk.endedAt == nil { talk.endedAt = now; talk.state = "interrupted"; try context.save() }
                    try ensureFullTranscriptSession(talk, context: context)
                } catch { self.error = error.localizedDescription }
            }
        }
        // Retained historical holds still need truthful status, but must not restart audio recovery.
        for talk in allTalks where talk.state == "readOnly" && turnCapture.hasSession(talk.id) {
            try? reconcileStagedCaptions(for: talk)
        }
        for talk in allTalks where !talk.applied && talk.state != "readOnly" && needsTranscriptFallback(talk) && turnCapture.hasSession(talk.id) && organizeOverride == nil
            && (explicitRetry || talk.state != "awaitingTranscriptAck") {
            do { try await recoverTranscriptAudio(talk, context: context, now: now) }
            catch { self.error = error.localizedDescription }
        }
        let talks = allTalks.filter { !turnCapture.hasSession($0.id) || organizeOverride != nil }
        var held = Set<UUID>()
        for talk in talks {
            do {
                try VoiceOrganizationRecovery.requireKnownOrganization(talk)
                try reconcileStagedCaptions(for: talk)
                if let record = audioRecovery.record(talk.id), record.resolved,
                   let receipt = record.choiceHistory?.last,
                   !choiceProjectionMatches(talk) || talk.failure == AudioRecoveryLedger.choiceHoldMessage {
                    try audioRecovery.update(talk.id) { $0.pendingChoice = receipt; $0.phase = "choosing"; $0.choice = nil }
                }
            }
            catch { held.insert(talk.id) } // One conflicting projection must not starve independent sessions.
        }
        for talk in talks where !held.contains(talk.id) && !talk.applied && (!talk.closeConfirmed || talk.failure == AudioRecoveryLedger.choiceHoldMessage || talk.recoveredUserWords != nil) {
            if talk.endedAt == nil {
                talk.endedAt = now; talk.state = "interrupted"; try context.save()
            }
            try audioRecovery.stopped(id: talk.id, audioName: talk.audioName, at: talk.endedAt!, interrupted: true)
            // A missing local decision is not proof that restored/legacy recovered text was accepted.
            if let words = talk.recoveredUserWords, audioRecovery.record(talk.id)?.attempts.isEmpty == true,
               audioRecovery.record(talk.id)?.choice != "rerunRequested" {
                try audioRecovery.update(talk.id) {
                    $0.attempts.append(.init(at: now, text: words, outcome: "existingRecoveredSourceNeedsReview"))
                    $0.phase = "review"; $0.choice = nil
                }
            }
            if talk.recoveredUserWords != nil, audioRecovery.record(talk.id)?.choiceHistory?.last == nil,
               audioRecovery.record(talk.id)?.pendingChoice == nil, audioRecovery.record(talk.id)?.choice != "rerunRequested" {
                try audioRecovery.update(talk.id) { $0.phase = "review"; $0.choice = nil }
            }
            if talk.failure == AudioRecoveryLedger.choiceHoldMessage, audioRecovery.record(talk.id)?.pendingChoice == nil {
                try audioRecovery.update(talk.id) { $0.phase = "review"; $0.choice = nil }
            }
        }
        for record in audioRecovery.records where record.pendingChoice == nil && (record.phase == "queued" || (explicitRetry && record.phase == "failed")) {
            guard !held.contains(record.id), let talk = talks.first(where: { $0.id == record.id }) else { continue }
            isProcessing = true; status = "Recovering interrupted audio…"
            let task = Task { try await transcribeAudio(record.audioName, Self.audioDirectory) }
            let lease = AudioRecoveryBackgroundLease()
            lease.begin { task.cancel() }
            defer { lease.end(); isProcessing = false }
            do {
                try audioRecovery.update(record.id) { $0.phase = "running" }
                let text = try await task.value
                if task.isCancelled { throw CancellationError() }
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw JournalRecordingError.message("No speech recovered.") }
                try Task.checkCancellation()
                let captions = try VoiceConversationStore.fragments(for: talk, context: context)
                    .filter { $0.speaker == "user" }.map(\.text).joined()
                let agrees = talk.recoveredUserWords == nil && AudioRecoveryLedger.agrees(captions: captions, recovered: text)
                try audioRecovery.update(record.id) {
                    $0.attempts.append(.init(at: now, text: text, outcome: agrees ? "exactMatch" : "uncertainOverlap"))
                    $0.phase = agrees ? "resolved" : "review"
                    $0.choice = agrees ? "captions" : nil
                }
                if !agrees { error = "Recovered microphone text differs from live captions. Review it before updating the journal." }
            } catch {
                let cancelled = error is CancellationError || task.isCancelled
                task.cancel()
                try audioRecovery.update(record.id) {
                    $0.attempts.append(.init(at: now, text: nil, outcome: cancelled ? "suspended" : "recognitionFailed"))
                    $0.phase = cancelled ? "queued" : "failed"
                }
                self.error = cancelled ? "Audio recovery queued until the app can run again." : "On-device recovery failed or isn't available. Captions and audio are kept; retry recovery."
            }
        }
        maintainRecoveryAudio(now: now)
        recoveryRevision += 1
    }

    private func needsTranscriptFallback(_ talk: VoiceConversation) -> Bool {
        !talk.closeConfirmed || talk.recoveredUserWords != nil
            || audioRecovery.record(talk.id)?.latestText != nil
            || audioRecovery.record(talk.id)?.pendingChoice?.selectedRecovered != nil
    }

    private func recoverTranscriptAudio(_ talk: VoiceConversation, context: ModelContext, now: Date) async throws {
        try VoiceOrganizationRecovery.requireKnownOrganization(talk)
        try reconcileStagedCaptions(for: talk)
        if talk.endedAt == nil {
            talk.endedAt = now; talk.state = "interrupted"; try context.save()
        }
        turnCapture.finish(id: talk.id, confirmed: false, at: talk.endedAt!)
        try audioRecovery.stopped(id: talk.id, audioName: talk.audioName, at: talk.endedAt!, interrupted: true)
        let scope = memoryScope()
        if (turnCapture.retainedPieces(for: talk.id) ?? []).allSatisfy({ $0.text.isEmpty }),
           audioRecovery.record(talk.id)?.latestText == nil, talk.recoveredUserWords == nil,
           !FileManager.default.fileExists(atPath: Self.audioDirectory.appending(path: talk.audioName).path) {
            talk.state = "empty"; try context.save()
            try turnCapture.completeTranscriptRecovery(sessionID: talk.id, append: nil)
            return
        }
        // This method is serialized by recoverPending; no prior recognizer is still running here.
        if let record = audioRecovery.record(talk.id), record.transcriptionRunning == true,
           let operation = record.recoveryOperationID {
            try audioRecovery.failTranscriptRecovery(id: talk.id, operation: operation, cancelled: true, now: now)
        }
        if let operation = try audioRecovery.beginTranscriptRecovery(id: talk.id) {
            // A previously saved recognition result remains the exact fallback; no second recognition is needed.
            let existing = audioRecovery.record(talk.id)?.latestText ?? audioRecovery.record(talk.id)?.pendingChoice?.selectedRecovered ?? talk.recoveredUserWords
            isProcessing = true; status = "Recovering interrupted audio…"
            defer { isProcessing = false }
            if let existing, !existing.isEmpty {
                try audioRecovery.finishTranscriptRecovery(id: talk.id, operation: operation, text: existing)
            } else {
                let task = Task { try await transcribeAudio(talk.audioName, Self.audioDirectory) }
                let lease = AudioRecoveryBackgroundLease(); lease.begin { task.cancel() }
                defer { lease.end() }
                let text: String
                do {
                    text = try await task.value
                    try Task.checkCancellation()
                    guard !task.isCancelled, memoryScope() == scope else { throw CancellationError() }
                    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw JournalRecordingError.message("No speech recovered.") }
                } catch {
                    let cancelled = error is CancellationError || task.isCancelled || memoryScope() != scope
                    task.cancel()
                    try audioRecovery.failTranscriptRecovery(id: talk.id, operation: operation, cancelled: cancelled, now: now)
                    throw error
                }
                // Disk errors do not consume a transcription retry or permit audio deletion.
                try audioRecovery.finishTranscriptRecovery(id: talk.id, operation: operation, text: text)
            }
        }
        guard memoryScope() == scope else { throw SupabaseBackupError.differentOwner }
        if let record = audioRecovery.record(talk.id), record.recoveryAppend != nil || (record.transcriptionFailures ?? 0) >= 3 {
            try turnCapture.completeTranscriptRecovery(sessionID: talk.id, append: record.recoveryAppend)
            await syncTurns?(true)
        }
    }

    func maintainRecoveryAudio(now: Date = .now) {
        guard !isActive, let context else { return }
        do {
            let talks = try context.fetch(FetchDescriptor<VoiceConversation>())
            let applied = Set(talks.filter {
                $0.applied && !legacyCaptions.loadFailed && legacyCaptions.pending($0.id).isEmpty
                    && (try? requireConfirmedRecovery($0)) != nil
            }.map(\.id))
            try audioRecovery.cleanupTranscriptAudio(directory: Self.audioDirectory, now: now)
            let held = audioRecovery.records.filter { $0.phase != "expired" && $0.overdue(now) && (!$0.managed || !$0.resolved || !applied.contains($0.id)) }
            audioRetentionWarning = held.isEmpty ? nil : "\(held.count) recording(s) are older than two days and kept because recovery/journaling is unresolved or they predate the new policy. Existing recordings require approval before deletion."
            recoveryRevision += 1
        } catch { self.error = error.localizedDescription }
    }

    private func process(_ conversation: VoiceConversation) async throws {
        guard savesTalks,!isProcessing,let context,!conversation.applied else{return}
        let trace=diagnosticContext(conversation.id),began=ProcessInfo.processInfo.systemUptime,scope=memoryScope()
        diagnostics.record(.organizationStarted,context:trace)
        do {
            try await processSaved(conversation)
            diagnostics.record(conversation.applied ? .organizationSaved:.organizationPartial,context:trace,elapsed:ProcessInfo.processInfo.systemUptime-began)
            // A durable source/receipt needs backup even when no journal field changed.
            // Navigation is not a save event, and a different owner must not trigger it.
            if conversation.applied, memoryScope() == scope {
                await organizationSaved?()
                if memoryScope() == scope, let cloud, let persistence {
                    await cloud.syncPending(context, persistence: persistence)
                }
            }
        } catch {diagnostics.record(.organizationFailed,context:trace,failure:.category(error),elapsed:ProcessInfo.processInfo.systemUptime-began);throw error}
    }
    private func processSaved(_ conversation: VoiceConversation) async throws {
        guard savesTalks, !isProcessing, let context, !conversation.applied else { return }
        try VoiceOrganizationRecovery.requireKnownOrganization(conversation)
        if let organizeOverride {
            try requireConfirmedRecovery(conversation)
            try reconcileStagedCaptions(for: conversation)
            let day = try VoiceConversationStore.resolveDayKey(for: conversation, context: context)
            guard DateEditPolicy.isEditable(dayKey: day) else { throw JournalRecordingError.message("Journal date is read-only.") }
            try await organizeOverride(conversation)
            return
        }
        try ensureFullTranscriptSession(conversation, context: context)
        do { try await processFullTranscript(conversation, context: context) }
        catch {
            organizationNeedsRetry = true; conversation.failure = error.localizedDescription
            try? context.save(); throw error
        }
    }

    private func ensureFullTranscriptSession(_ talk: VoiceConversation, context: ModelContext) throws {
        if turnCapture.hasSession(talk.id) { return }
        try VoiceOrganizationRecovery.requireKnownOrganization(talk)
        try replayLegacyCaptions(for: talk)
        let day = try VoiceConversationStore.resolveDayKey(for: talk, context: context)
        guard let ended = talk.endedAt else { throw JournalRecordingError.message("Finish the conversation before organization.") }
        let fragments = try VoiceConversationStore.fragments(for: talk, context: context)
        let prefix = talk.id.uuidString + ":"
        let pieces = try fragments.map { fragment -> TurnPiece in
            guard fragment.id.hasPrefix(prefix) else { throw SupabaseBackupError.invalidRecord }
            return TurnPiece(id: String(fragment.id.dropFirst(prefix.count)), speaker: fragment.speaker, text: fragment.text,
                startMS: fragment.startMS, endMS: fragment.endMS, sequence: fragment.sequence, receivedAt: fragment.receivedAt)
        }
        var source = TurnSession(conversationID: talk.id.uuidString, dayKey: day, timeZone: "legacy_unrecorded",
            startedAt: talk.startedAt, endedAt: ended, state: talk.closeConfirmed ? "ended" : "interrupted", revision: 1)
        source.transcriptFinalized = talk.closeConfirmed
        try turnCapture.adoptClosedSession(source, pieces: pieces)
    }

    /// One frozen source and one durable response; provider retries never replace a saved result.
    private func processFullTranscript(_ conversation: VoiceConversation, context: ModelContext) async throws {
        try reconcileStagedCaptions(for: conversation)
        let scope = memoryScope()
        let day = try VoiceConversationStore.resolveDayKey(for: conversation, context: context)
        guard DateEditPolicy.isEditable(dayKey: day) else {
            conversation.state = "readOnly"
            try context.save()
            throw JournalRecordingError.message("This older journal date is read-only. The complete conversation is kept.")
        }
        guard conversation.endedAt != nil else { throw JournalRecordingError.message("Finish the conversation before organization.") }
        if needsTranscriptFallback(conversation) {
            guard let record = audioRecovery.record(conversation.id),
                  record.recoveryAppend != nil || (record.transcriptionFailures ?? 0) >= 3 else {
                throw JournalRecordingError.message("Interrupted audio recovery is pending. The live transcript is saved; retry recovery.")
            }
            try turnCapture.completeTranscriptRecovery(sessionID: conversation.id, append: record.recoveryAppend)
        }
        try turnCapture.prepareFullTranscriptUpload(sessionID: conversation.id)
        let package = try turnCapture.transcriptPackage(sessionID: conversation.id)
        guard !package.transcript.isEmpty else { throw JournalRecordingError.message("No transcript text was received. The session is kept.") }
        try audioRecovery.register(id: conversation.id, audioName: conversation.audioName)
        try audioRecovery.freezeTranscript(id: conversation.id, package: package)
        conversation.hwmtRestoredSession = try JSONEncoder().encode(package)
        try context.save()
        isProcessing = true; savedDay = nil; completedWithoutJournalAddition = false; status = "Saving complete conversation…"
        defer { isProcessing = false; recoveryRevision += 1 }
        await syncTurns?(true)
        try Task.checkCancellation()
        guard memoryScope() == scope else { throw SupabaseBackupError.differentOwner }
        guard turnCapture.transcriptAcknowledged(sessionID: conversation.id, revision: package.revision) else {
            // Legacy partial-save states carry provenance holds; never replace them
            // with the new full-transcript wait marker.
            if ["pending","interrupted","awaitingTranscriptAck"].contains(conversation.state) {
                conversation.state = "awaitingTranscriptAck"
                try context.save()
            }
            throw JournalRecordingError.message("Conversation is saved on this phone and waiting for Supabase confirmation. Organization will retry after backup.")
        }
        // Stop the backup-only automatic retry before any provider request. Provider/save
        // failures keep their existing explicit/activation recovery behavior, not a paid timer loop.
        if conversation.state == "awaitingTranscriptAck" {
            conversation.state = "pending"
            try context.save()
        }
        // The recovered source is now finalized and durably acknowledged. A prior
        // Live disconnection error no longer describes this organization attempt.
        // New provider/application failures are still surfaced by the caller.
        status = "Organizing complete conversation…"; error = nil
        let fields: FullJournalFields
        if let saved = audioRecovery.record(conversation.id)?.organizedFields { fields = saved }
        else {
            fields = try await organizeTranscript(package.transcript)
            try Task.checkCancellation()
            guard memoryScope() == scope else { throw SupabaseBackupError.differentOwner }
            guard try turnCapture.transcriptPackage(sessionID: conversation.id) == package else { throw SupabaseBackupError.conflict }
            try audioRecovery.saveOrganizedFields(id: conversation.id, revision: package.revision, fields: fields)
        }
        let outcome = try VoiceOrganizationRecovery.applyFull(fields, package: package, talk: conversation, context: context)
        // A valid empty response finishes this session without adding journal text.
        // Keep its receipt/source and avoid a fabricated journal-save confirmation or tab jump.
        completedWithoutJournalAddition = fields.sections.items.isEmpty
        organizationNeedsRetry = false; error = nil
        savedDay = completedWithoutJournalAddition ? nil : outcome.entry?.dayKey
        status = completedWithoutJournalAddition ? "Conversation saved. No new journal content was added." : "Saved"
    }

    static var audioDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "LiveVoiceAudio", directoryHint: .isDirectory)
    }
}

@MainActor
enum VoiceReflectionPolicy {
    static func canRefresh(_ entry: DailyEntry, finding: AIFinding, conversations: [VoiceConversation], now: Date = .now) -> Bool {
        entry.dayKey < DateKeys.dayKey(for: now) && finding.sourceUpdatedAt != entry.updatedAt
            && AnalysisPolicy.isReady(text: entry.userText)
            && !conversations.contains { !$0.applied && $0.state != "empty" && ($0.journalDayKey == nil || $0.journalDayKey == entry.dayKey) }
    }

    static func save(_ payload: FindingPayload, entry: DailyEntry, sourceUpdatedAt: Date, context: ModelContext) throws {
        guard entry.updatedAt == sourceUpdatedAt else {
            throw JournalRecordingError.message("This day changed while reflecting. Try again when ready.")
        }
        let key = entry.dayKey
        let existing = try context.fetch(FetchDescriptor<AIFinding>(predicate: #Predicate { $0.dayKey == key })).first
        guard existing?.hwmtState == nil else { throw HWMT.Failure.sourceChanged }
        let finding = existing ?? AIFinding(dayKey: key, date: entry.date, payload: payload)
        let old = (finding.health, finding.wealth, finding.mood, finding.time, finding.pattern,
                   finding.helped, finding.hurt, finding.nextAction, finding.sourceUpdatedAt, finding.createdAt)
        finding.health = payload.health
        finding.wealth = payload.wealth
        finding.mood = payload.mood
        finding.time = payload.time
        finding.pattern = payload.pattern
        finding.helped = payload.helped
        finding.hurt = payload.hurt
        finding.nextAction = payload.nextAction
        finding.sourceUpdatedAt = sourceUpdatedAt
        finding.createdAt = .now
        if existing == nil { context.insert(finding) }
        do { try context.save() } catch {
            if existing == nil { context.delete(finding) }
            else {
                (finding.health, finding.wealth, finding.mood, finding.time, finding.pattern,
                 finding.helped, finding.hurt, finding.nextAction, finding.sourceUpdatedAt, finding.createdAt) = old
            }
            throw error
        }
    }

    static func next(entries: [DailyEntry], findings: [AIFinding], conversations: [VoiceConversation], now: Date = .now)
        -> DailyEntry?
    {
        let pending = conversations.filter { !$0.applied && $0.state != "empty" }
        guard pending.allSatisfy({ $0.journalDayKey != nil }) else { return nil }
        let completedKeys = Set(conversations.filter { $0.applied }.compactMap(\.journalDayKey))
        let pendingKeys = Set(pending.compactMap(\.journalDayKey))
        return entries.sorted { $0.dayKey < $1.dayKey }.first { entry in
            entry.dayKey < DateKeys.dayKey(for: now) && completedKeys.contains(entry.dayKey)
                && !pendingKeys.contains(entry.dayKey) && AnalysisPolicy.isReady(text: entry.userText)
                && !findings.contains(where: { $0.dayKey == entry.dayKey })
        }
    }
}

/// End the assertion at expiration, without waiting for asynchronous Speech cleanup.
@MainActor
private final class AudioRecoveryBackgroundLease {
    private var token: UIBackgroundTaskIdentifier = .invalid
    func begin(cancel: @escaping () -> Void) {
        token = UIApplication.shared.beginBackgroundTask(withName: "Interrupted audio recovery") { [weak self] in
            cancel()
            Task { @MainActor in self?.end() }
        }
    }
    func end() {
        guard token != .invalid else { return }
        let previous = token; token = .invalid
        UIApplication.shared.endBackgroundTask(previous)
    }
}
