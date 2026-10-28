import AVFoundation
import Foundation
import Observation
import SwiftData

@MainActor @Observable
final class VoiceJournalCoordinator {
    let live = LiveVoiceSession()
    // Explicit preview instances can opt out; normal app conversations capture a real journal.
    let savesTalks: Bool
    private(set) var status = ""
    private(set) var error: String?
    private(set) var isProcessing = false
    private(set) var savedDay: String?
    private var current: VoiceConversation?
    private var context: ModelContext?
    private var cloud: CloudSyncCoordinator?
    private var persistence: JournalPersistence?
    private var isReflecting = false

    init(savesTalks: Bool = true) { self.savesTalks = savesTalks }

    var isActive: Bool { live.state == .connecting || live.state == .listening || live.state == .closing }

    func configure(context: ModelContext, cloud: CloudSyncCoordinator, persistence: JournalPersistence) {
        self.context = context
        self.cloud = cloud
        self.persistence = persistence
        live.onEvent = { [weak self] event in try self?.receive(event) }
        live.onClosed = { [weak self] confirmed in
            Task { await self?.closed(confirmed: confirmed) }
        }
        if !isActive { JournalVoiceActivity.removeStale() }
    }

    func start() async {
        guard !isActive, !isProcessing, let context else { return }
        error = nil
        savedDay = nil
        do {
            guard let key = try KeychainStore.readAPIKey(), !key.isEmpty else {
                throw JournalRecordingError.message("Add your OpenAI key in Settings.")
            }
            current = nil
            var audioURL: URL?
            if savesTalks {
                let conversation = VoiceConversation()
                conversation.isJournalSession = true
                conversation.audioName = "live-\(conversation.id.uuidString).caf"
                context.insert(conversation)
                try context.save()
                current = conversation
                audioURL = Self.audioDirectory.appending(path: conversation.audioName)
            }
            let dayKey = DateKeys.dayKey(for: current?.date ?? .now)
            let today = try context.fetch(FetchDescriptor<DailyEntry>(predicate: #Predicate { $0.dayKey == dayKey }))
                .first
            await live.start(
                key: key, today: today?.labeledText ?? "",
                audioURL: audioURL)
        } catch { self.error = error.localizedDescription }
    }

    func end() async {
        if live.state == .connecting { live.cancelConnecting() } else { await live.end() }
    }

    func recoverPending() async {
        guard savesTalks, !isActive, !isProcessing, let context else { return }
        do {
            let pending = try context.fetch(
                FetchDescriptor<VoiceConversation>(
                    predicate: #Predicate { !$0.applied && $0.isJournalSession && $0.state != "empty" }, sortBy: [SortDescriptor(\.startedAt)]))
            for conversation in pending {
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
                if !conversation.closeConfirmed, conversation.recoveredUserWords == nil,
                    FileManager.default.fileExists(
                        atPath: Self.audioDirectory.appending(path: conversation.audioName).path),
                    #available(iOS 26.0, *)
                {
                    isProcessing = true
                    status = "Recovering conversation…"
                    do {
                        conversation.recoveredUserWords = try await SavedAudioTranscriber.recover(
                            names: [conversation.audioName], directory: Self.audioDirectory)
                        try context.save()
                        isProcessing = false
                    } catch {
                        isProcessing = false
                        throw error
                    }
                }
                let words = try VoiceConversationStore.userWords(for: conversation, context: context)
                guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                try await process(conversation)
            }
        } catch { self.error = error.localizedDescription }
    }

    func reflectCompletedDay() async {
        guard savesTalks, !isActive, !isProcessing, !isReflecting, let context else { return }
        #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"] != nil { return }
        #endif
        isReflecting = true
        defer { isReflecting = false }
        do {
            guard let key = try KeychainStore.readAPIKey(), !key.isEmpty else { return }
            let conversations = try context.fetch(FetchDescriptor<VoiceConversation>(predicate: #Predicate { $0.isJournalSession }))
            let findings = try context.fetch(FetchDescriptor<AIFinding>())
            let entries = try context.fetch(FetchDescriptor<DailyEntry>(sortBy: [SortDescriptor(\.date)]))
            guard
                let entry = VoiceReflectionPolicy.next(
                    entries: entries, findings: findings, conversations: conversations)
            else { return }
            let sourceDate = entry.updatedAt
            let payload = try await OpenAIClient.analyze(today: entry, history: entries, apiKey: key)
            let finding = AIFinding(dayKey: entry.dayKey, date: entry.date, payload: payload)
            finding.sourceUpdatedAt = sourceDate
            context.insert(finding)
            try context.save()
        } catch { self.error = "Daily reflection is pending. Your journal is saved. \(error.localizedDescription)" }
    }

    private func receive(_ event: LiveVoiceEvent) throws {
        guard savesTalks, let current, let context else { return }
        if event.type == "session.started" {
            current.remoteID = (event.object["session"] as? [String: Any])?["id"] as? String
            try context.save()
        }
        if let speaker = event.speaker, let text = event.text {
            do {
                try VoiceConversationStore.receive(
                    .init(
                        conversation: current, eventID: event.id, speaker: speaker, text: text, startMS: event.startMS,
                        endMS: event.endMS), conversation: current, context: context)
            } catch {
                // Expose the existing persistent Retry saving control if the disk write still fails.
                persistence?.save(context)
                throw error
            }
        }
    }

    private func closed(confirmed: Bool) async {
        guard savesTalks else {
            current = nil
            status = "Talk ended"
            error = confirmed ? nil : live.message
            return
        }
        guard let current, let context else { return }
        current.endedAt = .now
        current.closeConfirmed = confirmed
        current.durationSeconds = live.seconds
        current.state = confirmed ? "pending" : "interrupted"
        current.failure = confirmed ? nil : live.message
        do {
            try context.save()
            if !confirmed {
                error = live.message
                return
            }
            let words = try VoiceConversationStore.userWords(for: current, context: context)
            guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                error = "No words were transcribed. Your audio is kept. Try again."
                return
            }
            try await process(current)
        } catch { self.error = error.localizedDescription }
    }

    private func process(_ conversation: VoiceConversation) async throws {
        guard savesTalks, !isProcessing, let context, !conversation.applied else { return }
        isProcessing = true
        status = "Updating journal…"
        defer { isProcessing = false }
        conversation.state = "processing"
        try context.save()
        do {
            guard let key = try KeychainStore.readAPIKey(), !key.isEmpty else { throw KeychainError.emptyValue }
            let parts = try VoiceConversationStore.fragments(for: conversation, context: context)
            let words = try VoiceConversationStore.userWords(for: conversation, context: context)
            let transcript = parts.map { "\($0.speaker): \($0.text)" }.joined(separator: "\n")
            let sections = try await VoiceJournalExtractor.extract(userWords: words, conversation: transcript, key: key)
            let entry = try VoiceConversationStore.apply(sections, conversation: conversation, context: context)
            status = "Saved"
            error = nil
            savedDay = entry.dayKey
            if let cloud, let persistence { await cloud.syncPending(context, persistence: persistence) }
        } catch {
            conversation.state = "pending"
            conversation.failure = error.localizedDescription
            try? context.save()
            throw error
        }
    }

    static var audioDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "LiveVoiceAudio", directoryHint: .isDirectory)
    }
}

@MainActor
enum VoiceReflectionPolicy {
    static func next(entries: [DailyEntry], findings: [AIFinding], conversations: [VoiceConversation], now: Date = .now)
        -> DailyEntry?
    {
        let completedKeys = Set(conversations.filter { $0.applied }.map { DateKeys.dayKey(for: $0.date) })
        let pendingKeys = Set(conversations.filter { !$0.applied && $0.state != "empty" }.map { DateKeys.dayKey(for: $0.date) })
        return entries.sorted { $0.date < $1.date }.first { entry in
            entry.date < DateKeys.startOfDay(for: now) && completedKeys.contains(entry.dayKey)
                && !pendingKeys.contains(entry.dayKey) && AnalysisPolicy.isReady(text: entry.userText)
                && !findings.contains(where: { $0.dayKey == entry.dayKey })
        }
    }
}
