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

    func testOrdinaryAndAdviceSpeechNeverStartsBackendWork() async throws {
        let h = Harness(); defer { h.close() }
        for (index, text) in ["Today I watered a plant.", "What should I learn next?", "Tell me a joke.", "What do you think about my work?", "Read this aloud.", "Actually, never mind."].enumerated() {
            try h.receive(text, start: Double(index * 1000), end: Double(index * 1000 + 900))
            try await drain()
        }
        try await drain()
        XCTAssertTrue(h.questions.isEmpty); XCTAssertTrue(h.updates.isEmpty)
        XCTAssertTrue(h.recall.permitsBackgroundGuidance)
    }
    func testDelegationSelectsCurrentWindowAndPreservesOriginalReadingData() async throws {
        let h = Harness(); defer { h.close() }
        try h.receive("Earlier story about June 2025.", start: 0, end: 900)
        try h.receive("Thanks.", start: 1000, end: 2000, speaker: "assistant")
        try h.receive("Read my journal for August 3, 2026.", start: 3000, end: 4000)
        XCTAssertTrue(h.reads.isEmpty)
        h.recall.delegate(id: "current", offsetMS: 4100)
        try h.receive("late old words", start: 800, end: 950)
        try await until { h.finals.count == 1 }
        XCTAssertEqual(h.reads, ["2026-08-03"])
        XCTAssertEqual(h.memory.readout?.day, "2026-08-03")
        XCTAssertEqual(h.finals.last?.delegationID, "current")
        XCTAssertFalse(h.updates.contains { $0.type == "session.instructions.append" })
    }
    func testContinuationAfter650msRevisesAlreadyDelegatedWork() async throws {
        let h = Harness(settleDelay: .milliseconds(400)); defer { h.close() }
        h.holds.insert("2026-08-03")
        try h.receive("Read my journal for August 3", start: 0, end: 900)
        h.recall.delegate(id: "original", offsetMS: 950)
        try await until { h.pending["2026-08-03"] != nil }
        try await Task.sleep(for: .milliseconds(300))
        try h.receive(" 2025.", start: 900, end: 1200)
        try await until { h.finals.count == 1 }
        h.release("2026-08-03"); try await drain()
        XCTAssertEqual(h.reads, ["2026-08-03", "2025-08-03"])
        XCTAssertFalse(h.updates.contains { $0.content.contains("Original journal for 2026-08-03.") })
    }
    func testSegmentedQuestionWaitsForDelegation() async throws {
        let h = Harness(); defer { h.close() }
        try h.receive("Read my journal for ", start: 0, end: 400)
        try h.receive("August 3 ", start: 400, end: 700)
        try h.receive("2026.", start: 700, end: 1000)
        try await drain(); XCTAssertTrue(h.reads.isEmpty)
        h.recall.delegate(id: "complete", offsetMS: 1100)
        try await until { h.finals.count == 1 }
        XCTAssertEqual(h.questions, ["Read my journal for August 3 2026."])
    }
    func testYearCorrectionUsesNewDelegationAndRetainsPreviousReadIntent() async throws {
        let h = Harness(); defer { h.close() }; h.empty.insert("2006-08-03")
        try h.receive("Read my journal for August 3, 2006.", start: 0, end: 900)
        h.recall.delegate(id: "first", offsetMS: 1000)
        try await until { h.finals.count == 1 }
        try h.receive("No, 2026.", start: 2000, end: 2500)
        try await drain(); XCTAssertEqual(h.finals.count, 1)
        h.recall.delegate(id: "correction", offsetMS: 2600)
        try await until { h.finals.count == 2 }
        XCTAssertEqual(h.reads, ["2006-08-03", "2026-08-03"])
        XCTAssertEqual(h.memory.readout?.day, "2026-08-03")
    }
    func testDateSwitchUsesNewDelegationAndKeepsExactFieldWords() async throws {
        let h = Harness(); defer { h.close() }
        try h.receive("Read my wake-up time for August 3, 2026.", start: 0, end: 900)
        h.recall.delegate(id: "first", offsetMS: 1000)
        try await until { h.finals.count == 1 }
        try h.receive("November 1, 2026.", start: 2000, end: 2400)
        h.recall.delegate(id: "next", offsetMS: 2500)
        try await until { h.finals.count == 2 }
        XCTAssertEqual(h.memory.readout?.sections.first?.text, "6 then sleep at 8")
        XCTAssertEqual(h.memory.readout?.day, "2026-11-01")
    }
    func testFreshDelegationReplacesSuspendedWorkWithoutOldResultEscaping() async throws {
        let h = Harness(); defer { h.close() }; h.holds.insert("2026-08-03")
        try h.receive("Read August 3, 2026.", start: 0, end: 900)
        h.recall.delegate(id: "old", offsetMS: 1000)
        try await until { h.pending["2026-08-03"] != nil }
        try h.receive("Tell me my wake-up time for November 1, 2026.", start: 2000, end: 2900)
        h.recall.delegate(id: "new", offsetMS: 3000)
        try await until { h.finals.count == 1 }
        h.release("2026-08-03"); try await drain()
        XCTAssertEqual(h.reads.last, "2026-11-01")
        XCTAssertFalse(h.updates.contains { $0.content.contains("Original journal for 2026-08-03.") })
    }
    func testStopCancelsPendingWorkAndNewSpeechCanBeDelegated() async throws {
        let h = Harness(); defer { h.close() }; h.holds.insert("2026-08-03")
        try h.receive("Read August 3, 2026.", start: 0, end: 900)
        h.recall.delegate(id: "old", offsetMS: 1000)
        try await until { h.pending["2026-08-03"] != nil }
        try h.receive("Wait.", start: 2000, end: 2200)
        h.recall.delegate(id: "late", offsetMS: 1000)
        h.release("2026-08-03"); try await drain()
        XCTAssertTrue(h.finals.isEmpty); XCTAssertEqual(h.recall.phase, .waiting)
        try h.receive("Read November 1 2026.", start: 3000, end: 4000)
        h.recall.delegate(id: "new", offsetMS: 4100)
        try await until { h.finals.count == 1 }
        XCTAssertEqual(h.reads.last, "2026-11-01")
    }
    func testNewOrdinaryStoryEndsRecallPhaseWithoutANewLookup() async throws {
        let h = Harness(); defer { h.close() }
        try h.receive("Read August 3, 2026.", start: 0, end: 900)
        h.recall.delegate(id: "read", offsetMS: 1000)
        try await until { h.finals.count == 1 }
        XCTAssertFalse(h.recall.permitsBackgroundGuidance)
        try h.receive("Today I went for a walk.", start: 3000, end: 4000)
        try await drain()
        XCTAssertTrue(h.recall.permitsBackgroundGuidance); XCTAssertEqual(h.finals.count, 1)
    }
    func testDelegationBeforeCaptionIsRetained() async throws {
        let h = Harness(); defer { h.close() }
        h.recall.delegate(id: "early", offsetMS: 1500)
        try h.receive("Read November 1 2026.", start: 0, end: 1200)
        try await until { h.finals.count == 1 }
        XCTAssertEqual(h.finals.last?.delegationID, "early")
    }
    func testEndAndOwnerChangeRejectLateResults() async throws {
        for changedOwner in [false, true] {
            let h = Harness(); defer { h.close() }; h.holds.insert("2026-08-03")
            try h.receive("Read August 3, 2026.", start: 0, end: 900)
            h.recall.delegate(id: "read", offsetMS: 1000)
            try await until { h.pending["2026-08-03"] != nil }
            if changedOwner { h.owner = "other-owner" } else { h.active = false; h.recall.cancel() }
            h.release("2026-08-03"); try await drain(); XCTAssertTrue(h.finals.isEmpty)
        }
    }
    func testLookupFailureIsNotReportedAsAnEmptyDate() async throws {
        let h = Harness(); defer { h.close() }; h.fail = true
        try h.receive("Read August 3, 2026.", start: 0, end: 900)
        h.recall.delegate(id: "read", offsetMS: 1000)
        try await until { h.finals.count == 1 }
        XCTAssertTrue(h.updates.contains { $0.content.contains("Historical lookup failed") })
        XCTAssertFalse(h.updates.contains { $0.content.contains("no saved entry for") })
    }
}
