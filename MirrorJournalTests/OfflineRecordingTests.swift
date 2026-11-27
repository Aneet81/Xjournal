import XCTest
import SwiftData
@testable import MirrorJournal

@MainActor final class OfflineRecordingTests: XCTestCase {
    func testPrimaryMicrophoneUsesLiveOnlyWithPermissionAndKnownConnectivity() {
        for connected: Bool? in [nil, false, true] {
            XCTAssertTrue(LiveVoiceView.usesLocalMicrophone(sharingAllowed: false, connected: connected))
        }
        XCTAssertTrue(LiveVoiceView.usesLocalMicrophone(sharingAllowed: true, connected: nil))
        XCTAssertTrue(LiveVoiceView.usesLocalMicrophone(sharingAllowed: true, connected: false))
        XCTAssertFalse(LiveVoiceView.usesLocalMicrophone(sharingAllowed: true, connected: true))
    }

    func testEndWhilePermissionPendingCannotStartRecording() async throws {
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let queue = OfflineRecordingQueue()
        var answer: CheckedContinuation<Bool, Never>?
        let opening = Task {
            await queue.start(context: db.mainContext, scope: { "device" }, permission: {
                await withCheckedContinuation { answer = $0 }
            })
        }
        for _ in 0..<100 where answer == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotNil(answer)
        await queue.stop()
        answer?.resume(returning: true)
        await opening.value
        XCTAssertFalse(queue.active)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<OfflineRecording>()), 0)
    }

    func testTranscriptionFailureKeepsJobAndOwnerChangeDiscardsLateResult() async throws {
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let job = OfflineRecording(owner: "account:a")
        db.mainContext.insert(job)
        try db.mainContext.save()
        let queue = OfflineRecordingQueue()
        var owner = job.owner
        for _ in 0..<3 {
            await queue.process(container: db, owner: { owner }, retry: true, connected: { true }) { _ in
                throw JournalRecordingError.message("Synthetic failure")
            }
        }
        XCTAssertTrue(queue.held)
        await queue.process(container: db, owner: { owner }, connected: { true }) { _ in
            XCTFail("Automatic retries must pause"); return ""
        }
        await queue.process(container: db, owner: { owner }, retry: true, connected: { true }) { _ in
            owner = "account:b"
            return "Old result"
        }
        XCTAssertFalse(job.applied)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 0)
    }

    func testDiskFullMessageDistinguishesPartialAudioFromNoAudio() {
        let error = NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteOutOfSpace.rawValue)
        XCTAssertEqual(OfflineRecordingQueue.captureFailureMessage(error, hasAudio: true),
                       "Storage is full. The audio saved so far will be checked.")
        XCTAssertEqual(OfflineRecordingQueue.captureFailureMessage(error, hasAudio: false),
                       "Storage is full. Free some space before recording again.")
    }

    func testRecoveryDefersResultWhileAnotherRecordingIsOpening() async throws {
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let job = OfflineRecording(owner: "account:test")
        db.mainContext.insert(job)
        try db.mainContext.save()
        let queue = OfflineRecordingQueue()
        var permission: CheckedContinuation<Bool, Never>?
        var opening: Task<Void, Never>?
        await queue.process(container: db, owner: { job.owner }, connected: { true }) { _ in
            opening = Task {
                await queue.start(context: db.mainContext, scope: { job.owner }, permission: {
                    await withCheckedContinuation { permission = $0 }
                })
            }
            while permission == nil { await Task.yield() }
            return "Recovered voice note."
        }
        XCTAssertFalse(job.applied)
        XCTAssertEqual(job.failures, 0)
        await queue.stop()
        permission?.resume(returning: false)
        await opening?.value
        await queue.process(container: db, owner: { job.owner }, connected: { true }) { _ in "Recovered voice note." }
        XCTAssertTrue(job.applied)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 1)
    }

    func testReconnectAfterReopenAppendsOnceToLockedDayWithoutReplacingEdits() async throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        func open() throws -> ModelContainer {
            try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(url: url.appending(path: "notes.store")))
        }
        let date = Date.now.addingTimeInterval(-86400 * 5)
        let owner = "account:test"
        let queue = OfflineRecordingQueue()
        var requests = 0
        func process(_ db: ModelContainer, online: Bool, scope: String) async {
            await queue.process(container: db, owner: { scope }, connected: { online }) { _ in
                requests += 1
                return "New voice note."
            }
        }
        do {
            let db = try open()
            let entry = DailyEntry(date: date)
            entry.journal = "My edit."
            entry.rating = 4
            db.mainContext.insert(entry)
            db.mainContext.insert(OfflineRecording(owner: owner, date: date))
            try db.mainContext.save()
            await process(db, online: false, scope: owner)
            XCTAssertEqual(requests, 0)
        }
        do {
            let db = try open()
            await process(db, online: true, scope: "other")
            XCTAssertEqual(requests, 0)
            await process(db, online: true, scope: owner)
        }
        let reopened = try open()
        await process(reopened, online: true, scope: owner)
        let entry = try XCTUnwrap(reopened.mainContext.fetch(FetchDescriptor<DailyEntry>()).onlyEntry)
        XCTAssertEqual(entry.dayKey, DateKeys.dayKey(for: date))
        XCTAssertEqual(entry.journal, "My edit.\nNew voice note.")
        XCTAssertEqual(entry.rating, 4)
        XCTAssertEqual(requests, 1)
    }
}
private extension Array {
    var onlyEntry: Element? { count == 1 ? first : nil }
}
