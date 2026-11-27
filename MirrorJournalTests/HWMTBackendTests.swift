import XCTest
import SwiftData
@testable import MirrorJournal

@MainActor final class HWMTBackendTests: XCTestCase {
    func testActualBackendResultDecodesAndRestoresWithNativeEvidence() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "BackendHWMTResult", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let result = try JSONDecoder().decode(FindingBackup.self, from: data)
        let state = try XCTUnwrap(result.hwmt)
        try HWMT.validateBackup(state, day: "2026-11-09", payload: .init(health: result.health, wealth: result.wealth, mood: result.mood, time: result.time))
        XCTAssertEqual(state.batches.count, 1)
        XCTAssertEqual(result.health, "The user reported a walk.")
        XCTAssertEqual(result.wealth, "")
        let record = try SupabaseRecord.make("daily_findings", "2026-11-09", day: "2026-11-09", value: result)
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        try SupabaseSnapshots.restore([record], container: db)
        XCTAssertEqual(try db.mainContext.fetch(FetchDescriptor<AIFinding>()).first?.health, result.health)
    }

    func testActualTypedWorkerConnectionRestoresAndIsAvailableToDayRecall() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "BackendHWMTConnection", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let result = try JSONDecoder().decode(FindingBackup.self, from: data)
        let state = try XCTUnwrap(result.hwmt)
        let payload = FindingPayload(health:result.health,wealth:result.wealth,mood:result.mood,time:result.time,connection:result.connection)
        try HWMT.validateBackup(state,day:"2026-11-26",payload:payload)
        XCTAssertEqual(state.batches.first?.sourceRanges.first?.origin,"typed_journal")
        XCTAssertEqual(state.payload.connection,result.connection)
        let record = try SupabaseRecord.make("daily_findings","2026-11-26",day:"2026-11-26",value:result)
        let db = try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        let parent = DailyEntry(date:try XCTUnwrap(DateKeys.date(forDayKey:"2026-11-26")))
        db.mainContext.insert(parent);try db.mainContext.save()
        try SupabaseSnapshots.restore([record],container:db)
        XCTAssertEqual(try db.mainContext.fetch(FetchDescriptor<AIFinding>()).first?.connection,result.connection)
        let memory = DayMemory(day:"2026-11-26",records:[record],issues:[])
        XCTAssertTrue(memory.sources().0.contains { $0.kind == "AI interpretation" && $0.text == result.connection })
    }

    func testLinkedBackendWindowsDecodeAndRestoreWithAllSourceRanges() throws {
        let url = try XCTUnwrap(Bundle(for:Self.self).url(forResource:"BackendHWMTLinked",withExtension:"json"))
        let finding = try JSONDecoder().decode(FindingBackup.self,from:Data(contentsOf:url))
        let state = try XCTUnwrap(finding.hwmt)
        let payload = FindingPayload(health:finding.health,wealth:finding.wealth,mood:finding.mood,time:finding.time,connection:finding.connection)
        try HWMT.validateBackup(state,day:"2026-11-26",payload:payload)
        XCTAssertGreaterThan(state.batches.count,1)
        XCTAssertEqual(state.batches.reduce(0){$0+$1.userWords},1200)
        XCTAssertTrue(state.batches.allSatisfy { !$0.contextComplete && $0.chainID == String(repeating:"c",count:64) })
        for (index,batch) in state.batches.enumerated() {
            XCTAssertEqual(batch.previousBatchIDs,state.batches.prefix(index).map(\.id))
        }
        let ranges = state.batches.flatMap(\.sourceRanges).filter { $0.speaker == "user" }
        XCTAssertEqual(ranges.first?.startUTF8,0)
        for index in ranges.indices.dropFirst() { XCTAssertEqual(ranges[index].startUTF8,ranges[index-1].endUTF8) }
        XCTAssertEqual(ranges.last?.endUTF8,String(repeating:"I walked. 🌳 ",count:600).utf8.count)
        let db = try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        let record = try SupabaseRecord.make("daily_findings","2026-11-26",day:"2026-11-26",value:finding)
        try SupabaseSnapshots.restore([record],container:db)
        let restored = try XCTUnwrap(db.mainContext.fetch(FetchDescriptor<AIFinding>()).first)
        XCTAssertEqual(restored.health,finding.health)
        let decoded = try JSONDecoder().decode(HWMT.State.self,from:try XCTUnwrap(restored.hwmtState))
        XCTAssertEqual(decoded.batches,state.batches)
    }

    func testProductionAnalyzerWaitsForServerOwnershipAndKeepsHandoverAcrossReopen() async throws {
        let name = "backend-gate-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let owner = "account:77777777-7777-4777-8777-777777777777"
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        func configured() -> HWMTAnalysis {
            let analysis = HWMTAnalysis(defaults: defaults)
            analysis.configure(container: db, scope: { owner }, permit: { "verified" }, sources: { XCTFail("Managed/unknown ownership must not load or analyze sources"); return [] })
            return analysis
        }
        let first = configured(); await first.pump()
        XCTAssertTrue(first.status.contains("Checking server"))
        defaults.set(true, forKey: "hwmt.backendKnown." + owner)
        defaults.set(true, forKey: "hwmt.backendManaged." + owner)
        await first.pump(); XCTAssertTrue(first.status.contains("runs on the server"))
        let reopened = configured(); await reopened.pump()
        XCTAssertTrue(reopened.status.contains("runs on the server"))
    }

    func testSchedulePreservesChosenMinuteTimezoneAndThreshold() throws {
        let schedule = try JSONDecoder().decode(SupabaseBackup.HWMTBackendSchedule.self, from: Data("""
        {"enabled":true,"managed":true,"minute_of_day":1320,"time_zone":"America/New_York","word_threshold":1200,"first_day":"2026-11-09"}
        """.utf8))
        XCTAssertFalse(schedule.hasAIConsent)
        XCTAssertEqual(schedule.minute_of_day, 1320)
        XCTAssertEqual(schedule.word_threshold, 1200)
        XCTAssertEqual(schedule.time_zone, "America/New_York")
    }
}
