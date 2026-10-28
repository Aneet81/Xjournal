import Foundation
import ActivityKit
import SwiftData
import XCTest

@testable import MirrorJournal

@MainActor
final class VoiceConversationTests: XCTestCase {
    func testRealJournalingIsDefaultButOldDevelopmentTalksAreNotRecovered() async throws {
        let (container, oldTest) = try fixture()
        let coordinator = VoiceJournalCoordinator()
        XCTAssertTrue(coordinator.savesTalks)
        XCTAssertFalse(oldTest.isJournalSession)
        coordinator.configure(context: container.mainContext, cloud: CloudSyncCoordinator(), persistence: JournalPersistence())
        await coordinator.recoverPending()
        XCTAssertNil(oldTest.endedAt)
        XCTAssertFalse(oldTest.applied)
        XCTAssertEqual(try container.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 0)
        let real = VoiceConversation()
        real.isJournalSession = true
        container.mainContext.insert(real)
        try container.mainContext.save()
        let marked = try container.mainContext.fetch(FetchDescriptor<VoiceConversation>(predicate: #Predicate { $0.isJournalSession }))
        XCTAssertEqual(marked.map(\.id), [real.id])
    }

    func testLockScreenPayloadContainsOnlyPublicStatusAndEndRoutesToApp() async throws {
        let attributes = JournalVoiceAttributes(sessionID: "current-session", startedAt: Date(timeIntervalSince1970: 0))
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(attributes)) as! [String: Any]
        XCTAssertEqual(Set(encoded.keys), ["sessionID", "startedAt"])
        let previous = JournalVoiceActivityBridge.end
        defer { JournalVoiceActivityBridge.end = previous }
        var ended: String?
        JournalVoiceActivityBridge.end = { id in ended = id }
        _ = try await EndJournalConversationIntent(sessionID: "current-session").perform()
        XCTAssertEqual(ended, "current-session")
        XCTAssertFalse(EndJournalConversationIntent.openAppWhenRun)
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "NSSupportsLiveActivities") as? Bool, true)
    }

    func testSilenceWaitsForMicrophoneAndPlaybackThenPromptsOnlyOnce() {
        var policy = ConversationSilencePolicy(now: 100)
        XCTAssertFalse(policy.shouldPrompt(now: 104.9, microphoneActivity: 100, outputActive: false))
        // Continuing speech prevents a prompt even when transcript events have not arrived.
        XCTAssertFalse(policy.shouldPrompt(now: 106, microphoneActivity: 105, outputActive: false))
        // Queued speaker audio means this is not a quiet spell.
        XCTAssertFalse(policy.shouldPrompt(now: 112, microphoneActivity: 105, outputActive: true))
        XCTAssertFalse(policy.shouldPrompt(now: 116.9, microphoneActivity: 105, outputActive: false))
        XCTAssertTrue(policy.shouldPrompt(now: 117, microphoneActivity: 105, outputActive: false))
        // The bot's own continuation must not start an endless sequence of prompts.
        policy.activity(at: 120)
        XCTAssertFalse(policy.shouldPrompt(now: 130, microphoneActivity: 120, outputActive: false))
        policy.userSpoke(at: 131)
        XCTAssertFalse(policy.shouldPrompt(now: 135, microphoneActivity: 131, outputActive: false))
        XCTAssertTrue(policy.shouldPrompt(now: 136, microphoneActivity: 131, outputActive: false))
    }

    func testConversationMethodIsBundledAndBackgroundAudioIsEnabled() throws {
        let session = try XCTUnwrap(JournalVoicePrompt.configuration(today: "")["session"] as? [String: Any])
        let guide = try XCTUnwrap(session["instructions"] as? String)
        XCTAssertTrue(guide.contains("CONVERSATION METHOD"))
        XCTAssertTrue(guide.contains("Backchannel policy:"))
        XCTAssertTrue(guide.contains("Interruption policy:"))
        XCTAssertTrue(guide.contains("JOURNAL CAPTURE AND PRIVACY"))
        let modes = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])
        XCTAssertTrue(modes.contains("audio"))
    }

    func testDevelopmentTalkDoesNotPersistEventsOrRecoverOldTalks() async throws {
        let (container, previous) = try fixture()
        let context = container.mainContext
        let coordinator = VoiceJournalCoordinator(savesTalks: false)
        coordinator.configure(context: context, cloud: CloudSyncCoordinator(), persistence: JournalPersistence())
        XCTAssertFalse(coordinator.savesTalks)
        let event = try LiveVoiceEvent(data: Data(
            #"{"type":"session.input_transcript.delta","event_id":"test","delta":"Development only"}"#.utf8))
        try coordinator.live.onEvent?(event)
        coordinator.live.onClosed?(true)
        await coordinator.recoverPending()
        await coordinator.reflectCompletedDay()
        await Task.yield()
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VoiceConversation>()), 1)
        XCTAssertNil(previous.endedAt)
        XCTAssertFalse(previous.applied)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DailyEntry>()), 0)
        XCTAssertNil(coordinator.savedDay)
        XCTAssertNil(coordinator.error)
    }

    func testLiveVoiceUsesMasculineVoiceAndNoServerSessionStorage() throws {
        let session = try XCTUnwrap(JournalVoicePrompt.configuration(today: "")["session"] as? [String: Any])
        XCTAssertEqual(session["store"] as? Bool, false)
        let audio = try XCTUnwrap(session["audio"] as? [String: Any])
        let output = try XCTUnwrap(audio["output"] as? [String: Any])
        XCTAssertEqual(output["voice"] as? String, "meridian")
    }

    private func fixture() throws -> (ModelContainer, VoiceConversation) {
        let container = try ModelContainer(
            for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let conversation = VoiceConversation()
        container.mainContext.insert(conversation)
        try container.mainContext.save()
        return (container, conversation)
    }

    func testBothSpeakersPersistButOnlyUserEvidenceCanEnterJournal() throws {
        let (container, conversation) = try fixture()
        let context = container.mainContext
        try VoiceConversationStore.receive(
            .init(conversation: conversation, eventID: "1", speaker: "assistant", text: "You studied eight hours."),
            conversation: conversation, context: context)
        try VoiceConversationStore.receive(
            .init(conversation: conversation, eventID: "2", speaker: "user", text: "I worked two hours."),
            conversation: conversation, context: context)
        conversation.endedAt = .now
        let invented = VoiceJournalSections(
            organization: .init(studyHours: .init(value: "8", evidence: "You studied eight hours.")))
        XCTAssertThrowsError(try VoiceConversationStore.apply(invented, conversation: conversation, context: context))
        XCTAssertEqual(try VoiceConversationStore.fragments(for: conversation, context: context).count, 2)
        let result = try VoiceConversationStore.apply(
            .init(
                organization: .init(workHours: .init(value: "2", evidence: "I worked two hours.")),
                journal: .init(value: "I worked two hours.", evidence: "I worked two hours.")),
            conversation: conversation, context: context)
        XCTAssertEqual(result.journal, "I worked two hours.")
        XCTAssertEqual(result.workHours, "2")
        XCTAssertEqual(result.studyHours, "")
    }

    func testRepeatedUserStatementsStayButDuplicateEventsAndRetriesDoNotDuplicateJournal() throws {
        let (container, first) = try fixture()
        let context = container.mainContext
        let fragment = VoiceTranscriptFragment(
            conversation: first, eventID: "event", speaker: "user", text: "I went for a walk. ")
        try VoiceConversationStore.receive(fragment, conversation: first, context: context)
        try VoiceConversationStore.receive(
            .init(conversation: first, eventID: "event", speaker: "user", text: "I went for a walk. "),
            conversation: first, context: context)
        first.endedAt = .now
        let sections = VoiceJournalSections(
            organization: .empty, journal: .init(value: "I went for a walk. ", evidence: "I went for a walk."))
        let entry = try VoiceConversationStore.apply(sections, conversation: first, context: context)
        _ = try VoiceConversationStore.apply(sections, conversation: first, context: context)
        XCTAssertEqual(entry.journal, "I went for a walk. ")
        let second = VoiceConversation()
        context.insert(second)
        try VoiceConversationStore.receive(
            .init(conversation: second, eventID: "event", speaker: "user", text: "I went for a walk. "),
            conversation: second, context: context)
        second.endedAt = .now
        _ = try VoiceConversationStore.apply(sections, conversation: second, context: context)
        XCTAssertEqual(entry.journal, "I went for a walk. \nI went for a walk. ")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DailyEntry>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 2)
    }

    func testLegacyStoreAndUnprocessedFragmentsSurviveReopen() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "voice-migration-\(UUID().uuidString).store")
        try autoreleasepool {
            let old = try ModelContainer(
                for: DailyEntry.self, AIFinding.self, JournalRecordingDraft.self,
                configurations: ModelConfiguration(url: url))
            let entry = DailyEntry(date: .now)
            entry.journal = "My existing journal"
            entry.rating = 4
            old.mainContext.insert(entry)
            try old.mainContext.save()
        }
        try autoreleasepool {
            let upgraded = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(url: url))
            let conversation = VoiceConversation()
            upgraded.mainContext.insert(conversation)
            try VoiceConversationStore.receive(
                .init(conversation: conversation, eventID: "saved", speaker: "user", text: "Unprocessed words"),
                conversation: conversation, context: upgraded.mainContext)
        }
        let reopened = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(url: url))
        let entry = try XCTUnwrap(reopened.mainContext.fetch(FetchDescriptor<DailyEntry>()).first)
        XCTAssertEqual(entry.journal, "My existing journal")
        XCTAssertEqual(entry.rating, 4)
        let conversation = try XCTUnwrap(reopened.mainContext.fetch(FetchDescriptor<VoiceConversation>()).first)
        XCTAssertFalse(conversation.applied)
        XCTAssertEqual(
            try VoiceConversationStore.userWords(for: conversation, context: reopened.mainContext), "Unprocessed words")
    }

    func testReflectionDoesNotAnalyzeImportedHistoryTodayOrUnprocessedConversations() {
        let today = DailyEntry(date: .now)
        let yesterday = DailyEntry(date: Calendar.current.date(byAdding: .day, value: -1, to: .now)!)
        for entry in [today, yesterday] {
            entry.journal = String(repeating: "A real day with enough words to reflect on. ", count: 8)
        }
        XCTAssertNil(VoiceReflectionPolicy.next(entries: [yesterday, today], findings: [], conversations: []))
        let session = VoiceConversation(date: yesterday.date)
        session.applied = true
        XCTAssertEqual(
            VoiceReflectionPolicy.next(entries: [today, yesterday], findings: [], conversations: [session])?.dayKey,
            yesterday.dayKey)
        let pending = VoiceConversation(date: yesterday.date)
        XCTAssertNil(VoiceReflectionPolicy.next(entries: [yesterday], findings: [], conversations: [session, pending]))
        let payload = FindingPayload(
            health: "", wealth: "", mood: "", time: "", pattern: "", helped: "", hurt: "", nextAction: "")
        let finding = AIFinding(dayKey: yesterday.dayKey, date: yesterday.date, payload: payload)
        XCTAssertNil(VoiceReflectionPolicy.next(entries: [yesterday], findings: [finding], conversations: [session]))
    }
}
