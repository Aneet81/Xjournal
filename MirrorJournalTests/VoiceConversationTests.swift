import Foundation
import ActivityKit
import SwiftData
import XCTest

@testable import MirrorJournal

@MainActor
final class VoiceConversationTests: XCTestCase {
    func testDailyAppendUsesSessionChronologyAndLatestScalarNotProcessingOrder() throws {
        let (db, unused) = try fixture()
        let context = db.mainContext
        context.delete(unused)
        let base = DateKeys.startOfDay(for: .now).addingTimeInterval(60)
        func apply(_ offset: Double, _ text: String, _ wake: String) throws -> (VoiceConversation, DailyEntry) {
            let talk = VoiceConversation(date: base.addingTimeInterval(offset))
            context.insert(talk)
            talk.endedAt = base.addingTimeInterval(offset + 1)
            try VoiceConversationStore.receive(.init(conversation: talk, eventID: "one", speaker: "user", text: text), conversation: talk, context: context)
            let sections = VoiceJournalSections(organization: .init(wakeUp: .init(value: wake, evidence: text), learned: .init(value: text, evidence: text)), journal: .init(value: text, evidence: text))
            return (talk, try VoiceConversationStore.apply(sections, conversation: talk, context: context))
        }
        let (_, entry) = try apply(200, "Later", "9")
        let (earlier, _) = try apply(100, "Earlier", "8")
        XCTAssertEqual(entry.journal, "Earlier\nLater")
        XCTAssertEqual(entry.learned, "Earlier\nLater")
        XCTAssertEqual(entry.wakeUp, "9")
        _ = try VoiceConversationStore.apply(.init(organization: .empty), conversation: earlier, context: context)
        XCTAssertEqual(entry.journal, "Earlier\nLater")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DailyEntry>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 2)
        entry.journal = "Manually revised"
        entry.learned = "" // Clearing a field must not resurrect previous receipts.
        entry.updatedAt = base.addingTimeInterval(250)
        try context.save()
        _ = try apply(300, "New", "10")
        XCTAssertEqual(entry.journal, "Manually revised\nNew")
        XCTAssertEqual(entry.learned, "New")
        _ = try apply(150, "Recovered old", "7")
        XCTAssertEqual(entry.wakeUp, "10")
        XCTAssertEqual(entry.journal, "Manually revised\nRecovered old\nNew")
    }

    func testLegacyReceiptUpgradePreservesOriginalAndIntentionalRepetition() throws {
        let (db, first) = try fixture()
        let context = db.mainContext
        let entry = DailyEntry(date: first.date)
        entry.journal = "Imported original\nRepeated"
        entry.wakeUp = "9"
        entry.updatedAt = first.startedAt.addingTimeInterval(500)
        context.insert(entry)
        first.applied = true
        let sections = VoiceJournalSections(organization: .init(wakeUp: .init(value: "8", evidence: "Repeated")), journal: .init(value: "Repeated", evidence: "Repeated"))
        context.insert(VoiceJournalContribution(conversation: first, sections: try JSONEncoder().encode(sections), userWords: "Repeated"))
        let next = VoiceConversation(date: first.startedAt.addingTimeInterval(1))
        context.insert(next)
        next.endedAt = .now
        try VoiceConversationStore.receive(.init(conversation: next, eventID: "event", speaker: "user", text: "Repeated"), conversation: next, context: context)
        _ = try VoiceConversationStore.apply(sections, conversation: next, context: context)
        XCTAssertEqual(entry.journal, "Imported original\nRepeated\nRepeated")
        XCTAssertEqual(entry.wakeUp, "9")
    }

    func testDelayedSessionCannotReplaceManuallyCorrectedScalar() throws {
        let (db, first) = try fixture()
        let context = db.mainContext
        first.startedAt = DateKeys.startOfDay(for: .now).addingTimeInterval(60)
        first.endedAt = .now
        try VoiceConversationStore.receive(.init(conversation: first, eventID: "first", speaker: "user", text: "At eight"), conversation: first, context: context)
        let entry = try VoiceConversationStore.apply(.init(organization: .init(wakeUp: .init(value: "8", evidence: "At eight"))), conversation: first, context: context)
        entry.wakeUp = "9"
        entry.updatedAt = first.startedAt.addingTimeInterval(500)
        let late = VoiceConversation(date: first.startedAt.addingTimeInterval(100))
        late.endedAt = .now
        context.insert(late)
        try VoiceConversationStore.receive(.init(conversation: late, eventID: "late", speaker: "user", text: "At seven"), conversation: late, context: context)
        _ = try VoiceConversationStore.apply(.init(organization: .init(wakeUp: .init(value: "7", evidence: "At seven"))), conversation: late, context: context)
        XCTAssertEqual(entry.wakeUp, "9")
        let laterRecovery = VoiceConversation(date: first.startedAt.addingTimeInterval(200))
        laterRecovery.endedAt = .now
        context.insert(laterRecovery)
        try VoiceConversationStore.receive(.init(conversation: laterRecovery, eventID: "more", speaker: "user", text: "At six"), conversation: laterRecovery, context: context)
        _ = try VoiceConversationStore.apply(.init(organization: .init(wakeUp: .init(value: "6", evidence: "At six"))), conversation: laterRecovery, context: context)
        XCTAssertEqual(entry.wakeUp, "9")
    }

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

    func testInitialHistoryIsAvailableInSessionInputAndWithinProviderLimit() throws {
        let history = String(repeating: "2020-07-05 [Journal]: I visited the park.\n", count: 600)
        let event = try JournalVoicePrompt.configuration(today: "TODAY", opening: "Hello", history: history)
        let session = try XCTUnwrap(event["session"] as? [String: Any])
        let input = try XCTUnwrap(session["input"] as? [[String: Any]])
        let content = try XCTUnwrap(input.first?["content"] as? [[String: Any]])
        let text = try XCTUnwrap(content.first?["text"] as? String)
        XCTAssertTrue(text.contains("2020-07-05"))
        XCTAssertLessThan(text.utf8.count, 8192)
        XCTAssertTrue((session["instructions"] as? String)?.contains("TODAY") == true)
        let unicode = JournalVoicePrompt.bounded(String(repeating: "東京👩🏽‍💻", count: 8000), bytes: 1500)
        XCTAssertLessThanOrEqual(unicode.utf8.count, 1500)
        XCTAssertFalse(unicode.contains("�"))
    }
    func testBundledGuideHasSingleSectionsAndLeavesRoomForTodayNotes() throws {
        let session = try XCTUnwrap(JournalVoicePrompt.configuration(today: String(repeating: "x", count: 8000))["session"] as? [String: Any])
        let instructions = try XCTUnwrap(session["instructions"] as? String)
        for heading in ["ROLE AND PURPOSE\n", "CONVERSATION METHOD\n", "CONTEXT AND MEMORY\n", "Delegation policy:\n", "JOURNAL CAPTURE AND PRIVACY\n"] {
            XCTAssertEqual(instructions.components(separatedBy: heading).count - 1, 1, heading)
        }
        XCTAssertLessThan(instructions.utf8.count, 16_384)
        XCTAssertTrue(instructions.hasSuffix(String(repeating: "x", count: 8000)))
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
        coordinator.live.onClosing?()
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
