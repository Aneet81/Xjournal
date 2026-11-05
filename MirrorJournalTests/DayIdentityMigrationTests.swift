import Foundation
import SwiftData
import XCTest
@testable import MirrorJournal

/// Exact pre-pin entity shape; nested entity names follow the existing LegacyMigrationTests strategy.
private enum PreJournalDayPinSchema {
    @Model final class VoiceConversation {
        @Attribute(.unique) var id: UUID
        var date: Date
        var startedAt: Date
        var endedAt: Date?
        var state: String = "capturing"
        var closeConfirmed: Bool = false
        var applied: Bool = false
        var isJournalSession: Bool = false
        var failure: String?
        var remoteID: String?
        var audioName: String = ""
        var nextSequence: Int = 0
        var durationSeconds: Double = 0
        var recoveredUserWords: String? = nil
        init(id: UUID, date: Date) {
            self.id = id; self.date = date; self.startedAt = date.addingTimeInterval(60)
        }
    }
}

@MainActor
final class DayIdentityMigrationTests: XCTestCase {
    private func wireClone(_ old: PreJournalDayPinSchema.VoiceConversation) -> VoiceConversation {
        let copy = VoiceConversation(date: old.startedAt)
        copy.id = old.id; copy.date = old.date; copy.startedAt = old.startedAt; copy.endedAt = old.endedAt
        copy.state = old.state; copy.closeConfirmed = old.closeConfirmed; copy.applied = old.applied
        copy.isJournalSession = old.isJournalSession; copy.failure = old.failure; copy.remoteID = old.remoteID
        copy.audioName = old.audioName; copy.nextSequence = old.nextSequence
        copy.durationSeconds = old.durationSeconds; copy.recoveredUserWords = old.recoveredUserWords
        return copy
    }
    private func wire(_ conversation: VoiceConversation) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(ConversationBackup(conversation))
    }
    func testPrePinStoreMigratesAndReopensWithoutRedatingOrChangingWirePayloads() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "day-pin-migration-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "default.store")
        let formatter = ISO8601DateFormatter()
        let dates = try ["2026-11-05T05:00:00Z", "2026-11-06T05:00:00Z", "2026-11-07T05:00:00Z"].map { try XCTUnwrap(formatter.date(from: $0)) }
        var ny = Calendar(identifier: .gregorian); ny.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        var la = Calendar(identifier: .gregorian); la.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let ids = [UUID(), UUID(), UUID()]
        var originals: [UUID: Data] = [:]
        try autoreleasepool {
            let old = try ModelContainer(for: PreJournalDayPinSchema.VoiceConversation.self,
                DailyEntry.self, AIFinding.self, JournalRecordingDraft.self,
                VoiceTranscriptFragment.self, VoiceJournalContribution.self,
                configurations: ModelConfiguration(url: url))
            let context = old.mainContext
            for index in ids.indices {
                let talk = PreJournalDayPinSchema.VoiceConversation(id: ids[index], date: dates[index])
                talk.isJournalSession = true; talk.endedAt = dates[index].addingTimeInterval(120)
                talk.state = index == 1 ? "saved" : "pending"
                talk.closeConfirmed = index == 1; talk.applied = index == 1
                talk.failure = index == 0 ? "Synthetic pending recovery" : nil
                talk.remoteID = "synthetic-remote-\(index)"
                talk.audioName = "live-synthetic-\(index).caf"; talk.durationSeconds = 60
                talk.nextSequence = index == 0 ? 2 : 0
                talk.recoveredUserWords = index == 0 ? "Preserved recovered user words." : nil
                context.insert(talk)
                let copy = wireClone(talk); originals[talk.id] = try wire(copy)
                if index == 0 {
                    for (sequence, speaker, text) in [(0, "user", "Repeated source. Repeated source."), (1, "assistant", "Synthetic reply.")] {
                        let fragment = VoiceTranscriptFragment(conversation: copy, eventID: "old-\(sequence)", speaker: speaker,
                            text: text, startMS: Double(sequence * 100), endMS: Double(sequence * 100 + 50),
                            receivedAt: dates[index].addingTimeInterval(Double(sequence) + 0.125))
                        fragment.sequence = sequence; context.insert(fragment)
                    }
                }
                if index == 1 {
                    let sections = try JSONEncoder().encode(VoiceJournalSections(organization: .empty))
                    context.insert(VoiceJournalContribution(conversation: copy, sections: sections,
                        userWords: "Preserved receipt words.", dayKey: "2026-11-06"))
                }
            }
            let entry = DailyEntry(date: dates[0], calendar: ny)
            entry.journal = "Preserved dated journal."; entry.rating = 0; context.insert(entry)
            try context.save()
        }
        try autoreleasepool {
            let upgraded = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(url: url))
            let context = upgraded.mainContext
            let talks = try context.fetch(FetchDescriptor<VoiceConversation>())
            XCTAssertEqual(talks.count, 3); XCTAssertTrue(talks.allSatisfy { $0.journalDayKey == nil })
            for talk in talks { XCTAssertEqual(try wire(talk), originals[talk.id]) }
            let entry = try XCTUnwrap(context.fetch(FetchDescriptor<DailyEntry>()).first)
            XCTAssertEqual(entry.dayKey, "2026-11-05"); XCTAssertEqual(entry.date, dates[0])
            XCTAssertEqual(entry.journal, "Preserved dated journal."); XCTAssertEqual(entry.rating, 0)
            let fragments = try context.fetch(FetchDescriptor<VoiceTranscriptFragment>(sortBy: [SortDescriptor(\.sequence)]))
            XCTAssertEqual(fragments.map(\.text), ["Repeated source. Repeated source.", "Synthetic reply."])
            XCTAssertEqual(fragments.map(\.speaker), ["user", "assistant"])
            let byID = Dictionary(uniqueKeysWithValues: talks.map { ($0.id, $0) })
            XCTAssertEqual(try VoiceConversationStore.resolveDayKey(for: XCTUnwrap(byID[ids[0]]), context: context), "2026-11-05")
            XCTAssertEqual(try VoiceConversationStore.resolveDayKey(for: XCTUnwrap(byID[ids[1]]), context: context), "2026-11-06")
            XCTAssertThrowsError(try VoiceConversationStore.resolveDayKey(for: XCTUnwrap(byID[ids[2]]), context: context))
            let report = try SupabaseSnapshots.captureWithDayHolds(context, calendar: la)
            XCTAssertEqual(report.heldConversationIDs, [ids[2]])
            XCTAssertEqual(report.records.filter { $0.table == "conversations" }.count, 2)
            XCTAssertThrowsError(try SupabaseSnapshots.capture(context, calendar: la))
            let allLocal = try SupabaseSnapshots.capture(context, includeLocalOnly: true, calendar: la)
            XCTAssertEqual(allLocal.filter { $0.table == "conversations" }.count, 3)
            XCTAssertNil(try XCTUnwrap(allLocal.first { $0.table == "conversations" && $0.record_key == ids[2].uuidString }).day_key)
            for talk in talks { XCTAssertEqual(try wire(talk), originals[talk.id]) }
            XCTAssertEqual(byID[ids[0]]?.audioName, "live-synthetic-0.caf")
            try context.save()
        }
        let reopened = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(url: url))
        let final = try reopened.mainContext.fetch(FetchDescriptor<VoiceConversation>())
        let byID = Dictionary(uniqueKeysWithValues: final.map { ($0.id, $0) })
        XCTAssertEqual(byID[ids[0]]?.journalDayKey, "2026-11-05")
        XCTAssertEqual(byID[ids[1]]?.journalDayKey, "2026-11-06")
        XCTAssertNil(byID[ids[2]]?.journalDayKey)
        for talk in final { XCTAssertEqual(try wire(talk), originals[talk.id]) }
        XCTAssertEqual(try reopened.mainContext.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 2)
        XCTAssertEqual(try reopened.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 1)
    }
}
