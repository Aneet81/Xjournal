import Foundation
import SwiftData
import XCTest
@testable import MirrorJournal

@MainActor
final class CaptionProjectionRecoveryTests: XCTestCase {
    private var folders: [URL] = []
    override func tearDown() { folders.forEach { try? FileManager.default.removeItem(at: $0) }; folders = [] }
    private func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString); folders.append(url); return url
    }
    private func event(_ id: String, _ text: String, at date: Date, start: Double) throws -> LiveVoiceEvent {
        try LiveVoiceEvent(data: JSONSerialization.data(withJSONObject: ["type":"session.input_transcript.delta","event_id":id,"delta":text,"start_ms":start,"end_ms":start + 100]), receivedAt: date)
    }
    func testCoordinatorEndPersistsClosedReceiptAndRelaunchDoesNotResend() async throws {
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = db.mainContext
        let talk = VoiceConversation(date: oldDate); talk.isJournalSession = true
        context.insert(talk); try context.save()
        let directory = folder()
        let capture = ConversationTurnCapture(enabled: true, directory: directory)
        capture.begin(id: talk.id, startedAt: talk.startedAt, dayKey: try VoiceConversationStore.resolveDayKey(for: talk, context: context))
        let voice = VoiceJournalCoordinator(recoveryDirectory: folder(), turnCapture: capture)
        let uploaded = expectation(description: "End drains a closed checkpoint through configured backup")
        var requests: [TurnCheckpoint] = []
        voice.configure(context: context, cloud: CloudSyncCoordinator(), persistence: JournalPersistence(), syncTurns: { drainClosed in
            XCTAssertTrue(drainClosed)
            await capture.sync(owner: "synthetic-owner", drainClosed: drainClosed) { checkpoint in
                requests.append(checkpoint)
                return checkpoint.session_payload.revision
            }
            uploaded.fulfill()
        })
        try voice.captureCaption(event("end-receipt", "Keep the original words.", at: oldDate, start: 0), conversation: talk)
        await voice.closed(confirmed: true, conversation: talk)
        await fulfillment(of: [uploaded], timeout: 5)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.session_payload.state, "ended")
        XCTAssertEqual(requests.first?.session_payload.turns.map(\.text).joined(), "Keep the original words.")
        XCTAssertFalse(capture.hasPending)
        let relaunched = ConversationTurnCapture(enabled: true, directory: directory)
        XCTAssertFalse(relaunched.hasPending)
        XCTAssertEqual(relaunched.snapshots.first, requests.first?.session_payload)
        await relaunched.sync(owner: "synthetic-owner", drainClosed: true) { _ in
            XCTFail("Coordinator's acknowledged End must not upload again after relaunch")
            return -1
        }
        // The historical lock prevents organization/API calls; checkpoint backup is independent.
        XCTAssertEqual(try VoiceConversationStore.userWords(for: talk, context: context), "Keep the original words.")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 0)
    }
    func testFailedLegacySaveThenAnotherCaptionMustKeepBothCanonicalSequences() throws {
        let container = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext; context.autosaveEnabled = false
        let talk = VoiceConversation(date: .now); talk.isJournalSession = true; context.insert(talk); try context.save()
        let capture = ConversationTurnCapture(enabled: true, directory: folder())
        capture.begin(id: talk.id, startedAt: talk.startedAt, dayKey: DateKeys.dayKey(for: talk.date))
        var fail = true
        let voice = VoiceJournalCoordinator(recoveryDirectory: folder(), turnCapture: capture, saveCaption: { c in
            if fail { fail = false; throw JournalRecordingError.message("Synthetic disk failure") }
            try c.save()
        })
        voice.configure(context: context, cloud: CloudSyncCoordinator(), persistence: JournalPersistence())
        XCTAssertThrowsError(try voice.captureCaption(event("first", "First. ", at: talk.startedAt, start: 0), conversation: talk))
        XCTAssertEqual(capture.snapshots[0].turns.map(\.text).joined(), "First. ")
        try voice.captureCaption(event("second", "Second.", at: talk.startedAt.addingTimeInterval(1), start: 200), conversation: talk)
        let fragments = try VoiceConversationStore.fragments(for: talk, context: context)
        XCTAssertEqual(fragments.map(\.sequence), [0, 1])
        XCTAssertEqual(fragments.map(\.text), ["First. ", "Second."])
        XCTAssertEqual(talk.nextSequence, 2)
        XCTAssertEqual(try VoiceConversationStore.userWords(for: talk, context: context), "First. Second.")
    }
    private let oldDate = ISO8601DateFormatter().date(from: "2026-04-12T16:00:00Z")!
    private func database(_ url: URL? = nil) throws -> ModelContainer {
        try ModelContainer(for: VoiceDatabase.schema, configurations: url.map { ModelConfiguration(url: $0) } ?? ModelConfiguration(isStoredInMemoryOnly: true))
    }
    private struct Document: Encodable { var dayKey: String; var sessions: [TurnSession] }

    func testFailureThenEndRetryAndDiskReopenPreserveOrganizationAndRestoreSources() async throws {
        let directory = folder(), dbURL = directory.appending(path: "captions.store"), captureURL = directory.appending(path: "capture")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var id: UUID!
        do {
            let db = try database(dbURL), c = db.mainContext; c.autosaveEnabled = false
            let talk = VoiceConversation(date: oldDate); id = talk.id; talk.isJournalSession = true; c.insert(talk); try c.save()
            let capture = ConversationTurnCapture(enabled: true, directory: captureURL)
            capture.begin(id: talk.id, startedAt: talk.startedAt, dayKey: DateKeys.dayKey(for: talk.date))
            var fail = true
            let voice = VoiceJournalCoordinator(recoveryDirectory: folder(), transcribeAudio: { _,_ in "First. Second." }, turnCapture: capture, saveCaption: { context in
                if fail { fail = false; throw JournalRecordingError.message("One synthetic failure") }; try context.save()
            })
            voice.configure(context: c, cloud: CloudSyncCoordinator(), persistence: JournalPersistence())
            let first = try event("first", "First. ", at: oldDate, start: 0)
            XCTAssertThrowsError(try voice.captureCaption(first, conversation: talk))
            XCTAssertTrue(voice.captionProjectionNeedsRetry)
            XCTAssertNotNil(voice.error)
            try voice.captureCaption(event("second", "Second.", at: oldDate.addingTimeInterval(1), start: 200), conversation: talk)
            try voice.captureCaption(first, conversation: talk) // Retry the original transport ID.
            await voice.closed(confirmed: true, conversation: talk)
            await voice.recoverPending(explicitRetry: true)
            XCTAssertEqual(try VoiceConversationStore.userWords(for: talk, context: c), "First. Second.")
            XCTAssertEqual(try VoiceConversationStore.fragments(for: talk, context: c).count, 2)
            let day = DateKeys.dayKey(for: talk.date)
            var rows = try SupabaseSnapshots.capture(c).filter { $0.table != "transcript_fragments" }
            rows.append(try .make("daily_conversations", day, day: day, value: Document(dayKey: day, sessions: capture.snapshots)))
            let target = try database()
            try SupabaseSnapshots.restore(rows, container: target)
            try SupabaseSnapshots.restore(rows, container: target)
            let restored = try XCTUnwrap(target.mainContext.fetch(FetchDescriptor<VoiceConversation>()).first)
            XCTAssertEqual(try VoiceConversationStore.userWords(for: restored, context: target.mainContext), "First. Second.")
            XCTAssertEqual(try target.mainContext.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 2)
        }
        let reopened = try database(dbURL), c = reopened.mainContext
        let talk = try XCTUnwrap(c.fetch(FetchDescriptor<VoiceConversation>()).first { $0.id == id })
        let capture = ConversationTurnCapture(enabled: true, directory: captureURL)
        let voice = VoiceJournalCoordinator(recoveryDirectory: folder(), turnCapture: capture)
        voice.configure(context: c, cloud: CloudSyncCoordinator(), persistence: JournalPersistence())
        try voice.reconcileStagedCaptions(for: talk)
        XCTAssertEqual(try VoiceConversationStore.fragments(for: talk, context: c).map(\.sequence), [0, 1])
        XCTAssertEqual(try VoiceConversationStore.userWords(for: talk, context: c), "First. Second.")
        XCTAssertEqual(talk.nextSequence, 2)
    }
    func testRelaunchRecoversOnlyFailedCaptionBeforeAnyNextCaptionOrOrganization() async throws {
        let directory = folder(), dbURL = directory.appending(path: "captions.store"), captureURL = directory.appending(path: "capture")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let db = try database(dbURL), c = db.mainContext; c.autosaveEnabled = false
            let talk = VoiceConversation(date: oldDate); talk.isJournalSession = true; c.insert(talk); try c.save()
            let capture = ConversationTurnCapture(enabled: true, directory: captureURL)
            capture.begin(id: talk.id, startedAt: talk.startedAt, dayKey: DateKeys.dayKey(for: talk.date))
            let voice = VoiceJournalCoordinator(recoveryDirectory: folder(), turnCapture: capture, saveCaption: { _ in throw JournalRecordingError.message("Disk full fixture") })
            voice.configure(context: c, cloud: CloudSyncCoordinator(), persistence: JournalPersistence())
            XCTAssertThrowsError(try voice.captureCaption(event("first", "First.", at: oldDate.addingTimeInterval(0.123456789), start: 0), conversation: talk))
            XCTAssertEqual(try c.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 0)
        }
        let db = try database(dbURL), c = db.mainContext
        let capture = ConversationTurnCapture(enabled: true, directory: captureURL)
        let voice = VoiceJournalCoordinator(recoveryDirectory: folder(), transcribeAudio: { _,_ in "First." }, turnCapture: capture)
        voice.configure(context: c, cloud: CloudSyncCoordinator(), persistence: JournalPersistence())
        await voice.recoverPending(explicitRetry: true)
        let talk = try XCTUnwrap(c.fetch(FetchDescriptor<VoiceConversation>()).first)
        XCTAssertEqual(try VoiceConversationStore.userWords(for: talk, context: c), "First.")
        XCTAssertEqual(talk.nextSequence, 1)
        XCTAssertEqual(try VoiceConversationStore.fragments(for: talk, context: c).first?.receivedAt, oldDate.addingTimeInterval(0.123456789))
        XCTAssertEqual(try c.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 1)
        await voice.recoverPending(explicitRetry: true)
        XCTAssertEqual(try c.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 1)
    }
    func testConflictingExistingCaptionIsHeldWithoutReplacement() async throws {
        let db = try database(), c = db.mainContext
        let talk = VoiceConversation(date: oldDate); talk.isJournalSession = true; c.insert(talk)
        try VoiceConversationStore.receive(.init(conversation: talk, eventID: "first", speaker: "user", text: "Existing original.", receivedAt: oldDate), conversation: talk, context: c)
        let capture = ConversationTurnCapture(enabled: true, directory: folder())
        capture.begin(id: talk.id, startedAt: talk.startedAt, dayKey: DateKeys.dayKey(for: talk.date))
        let voice = VoiceJournalCoordinator(recoveryDirectory: folder(), turnCapture: capture)
        voice.configure(context: c, cloud: CloudSyncCoordinator(), persistence: JournalPersistence())
        XCTAssertThrowsError(try voice.captureCaption(event("first", "Other checkpoint version.", at: oldDate, start: 0), conversation: talk))
        XCTAssertEqual(try VoiceConversationStore.userWords(for: talk, context: c), "Existing original.")
        XCTAssertEqual(capture.snapshots[0].turns[0].text, "Other checkpoint version.")
        XCTAssertTrue(voice.captionProjectionNeedsRetry); XCTAssertNotNil(voice.error)
        let healthy = VoiceConversation(date: oldDate.addingTimeInterval(1)); healthy.isJournalSession = true
        healthy.closeConfirmed = true; healthy.endedAt = oldDate.addingTimeInterval(2)
        c.insert(healthy); try c.save()
        capture.begin(id: healthy.id, startedAt: healthy.startedAt, dayKey: DateKeys.dayKey(for: healthy.date))
        try voice.captureCaption(event("healthy", "Independent words.", at: oldDate, start: 0), conversation: healthy)
        await voice.recoverPending()
        XCTAssertEqual(try VoiceConversationStore.userWords(for: healthy, context: c), "Independent words.")
        XCTAssertTrue(voice.captionProjectionNeedsRetry)
        XCTAssertNotNil(voice.captionProjectionError, "An independent success cannot hide the held source conflict")
        XCTAssertFalse(voice.captionProjectionIsSourceReview, "A real local caption conflict still needs the storage retry path")
    }

    func testOrganizationReceivesBothRepairedCaptionsAndCreatesOneReceipt() async throws {
        let db = try database(), c = db.mainContext
        let talk = VoiceConversation(); talk.isJournalSession = true; c.insert(talk); try c.save()
        let capture = ConversationTurnCapture(enabled: true, directory: folder())
        capture.begin(id: talk.id, startedAt: talk.startedAt, dayKey: DateKeys.dayKey(for: talk.date))
        var fail = true
        let voice = VoiceJournalCoordinator(recoveryDirectory: folder(), turnCapture: capture, saveCaption: { context in
            if fail { fail = false; throw JournalRecordingError.message("One failed save") }; try context.save()
        })
        voice.configure(context: c, cloud: CloudSyncCoordinator(), persistence: JournalPersistence())
        XCTAssertThrowsError(try voice.captureCaption(event("first", "First. ", at: talk.startedAt, start: 0), conversation: talk))
        try voice.captureCaption(event("second", "Second.", at: talk.startedAt.addingTimeInterval(1), start: 200), conversation: talk)
        talk.endedAt = .now; talk.closeConfirmed = true; talk.state = "pending"; try c.save()
        capture.finish(id: talk.id, confirmed: true)
        let result = try await VoiceOrganizationRecovery.resume(talk, context: c) { text, index, names in
            XCTAssertEqual(text, "First. Second.")
            var body = Dictionary(uniqueKeysWithValues: VoiceOrganizationRecovery.names.map { ($0, NSNull() as Any) })
            body["journal"] = ["value":text, "evidence":text]
            return try OrganizationChunkReport.inspect(JSONSerialization.data(withJSONObject: body), source: text, fullSource: text, chunk: index, requested: names)
        }
        XCTAssertTrue(result.complete)
        XCTAssertEqual(result.entry?.journal, "First. Second.")
        _ = try await VoiceOrganizationRecovery.resume(talk, context: c) { _,_,_ in XCTFail("Receipt replay must not organize again"); return .init() }
        XCTAssertEqual(try c.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 1)
        XCTAssertEqual(try c.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 2)
    }

    func testDisabledStageSaveFailureKeepsFollowingCaptionsAndRetrySequence() throws {
        let db=try database(),c=db.mainContext;c.autosaveEnabled=false
        let talk=VoiceConversation(date:oldDate);talk.isJournalSession=true;c.insert(talk);try c.save()
        var fail=true
        let voice=VoiceJournalCoordinator(recoveryDirectory:folder(),turnCapture:ConversationTurnCapture(enabled:false,directory:folder()),saveCaption:{ context in
            if fail {fail=false;throw JournalRecordingError.message("Synthetic legacy save failure")}
            try context.save()
        })
        voice.configure(context:c,cloud:CloudSyncCoordinator(configuration:{nil}),persistence:JournalPersistence())
        let first=try event("legacy-first","First. ",at:oldDate,start:0)
        XCTAssertNoThrow(try voice.captureCaption(first,conversation:talk))
        XCTAssertTrue(voice.captionProjectionNeedsRetry);XCTAssertNotNil(voice.error)
        try voice.captureCaption(event("legacy-second","Second.",at:oldDate.addingTimeInterval(1),start:200),conversation:talk)
        try voice.captureCaption(first,conversation:talk)
        let fragments=try VoiceConversationStore.fragments(for:talk,context:c)
        XCTAssertEqual(fragments.map(\.sequence),[0,1]);XCTAssertEqual(fragments.map(\.text),["First. ","Second."])
        XCTAssertEqual(talk.nextSequence,2);XCTAssertFalse(voice.captionProjectionNeedsRetry)
    }

}
