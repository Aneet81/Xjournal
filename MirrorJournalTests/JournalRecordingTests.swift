import Foundation
import SwiftData
import XCTest
@testable import MirrorJournal

@MainActor
final class JournalRecordingTests: XCTestCase {
    private func fixture() throws -> (ModelContainer, DailyEntry, JournalRecordingDraft) {
        let container = try ModelContainer(for: DailyEntry.self, JournalRecordingDraft.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let entry = DailyEntry(date: .now)
        entry.journal = "Earlier words"
        entry.learned = "Existing lesson"
        entry.wakeUp = "8 AM"
        entry.rating = 4
        let draft = JournalRecordingDraft(entry: entry)
        draft.transcript = "I worked two hours. Tomorrow I will call customers."
        container.mainContext.insert(entry)
        container.mainContext.insert(draft)
        try container.mainContext.save()
        return (container, entry, draft)
    }

    func testApplyOnceAndMissingFieldsPreserveExistingValues() throws {
        let (container, entry, draft) = try fixture()
        let organization = JournalOrganization(workHours: .init(value: "2", evidence: "I worked two hours."), forTomorrow: .init(value: "Call customers", evidence: "Tomorrow I will call customers."))
        try organization.validate(transcript: draft.transcript)
        try JournalRecordingCommit.apply(draft, organization: organization, to: entry, context: container.mainContext)
        try JournalRecordingCommit.apply(draft, organization: organization, to: entry, context: container.mainContext)
        XCTAssertEqual(entry.journal, "Earlier words\n" + draft.transcript)
        XCTAssertEqual(entry.forTomorrow, "Call customers")
        XCTAssertEqual(entry.learned, "Existing lesson")
        XCTAssertEqual(entry.wakeUp, "8 AM")
        XCTAssertEqual(entry.workHours, "2")
        XCTAssertEqual(entry.rating, 4)
        XCTAssertTrue(entry.needsCloudSync)
        XCTAssertTrue(draft.applied)
    }

    func testStaleReviewCannotOverwriteManualEdits() throws {
        let (container, entry, draft) = try fixture()
        entry.updatedAt = entry.updatedAt.addingTimeInterval(1)
        XCTAssertThrowsError(try JournalRecordingCommit.apply(draft, organization: .empty, to: entry, context: container.mainContext))
        XCTAssertEqual(entry.journal, "Earlier words")
        XCTAssertFalse(draft.applied)
    }

    func testDateIsPinnedAcrossMidnightAndCannotWriteAnotherDay() throws {
        let (container, entry, draft) = try fixture()
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: entry.date)!
        try JournalRecordingCommit.apply(draft, organization: .empty, to: entry, context: container.mainContext, now: tomorrow)
        XCTAssertEqual(DateKeys.dayKey(for: draft.date), entry.dayKey)
        let other = DailyEntry(date: tomorrow)
        let newDraft = JournalRecordingDraft(entry: entry)
        newDraft.transcript = "Different words"
        XCTAssertThrowsError(try JournalRecordingCommit.apply(newDraft, organization: .empty, to: other, context: container.mainContext, now: tomorrow))
    }

    func testOldDraftRemainsReadOnly() throws {
        let (container, entry, draft) = try fixture()
        let future = Calendar.current.date(byAdding: .day, value: 3, to: entry.date)!
        XCTAssertThrowsError(try JournalRecordingCommit.apply(draft, organization: .empty, to: entry, context: container.mainContext, now: future))
        XCTAssertFalse(draft.applied)
    }

    func testEvidenceMustComeFromCurrentTranscript() {
        let bad = JournalOrganization(learned: .init(value: "Deployment", evidence: "Last year I learned deployment"))
        XCTAssertThrowsError(try bad.validate(transcript: "I went to work today"))
        XCTAssertNoThrow(try JournalOrganization.empty.validate(transcript: "I went to work today"))
    }

    func testTranscriptRevisionsDoNotEraseEarlierPhrases() {
        var segments = JournalTranscriptSegments()
        XCTAssertEqual(segments.receive(start: 0, end: 2, text: "I woke up"), "I woke up")
        XCTAssertEqual(segments.receive(start: 0, end: 2, text: "I woke up at eight."), "I woke up at eight.")
        XCTAssertEqual(segments.receive(start: 5, end: 7, text: "I worked."), "I woke up at eight. I worked.")
        XCTAssertEqual(segments.receive(start: 5, end: 8, text: "I worked two hours."), "I woke up at eight. I worked two hours.")
    }

    func testDraftAndApplyReceiptSurviveDiskReopen() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "draft-\(UUID().uuidString).store")
        try autoreleasepool {
            let container = try ModelContainer(for: DailyEntry.self, JournalRecordingDraft.self, configurations: ModelConfiguration(url: url))
            let entry = DailyEntry(date: .now)
            let draft = JournalRecordingDraft(entry: entry)
            draft.transcript = "Saved words"
            container.mainContext.insert(entry)
            container.mainContext.insert(draft)
            try JournalRecordingCommit.apply(draft, organization: .empty, to: entry, context: container.mainContext)
        }
        let reopened = try ModelContainer(for: DailyEntry.self, JournalRecordingDraft.self, configurations: ModelConfiguration(url: url))
        let draft = try XCTUnwrap(reopened.mainContext.fetch(FetchDescriptor<JournalRecordingDraft>()).first)
        let entry = try XCTUnwrap(reopened.mainContext.fetch(FetchDescriptor<DailyEntry>()).first)
        XCTAssertTrue(draft.applied)
        XCTAssertEqual(draft.transcript, "Saved words")
        try JournalRecordingCommit.apply(draft, organization: .empty, to: entry, context: reopened.mainContext)
        XCTAssertEqual(entry.journal, "Saved words")
    }
}
