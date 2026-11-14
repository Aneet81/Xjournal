import Foundation
import XCTest
@testable import MirrorJournal

@MainActor final class VoiceRecallCoordinatorTests: XCTestCase {
    @MainActor private final class Harness {
        let delivery = VoiceLookupDelivery()
        lazy var recall = VoiceRecallCoordinator(delivery: delivery)
        var owner: String? = "synthetic-owner"
        var active = true
        var reads: [String] = []
        var questions: [String] = []
        var updates: [VoiceRecallCoordinator.Update] = []
        var holds = Set<String>()
        var pending: [String: CheckedContinuation<DayMemory, Never>] = [:]
        var empty = Set<String>()
        var fail = false
        var next = 0
        var memory: SingleDayMemory!
        init(settleDelay: Duration = .milliseconds(5)) {
            memory = SingleDayMemory(read: { [weak self] day in
                guard let self else { throw CancellationError() }
                self.reads.append(day)
                if self.holds.contains(day) { return await withCheckedContinuation { self.pending[day] = $0 } }
                if self.fail { throw URLError(.notConnectedToInternet) }
                return self.row(day)
            }, scope: { [weak self] in self?.owner }, answer: { _,sources,_,_ in sources.map(\.text).joined() })
            recall.configure(scope: { [weak self] in self?.owner }, active: { [weak self] in self?.active == true },
                             settleDelay: settleDelay, load: { [weak self] question, prior, resolved in
                guard let self else { throw CancellationError() }
                self.questions.append(question)
                let text = try await self.memory.reply(to: question, priorRequests: prior, didResolve: resolved)
                return .init(text: text, exactReading: self.memory.readout != nil)
            }, send: { [weak self] update in
                guard update.origin() else { throw CancellationError() }
                self?.updates.append(update)
            })
        }
        func row(_ day: String) -> DayMemory {
            DayMemory(day: day, records: empty.contains(day) ? [] : [SupabaseRecord(table: "journal_entries", record_key: day,
                day_key: day, conversation_key: nil, payload: ["journal": .string("Original journal for \(day)."), "wakeUp": .string("6 then sleep at 8")])], issues: [])
        }
        func receive(_ text: String, start: Double, end: Double, speaker: String = "user") throws {
            next += 1
            recall.receive(try LiveVoiceEvent(data: JSONSerialization.data(withJSONObject: [
                "type": speaker == "user" ? "session.input_transcript.delta" : "session.output_transcript.delta",
                "event_id": "synthetic-\(next)", "delta": text, "start_ms": start, "end_ms": end])))
        }
        func release(_ day: String) { pending.removeValue(forKey: day)?.resume(returning: row(day)) }
        func close() { recall.cancel(); for day in Array(pending.keys) { release(day) } }
        var finals: [VoiceRecallCoordinator.Update] { updates.filter(\.final) }
    }
    private func until(_ predicate: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<200 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Synthetic event flow did not reach expected state", file: file, line: line)
    }
    private func drain() async throws { try await Task.sleep(for: .milliseconds(25)) }

    func testDelegationOffsetSelectsLatestTurnAndLateOldCaptionCannotReplaceIt() async throws {
        let h = Harness(); defer { h.close() }
        try h.receive("Earlier story about June 2025.", start: 0, end: 900)
        try h.receive("Thanks.", start: 1000, end: 2000, speaker: "assistant")
        try h.receive("Read my journal for August 3, 2026.", start: 3000, end: 4000)
        h.recall.delegate(id: "provider-current", offsetMS: 4100)
        try h.receive("late earlier words", start: 800, end: 950)
        try await until { !h.finals.isEmpty }
        XCTAssertEqual(h.reads, ["2026-08-03"])
        XCTAssertEqual(h.questions, ["Read my journal for August 3, 2026."])
        XCTAssertEqual(h.finals.last?.delegationID, "provider-current")
        XCTAssertEqual(h.finals.last?.type, "session.instructions.append")
    }
    func testCaptionContinuationAfterLookupStartsReplacesAndAutomaticallyRestartsWork() async throws {
        let h = Harness(settleDelay: .milliseconds(400)); defer { h.close() }; h.holds.insert("2026-08-03")
        try h.receive("Read my journal for August 3", start: 0, end: 900)
        try await until { h.pending["2026-08-03"] != nil }
        // Past the old delegation-relative 650ms boundary, without another delegation.
        try await Task.sleep(for: .milliseconds(300))
        try h.receive(" 2025.", start: 900, end: 1200)
        try await until { !h.finals.isEmpty }
        XCTAssertEqual(h.reads, ["2026-08-03", "2025-08-03"])
        XCTAssertTrue(h.updates.contains { $0.content.contains("Original journal for 2025-08-03.") })
        h.release("2026-08-03"); try await drain()
        XCTAssertEqual(h.finals.count, 1)
        XCTAssertFalse(h.updates.contains { $0.content.contains("Original journal for 2026-08-03.") })
    }
    func testDateFragmentDoesNotDiscardReadIntentBeforeTheDateArrives() async throws {
        let h = Harness(); defer { h.close() }
        try h.receive("Read my journal for ", start: 0, end: 400)
        try h.receive("August 3 ", start: 400, end: 700)
        try h.receive("2026.", start: 700, end: 1000)
        try await until { !h.finals.isEmpty }
        XCTAssertEqual(h.questions, ["Read my journal for August 3 2026."])
        XCTAssertEqual(h.finals.last?.type, "session.instructions.append")
    }
    func testWrongYearEmptyResultCanBeCorrectedWithoutAnotherDelegation() async throws {
        let h = Harness(); defer { h.close() }; h.empty.insert("2006-08-03")
        try h.receive("Read my journal for August 3, 2006.", start: 0, end: 900)
        try await until { h.finals.count == 1 }
        XCTAssertTrue(h.updates.contains { $0.content.contains("no saved entry for 2006-08-03") })
        try h.receive("No, 2026.", start: 2000, end: 2500)
        try await until { h.finals.count == 2 }
        XCTAssertEqual(h.reads, ["2006-08-03", "2026-08-03"])
        XCTAssertEqual(h.memory.readout?.day, "2026-08-03")
        XCTAssertEqual(h.finals.last?.type, "session.instructions.append")
        try h.receive("Wait, I meant 2025.", start: 3000, end: 3500)
        try await until { h.finals.count == 3 }
        XCTAssertEqual(h.reads.last, "2025-08-03")
    }
    func testBareDateSwitchPreservesReadModeAndOriginalFieldWords() async throws {
        let h = Harness(); defer { h.close() }
        try h.receive("Read my wake-up time for August 3, 2026.", start: 0, end: 900)
        try await until { h.finals.count == 1 }
        try h.receive("November 1, 2026.", start: 2000, end: 2400)
        try await until { h.finals.count == 2 }
        XCTAssertEqual(h.memory.readout?.day, "2026-11-01")
        XCTAssertEqual(h.memory.readout?.sections.first?.field, "wakeUp")
        XCTAssertEqual(h.memory.readout?.sections.first?.text, "6 then sleep at 8")
    }
    func testNewQuestionReplacesSlowReadAndNamesResolvedDateBeforeResult() async throws {
        let h = Harness(); defer { h.close() }; h.holds.insert("2026-08-03")
        try h.receive("Read my journal for August 3, 2026.", start: 0, end: 900)
        try await until { h.pending["2026-08-03"] != nil }
        XCTAssertTrue(h.updates.contains { $0.type == "session.commentary.append" && $0.content.contains("2026-08-03") && !$0.final })
        XCTAssertTrue(h.finals.isEmpty)
        try h.receive("Stop and tell me only my wake-up time for November 1, 2026.", start: 2000, end: 2900)
        try await until { !h.finals.isEmpty }
        XCTAssertEqual(h.reads, ["2026-08-03", "2026-11-01"])
        XCTAssertTrue(h.updates.contains { $0.content.contains("6 then sleep at 8") })
        h.release("2026-08-03"); try await drain()
        XCTAssertEqual(h.finals.count, 1)
        XCTAssertFalse(h.updates.contains { $0.content.contains("Original journal for 2026-08-03.") })
    }
    func testRelativeDateCorrectionAutomaticallySwitchesTheExistingRead() async throws {
        let h = Harness(); defer { h.close() }
        try h.receive("Read my journal for August 3, 2026.", start: 0, end: 900)
        try await until { h.finals.count == 1 }
        try h.receive("Yesterday.", start: 2000, end: 2400)
        try await until { h.finals.count == 2 }
        let expected = DateKeys.dayKey(for: Calendar.current.date(byAdding: .day, value: -1, to: .now)!)
        XCTAssertEqual(h.reads.last, expected)
        XCTAssertEqual(h.memory.readout?.day, expected)
        XCTAssertEqual(h.finals.last?.type, "session.instructions.append")
    }
    func testStopWaitAndLateDelegationStayQuietUntilANewRequest() async throws {
        let h = Harness(); defer { h.close() }; h.holds.insert("2026-08-03")
        try h.receive("Read August 3, 2026.", start: 0, end: 900)
        try await until { h.pending["2026-08-03"] != nil }
        try h.receive("Wait.", start: 2000, end: 2200)
        h.recall.delegate(id: "late", offsetMS: 1000)
        h.release("2026-08-03"); try await drain()
        XCTAssertEqual(h.recall.phase, .waiting); XCTAssertTrue(h.finals.isEmpty)
        XCTAssertFalse(h.recall.permitsBackgroundGuidance)
        try h.receive("What was my wake-up time on November 1, 2026?", start: 3000, end: 4000)
        try await until { h.finals.count == 1 }
        XCTAssertEqual(h.reads.last, "2026-11-01")
    }
    func testGuidanceCannotCompeteWithRecallButANewStoryReturnsToConversation() async throws {
        let h = Harness(); defer { h.close() }; h.holds.insert("2026-08-03")
        try h.receive("Read August 3, 2026.", start: 0, end: 900)
        XCTAssertFalse(h.recall.permitsBackgroundGuidance)
        try await until { h.recall.phase == .retrieving }
        XCTAssertFalse(h.recall.permitsBackgroundGuidance)
        h.release("2026-08-03"); try await until { h.recall.phase == .responding }
        XCTAssertFalse(h.recall.permitsBackgroundGuidance, "Append completion is not speech completion")
        try h.receive("Today I went for a walk.", start: 3000, end: 4000)
        XCTAssertTrue(h.recall.permitsBackgroundGuidance)
        XCTAssertNil(h.recall.current)
    }
    func testDelegationBeforeCaptionIsNotLostAndOrdinarySpeechNeedsNoLookup() async throws {
        let h = Harness(); defer { h.close() }
        try h.receive("What is two plus two?", start: 0, end: 500)
        try await drain()
        XCTAssertTrue(h.reads.isEmpty); XCTAssertTrue(h.recall.permitsBackgroundGuidance)
        h.recall.delegate(id: "early", offsetMS: 2000)
        try h.receive("Read my journal for November 1, 2026.", start: 1000, end: 1800)
        try await until { !h.finals.isEmpty }
        XCTAssertEqual(h.reads, ["2026-11-01"])
    }
    func testRapidCorrectionsRemainSeparateWithoutAnyAssistantCaption() async throws {
        let h = Harness(); defer { h.close() }
        try h.receive("Read wake-up on June 15 2026", start: 0, end: 600)
        try h.receive("Now read sleep on August 3 2026", start: 1000, end: 1600)
        try h.receive("Actually July 2 2025", start: 2000, end: 2600)
        try await until { !h.finals.isEmpty }
        XCTAssertEqual(h.questions, ["Actually July 2 2025"])
        XCTAssertEqual(h.reads, ["2025-07-02"])
    }
    func testProtocolDelegationArrivingBeforeAnyCaptionResumesWhenCaptionArrives() async throws {
        let h = Harness(); defer { h.close() }
        h.recall.receive(try LiveVoiceEvent(data: JSONSerialization.data(withJSONObject: [
            "type": "session.delegation.created", "offset_ms": 1500,
            "delegation": ["target": "client", "id": "provider-first"]])))
        try h.receive("Read November 1 2026.", start: 0, end: 1200)
        try await until { !h.finals.isEmpty }
        XCTAssertEqual(h.reads, ["2026-11-01"])
        XCTAssertEqual(h.finals.last?.delegationID, "provider-first")
    }
    func testEndAndOwnerChangeRejectLateResults() async throws {
        for changedOwner in [false, true] {
            let h = Harness(); defer { h.close() }; h.holds.insert("2026-08-03")
            try h.receive("Read August 3, 2026.", start: 0, end: 900)
            try await until { h.pending["2026-08-03"] != nil }
            if changedOwner { h.owner = "other-owner" } else { h.active = false; h.recall.cancel() }
            h.release("2026-08-03"); try await drain()
            XCTAssertTrue(h.finals.isEmpty)
        }
    }
    func testLookupFailureIsNotReportedAsAnEmptyDate() async throws {
        let h = Harness(); defer { h.close() }; h.fail = true
        try h.receive("Read August 3, 2026.", start: 0, end: 900)
        try await until { !h.finals.isEmpty }
        XCTAssertTrue(h.updates.contains { $0.content.contains("Historical lookup failed") })
        XCTAssertFalse(h.updates.contains { $0.content.contains("no saved entry for") })
    }
}
