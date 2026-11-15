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
