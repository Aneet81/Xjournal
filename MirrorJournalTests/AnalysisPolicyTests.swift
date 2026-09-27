import XCTest
@testable import MirrorJournal

final class AnalysisPolicyTests: XCTestCase {
    func testReadinessRequiresFiftyWords() {
        let fortyNine = Array(repeating: "word", count: 49).joined(separator: " ")
        let fifty = Array(repeating: "word", count: 50).joined(separator: " ")

        XCTAssertFalse(AnalysisPolicy.isReady(text: fortyNine))
        XCTAssertTrue(AnalysisPolicy.isReady(text: fifty))
    }

    func testWordCountHandlesWhitespaceAndNewlines() {
        XCTAssertEqual(AnalysisPolicy.wordCount(in: "one  two\nthree\t four"), 4)
    }

    func testFindingBlocksOnlyMatchingDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let today = Date(timeIntervalSince1970: 1_800_000_000)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let payload = FindingPayload(
            health: "h", wealth: "w", mood: "m", time: "t",
            pattern: "p", helped: "yes", hurt: "no", nextAction: "act"
        )

        let oldFinding = AIFinding(
            dayKey: DateKeys.dayKey(for: yesterday, calendar: calendar),
            date: yesterday,
            payload: payload
        )
        XCTAssertFalse(AnalysisPolicy.hasFindingToday([oldFinding], now: today, calendar: calendar))

        let currentFinding = AIFinding(
            dayKey: DateKeys.dayKey(for: today, calendar: calendar),
            date: today,
            payload: payload
        )
        XCTAssertTrue(AnalysisPolicy.hasFindingToday([oldFinding, currentFinding], now: today, calendar: calendar))
    }
}

