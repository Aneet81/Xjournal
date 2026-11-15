import AVFoundation
import SwiftData
import XCTest
@testable import MirrorJournal

@MainActor
final class ReliabilityTests: XCTestCase {
    func testRetiredSheetsMetadataSurvivesReopenAndDoesNotChangeSupabasePayload() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "sheets-retirement-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "fixture.store")
        let timestamp = Date(timeIntervalSince1970: 1_800_000_000)
        try autoreleasepool {
            let db = try ModelContainer(for: DailyEntry.self, configurations: ModelConfiguration(url: url))
            let entry = DailyEntry(date: timestamp)
            entry.journal = "Synthetic retained journal"
            entry.needsCloudSync = true
            entry.lastCloudSyncAt = timestamp
            db.mainContext.insert(entry)
            try db.mainContext.save()
        }
        let db = try ModelContainer(for: DailyEntry.self, configurations: ModelConfiguration(url: url))
        let entry = try XCTUnwrap(db.mainContext.fetch(FetchDescriptor<DailyEntry>()).first)
        XCTAssertEqual(entry.journal, "Synthetic retained journal")
        XCTAssertTrue(entry.needsCloudSync)
        XCTAssertEqual(entry.lastCloudSyncAt, timestamp)
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let before = try encoder.encode(JournalBackup(entry))
        entry.needsCloudSync = false; entry.lastCloudSyncAt = nil
        XCTAssertEqual(try encoder.encode(JournalBackup(entry)), before)
    }

    func testHWMTBackgroundRequestDoesNotRequireSheetsConfiguration() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(NightlyBackup.requestedDate(after: now, hwmtEnabled: true), NightlyBackup.nextHWMTDate(after: now))
        XCTAssertNil(NightlyBackup.requestedDate(after: now, hwmtEnabled: false))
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
