import Foundation
import SwiftData
import XCTest
@testable import MirrorJournal

@MainActor final class ServerRecoveryProjectionTests: XCTestCase {
    func testUnreadableStagedArchiveCannotFallThroughToOrganizingOnlyTheOldPhoneSource() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bytes = Data("Unreadable synthetic checkpoint".utf8)
        let file = directory.appending(path: "outbox.json"); try bytes.write(to: file)
        let capture = ConversationTurnCapture(enabled: true, directory: directory)
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let talk = VoiceConversation(); talk.isJournalSession = true; db.mainContext.insert(talk)
        try VoiceConversationStore.receive(.init(conversation: talk, eventID: "original", speaker: "user", text: "Original phone words."), conversation: talk, context: db.mainContext)
        let voice = VoiceJournalCoordinator(recoveryDirectory: directory.appending(path: "recovery"), turnCapture: capture)
        voice.configure(context: db.mainContext, cloud: CloudSyncCoordinator(), persistence: JournalPersistence())
        XCTAssertNil(capture.retainedPieces(for: talk.id))
        XCTAssertThrowsError(try voice.reconcileStagedCaptions(for: talk))
        XCTAssertTrue(voice.captionProjectionNeedsRetry)
        XCTAssertNotNil(voice.error)
        XCTAssertEqual(try VoiceConversationStore.userWords(for: talk, context: db.mainContext), "Original phone words.")
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }
}
