import Foundation
import SwiftData
import XCTest
@testable import MirrorJournal

@MainActor
final class DayIdentityIntegrationTests: XCTestCase {
    private func calendar(_ zone: String) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone)); return calendar
    }
    func testPinnedDayControlsEditWindowInsteadOfReceivingMidnightConversion() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-07T01:00:00Z"))
        for (zone, editable) in [("America/New_York",true),("America/Los_Angeles",true),("UTC",false)] {
            XCTAssertEqual(DateEditPolicy.isEditable(dayKey: "2026-11-05", now: now, calendar: try calendar(zone)), editable, zone)
        }
        XCTAssertFalse(DateEditPolicy.isEditable(dayKey: "2026-02-31", now: now))
    }
    func testDisplayAnchorsUseExplicitIdentityWithoutMutatingSourceTimestamp() throws {
        let ny = try calendar("America/New_York")
        let original = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-05T05:00:00Z"))
        let entry = DailyEntry(date: original, calendar: ny)
        for zone in ["America/New_York","America/Los_Angeles","UTC"] {
            let receiving = try calendar(zone)
            XCTAssertEqual(DateKeys.dayKey(for: entry.displayDate(calendar: receiving), calendar: receiving), "2026-11-05", zone)
            XCTAssertEqual(entry.date, original)
            XCTAssertEqual(entry.dayKey, "2026-11-05")
        }
    }
    func testOrganizationAfterRestoreUsesEnvelopeDayAndPreservesExistingJournalDate() async throws {
        let ny = try calendar("America/New_York"), la = try calendar("America/Los_Angeles")
        let original = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-05T05:00:00Z"))
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-06T15:00:00Z"))
        let source = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let talk = VoiceConversation(date: original, calendar: ny)
        talk.isJournalSession = true; talk.endedAt = original.addingTimeInterval(10); talk.closeConfirmed = true
        source.mainContext.insert(talk)
        try VoiceConversationStore.receive(.init(conversation: talk, eventID: "word", speaker: "user", text: "Original day words."), conversation: talk, context: source.mainContext)
        let entry = DailyEntry(date: original, calendar: ny); source.mainContext.insert(entry); try source.mainContext.save()
        let rows = try SupabaseSnapshots.capture(source.mainContext, calendar: ny)
        let receiver = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        try SupabaseSnapshots.restore(rows, container: receiver, calendar: la)
        let restored = try XCTUnwrap(receiver.mainContext.fetch(FetchDescriptor<VoiceConversation>()).first)
        let result = try await VoiceOrganizationRecovery.resume(restored, context: receiver.mainContext, now: now) { text,index,names in
            var body = Dictionary(uniqueKeysWithValues: VoiceOrganizationRecovery.names.map { ($0,NSNull() as Any) })
            body["journal"] = ["value":text,"evidence":text]
            return try OrganizationChunkReport.inspect(JSONSerialization.data(withJSONObject: body),source:text,fullSource:text,chunk:index,requested:names)
        }
        XCTAssertTrue(result.complete)
        XCTAssertEqual(result.entry?.dayKey, "2026-11-05")
        XCTAssertEqual(result.entry?.date, original)
        XCTAssertEqual(result.entry?.journal, "Original day words.")
        XCTAssertEqual(try receiver.mainContext.fetch(FetchDescriptor<VoiceJournalContribution>()).first?.dayKey, "2026-11-05")
        let uploaded = try SupabaseSnapshots.capture(receiver.mainContext, calendar: la)
        XCTAssertTrue(uploaded.filter { $0.table == "conversations" || $0.table == "journal_entries" || $0.table == "journal_contributions" }.allSatisfy { $0.day_key == "2026-11-05" })
        XCTAssertEqual(restored.date, original)
    }
}
