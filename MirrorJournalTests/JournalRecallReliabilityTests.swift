import XCTest
import Supabase
@testable import MirrorJournal

@MainActor final class JournalRecallReliabilityTests: XCTestCase {
    private func memory(_ day: String, _ wake: String = "6 then sleep at 8") -> DayMemory {
        .init(day: day, records: [.init(table: "journal_entries", record_key: day, day_key: day,
            payload: ["wakeUp": .string(wake), "bedtime": .string("around eleven"), "journal": .string("Original words for " + day)])], issues: [])
    }
    func testMixedTimeWordsAndNumbersAreReturnedUnchangedWithoutSelector() async throws {
        let m = SingleDayMemory(read: { self.memory($0) }, answer: { _,_,_,_ in XCTFail("Field lookup must not need a selector"); return "" })
        let reply = try await m.reply(to: "What time did I wake up on August 3 2026?")
        XCTAssertTrue(reply.contains("6 then sleep at 8")); XCTAssertTrue(reply.contains("Wake-up time"))
        XCTAssertTrue(reply.contains("never invent AM/PM")); XCTAssertNil(m.readout)
        let exact = try await m.reply(to: "Read my sleep time")
        XCTAssertTrue(exact.contains("around eleven")); XCTAssertNotNil(m.readout)
        let numeric = DayMemory(day: "2026-08-03", records: [.init(table: "journal_entries", record_key: "2026-08-03", day_key: "2026-08-03", payload: ["wakeUp": .integer(6), "studyHours": .double(1.5)])], issues: [])
        XCTAssertTrue(numeric.sources().0.contains { $0.text == "6" })
        XCTAssertTrue(numeric.sources().0.contains { $0.text == "1.5" })
        let numericRead = try DayMemoryReadout.make(day: numeric.day, fields: ["wakeUp", "studyHours"], records: numeric.records)
        XCTAssertEqual(numericRead.sections.map(\.text), ["6", "1.5"])

    }
    func testCloudMonthFieldLookupThenDaySwitchAndOwnerChange() async throws {
        var owner: String? = "a", queries: [String] = []
        let m = SingleDayMemory(read: { self.memory($0) }, scope: { owner }, monthRead: { month in
            queries.append(month); return [self.memory(month + "-15"), self.memory(month + "-01", "seven thirty")]
        }, answer: { _,_,_,_ in "discussion" })
        let reply = try await m.reply(to: "What were my wake-up times in June 2026?")
        XCTAssertEqual(queries, ["2026-06"]); XCTAssertTrue(reply.contains("2026-06-15")); XCTAssertTrue(reply.contains("seven thirty"))
        _ = try await m.reply(to: "Read sleep times for that month")
        XCTAssertEqual(queries, ["2026-06", "2026-06"])
        _ = try await m.reply(to: "2025")
        XCTAssertEqual(queries.last, "2025-06")
        let ambiguous = try await m.reply(to: "June or July 2026")
        XCTAssertTrue(ambiguous.contains("which single month"))
        let day = try await m.reply(to: "What time did I wake up August 3 2026?")
        XCTAssertTrue(day.contains("2026-08-03")); XCTAssertEqual(queries.count, 3)
        owner = "b"
        do { _ = try await m.reply(to: "June 2026"); XCTFail("Owner changed") } catch {}
    }
    func testMonthlyBoundsBudgetAndEmptyCoverageAreExplicit() throws {
        XCTAssertEqual(JournalMonthRequest.bounds("2025-12")?.1, "2026-01-01")
        XCTAssertNil(JournalMonthRequest.bounds("2026-13"))
        XCTAssertNil(JournalMonthRequest.parse("May I read my journal?", now: .now, timeZone: .current, selected: "2026-06-01"))
        XCTAssertFalse(JournalMonthRequest.hasMonthReference("May I read my journal?"))
        XCTAssertEqual(MemoryDateResolver.resolve("June fifteen twenty twenty six", now: .now, timeZone: .current), .day("2026-06-15"))
        XCTAssertNil(JournalMonthRequest.parse("June 15 2026", now: .now, timeZone: .current, selected: nil))
        let all = try JournalMonthRequest.context(month: "2026-06", question: "wake up", days: [memory("2026-06-01", String(repeating: "word ", count: 10000))])
        XCTAssertTrue(all.contains("1 entries exceed")); XCTAssertTrue(all.contains("2026-06-01"))
        XCTAssertThrowsError(try JournalMonthRequest.context(month: "2026-06", question: "wake up", days: [memory("2026-07-01")]))
        XCTAssertThrowsError(try JournalMonthRequest.context(month: "2026-06", question: "wake up", days: [memory("2026-06-01"), memory("2026-06-01")]))
        let empty = try JournalMonthRequest.context(month: "2025-06", question: "wake up", days: [])
        XCTAssertTrue(empty.contains("particular month and year")); XCTAssertTrue(empty.contains("Returned 0 of 0"))
    }
    func testRapidUserQuestionsHaveSeparateDelegationBoundariesWithoutAssistantCaption() throws {
        var d = MemoryDialogue()
        func caption(_ id: String, _ text: String) throws -> LiveVoiceEvent {
            try LiveVoiceEvent(data: JSONSerialization.data(withJSONObject: ["type": "session.input_transcript.delta", "event_id": id, "delta": text]))
        }
        d.receive(try caption("a", "Read wake up on June 15 2026"))
        let a = d.takeRequest(); XCTAssertTrue(a.question.contains("June 15"))
        d.receive(try caption("b", "Now read sleep on August 3 2026"))
        let b = d.takeRequest(); XCTAssertFalse(b.question.contains("June")); XCTAssertTrue(b.question.contains("August 3")); XCTAssertEqual(b.prior, [a.question])
        d.receive(try caption("c", "Actually July 2 2025"))
        let c = d.takeRequest(); XCTAssertFalse(c.question.contains("August")); XCTAssertEqual(c.prior, [a.question,b.question])
    }
    func testSlowMonthCannotReplaceNewerDayAndFailureDoesNotBecomeMissing() async throws {
        var held: CheckedContinuation<[DayMemory], Never>?
        let m = SingleDayMemory(read: { self.memory($0) }, monthRead: { _ in await withCheckedContinuation { held = $0 } }, answer: { _,_,_,_ in "day" })
        let task = Task { try await m.reply(to: "June 2026") }
        for _ in 0..<1000 where held == nil { await Task.yield() }
        let continuation = try XCTUnwrap(held)
        let day = try await m.reply(to: "What time did I wake August 3 2026?")
        XCTAssertTrue(day.contains("2026-08-03"))
        continuation.resume(returning: [memory("2026-06-01")])
        do { _ = try await task.value; XCTFail("Stale month escaped") } catch is CancellationError {} catch { XCTFail("Unexpected error") }
    }
    func testMonthSelectionDoesNotCaptureNewTopicSearch() async throws {
        var searches = 0
        let m = SingleDayMemory(read: { self.memory($0) }, monthRead: { _ in [self.memory("2026-06-01")] }, answer: { _,_,_,_ in "" })
        m.topic = TopicMemory(candidates: { _ in searches += 1; return [] }, read: { self.memory($0) }, scope: { "fixture" })
        _ = try await m.reply(to: "June 2026")
        _ = try await m.reply(to: "find entries about guitar")
        XCTAssertEqual(searches, 1)
    }

}
