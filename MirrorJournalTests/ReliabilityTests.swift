import AVFoundation
import SwiftData
import XCTest
@testable import MirrorJournal

@MainActor
final class ReliabilityTests: XCTestCase {
    func testSheetsPauseKeepsPendingEntriesAndResumeUsesExistingQueue() async throws {
        let container = try ModelContainer(for: DailyEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let entry = DailyEntry(date: .now)
        entry.journal = "Synthetic pending journal"
        entry.needsCloudSync = true
        container.mainContext.insert(entry)
        try container.mainContext.save()
        var paused = true
        var sends = 0
        var configurationReads = 0
        let cloud = CloudSyncCoordinator(configuration: {
            configurationReads += 1
            return .init(url: "https://example.invalid", token: "synthetic")
        }, isPaused: { paused }) { payload, _ in
            sends += 1
            return CloudSyncReceipt(date: payload.date, row: 2)
        }
        cloud.refresh(container.mainContext)
        let blocked = await cloud.syncPending(container.mainContext, persistence: JournalPersistence())
        XCTAssertFalse(blocked)
        XCTAssertEqual(sends, 0)
        XCTAssertEqual(configurationReads, 0)
        XCTAssertTrue(entry.needsCloudSync)
        XCTAssertNil(entry.lastCloudSyncAt)
        XCTAssertEqual(cloud.status, "Google Sheets sync paused")
        paused = false
        let resumed = await cloud.syncPending(container.mainContext, persistence: JournalPersistence())
        XCTAssertTrue(resumed)
        XCTAssertEqual(sends, 1)
        XCTAssertFalse(entry.needsCloudSync)
        XCTAssertEqual(entry.journal, "Synthetic pending journal")
    }

    func testPauseDuringUploadStopsBeforeNextPendingEntry() async throws {
        let container = try ModelContainer(for: DailyEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let first = DailyEntry(date: .now)
        let second = DailyEntry(date: .now.addingTimeInterval(-86400))
        first.needsCloudSync = true; second.needsCloudSync = true
        container.mainContext.insert(first); container.mainContext.insert(second)
        var paused = false
        var sends = 0
        let cloud = CloudSyncCoordinator(configuration: { .init(url: "https://example.invalid", token: "synthetic") }, isPaused: { paused }) { payload, _ in
            sends += 1
            paused = true
            return CloudSyncReceipt(date: payload.date, row: 2)
        }
        let result = await cloud.syncPending(container.mainContext, persistence: JournalPersistence())
        XCTAssertFalse(result)
        XCTAssertEqual(sends, 1)
        XCTAssertEqual([first, second].filter(\.needsCloudSync).count, 1)
        XCTAssertEqual(cloud.status, "Google Sheets sync paused")
    }

    func testEditsDuringUploadStayPending() async throws {
        let container = try ModelContainer(for: DailyEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let entry = DailyEntry(date: .now)
        entry.journal = "Version one"
        entry.needsCloudSync = true
        context.insert(entry)
        let cloud = CloudSyncCoordinator(configuration: { .init(url: "https://example.invalid", token: "test") }, isPaused: { false }) { payload, _ in
            XCTAssertEqual(payload.journal, "Version one")
            entry.journal = "Version two typed during upload"
            return CloudSyncReceipt(date: payload.date, row: 2)
        }
        let result = await cloud.syncPending(context, persistence: JournalPersistence())
        XCTAssertFalse(result)
        XCTAssertTrue(entry.needsCloudSync)
        XCTAssertTrue(cloud.canRetry)
    }

    func testSecondDoneDuringUploadIsDrainedWithoutLosingChanges() async throws {
        let container = try ModelContainer(for: DailyEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let persistence = JournalPersistence()
        let entry = DailyEntry(date: .now)
        entry.journal = "First"
        entry.needsCloudSync = true
        context.insert(entry)
        var sent: [String] = []
        var cloud: CloudSyncCoordinator!
        cloud = CloudSyncCoordinator(configuration: { .init(url: "https://example.invalid", token: "test") }, isPaused: { false }) { payload, _ in
            sent.append(payload.journal)
            if sent.count == 1 {
                entry.journal = "Second"
                _ = await cloud.syncPending(context, persistence: persistence)
            }
            return CloudSyncReceipt(date: payload.date, row: 2)
        }
        let result = await cloud.syncPending(context, persistence: persistence)
        XCTAssertTrue(result)
        XCTAssertEqual(sent, ["First", "Second"])
        XCTAssertFalse(entry.needsCloudSync)
    }

    func testRejectedUploadKeepsEntryPending() async throws {
        let container = try ModelContainer(for: DailyEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let entry = DailyEntry(date: .now)
        entry.needsCloudSync = true
        container.mainContext.insert(entry)
        let cloud = CloudSyncCoordinator(configuration: { .init(url: "https://example.invalid", token: "test") }, isPaused: { false }) { _, _ in
            throw CloudSyncError.rejected("unauthorized")
        }
        let result = await cloud.syncPending(container.mainContext, persistence: JournalPersistence())
        XCTAssertFalse(result)
        XCTAssertTrue(entry.needsCloudSync)
        XCTAssertNil(entry.lastCloudSyncAt)
        XCTAssertTrue(cloud.status.contains("Sync token mismatch"))
    }

    func testSaveFailureIsVisibleAndOnlySuccessfulRetryClearsIt() {
        let persistence = JournalPersistence()
        XCTAssertFalse(persistence.save { throw CocoaError(.fileWriteOutOfSpace) })
        XCTAssertNotNil(persistence.errorMessage)
        XCTAssertTrue(persistence.save {})
        XCTAssertNil(persistence.errorMessage)
    }

    func testAudioBetweenSegmentsIsCopiedAndDeliveredInOrder() throws {
        let relay = SpeechAudioRelay()
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1))
        buffer.frameLength = 1
        buffer.floatChannelData![0][0] = 1
        relay.append(buffer)
        buffer.floatChannelData![0][0] = 2
        var samples: [Float] = []
        XCTAssertTrue(relay.connect { samples.append($0.floatChannelData![0][0]) })
        relay.append(buffer)
        relay.disconnect()
        buffer.floatChannelData![0][0] = 3
        relay.append(buffer)
        buffer.floatChannelData![0][0] = 4
        XCTAssertTrue(relay.connect { samples.append($0.floatChannelData![0][0]) })
        relay.append(buffer)
        XCTAssertEqual(samples, [1, 2, 3, 4])
    }

    func testAudioOverflowIsReportedInsteadOfSilentlyDroppingWords() throws {
        let relay = SpeechAudioRelay(maximumBuffers: 1)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1))
        buffer.frameLength = 1
        relay.append(buffer)
        relay.append(buffer)
        XCTAssertFalse(relay.connect { _ in })
        relay.reset()
        XCTAssertTrue(relay.connect { _ in })
    }

    func testNightlyRequestUsesNext1159PMInLocalCalendar() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 9, day: 27, hour: 23, minute: 59, second: 30))!
        let next = try XCTUnwrap(NightlyBackup.nextDate(after: now, calendar: calendar))
        let parts = calendar.dateComponents([.day, .hour, .minute], from: next)
        XCTAssertEqual(parts.day, 28)
        XCTAssertEqual(parts.hour, 23)
        XCTAssertEqual(parts.minute, 59)
    }
}
