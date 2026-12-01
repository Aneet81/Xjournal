import Foundation
import SwiftData
import XCTest
@testable import MirrorJournal

#if DEBUG && targetEnvironment(simulator)
/// Real SDK + production callback/account/consent path; synthetic Auth HTTP only, never an email send.
@MainActor final class VerifiedEmailLinkTests: XCTestCase {
    func testNewEmailLinkStartsEmptyPrivateJournalAndRemembersLocalChoice() async throws {
        let keys = ["JOURNAL_SYNTHETIC_AUTH", "JOURNAL_SIGN_IN_PREVIEW", "JOURNAL_UI_TEST_ID"]
        let previous = keys.map { ProcessInfo.processInfo.environment[$0] }
        defer {
            for (key, value) in zip(keys, previous) {
                if let value { setenv(key, value, 1) } else { unsetenv(key) }
            }
        }
        setenv(keys[0], "1", 1); setenv(keys[1], "1", 1); setenv(keys[2], UUID().uuidString, 1)
        let db = try ModelContainer(for: VoiceDatabase.schema,
                                   configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let backup = try XCTUnwrap(AccountUITestFixture.backup())
        let consentURL = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "/consent.json")
        let consent = AISharingConsent(url: consentURL); backup.aiSharingConsent = consent
        await backup.configure(db)
        XCTAssertFalse(backup.signedIn)
        XCTAssertNil(backup.journalAccessScope)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 0)

        // Sending is intercepted by AccountFixtureHTTP. The callback exchanges a PKCE code through the real SDK.
        await backup.sendCode("tester@example.invalid")
        await backup.handle(try XCTUnwrap(URL(string: "journalvoice://auth?code=synthetic-email-link")))
        XCTAssertTrue(backup.signedIn, backup.status)
        let scope = try XCTUnwrap(backup.journalAccessScope)
        XCTAssertEqual(scope, "account:11111111-1111-4111-8111-111111111149")
        XCTAssertTrue(consent.needsJournalServiceChoice(for: scope))
        XCTAssertFalse(backup.enabled)
        XCTAssertFalse(consent.allowed)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 0)
        let local = await backup.keepJournalLocal(); XCTAssertTrue(local)
        XCTAssertTrue(backup.localJournalReady)
        let entry = DailyEntry(date: .now); entry.journal = "Virtual new-account journal."
        db.mainContext.insert(entry)
        let recording = OfflineRecording(owner: scope); db.mainContext.insert(recording)
        try db.mainContext.save()

        // A new SDK/account facade restores only this synthetic account, without broadening consent.
        let reopened = try XCTUnwrap(AccountUITestFixture.backup())
        let remembered = AISharingConsent(url: consentURL); reopened.aiSharingConsent = remembered
        await reopened.configure(db)
        XCTAssertEqual(reopened.journalAccessScope, scope)
        XCTAssertTrue(reopened.localJournalReady)
        XCTAssertFalse(remembered.allowed)
        XCTAssertFalse(reopened.enabled)
        XCTAssertEqual(try db.mainContext.fetch(FetchDescriptor<DailyEntry>()).map(\.journal), ["Virtual new-account journal."])
        XCTAssertEqual(try db.mainContext.fetch(FetchDescriptor<OfflineRecording>()).map(\.owner), [scope])
    }
}
#endif
