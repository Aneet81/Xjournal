import XCTest
@testable import MirrorJournal

@MainActor final class TranscriptRecoveryLifecycleTests: XCTestCase {
    private var folders: [URL] = []
    override func tearDown() { folders.forEach { try? FileManager.default.removeItem(at: $0) }; folders = [] }
    private func fixture() throws -> (URL, AudioRecoveryLedger, UUID) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "transcript-recovery-" + UUID().uuidString)
        folders.append(folder)
        let ledger = AudioRecoveryLedger(directory: folder), id = UUID()
        try ledger.register(id: id, audioName: "live-synthetic.caf")
        return (folder, ledger, id)
    }
    func testReviewedDeletionRemovesOnlySelectedFileAndRejectsChangedIdentity() throws {
        let (folder, ledger, id) = try fixture()
        let file = folder.appending(path: "live-synthetic.caf")
        try Data("demo".utf8).write(to: file)
        let keep = folder.appending(path: "live-keep.caf")
        try Data("keep".utf8).write(to: keep)
        try ledger.update(id) { $0.phase = "queued" }
        let selected = try ledger.recordingInventory()
        try ledger.update(id) { $0.audioName = "live-changed.caf" }
        XCTAssertThrowsError(try ledger.deleteReviewedAudio(selected, directory: folder))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        try ledger.update(id) { $0.audioName = "live-synthetic.caf" }
        try ledger.deleteReviewedAudio(selected, directory: folder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: keep.path))
        XCTAssertEqual(ledger.record(id)?.phase, "expired")
    }

    func testIndividualDeletionPreservesOtherLedgerRecordAndAudio() throws {
        let (folder, ledger, id) = try fixture()
        try ledger.update(id) { $0.phase = "queued" }
        let other = UUID()
        try ledger.stopped(id: other, audioName: "live-other.caf", at: .now, interrupted: true)
        for name in ["live-synthetic.caf", "live-other.caf"] { try Data("synthetic".utf8).write(to: folder.appending(path: name)) }
        let selected = try XCTUnwrap(ledger.recordingInventory().first(where: { $0.id == id }))
        try ledger.deleteReviewedAudio([selected], directory: folder)
        XCTAssertEqual(ledger.record(id)?.phase, "expired")
        XCTAssertEqual(ledger.record(other)?.phase, "queued")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appending(path: "live-other.caf").path))
        XCTAssertEqual(try ledger.recordingInventory().map(\.id), [other])
    }

    func testInventoryIncludesIdentityAndStatusButNoRecoveryText() throws {
        let (_, ledger, id) = try fixture()
        try ledger.update(id) { $0.phase = "review"; $0.attempts.append(.init(at: .now, text: "PRIVATE SYNTHETIC WORDS", outcome: "review")) }
        let inventory = try ledger.recordingInventory()
        XCTAssertEqual(inventory.count, 1)
        XCTAssertEqual(inventory.first?.id, id)
        let encoded = try JSONEncoder().encode(inventory)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("PRIVATE SYNTHETIC WORDS"))
        XCTAssertEqual(ledger.record(id)?.phase, "review")
    }

    func testOverlappingRecoverySavedOnceAcrossReopenWithoutChangingWords() throws {
        let (folder, ledger, id) = try fixture()
        let operation = try XCTUnwrap(ledger.beginTranscriptRecovery(id: id))
        let text = " I tried. I tried.\nStill trying. "
        try ledger.finishTranscriptRecovery(id: id, operation: operation, text: text)
        try ledger.finishTranscriptRecovery(id: id, operation: operation, text: text)
        let reopened = AudioRecoveryLedger(directory: folder)
        XCTAssertEqual(reopened.record(id)?.recoveryAppend?.text, text)
        XCTAssertEqual(reopened.record(id)?.attempts.count, 1)
        XCTAssertNil(try reopened.beginTranscriptRecovery(id: id))
        XCTAssertFalse(reopened.eligibleForTranscriptCleanup(try XCTUnwrap(reopened.record(id))))
        XCTAssertThrowsError(try reopened.finishTranscriptRecovery(id: id, operation: operation, text: "Changed retry."))
    }
    func testInitialFailurePlusTwoFailedRetriesAreRequiredForDeletionEligibility() throws {
        let (_, ledger, id) = try fixture()
        for attempt in 1...3 {
            let operation = try XCTUnwrap(ledger.beginTranscriptRecovery(id: id))
            try ledger.failTranscriptRecovery(id: id, operation: operation, cancelled: false)
            try ledger.failTranscriptRecovery(id: id, operation: operation, cancelled: false)
            let record = try XCTUnwrap(ledger.record(id))
            XCTAssertEqual(record.transcriptionFailures, attempt)
            XCTAssertEqual(ledger.eligibleForTranscriptCleanup(record), attempt == 3)
            XCTAssertNil(record.confirmedOrganizationRevision)
        }
        XCTAssertNil(try ledger.beginTranscriptRecovery(id: id))
    }
    func testInterruptedAttemptResumesWithoutCountingAsFailedRetryAndRejectsOldCallback() throws {
        let (folder, ledger, id) = try fixture()
        let old = try XCTUnwrap(ledger.beginTranscriptRecovery(id: id))
        XCTAssertNil(try ledger.beginTranscriptRecovery(id: id))
        let reopened = AudioRecoveryLedger(directory: folder)
        let fresh = try XCTUnwrap(reopened.beginTranscriptRecovery(id: id))
        XCTAssertNotEqual(old, fresh)
        try reopened.failTranscriptRecovery(id: id, operation: old, cancelled: false)
        XCTAssertEqual(reopened.record(id)?.transcriptionFailures ?? 0, 0)
        XCTAssertThrowsError(try reopened.finishTranscriptRecovery(id: id, operation: old, text: "Late old result."))
        try reopened.failTranscriptRecovery(id: id, operation: fresh, cancelled: true)
        XCTAssertEqual(reopened.record(id)?.transcriptionFailures ?? 0, 0)
    }
    func testOnlyMatchingDurablySavedOrganizationConfirmationAllowsSuccessfulCleanup() throws {
        let (folder, ledger, id) = try fixture()
        try ledger.organized(id: id, revision: 12)
        XCTAssertFalse(ledger.eligibleForTranscriptCleanup(try XCTUnwrap(ledger.record(id))))
        XCTAssertThrowsError(try ledger.confirmOrganization(id: id, revision: 11))
        try ledger.confirmOrganization(id: id, revision: 12)
        let reopened = AudioRecoveryLedger(directory: folder)
        XCTAssertTrue(reopened.eligibleForTranscriptCleanup(try XCTUnwrap(reopened.record(id))))
        try reopened.organized(id: id, revision: 12)
        XCTAssertTrue(reopened.eligibleForTranscriptCleanup(try XCTUnwrap(reopened.record(id))))
        XCTAssertThrowsError(try reopened.organized(id: id, revision: 11))
        try reopened.organized(id: id, revision: 13)
        XCTAssertFalse(reopened.eligibleForTranscriptCleanup(try XCTUnwrap(reopened.record(id))))
    }
    func testFailedConfirmationWriteDoesNotMakeAudioEligible() throws {
        let (folder, ledger, id) = try fixture()
        try ledger.organized(id: id, revision: 2)
        let failing = AudioRecoveryLedger(directory: folder, write: { _,_ in throw CocoaError(.fileWriteOutOfSpace) })
        XCTAssertThrowsError(try failing.confirmOrganization(id: id, revision: 2))
        XCTAssertFalse(failing.eligibleForTranscriptCleanup(try XCTUnwrap(failing.record(id))))
        XCTAssertFalse(ledger.eligibleForTranscriptCleanup(try XCTUnwrap(AudioRecoveryLedger(directory: folder).record(id))))
    }
    func testFrozenSourceAndCompletedFieldsSurviveReopenWithoutChangingTheRequest() throws {
        let (folder, ledger, id) = try fixture()
        let now = Date.now
        let source = TurnSession(conversationID: id.uuidString, dayKey: DateKeys.dayKey(for: now), timeZone: "UTC", startedAt: now, endedAt: now, state: "interrupted", revision: 8)
        let package = SessionTranscript(session: source, recovery: .init(operationID: UUID(), text: "I tried. I tried."))
        try ledger.freezeTranscript(id: id, package: package)
        let fields = FullJournalFields(wakeUp: "", studyHours: "", workHours: "", didRight: "", learned: "", forTomorrow: "", journal: "I tried. I tried.", didWrong: "", bedtime: "", rating: nil)
        let reopened = AudioRecoveryLedger(directory: folder)
        XCTAssertEqual(reopened.record(id)?.finalTranscript, package)
        XCTAssertThrowsError(try reopened.saveOrganizedFields(id: id, revision: 7, fields: fields))
        try reopened.saveOrganizedFields(id: id, revision: 8, fields: fields)
        try reopened.saveOrganizedFields(id: id, revision: 8, fields: fields)
        let again = AudioRecoveryLedger(directory: folder)
        XCTAssertEqual(again.record(id)?.organizedFields, fields)
        XCTAssertFalse(again.eligibleForTranscriptCleanup(try XCTUnwrap(again.record(id))))
        var changed = fields; changed.journal = "Different result."
        XCTAssertThrowsError(try again.saveOrganizedFields(id: id, revision: 8, fields: changed))
        var later = source; later.revision = 9
        XCTAssertThrowsError(try again.freezeTranscript(id: id, package: SessionTranscript(session: later)))
        XCTAssertEqual(again.record(id)?.finalTranscript, package)
        XCTAssertEqual(again.record(id)?.organizedFields, fields)
    }

    func testCleanupRunsEveryTwoDaysAndOnlyRemovesEligibleAudio() throws {
        let (folder, ledger, id) = try fixture()
        let audio = folder.appending(path: "audio"); try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)
        let file = audio.appending(path: "live-synthetic.caf"); try Data("synthetic bytes".utf8).write(to: file)
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        try ledger.cleanupTranscriptAudio(directory: audio, now: now)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        try ledger.organized(id: id, revision: 3); try ledger.confirmOrganization(id: id, revision: 3)
        try ledger.cleanupTranscriptAudio(directory: audio, now: now.addingTimeInterval(86400))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        let reopened = AudioRecoveryLedger(directory: folder)
        try reopened.cleanupTranscriptAudio(directory: audio, now: now.addingTimeInterval(2 * 86400))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(reopened.record(id)?.phase, "expired")
        XCTAssertEqual(reopened.record(id)?.organizationRevision, 3)
        XCTAssertEqual(reopened.record(id)?.confirmedOrganizationRevision, 3)
    }

}
