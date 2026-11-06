import Foundation
import XCTest
@testable import MirrorJournal

@MainActor
final class RecentJournalContextTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/New_York")!
        return value
    }
    private func entry(_ day: String, _ text: String) -> RecentJournalContext.Entry {
        .init(dayKey: day, fields: [("Journal", text)])
    }
    func testSelectsNewestThreeNonemptyPastDaysWithinWeekWithAttribution() {
        let text = RecentJournalContext.select([
            entry("2026-11-06", "today excluded"), entry("2026-11-07", "future excluded"),
            entry("2026-10-29", "old excluded"), entry("2026-11-05", " "),
            entry("2026-11-04", "A"), entry("2026-11-03", "B"),
            entry("2026-10-30", "C"), entry("2026-11-02", "D")], today: "2026-11-06", calendar: calendar)
        XCTAssertTrue(text.contains("local DailyEntry/2026-11-04"))
        XCTAssertTrue(text.contains("local DailyEntry/2026-11-03"))
        XCTAssertTrue(text.contains("local DailyEntry/2026-11-02"))
        XCTAssertFalse(text.contains("excluded")); XCTAssertFalse(text.contains("Date: 2026-10-30"))
        XCTAssertTrue(text.contains("not raw speech")); XCTAssertTrue(text.contains("not verified current facts"))
        XCTAssertTrue(text.contains("[Journal] A"))
    }
    func testWindowUsesCivilDaysAcrossDSTAndYearBoundary() {
        XCTAssertEqual(RecentJournalContext.window(today: "2026-11-06", calendar: calendar),
                       ["2026-11-05", "2026-11-04", "2026-11-03", "2026-11-02", "2026-11-01", "2026-10-31", "2026-10-30"])
        XCTAssertEqual(RecentJournalContext.window(today: "2026-01-01", calendar: calendar).first, "2025-12-31")
    }
    func testUnicodeBudgetPreservesRepetitionsAndMarksPartialExcerpts() {
        let repeated = "Again. Again. " + String(repeating: "你好🙂", count: 3000)
        let text = RecentJournalContext.select([entry("2026-11-05", repeated), entry("2026-11-04", repeated), entry("2026-11-03", repeated)], today: "2026-11-06", calendar: calendar)
        XCTAssertLessThanOrEqual(text.utf8.count, 3600)
        XCTAssertTrue(text.contains("Again. Again.")); XCTAssertTrue(text.contains("[excerpt cut]"))
        XCTAssertFalse(text.contains("�"))
        for piece in LiveMemoryContext.pieces(text, maxBytes: 256) { XCTAssertLessThanOrEqual(piece.utf8.count, 256) }
    }
    func testFirstTimeEmptyInvalidAndAmbiguousSourcesGiveNoInventedMemory() {
        for entries in [[], [entry("2026-11-05", "\n")], [entry("2026-11-05", "A"), entry("2026-11-05", "B")]] {
            XCTAssertEqual(RecentJournalContext.select(entries, today: "2026-11-06", calendar: calendar), "")
        }
        XCTAssertEqual(RecentJournalContext.select([entry("2026-11-05", "A")], today: "bad", calendar: calendar), "")
    }

    private func settle() async { for _ in 0..<25 { await Task.yield() } }

    func testLateLoadAfterEndCannotSend() async {
        let delivery = RecentJournalContextDelivery()
        var continuation: CheckedContinuation<String, Never>?
        var sent: [String] = []
        delivery.begin(scope: { "owner" }, isActive: { true }, load: {
            await withCheckedContinuation { continuation = $0 }
        }, send: { sent.append($0) })
        await settle(); XCTAssertNotNil(continuation)
        delivery.cancel(); continuation?.resume(returning: "late source"); await settle()
        XCTAssertTrue(sent.isEmpty)
    }
    func testAccountChangeAndInactiveSessionRejectLateResults() async {
        for changeOwner in [true, false] {
            let delivery = RecentJournalContextDelivery()
            var owner: String? = "A", active = true
            var continuation: CheckedContinuation<String, Never>?
            var sent: [String] = []
            delivery.begin(scope: { owner }, isActive: { active }, load: {
                await withCheckedContinuation { continuation = $0 }
            }, send: { sent.append($0) })
            await settle(); XCTAssertNotNil(continuation)
            if changeOwner { owner = "B" } else { active = false }
            continuation?.resume(returning: "A's notes"); await settle()
            XCTAssertTrue(sent.isEmpty)
        }
    }
    func testReplacementSessionRejectsOldCompletionAndSendsOnlyNewContext() async {
        let delivery = RecentJournalContextDelivery()
        var continuation: CheckedContinuation<String, Never>?
        var sent: [String] = []
        delivery.begin(scope: { nil }, isActive: { true }, load: {
            await withCheckedContinuation { continuation = $0 }
        }, send: { sent.append($0) })
        await settle()
        delivery.begin(scope: { nil }, isActive: { true }, load: { "new context" }, send: { sent.append($0) })
        continuation?.resume(returning: "old context"); await settle()
        XCTAssertEqual(sent.count, 1); XCTAssertTrue(sent[0].contains("new context"))
    }
    func testChangeDuringAppendStopsRemainingPieces() async {
        let delivery = RecentJournalContextDelivery()
        var owner: String? = "A", sent: [String] = []
        delivery.begin(scope: { owner }, isActive: { true }, load: { String(repeating: "x", count: 1000) }, send: {
            sent.append($0); owner = nil
        })
        await settle(); XCTAssertEqual(sent.count, 1)
    }
    func testEmptyAndFailedLookupAreOptionalAndDoNotSend() async {
        let delivery = RecentJournalContextDelivery()
        var sent: [String] = []
        delivery.begin(scope: { nil }, isActive: { true }, load: { "" }, send: { sent.append($0) })
        await settle(); XCTAssertEqual(delivery.outcome, "empty")
        delivery.begin(scope: { nil }, isActive: { true }, load: { throw URLError(.cannotLoadFromNetwork) }, send: { sent.append($0) })
        await settle(); XCTAssertTrue(sent.isEmpty); XCTAssertEqual(delivery.outcome, "unavailable")
    }
}
