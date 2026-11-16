import XCTest
@testable import MirrorJournal

@MainActor final class JournalOrganizationServiceTests: XCTestCase {
    func testTypedAdmissionBlocksVoiceUntilFailureAndRestoresPresentation() async throws {
        var resume: CheckedContinuation<Void, Never>?
        let organizer = JournalOrganizationService { _ in
            await withCheckedContinuation { resume = $0 }
            throw CancellationError()
        }
        let voice = VoiceJournalCoordinator(savesTalks: false, organizationService: organizer)
        let oldStatus = voice.status
        let task = Task { try await organizer.organizeTyped("Synthetic", canStart: { voice.canOrganizeTyped }) }
        for _ in 0..<1000 { if resume != nil { break }; await Task.yield() }
        guard let resume else { task.cancel(); return XCTFail("Injected organizer did not start") }
        XCTAssertTrue(voice.isProcessing)
        XCTAssertFalse(voice.canOrganizeTyped)
        XCTAssertEqual(voice.status, "Organizing typed entry…")
        do {
            _ = try await organizer.organizeTyped("Second", canStart: { true })
            XCTFail("Concurrent typed dispatch must be rejected")
        } catch {}
        resume.resume()
        do { _ = try await task.value; XCTFail("Expected failure") } catch {}
        XCTAssertFalse(voice.isProcessing)
        XCTAssertTrue(voice.canOrganizeTyped)
        XCTAssertEqual(voice.status, oldStatus)
    }

    func testUnavailableVoiceDoesNotDispatchTypedRequest() async {
        var calls = 0
        let organizer = JournalOrganizationService { _ in calls += 1; throw CancellationError() }
        do {
            _ = try await organizer.organizeTyped("Synthetic", canStart: { false })
            XCTFail("Must defer while voice/recovery owns work")
        } catch {}
        XCTAssertEqual(calls, 0)
        XCTAssertFalse(organizer.organizingTyped)
    }
}
