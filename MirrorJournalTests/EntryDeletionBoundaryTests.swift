import XCTest
import SwiftData
@testable import MirrorJournal

/// Characterizes current unsupported deletion boundaries; not a user deletion implementation.
@MainActor final class EntryDeletionBoundaryTests: XCTestCase {
    private func database() throws -> ModelContainer {
        try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }
    private var date: Date { Date(timeIntervalSince1970: 946728000) }

    func testLocalRemovalIsAbsenceNotATombstoneAndCloudRestoreReturnsEntryOnce() throws {
        let db = try database(), context = db.mainContext
        let entry = DailyEntry(date: date); entry.journal = "Synthetic retained cloud journal."
        context.insert(entry); try context.save()
        let cloud = try SupabaseSnapshots.capture(context)
        XCTAssertEqual(cloud.filter { $0.table == "journal_entries" }.count, 1)
        context.delete(entry); try context.save()
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DailyEntry>()), 0)
        XCTAssertTrue(try SupabaseSnapshots.capture(context).filter { $0.table == "journal_entries" }.isEmpty,
                      "An absent row emits no deletion intent in the existing snapshot protocol")
        try SupabaseSnapshots.restore(cloud, container: db)
        try SupabaseSnapshots.restore(cloud, container: db)
        let restored = try ModelContext(db).fetch(FetchDescriptor<DailyEntry>())
        XCTAssertEqual(restored.count, 1)
        XCTAssertEqual(restored.first?.journal, "Synthetic retained cloud journal.")
    }

    func testLocalRemovalSurvivesStoreReopenButOldCloudCopyCanStillRestoreIt() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "entry-delete-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) } // Only this owned synthetic fixture.
        let config = ModelConfiguration(url: folder.appending(path: "synthetic.sqlite"))
        let first = try ModelContainer(for: VoiceDatabase.schema, configurations: config)
        let entry = DailyEntry(date: date); entry.journal = "Synthetic persistent cloud copy."
        first.mainContext.insert(entry); try first.mainContext.save()
        let cloud = try SupabaseSnapshots.capture(first.mainContext)
        first.mainContext.delete(entry); try first.mainContext.save()
        let reopened = try ModelContainer(for: VoiceDatabase.schema, configurations: config)
        XCTAssertEqual(try reopened.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 0)
        try SupabaseSnapshots.restore(cloud, container: reopened)
        try SupabaseSnapshots.restore(cloud, container: reopened)
        let restored = try ModelContainer(for: VoiceDatabase.schema, configurations: config)
        XCTAssertEqual(try restored.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 1)
        XCTAssertEqual(try restored.mainContext.fetch(FetchDescriptor<DailyEntry>()).first?.journal, "Synthetic persistent cloud copy.")
    }

    func testDeletingOnlyLocalJournalDoesNotCascadeFindingSessionOrReceipt() throws {
        let db = try database(), context = db.mainContext
        let entry = DailyEntry(date: date); entry.journal = "Synthetic journal."
        let talk = VoiceConversation(date: date); talk.isJournalSession = true; talk.applied = true; talk.endedAt = date
        let piece = VoiceTranscriptFragment(conversation: talk, eventID: "synthetic", speaker: "user", text: "Synthetic original speech.")
        let receipt = VoiceJournalContribution(conversation: talk, sections: Data("{}".utf8), userWords: piece.text)
        let finding = AIFinding(dayKey: entry.dayKey, date: date, payload: FindingPayload(health: "Synthetic health.", wealth: "", mood: "", time: ""))
        context.insert(entry); context.insert(talk); context.insert(piece); context.insert(receipt); context.insert(finding)
        try context.save(); context.delete(entry); try context.save()
        let reopened = ModelContext(db)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<DailyEntry>()), 0)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<AIFinding>()), 1)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<VoiceConversation>()), 1)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 1)
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 1)
        XCTAssertEqual(try reopened.fetch(FetchDescriptor<VoiceJournalContribution>()).first?.userWords, piece.text)
    }

    func testFreshLocalStoreRestoresCloudJournalButNotLocalOnlyAudio() throws {
        let source = try database(), fresh = try database()
        let entry = DailyEntry(date: date); entry.journal = "Synthetic cloud copy."
        let talk = VoiceConversation(date: date); talk.isJournalSession = true; talk.endedAt = date; talk.audioName = "synthetic-local-only.caf"
        source.mainContext.insert(entry); source.mainContext.insert(talk); try source.mainContext.save()
        let cloud = try SupabaseSnapshots.capture(source.mainContext)
        try SupabaseSnapshots.restore(cloud, container: fresh)
        XCTAssertEqual(try fresh.mainContext.fetch(FetchDescriptor<DailyEntry>()).first?.journal, entry.journal)
        XCTAssertEqual(try fresh.mainContext.fetch(FetchDescriptor<VoiceConversation>()).first?.audioName, "")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(cloud), as: UTF8.self).contains("synthetic-local-only.caf"))
    }
}
