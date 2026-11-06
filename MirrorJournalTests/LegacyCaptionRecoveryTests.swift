import Foundation
import SwiftData
import XCTest
@testable import MirrorJournal

@MainActor final class LegacyCaptionRecoveryTests: XCTestCase {
    private var folders: [URL] = []
    private let date = ISO8601DateFormatter().date(from: "2026-04-12T16:00:00Z")!
    override func tearDown() { folders.forEach { try? FileManager.default.removeItem(at: $0) } }
    private func folder() throws -> URL {
        let value = FileManager.default.temporaryDirectory.appending(path: "legacy-captions-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: value, withIntermediateDirectories: true); folders.append(value); return value
    }
    private func database(_ url: URL? = nil) throws -> ModelContainer {
        try ModelContainer(for: VoiceDatabase.schema, configurations: url.map { ModelConfiguration(url: $0) } ?? ModelConfiguration(isStoredInMemoryOnly: true))
    }
    private func talk(_ context: ModelContext) throws -> VoiceConversation {
        let value = VoiceConversation(date: date); value.isJournalSession = true; context.insert(value); try context.save(); return value
    }
    private func event(_ id: String, _ text: String, assistant: Bool = false, at: Double = 0) throws -> LiveVoiceEvent {
        try LiveVoiceEvent(data: JSONSerialization.data(withJSONObject: ["type": assistant ? "session.output_transcript.delta" : "session.input_transcript.delta", "event_id": id, "delta": text, "start_ms": at, "end_ms": at + 100]), receivedAt: date.addingTimeInterval(at / 1000))
    }
    private func voice(_ context: ModelContext, queue: LegacyCaptionRecovery, save: @escaping (ModelContext) throws -> Void = { try $0.save() }, lookup: ((ModelContext, String) throws -> VoiceTranscriptFragment?)? = nil) throws -> VoiceJournalCoordinator {
        let value = VoiceJournalCoordinator(recoveryDirectory: try folder(), transcribeAudio: { _,_ in "Again. Again." },
            turnCapture: ConversationTurnCapture(enabled: false, directory: try folder()), saveCaption: save, captionRecovery: queue, lookupCaption: lookup)
        value.configure(context: context, cloud: CloudSyncCoordinator(configuration: { nil }), persistence: JournalPersistence()); return value
    }
    func testPersistentFailureEndAndDiskReopenPreserveBothSpeakersRepeatsAndPinnedDay() async throws {
        let root = try folder(), store = root.appending(path: "voice.store"), queueURL = root.appending(path: "retry")
        var id: UUID!
        do {
            let db = try database(store), c = db.mainContext; c.autosaveEnabled = false
            let session = try talk(c); id = session.id
            let queue = LegacyCaptionRecovery(directory: queueURL)
            let value = try voice(c, queue: queue, save: { _ in throw JournalRecordingError.message("Synthetic unavailable store") })
            let first = try event("u1", "Again. ")
            XCTAssertNoThrow(try value.captureCaption(first, conversation: session))
            XCTAssertNoThrow(try value.captureCaption(event("a1", "Okay. ", assistant: true, at: 20), conversation: session))
            XCTAssertNoThrow(try value.captureCaption(event("u2", "Again.", at: 200), conversation: session))
            try value.captureCaption(first, conversation: session)
            await value.closed(confirmed: true, conversation: session)
            XCTAssertTrue(value.captionProjectionNeedsRetry); XCTAssertNotNil(value.error)
            XCTAssertEqual(queue.pending(id).count, 3)
            let attributes = try FileManager.default.attributesOfItem(atPath: queueURL.appending(path: "pending.json").path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
            XCTAssertEqual(try c.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 0)
        }
        let reopened = try database(store), c = reopened.mainContext
        let session = try XCTUnwrap(c.fetch(FetchDescriptor<VoiceConversation>()).first { $0.id == id })
        let queue = LegacyCaptionRecovery(directory: queueURL), value = try voice(c, queue: queue)
        XCTAssertTrue(value.captionProjectionNeedsRetry); XCTAssertNotNil(value.error)
        XCTAssertTrue(value.hasQueuedAudioRecovery) // Existing foreground maintenance now notices caption work too.
        await value.recoverPending() // Historical-day guard + injected recognition: no model request.
        // Explicit retry remains idempotent after automatic relaunch recovery.
        try value.reconcileStagedCaptions(for: session)
        try value.reconcileStagedCaptions(for: session)
        let fragments = try VoiceConversationStore.fragments(for: session, context: c)
        XCTAssertEqual(fragments.map(\.sequence), [0,1,2]); XCTAssertEqual(fragments.map(\.speaker), ["user","assistant","user"])
        XCTAssertEqual(fragments.map(\.text), ["Again. ","Okay. ","Again."])
        XCTAssertEqual(fragments.map(\.startMS), [0,20,200]); XCTAssertEqual(session.nextSequence, 3)
        XCTAssertEqual(session.journalDayKey, "2026-04-12")
        XCTAssertEqual(try VoiceConversationStore.userWords(for: session, context: c), "Again. Again.")
        XCTAssertFalse(value.captionProjectionNeedsRetry); XCTAssertTrue(LegacyCaptionRecovery(directory: queueURL).pending(id).isEmpty)
    }
    func testTwoFailedStoresStopClaimingDurabilityButVolatileCopyCanBeRetried() throws {
        let db = try database(), c = db.mainContext, session = try talk(c)
        var blocked = true
        let queue = LegacyCaptionRecovery(directory: try folder(), write: { data,url in
            if blocked { throw CocoaError(.fileWriteOutOfSpace) }; try data.write(to: url, options: .atomic)
        })
        let value = try voice(c, queue: queue, save: { context in
            if blocked { throw CocoaError(.fileWriteOutOfSpace) }; try context.save()
        })
        XCTAssertThrowsError(try value.captureCaption(event("first", "Exact words."), conversation: session))
        XCTAssertTrue(value.captionProjectionNeedsRetry); XCTAssertTrue(value.error?.contains("must stop") == true)
        XCTAssertEqual(queue.pending(session.id).first?.piece.text, "Exact words.")
        blocked = false
        try value.reconcileStagedCaptions(for: session)
        XCTAssertEqual(try VoiceConversationStore.userWords(for: session, context: c), "Exact words.")
        XCTAssertFalse(value.captionProjectionNeedsRetry)
    }
    func testAcknowledgmentWriteFailureRetainsExactQueueAndDoesNotRetireAnotherSession() throws {
        let db = try database(), c = db.mainContext, a = try talk(c), b = try talk(c)
        var sqlBlocked = true, journalBlocked = false
        let directory = try folder()
        let queue = LegacyCaptionRecovery(directory: directory, write: { data,url in
            if journalBlocked { throw CocoaError(.fileWriteOutOfSpace) }; try data.write(to: url, options: .atomic)
        })
        let value = try voice(c, queue: queue, save: { context in
            if sqlBlocked { throw CocoaError(.fileWriteOutOfSpace) }; try context.save()
        })
        try value.captureCaption(event("a", "First."), conversation: a)
        try value.captureCaption(event("b", "Second."), conversation: b)
        sqlBlocked = false; journalBlocked = true
        XCTAssertThrowsError(try value.reconcileStagedCaptions(for: a))
        XCTAssertEqual(try VoiceConversationStore.userWords(for: a, context: c), "First.")
        XCTAssertEqual(LegacyCaptionRecovery(directory: directory).pending(a.id).count, 1)
        journalBlocked = false; try value.reconcileStagedCaptions(for: a)
        XCTAssertTrue(queue.pending(a.id).isEmpty); XCTAssertEqual(queue.pending(b.id).count, 1)
        try value.reconcileStagedCaptions(for: b)
        XCTAssertEqual(try VoiceConversationStore.fragments(for: a, context: c).count, 1)
        XCTAssertEqual(try VoiceConversationStore.fragments(for: b, context: c).count, 1)
    }
    func testCachedProjectionCannotRetireQueueUntilIndependentDiskReadbackAgrees() throws {
        let db = try database(), c = db.mainContext, session = try talk(c)
        var mode = 0
        let queue = LegacyCaptionRecovery(directory: try folder())
        let value = try voice(c, queue: queue, save: { context in
            if mode == 0 { throw CocoaError(.fileWriteOutOfSpace) }
            if mode == 2 { try context.save() }
        })
        try value.captureCaption(event("a", "Exact."), conversation: session)
        mode = 1; XCTAssertThrowsError(try value.reconcileStagedCaptions(for: session))
        XCTAssertFalse(queue.pending(session.id).isEmpty)
        let independent = ModelContext(db)
        XCTAssertEqual(try independent.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 0)
        mode = 2; try value.reconcileStagedCaptions(for: session)
        XCTAssertTrue(queue.pending(session.id).isEmpty)
        XCTAssertEqual(try ModelContext(db).fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 1)
    }
    func testConflictingRetryKeepsBothCopiesAndDoesNotBlockHealthySessionCapture() throws {
        let db = try database(), c = db.mainContext, session = try talk(c), other = try talk(c)
        let directory = try folder(), queue = LegacyCaptionRecovery(directory: directory)
        var blocked = true
        let value = try voice(c, queue: queue, save: { context in
            if blocked { throw CocoaError(.fileWriteOutOfSpace) }; try context.save()
        })
        try value.captureCaption(event("same", "Original."), conversation: session)
        XCTAssertThrowsError(try value.captureCaption(event("same", "Changed."), conversation: session))
        let retained = try XCTUnwrap(LegacyCaptionRecovery(directory: directory).pending(session.id).first)
        XCTAssertEqual(retained.piece.text, "Original."); XCTAssertEqual(retained.alternatives.map(\.text), ["Changed."])
        blocked = false; XCTAssertThrowsError(try value.reconcileStagedCaptions(for: session))
        try value.captureCaption(event("other", "Healthy."), conversation: other)
        XCTAssertEqual(try VoiceConversationStore.userWords(for: other, context: c), "Healthy.")
        XCTAssertTrue(value.captionProjectionNeedsRetry)
    }
    func testUnreadableJournalIsHeldAndNeverOverwritten() throws {
        let db = try database(), c = db.mainContext, session = try talk(c), directory = try folder()
        let file = directory.appending(path: "pending.json"), original = Data("not a valid caption journal".utf8)
        try original.write(to: file)
        let queue = LegacyCaptionRecovery(directory: directory), value = try voice(c, queue: queue)
        XCTAssertTrue(value.captionProjectionNeedsRetry)
        XCTAssertThrowsError(try value.captureCaption(event("a", "Kept unknown."), conversation: session))
        XCTAssertThrowsError(try value.reconcileStagedCaptions(for: session))
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(try c.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 0)
    }
    func testPendingCaptionsKeepAudioRecoveryUnexpiredEvenWhenSessionIsMarkedApplied() throws {
        let db = try database(), c = db.mainContext, session = try talk(c)
        let queue = LegacyCaptionRecovery(directory: try folder())
        let value = try voice(c, queue: queue, save: { _ in throw CocoaError(.fileWriteOutOfSpace) })
        try value.captureCaption(event("pending", "Unresolved words."), conversation: session)
        session.applied = true
        session.audioName = "live-" + UUID().uuidString + ".caf"
        try c.save()
        XCTAssertFalse(FileManager.default.fileExists(atPath: VoiceJournalCoordinator.audioDirectory.appending(path: session.audioName).path))
        try value.audioRecovery.register(id: session.id, audioName: session.audioName)
        try value.audioRecovery.stopped(id: session.id, audioName: session.audioName, at: date, interrupted: false)
        value.maintainRecoveryAudio(now: date.addingTimeInterval(72 * 3600))
        XCTAssertEqual(value.audioRecovery.record(session.id)?.phase, "resolved")
        XCTAssertNotNil(value.audioRetentionWarning)
        XCTAssertFalse(queue.pending(session.id).isEmpty)
    }

    func testExistingStagedReviewHoldPrecedesLegacyProjectionAndAcknowledgment() throws {
        let db = try database(), c = db.mainContext, session = try talk(c)
        let queue = LegacyCaptionRecovery(directory: try folder())
        let legacy = try voice(c, queue: queue, save: { _ in throw CocoaError(.fileWriteOutOfSpace) })
        try legacy.captureCaption(event("pending", "Local retry words."), conversation: session)
        let stagedDirectory = try folder()
        try Data("Unreadable synthetic staged checkpoint".utf8).write(to: stagedDirectory.appending(path: "outbox.json"))
        let staged = ConversationTurnCapture(enabled: true, directory: stagedDirectory)
        let value = VoiceJournalCoordinator(recoveryDirectory: try folder(), turnCapture: staged, captionRecovery: queue)
        value.configure(context: c, cloud: CloudSyncCoordinator(configuration: { nil }), persistence: JournalPersistence())
        XCTAssertThrowsError(try value.reconcileStagedCaptions(for: session))
        XCTAssertEqual(try ModelContext(db).fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 0)
        XCTAssertEqual(queue.pending(session.id).count, 1)
        XCTAssertTrue(value.captionProjectionNeedsRetry)
    }

    func testRepeatedJournalWriteFailuresDoNotDiscardVolatileConflictVersions() throws {
        let directory = try folder(); var blocked = false
        let queue = LegacyCaptionRecovery(directory: directory, write: { data,url in
            if blocked { throw CocoaError(.fileWriteOutOfSpace) }; try data.write(to: url, options: .atomic)
        })
        let id = UUID()
        func entry(_ text: String) -> LegacyCaptionRecovery.Entry {
            .init(sessionID: id, dayKey: "2026-04-12", startedAt: date,
                  piece: TurnPiece(id: "same", speaker: "user", text: text, sequence: 0, receivedAt: date))
        }
        try queue.retain(entry("Original.")); blocked = true
        XCTAssertThrowsError(try queue.retain(entry("First alternative.")))
        XCTAssertThrowsError(try queue.retain(entry("Second alternative.")))
        blocked = false; try queue.flushVolatile()
        let restored = try XCTUnwrap(LegacyCaptionRecovery(directory: directory).pending(id).first)
        XCTAssertEqual(restored.piece.text, "Original.")
        XCTAssertEqual(restored.alternatives.map(\.text), ["First alternative.", "Second alternative."])
    }

    func testSavedPrefixReplayWhileLaterCaptionIsQueuedSurvivesEndAndReopen() async throws {
        let root = try folder(), store = root.appending(path: "voice.store"), retry = root.appending(path: "retry")
        var id: UUID!
        do {
            let db = try database(store), c = db.mainContext; c.autosaveEnabled = false
            let session = try talk(c); id = session.id
            var blocked = false
            let queue = LegacyCaptionRecovery(directory: retry)
            let value = try voice(c, queue: queue, save: { context in
                if blocked { throw CocoaError(.fileWriteOutOfSpace) }; try context.save()
            })
            try value.captureCaption(event("A", "Again. "), conversation: session)
            blocked = true
            try value.captureCaption(event("B", "Again. ", at: 200), conversation: session)
            // Same transport A arrives later; its first receipt and sequence must stay canonical.
            let replay = try LiveVoiceEvent(data: JSONSerialization.data(withJSONObject: ["type":"session.input_transcript.delta", "event_id":"A", "delta":"Again. ", "start_ms":0, "end_ms":100]), receivedAt: date.addingTimeInterval(20))
            try value.captureCaption(replay, conversation: session)
            XCTAssertEqual(queue.pending(id).map { $0.piece.id }, ["B"])
            XCTAssertEqual(queue.pending(id).map { $0.piece.sequence }, [1])
            await value.closed(confirmed: true, conversation: session)
            XCTAssertTrue(value.captionProjectionNeedsRetry)
        }
        let db = try database(store), c = db.mainContext
        let session = try XCTUnwrap(c.fetch(FetchDescriptor<VoiceConversation>()).first { $0.id == id })
        let queue = LegacyCaptionRecovery(directory: retry), value = try voice(c, queue: queue)
        try value.reconcileStagedCaptions(for: session)
        await value.closed(confirmed: true, conversation: session) // Historical date: no provider request.
        try value.captureCaption(event("A", "Again. "), conversation: session)
        let fragments = try VoiceConversationStore.fragments(for: session, context: c)
        XCTAssertEqual(fragments.map(\.sequence), [0,1]); XCTAssertEqual(fragments.map(\.text), ["Again. ","Again. "])
        XCTAssertEqual(fragments.first?.receivedAt, date)
        XCTAssertEqual(session.nextSequence, 2); XCTAssertTrue(queue.pending(id).isEmpty)
        XCTAssertFalse(value.captionProjectionNeedsRetry)
        XCTAssertEqual(try ModelContext(db).fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 2)
    }

    func testChangedSavedPrefixReplayKeepsConflictSeparateWithoutResequencingPendingSpeech() throws {
        let db = try database(), c = db.mainContext, session = try talk(c)
        var blocked = false
        let queue = LegacyCaptionRecovery(directory: try folder())
        let value = try voice(c, queue: queue, save: { context in
            if blocked { throw CocoaError(.fileWriteOutOfSpace) }; try context.save()
        })
        try value.captureCaption(event("A", "Original. "), conversation: session)
        blocked = true; try value.captureCaption(event("B", "Later. ", at: 200), conversation: session)
        try value.captureCaption(event("A", "Changed. "), conversation: session)
        try value.captureCaption(event("C", "Original. ", at: 400), conversation: session) // New ID, intentionally repeated speech.
        XCTAssertEqual(queue.pending(session.id).first { $0.piece.id == "A" }?.piece.sequence, 0)
        XCTAssertEqual(queue.pending(session.id).first { $0.piece.id == "B" }?.piece.sequence, 1)
        XCTAssertEqual(queue.pending(session.id).first { $0.piece.id == "C" }?.piece.sequence, 2)
        blocked = false; XCTAssertThrowsError(try value.reconcileStagedCaptions(for: session))
        XCTAssertEqual(try VoiceConversationStore.fragments(for: session, context: c).map(\.text), ["Original. "])
        XCTAssertTrue(value.captionProjectionNeedsRetry)
        XCTAssertEqual(queue.pending(session.id).count, 3)
    }

    func testTransientPrefixLookupFailureReconcilesAfterEndReopenWithoutInventingSequenceGap() async throws {
        let root = try folder(), store = root.appending(path: "voice.store"), retry = root.appending(path: "retry")
        var id: UUID!
        do {
            let db = try database(store), c = db.mainContext; c.autosaveEnabled = false
            let session = try talk(c); id = session.id
            var blocked = false, failLookup = false
            let queue = LegacyCaptionRecovery(directory: retry)
            let value = try voice(c, queue: queue, save: { context in
                if blocked { throw CocoaError(.fileWriteOutOfSpace) }; try context.save()
            }, lookup: { context,key in
                if failLookup { failLookup = false; throw CocoaError(.fileReadUnknown) }
                return try context.fetch(FetchDescriptor<VoiceTranscriptFragment>(predicate: #Predicate { $0.id == key })).first
            })
            try value.captureCaption(event("A", "Again. "), conversation: session)
            blocked = true; try value.captureCaption(event("B", "Again. ", at: 200), conversation: session)
            failLookup = true; try value.captureCaption(event("A", "Again. "), conversation: session)
            try value.captureCaption(event("C", "Again. ", at: 400), conversation: session)
            await value.closed(confirmed: true, conversation: session)
            XCTAssertEqual(queue.pending(id).count, 3); XCTAssertTrue(value.captionProjectionNeedsRetry)
            XCTAssertNotNil(queue.pending(id).first { $0.piece.id == "A" }?.unresolvedSequenceBase)
            XCTAssertNotNil(queue.pending(id).first { $0.piece.id == "C" }?.unresolvedSequenceBase)
        }
        let db = try database(store), c = db.mainContext
        let session = try XCTUnwrap(c.fetch(FetchDescriptor<VoiceConversation>()).first { $0.id == id })
        let queue = LegacyCaptionRecovery(directory: retry), value = try voice(c, queue: queue)
        XCTAssertNoThrow(try value.reconcileStagedCaptions(for: session))
        let fragments = try VoiceConversationStore.fragments(for: session, context: c)
        XCTAssertEqual(fragments.map(\.sequence), [0,1,2]); XCTAssertEqual(fragments.map(\.text), ["Again. ","Again. ","Again. "])
        XCTAssertEqual(fragments.map(\.id), ["A","B","C"].map { session.id.uuidString + ":" + $0 })
        XCTAssertTrue(queue.pending(id).isEmpty); XCTAssertFalse(value.captionProjectionNeedsRetry)
        XCTAssertEqual(try ModelContext(db).fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 3)
    }

    func testLookupUncertaintyCannotResolveChangedSavedContent() throws {
        let db = try database(), c = db.mainContext, session = try talk(c)
        let directory = try folder(), queue = LegacyCaptionRecovery(directory: directory)
        var blocked = false, failLookup = false
        let value = try voice(c, queue: queue, save: { context in
            if blocked { throw CocoaError(.fileWriteOutOfSpace) }; try context.save()
        }, lookup: { context,key in
            if failLookup { failLookup = false; throw CocoaError(.fileReadUnknown) }
            return try context.fetch(FetchDescriptor<VoiceTranscriptFragment>(predicate: #Predicate { $0.id == key })).first
        })
        try value.captureCaption(event("A", "Original. "), conversation: session)
        blocked = true; try value.captureCaption(event("B", "Later. ", at: 200), conversation: session)
        failLookup = true; try value.captureCaption(event("A", "Changed. "), conversation: session)
        blocked = false; XCTAssertThrowsError(try value.reconcileStagedCaptions(for: session))
        XCTAssertEqual(try VoiceConversationStore.fragments(for: session, context: c).map(\.text), ["Original. "])
        let restored = LegacyCaptionRecovery(directory: directory)
        XCTAssertEqual(restored.pending(session.id).first { $0.piece.id == "A" }?.piece.text, "Changed. ")
        XCTAssertEqual(restored.pending(session.id).first { $0.piece.id == "B" }?.piece.text, "Later. ")
        XCTAssertTrue(value.captionProjectionNeedsRetry)
    }
    func testOldUnmarkedOrderingGapDoesNotBecomeAnAutomaticallyRepairedSuffix() throws {
        let db = try database(), c = db.mainContext, session = try talk(c)
        let directory = try folder(), queue = LegacyCaptionRecovery(directory: directory)
        let value = try voice(c, queue: queue)
        try value.captureCaption(event("A", "Saved. "), conversation: session)
        try queue.retain(.init(sessionID: session.id, dayKey: session.journalDayKey!, startedAt: session.startedAt,
            piece: TurnPiece(id: "B", speaker: "user", text: "Gap.", sequence: 2, receivedAt: date)))
        // Optional provenance is absent in older JSON and must not be invented on reopen.
        let restored = LegacyCaptionRecovery(directory: directory), resumed = try voice(c, queue: restored)
        XCTAssertNil(restored.pending(session.id).first?.unresolvedSequenceBase)
        XCTAssertThrowsError(try resumed.reconcileStagedCaptions(for: session))
        XCTAssertEqual(try ModelContext(db).fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 1)
        XCTAssertEqual(restored.pending(session.id).first?.piece.sequence, 2)
    }

}
