import XCTest
@testable import MirrorJournal

final class PersonalLayoutTests: XCTestCase {
    @MainActor func testCompoundRequestIsOneReversibleChange() throws {
        let store = PersonalLayoutStore(directory: .temporaryDirectory.appending(path: UUID().uuidString))
        store.bind(UUID())
        let initial = store.displayed
        let request = "Move For Tomorrow to the first tab, rename it to Next Steps, then make my mic green and add a subtle effect"
        let proposal = try LayoutRequest.parse(request, current: initial)
        XCTAssertTrue(proposal.shows("tomorrow", in: .voice, original: .journal))
        XCTAssertEqual(proposal.option("tomorrow.title"), "Next Steps")
        XCTAssertEqual(proposal.micAccent, .green)
        XCTAssertEqual(proposal.glow, true)
        store.preview(proposal)
        store.cancel()
        XCTAssertEqual(store.displayed, initial)
        store.preview(proposal)
        store.apply()
        XCTAssertEqual(store.displayed, proposal)
        store.undo()
        XCTAssertEqual(store.displayed, initial)
        XCTAssertThrowsError(try LayoutRequest.parse("Hide Tomorrow and paint the stars", current: initial)) {
            XCTAssertTrue($0.localizedDescription.contains("paint the stars"))
        }
    }

    func testMoveForTomorrowToFirstTabUsesCurrentOrder() throws {
        var layout = try LayoutRequest.parse("move the for tommorow to first tab..", current: PersonalLayout())
        XCTAssertTrue(layout.shows("tomorrow", in: .voice, original: .journal))
        layout.set("first", "journal")
        layout = try LayoutRequest.parse("Please bring my For Tomorrow card onto the 1st tab", current: layout)
        XCTAssertTrue(layout.shows("tomorrow", in: .journal, original: .journal))
    }

    @MainActor func testConflictingDeviceEditKeepsWinnerAndCanUndoDisplacedRevision() async throws {
        let id = UUID()
        let first = PersonalLayoutStore(directory: .temporaryDirectory.appending(path: UUID().uuidString))
        first.bind(id)
        first.preview(.green)
        first.apply()
        let winner = LayoutCloudRow(user_id: id, revision: UUID(), version: 2,
                                    layout: try LayoutRequest.parse("Make my mic purple", current: PersonalLayout()))
        try await first.synchronize { _, _, _ in winner }
        XCTAssertEqual(first.displayed.micAccent, .purple)
        first.undo()
        try await first.synchronize { _, pending, bases in
            XCTAssertTrue(bases.contains(winner.revision))
            XCTAssertEqual(pending?.layout.micAccent, .green)
            return pending
        }
    }

    @MainActor func testIOFailureKeepsPreviewAndPreviousCompleteFile() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let id = UUID()
        let store = PersonalLayoutStore(directory: directory)
        store.bind(id)
        store.preview(.green)
        store.apply()
        let moved = directory.appendingPathExtension("preserved")
        try FileManager.default.moveItem(at: directory, to: moved)
        try Data().write(to: directory)
        store.preview(.blue)
        store.apply()
        XCTAssertNotNil(store.error)
        XCTAssertEqual(store.draft?.micAccent, .blue)
        let old = PersonalLayoutStore(directory: moved)
        old.bind(id)
        XCTAssertEqual(old.displayed.micAccent, .green)
    }

    @MainActor func testCardOrderVisibilityAndAliasValidation() throws {
        var layout = try LayoutRequest.parse("Hide What I Learned Today", current: PersonalLayout())
        XCTAssertEqual(layout.option("learned.visible"), "hidden")
        layout = try LayoutRequest.parse("Move things I did right above Tomorrow", current: layout)
        XCTAssertEqual(layout.cards, ["learned", "right", "tomorrow", "wrong"])
        layout = try LayoutRequest.parse("Add Learned", current: layout)
        XCTAssertEqual(layout.option("learned.visible"), "visible")
        XCTAssertThrowsError(try LayoutRequest.parse("Make my microphone green 42", current: layout))
    }

    @MainActor func testVerifiedOfflineLayoutOwnerIgnoresBackupEnrollmentAndRejectsSignoutOrSwitch() {
        let id = UUID()
        XCTAssertEqual(SupabaseAccountSession.layoutOwner(verified: nil, cached: id, lastVerified: id.uuidString, signedOut: false), id)
        XCTAssertNil(SupabaseAccountSession.layoutOwner(verified: nil, cached: UUID(), lastVerified: id.uuidString, signedOut: false))
        XCTAssertNil(SupabaseAccountSession.layoutOwner(verified: nil, cached: id, lastVerified: id.uuidString, signedOut: true))
    }
    @MainActor func testUnknownStyleAndNewFieldsRoundTrip() throws {
        let data = Data(#"{"micAccent":"future-color","settings":{"opening":"journal","future":{"v":2}},"newCard":[1,2]}"#.utf8)
        var layout = try JSONDecoder().decode(PersonalLayout.self, from: data)
        XCTAssertEqual(layout.micAccent, .original)
        XCTAssertEqual(layout.opening, .journal)
        layout.set("mic.tab", "journal")
        let roundTrip = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(layout)) as? [String: Any])
        XCTAssertEqual(roundTrip["micAccent"] as? String, "future-color")
        XCTAssertNotNil((roundTrip["settings"] as? [String: Any])?["future"])
        XCTAssertNotNil(roundTrip["newCard"])
    }

    @MainActor func testLateAcknowledgmentAndAccountSwitch() async throws {
        let id = UUID()
        let store = PersonalLayoutStore(directory: .temporaryDirectory.appending(path: UUID().uuidString))
        store.bind(id)
        store.preview(.green)
        store.apply()
        try await store.synchronize { _, old, _ in
            store.preview(.blue)
            store.apply()
            return old
        }
        try await store.synchronize { _, newer, _ in
            XCTAssertEqual(newer?.layout.micAccent, .blue)
            store.bind(UUID())
            return newer
        }
        XCTAssertEqual(store.displayed.micAccent, .original)
        store.bind(id)
        try await store.synchronize { _, newer, _ in
            XCTAssertEqual(newer?.layout.micAccent, .blue)
            return newer
        }
    }

    @MainActor func testOfflineRetryAndSecondDeviceRestore() async throws {
        let owner = UUID()
        let firstDirectory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let first = PersonalLayoutStore(directory: firstDirectory)
        first.bind(owner)
        let proposal = try LayoutRequest.parse("Make my mic green and add a subtle effect", current: first.displayed)
        first.preview(proposal)
        first.apply()
        do {
            try await first.synchronize { _, _, _ in throw URLError(.notConnectedToInternet) }
            XCTFail("Expected offline failure")
        } catch is URLError {}
        let reopened = PersonalLayoutStore(directory: firstDirectory)
        reopened.bind(owner)
        var cloud: LayoutCloudRow?
        try await reopened.synchronize { id, pending, _ in
            XCTAssertEqual(id, owner)
            cloud = try XCTUnwrap(pending)
            return cloud
        }
        try await reopened.synchronize { _, pending, _ in XCTAssertNil(pending); return cloud }
        let second = PersonalLayoutStore(directory: .temporaryDirectory.appending(path: UUID().uuidString))
        second.bind(owner)
        try await second.synchronize { _, pending, _ in XCTAssertNil(pending); return cloud }
        XCTAssertEqual(second.displayed, proposal)
        XCTAssertThrowsError(try LayoutRequest.parse("Make my mic green and delete today", current: proposal))
    }

    @MainActor func testMicPreviewApplyCancelReopenUndoAndSwitch() {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let owner = UUID()
        let store = PersonalLayoutStore(directory: directory)
        store.bind(owner)
        store.preview(.green)
        XCTAssertEqual(store.displayed.micAccent, .green)
        let reopened = PersonalLayoutStore(directory: directory)
        reopened.bind(owner)
        XCTAssertEqual(reopened.displayed.micAccent, .original)
        store.apply()
        store.preview(.blue)
        store.cancel()
        XCTAssertEqual(store.displayed.micAccent, .green)
        reopened.bind(nil)
        reopened.bind(owner)
        XCTAssertEqual(reopened.displayed.micAccent, .green)
        reopened.preview(.purple)
        reopened.bind(UUID())
        XCTAssertNil(reopened.draft)
        XCTAssertEqual(reopened.displayed.micAccent, .original)
        reopened.bind(owner)
        reopened.undo()
        XCTAssertEqual(reopened.displayed.micAccent, .original)
    }
}
