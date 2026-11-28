import XCTest
import SwiftData
import PDFKit
import UIKit
import UserNotifications
@testable import MirrorJournal

@MainActor
final class JournalImportTests: XCTestCase {
    private func store() throws -> ModelContainer { try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)) }
    private func root() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "journal-import-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    private func controller(_ db: ModelContainer, root: URL, owner: @escaping () -> String? = { "account:test-owner" }, notifications: JournalImportNotifications? = nil) -> JournalImportCoordinator {
        let value = JournalImportCoordinator(notifications: notifications); value.configure(container: db, owner: owner); value.bind(root: root); return value
    }
    private func wait(_ value: JournalImportCoordinator) async throws {
        for _ in 0..<300 {
            if !value.isBusy { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Import did not settle")
    }
    func testLocalImportsAreExcludedFromTalkProfileTimingAndReflection() async throws {
        let directory = try root(), db = try store()
        let day = "2024-11-27", today = "2024-11-28"
        let entry = DailyEntry(date: DateKeys.date(forDayKey: day)!)
        entry.journal = "I enjoy synthetic-private-import-marker."
        entry.documentImportCloudHold = true
        db.mainContext.insert(entry); try db.mainContext.save()
        let profile = PersonalProfileStore(directory: directory.appending(path: "profile"))
        profile.configure(container: db, scope: { "account:test-owner" })
        profile.prepareTalkHistory(today: today, calendar: .current)
        XCTAssertFalse(profile.startupContext(today: today, calendar: .current).contains("synthetic-private-import-marker"))
        XCTAssertNil(try profile.readTalkJournal(day: day))
        XCTAssertTrue(try ProfileEvidenceReader.read(container: db, days: [day], today: today).isEmpty)
        XCTAssertTrue(try TimingEvidenceReader.headers(container: db, today: today).isEmpty)
        do {
            _ = try await OpenAIClient.analyze(today: entry, history: [], apiKey: "unused-synthetic-key")
            XCTFail("A held import must stop before any provider request")
        } catch { XCTAssertTrue(error.localizedDescription.contains("this phone")) }
        let ordinary = DailyEntry(date: DateKeys.date(forDayKey: "2024-11-26")!)
        ordinary.journal = "An ordinary journal remains available."
        db.mainContext.insert(ordinary); try db.mainContext.save()
        XCTAssertNotNil(try profile.readTalkJournal(day: ordinary.dayKey))
    }
    func testConcurrentIdenticalJournalCannotBypassReviewedAbsence() throws {
        let db = try store()
        let day = "2024-11-27", entry = DailyEntry(date: DateKeys.date(forDayKey: "2024-11-27")!)
        entry.journal = "Concurrent original"
        db.mainContext.insert(entry); try db.mainContext.save()
        let desired = HistoricalJournalBatch.Snapshot(entry)
        XCTAssertThrowsError(try HistoricalJournalImporter.applyReviewed(
            [.init(date: day, expected: nil, desired: desired)], batchID: "synthetic",
            container: db, sourceIDs: [day: ["source"]], holdCloud: true))
        XCTAssertFalse(entry.documentImportCloudHold)
        XCTAssertNil(entry.documentImportSourceIDsData)
    }
    func testConservativeDatesAndUndatedContentAreNotLost() {
        XCTAssertEqual(JournalImportDates.heading("2024-11-27").day, "2024-11-27")
        XCTAssertNil(JournalImportDates.heading("03/04/2024").day)
        XCTAssertTrue(JournalImportDates.heading("03/04/2024").matched)
        XCTAssertEqual(JournalImportDates.heading("27 November 2024").day, "2024-11-27")
        XCTAssertFalse(JournalImportDates.valid("2024-02-30"))
        XCTAssertFalse(JournalImportDates.valid("2999-01-01"))
        let file = JournalImportDraft.File(name: "notes.txt", ext: "txt", fingerprint: "source")
        let entries = JournalImportDates.extract([.init(number: 1, text: "Undated introduction\n2024-11-27\nExact first line\n03/04/2024\nAmbiguous day")], file: file)
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(entries[0].date, "")
        XCTAssertTrue(entries[0].text.contains("Undated introduction"))
        XCTAssertEqual(entries[1].date, "2024-11-27")
        XCTAssertTrue(entries[1].text.contains("Exact first line"))
        XCTAssertEqual(entries[2].date, "")
        XCTAssertTrue(entries[2].text.contains("03/04/2024"))
    }
    func testTextFileReviewSavesRealJournalLocallyAndCleansTemporaryCopies() async throws {
        let directory = try root(), db = try store()
        let file = directory.appending(path: "journal.txt")
        let text = "2024-11-27\nMy exact journal words.\n2024-11-28\nAnother real day."
        try text.write(to: file, atomically: true, encoding: .utf8)
        let value = controller(db, root: directory.appending(path: "state"))
        value.choose([file]); try await wait(value)
        XCTAssertEqual(value.phase, .review); XCTAssertEqual(value.entries.count, 2)
        XCTAssertTrue(value.canSave)
        value.pause()
        XCTAssertEqual(value.phase, .review, "Backgrounding a completed read must retain review")
        let staged = value.files.map { JournalImportDisk(root: directory.appending(path: "state"), owner: "account:test-owner").file($0) }
        value.saveEntries()
        XCTAssertEqual(value.phase, .complete)
        let entries = try ModelContext(db).fetch(FetchDescriptor<DailyEntry>())
        XCTAssertEqual(entries.count, 2)
        XCTAssertTrue(entries.allSatisfy(\.documentImportCloudHold))
        XCTAssertTrue(entries.contains { $0.journal.contains("My exact journal words.") })
        XCTAssertTrue(staged.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), text)
        XCTAssertTrue(value.entries.allSatisfy { $0.text.isEmpty && $0.expected == nil })
        let active = try SupabaseSnapshots.captureWithDayHolds(ModelContext(db), selection: .activeBackup)
        XCTAssertTrue(active.records.filter { $0.table == "journal_entries" }.isEmpty)
        let full = try SupabaseSnapshots.capture(ModelContext(db))
        XCTAssertEqual(full.filter { $0.table == "journal_entries" }.count, 2)
    }
    func testRepeatedFilesAndReimportDoNotDuplicateSavedText() async throws {
        let directory = try root(), db = try store(), file = directory.appending(path: "journal.txt")
        try "2024-11-27\nExact source".write(to: file, atomically: true, encoding: .utf8)
        let value = controller(db, root: directory.appending(path: "state"))
        value.choose([file, file]); try await wait(value)
        XCTAssertEqual(value.files.count, 1); XCTAssertEqual(value.entries.count, 1)
        value.saveEntries(); value.discard()
        value.choose([file]); try await wait(value)
        XCTAssertTrue(value.entries[0].existing); XCTAssertFalse(value.entries[0].included)
        var entry = value.entries[0]; entry.included = true; value.update(entry); value.saveEntries()
        let saved = try ModelContext(db).fetch(FetchDescriptor<DailyEntry>())
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved[0].journal.components(separatedBy: "Exact source").count, 2)
    }
    func testExistingDateIsExcludedAndStaleReviewCannotOverwriteIt() async throws {
        let directory = try root(), db = try store()
        let context = ModelContext(db), old = DailyEntry(date: DateKeys.date(forDayKey: "2024-11-27")!)
        old.journal = "Existing text"; context.insert(old); try context.save()
        let file = directory.appending(path: "journal.txt")
        try "2024-11-27\nImported words".write(to: file, atomically: true, encoding: .utf8)
        let value = controller(db, root: directory.appending(path: "state"))
        value.choose([file]); try await wait(value)
        XCTAssertFalse(value.canSave); XCTAssertFalse(value.entries[0].included)
        var entry = value.entries[0]; entry.included = true; value.update(entry)
        old.journal = "An intervening edit"; try context.save()
        value.saveEntries()
        XCTAssertEqual(value.phase, .review)
        let saved = try ModelContext(db).fetch(FetchDescriptor<DailyEntry>())
        XCTAssertEqual(saved[0].journal, "An intervening edit")
        XCTAssertFalse(saved[0].documentImportCloudHold)
    }
    func testReviewSurvivesReopenAndOtherAccountCannotSeeOrSaveIt() async throws {
        let directory = try root(), db = try store(), file = directory.appending(path: "journal.txt"), state = directory.appending(path: "state")
        try "2024-11-27\nPrivate import".write(to: file, atomically: true, encoding: .utf8)
        var owner: String? = "account:first"
        let first = controller(db, root: state, owner: { owner })
        first.choose([file]); try await wait(first)
        let second = controller(db, root: state, owner: { owner })
        XCTAssertEqual(second.entries.count, 1)
        owner = "account:other"
        XCTAssertTrue(second.entries.isEmpty); second.saveEntries()
        XCTAssertTrue(try ModelContext(db).fetch(FetchDescriptor<DailyEntry>()).isEmpty)
        second.bind(root: state)
        XCTAssertTrue(second.entries.isEmpty)
        owner = "account:first"; second.bind(root: state)
        XCTAssertEqual(second.entries.count, 1)
    }
    func testUnreadableAndUnsupportedFilesDoNotBlockReadableFile() async throws {
        let directory = try root(), db = try store()
        let broken = directory.appending(path: "bad.pdf"), good = directory.appending(path: "good.txt")
        try Data("broken PDF".utf8).write(to: broken)
        try "2024-11-27\nReadable source".write(to: good, atomically: true, encoding: .utf8)
        let value = controller(db, root: directory.appending(path: "state"))
        value.choose([broken, good]); try await wait(value)
        XCTAssertEqual(value.files.filter { $0.state == .failed }.count, 1)
        XCTAssertEqual(value.entries.count, 1); XCTAssertTrue(value.canSave)
    }
    func testAmbiguousDateRequiresExplicitReview() async throws {
        let directory = try root(), db = try store(), file = directory.appending(path: "journal.txt")
        try "03/04/2024\nMy words".write(to: file, atomically: true, encoding: .utf8)
        let value = controller(db, root: directory.appending(path: "state"))
        value.choose([file]); try await wait(value)
        XCTAssertFalse(value.canSave)
        var entry = value.entries[0]; entry.date = "2024-04-03"; value.update(entry)
        XCTAssertTrue(value.canSave)
    }
    func testProtectedDiskOwnerValidationAndRecovery() throws {
        let directory = try root(), disk = JournalImportDisk(root: directory, owner: "account:first")
        var draft = JournalImportDraft(owner: "account:first"); draft.phase = .reading
        try disk.save(draft)
        XCTAssertEqual(try disk.load(owner: "account:first")?.phase, .reading)
        XCTAssertThrowsError(try disk.load(owner: "account:other"))
        let attributes = try FileManager.default.attributesOfItem(atPath: disk.directory.appending(path: "draft.json").path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }
    func testPDFReaderAndPageProgress() async throws {
        let directory = try root(), file = directory.appending(path: "journal.pdf")
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792))
        try renderer.writePDF(to: file) { context in
            for text in ["2024-11-27\nFirst page", "2024-11-28\nSecond page"] {
                context.beginPage(); (text as NSString).draw(at: CGPoint(x: 40, y: 40), withAttributes: [.font: UIFont.systemFont(ofSize: 20)])
            }
        }
        let pages = try await JournalDocumentReader().read(file) { _, _ in }
        XCTAssertEqual(pages.count, 2)
        XCTAssertTrue(pages[0].text.contains("First page"))
    }
    func testWordReader() async throws {
        let directory = try root(), file = directory.appending(path: "journal.docx")
        try Data(base64Encoded: Self.wordFixture)!.write(to: file)
        let pages = try await JournalDocumentReader().read(file) { _, _ in }
        XCTAssertTrue(pages[0].text.contains("2024-11-27"))
        XCTAssertTrue(pages[0].text.contains("Exact Word journal."))
    }
    func testScannedPDFUsesOnDeviceRecognition() async throws {
        let directory = try root(), file = directory.appending(path: "scan.pdf")
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1400, height: 500)).image { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 1400, height: 500))
            ("2024-11-27\nScanned journal text." as NSString).draw(at: CGPoint(x: 50, y: 80), withAttributes: [.font: UIFont.systemFont(ofSize: 60), .foregroundColor: UIColor.black])
        }
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 700, height: 250)).writePDF(to: file) { context in
            context.beginPage(); image.draw(in: CGRect(x: 0, y: 0, width: 700, height: 250))
        }
        XCTAssertTrue((PDFDocument(url: file)?.page(at: 0)?.string ?? "").isEmpty)
        let pages = try await JournalDocumentReader().read(file) { _, _ in }
        XCTAssertTrue(pages[0].text.contains("Scanned journal"))
    }
    func testRTFAndEncryptedPDFFailure() async throws {
        let directory = try root(), rtf = directory.appending(path: "journal.rtf")
        try Data(#"{\rtf1\ansi 2024-11-27\par Exact RTF text.}"#.utf8).write(to: rtf)
        let pages = try await JournalDocumentReader().read(rtf) { _, _ in }
        XCTAssertTrue(pages[0].text.contains("Exact RTF text."))
        let plain = directory.appending(path: "plain.pdf"), locked = directory.appending(path: "locked.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 200, height: 200)).writePDF(to: plain) { context in
            context.beginPage(); ("Protected synthetic text" as NSString).draw(at: CGPoint(x: 10, y: 20), withAttributes: [.font: UIFont.systemFont(ofSize: 12)])
        }
        XCTAssertTrue(PDFDocument(url: plain)!.write(to: locked, withOptions: [.userPasswordOption: "synthetic-test-password", .ownerPasswordOption: "synthetic-owner-password"]))
        do { _ = try await JournalDocumentReader().read(locked) { _, _ in }; XCTFail("Encrypted PDF admitted") }
        catch { XCTAssertTrue(error.localizedDescription.contains("password"), error.localizedDescription) }
    }
    func testExpiredDraftRemovesOnlyTemporaryCopies() throws {
        let directory = try root(), db = try store(), state = directory.appending(path: "state")
        let disk = JournalImportDisk(root: state, owner: "account:test-owner")
        var draft = JournalImportDraft(owner: "account:test-owner")
        draft.updatedAt = .now.addingTimeInterval(-8 * 86400)
        let file = JournalImportDraft.File(name: "journal.txt", ext: "txt", fingerprint: "synthetic")
        draft.files = [file]; draft.phase = .paused
        try disk.save(draft); try Data("temporary".utf8).write(to: disk.file(file))
        let orphan = disk.directory.appending(path: "orphan.txt")
        try Data("interrupted copy".utf8).write(to: orphan)
        let original = directory.appending(path: "original.txt"); try Data("original".utf8).write(to: original)
        let value = controller(db, root: state)
        XCTAssertTrue(value.files.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: disk.file(file).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
        try disk.prepare(); try Data("copy without durable draft".utf8).write(to: orphan)
        let reopened = controller(db, root: state)
        XCTAssertTrue(reopened.files.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
    }
    func testPausedStateRestoresAndOrdinaryJournalsStillUpload() throws {
        let directory = try root(), db = try store(), state = directory.appending(path: "state")
        var draft = JournalImportDraft(owner: "account:test-owner"); draft.phase = .reading
        try JournalImportDisk(root: state, owner: "account:test-owner").save(draft)
        let value = controller(db, root: state); XCTAssertEqual(value.phase, .paused)
        let context = ModelContext(db), ordinary = DailyEntry(date: DateKeys.date(forDayKey: "2024-01-01")!)
        ordinary.journal = "Ordinary entry"; context.insert(ordinary); try context.save()
        XCTAssertEqual(try SupabaseSnapshots.captureWithDayHolds(context, selection: .activeBackup).records.filter { $0.table == "journal_entries" }.count, 1)
    }
    func testMarkdownDateHeadingsKeepSeparateDays() {
        let file = JournalImportDraft.File(name: "synthetic.txt", ext: "txt", fingerprint: "source")
        let entries = JournalImportDates.extract([.init(number: 1, text: "2024-11-26\nFirst day.\n# 2024-11-27\nSecond day.\n## 2024-11-28\nThird day.")], file: file)
        XCTAssertEqual(entries.map(\.date), ["2024-11-26", "2024-11-27", "2024-11-28"])
        XCTAssertEqual(entries.count, 3)
        XCTAssertFalse(entries[0].text.contains("Second day"))
        XCTAssertFalse(entries[1].text.contains("Third day"))
    }
    func testNotificationPermissionCannotApplyToReplacementImport() async throws {
        let directory = try root(), db = try store()
        var permission: CheckedContinuation<Bool, Error>?
        var posted: [UNNotificationRequest] = []
        let client = JournalImportNotifications(request: { try await withCheckedThrowingContinuation { permission = $0 } },
                                                add: { posted.append($0) }, remove: { _ in })
        let value = controller(db, root: directory, notifications: client)
        let originalID = value.draft?.id
        let task = Task { await value.requestNotification() }
        for _ in 0..<100 where permission == nil { await Task.yield() }
        let suspended = try XCTUnwrap(permission)
        value.discard()
        XCTAssertNotEqual(value.draft?.id, originalID)
        suspended.resume(returning: true); await task.value
        XCTAssertFalse(try XCTUnwrap(value.draft).notifyWhenReady)
        XCTAssertNil(value.notificationStatus)
        XCTAssertTrue(posted.isEmpty)
    }
    func testNotificationPermissionCannotCrossSameOwnerRebinding() async throws {
        let directory = try root(), db = try store()
        var permission: CheckedContinuation<Bool, Error>?
        let client = JournalImportNotifications(request: { try await withCheckedThrowingContinuation { permission = $0 } },
                                                add: { _ in XCTFail("Stale permission posted") }, remove: { _ in })
        let value = controller(db, root: directory, notifications: client)
        let originalID = value.draft?.id
        try JournalImportDisk(root: directory, owner: "account:test-owner").save(try XCTUnwrap(value.draft))
        let task = Task { await value.requestNotification() }
        for _ in 0..<100 where permission == nil { await Task.yield() }
        let suspended = try XCTUnwrap(permission)
        value.bind(root: directory, force: true)
        XCTAssertEqual(value.draft?.id, originalID, "A new binding can reopen the very same draft")
        suspended.resume(returning: true); await task.value
        XCTAssertFalse(try XCTUnwrap(value.draft).notifyWhenReady)
        XCTAssertNil(value.notificationStatus)
    }
    func testNotificationIsGenericAndPermissionDenialLeavesImportUsable() async throws {
        let directory = try root(), db = try store(), file = directory.appending(path: "private-source.txt")
        try "2024-11-27\nPrivate synthetic journal marker.".write(to: file, atomically: true, encoding: .utf8)
        var allowed = false
        var posted: [UNNotificationRequest] = []
        let client = JournalImportNotifications(request: { allowed }, add: { posted.append($0) }, remove: { _ in })
        let value = controller(db, root: directory.appending(path: "state"), notifications: client)
        value.choose([file]); try await wait(value)
        await value.requestNotification()
        XCTAssertTrue(posted.isEmpty); XCTAssertTrue(value.canSave)
        XCTAssertFalse(try XCTUnwrap(value.draft).notifyWhenReady)
        allowed = true; await value.requestNotification()
        let notification = try XCTUnwrap(posted.first)
        XCTAssertEqual(notification.content.title, "Journal import ready")
        XCTAssertEqual(notification.content.body, "Open Xjournal to review your import.")
        XCTAssertTrue(notification.content.userInfo.isEmpty)
        XCTAssertFalse(notification.content.body.contains("private-source"))
        XCTAssertTrue(value.canSave)
    }
    func testLateNotificationDeliveryIsRemovedAfterDiscard() async throws {
        let directory = try root(), db = try store(), file = directory.appending(path: "source.txt")
        try "2024-11-27\nSynthetic entry.".write(to: file, atomically: true, encoding: .utf8)
        var delivery: CheckedContinuation<Void, Error>?
        var postedID: String?
        var removed: [String] = []
        let client = JournalImportNotifications(request: { true }, add: { request in
            postedID = request.identifier
            try await withCheckedThrowingContinuation { delivery = $0 }
        }, remove: { removed.append(contentsOf: $0) })
        let value = controller(db, root: directory.appending(path: "state"), notifications: client)
        value.choose([file]); try await wait(value)
        let task = Task { await value.requestNotification() }
        for _ in 0..<100 where delivery == nil { await Task.yield() }
        let suspended = try XCTUnwrap(delivery)
        value.discard(); let removedBeforeDelivery = removed.count
        suspended.resume(); await task.value
        XCTAssertGreaterThan(removed.count, removedBeforeDelivery)
        XCTAssertEqual(removed.last, postedID)
        XCTAssertNil(value.notificationStatus)
    }
    func testNotificationDeliveryFailureKeepsReviewAndSaveAvailable() async throws {
        let directory = try root(), db = try store(), file = directory.appending(path: "source.txt")
        try "2024-11-27\nSynthetic entry.".write(to: file, atomically: true, encoding: .utf8)
        let client = JournalImportNotifications(request: { true }, add: { _ in throw CocoaError(.fileWriteUnknown) }, remove: { _ in })
        let value = controller(db, root: directory.appending(path: "state"), notifications: client)
        value.choose([file]); try await wait(value); await value.requestNotification()
        XCTAssertTrue(value.canSave)
        XCTAssertTrue(value.notificationStatus?.contains("could not be delivered") == true)
    }
    private static let wordFixture = "UEsDBBQAAAAIAMmre10p261ZjAAAANAAAAARAAAAd29yZC9kb2N1bWVudC54bWxtj8EKwjAQRH8l9N5uGkQhxN78Bs8xjW0lyYZNSurf2wgiiJc3DDPLsKrIEc3qbchs8y4kWc7NnHOUAMnM1uvUYbRhz+5IXufd0gQFaYyExqa0hMk7EJwfweslNIMq8objs2qsoIo8CC4Obd+34qSg+kp6M/5WL5s2mV33DfbAlYJ23Z8b+OzA94fhBVBLAQIUAxQAAAAIAMmre10p261ZjAAAANAAAAARAAAAAAAAAAAAAACAAQAAAAB3b3JkL2RvY3VtZW50LnhtbFBLBQYAAAAAAQABAD8AAAC7AAAAAAA="
}
