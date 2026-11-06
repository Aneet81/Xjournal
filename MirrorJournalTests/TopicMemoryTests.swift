import Foundation
import Supabase
import XCTest
@testable import MirrorJournal

private final class TopicAuthStorage: AuthLocalStorage, @unchecked Sendable {
    func store(key: String, value: Data) throws { }
    func retrieve(key: String) throws -> Data? { nil }
    func remove(key: String) throws { }
}
private final class TopicHTTP: URLProtocol {
    static var requests: [URLRequest] = []
    static var rows: [[String: String]] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: Self.rows))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}

@MainActor final class TopicMemoryTests: XCTestCase {
    private func query(_ text: String) throws -> TopicMemoryQuery {
        guard case .query(let q) = TopicMemoryQuery.parse(text) else { throw SupabaseBackupError.invalidRecord }
        return q
    }
    private func day(_ key: String, _ text: String) -> DayMemory {
        .init(day: key, records: [.init(table: "journal_entries", record_key: key, day_key: key, conversation_key: nil, payload: ["journal": .string(text)])], issues: [])
    }
    private func settle() async { for _ in 0..<25 { await Task.yield() } }
    func testExplicitTopicParsingBoundsAndLiteralFilterSafety() throws {
        for phrase in ["Find entries about guitar practice.", "Search my journal for guitar practice", "When did I mention guitar practice?", "What did I say about guitar practice?", "Remember our conversations about guitar practice?"] {
            XCTAssertEqual(try query(phrase).terms, ["guitar", "practice"])
        }
        XCTAssertEqual(TopicMemoryQuery.parse("What else?"), .notTopic)
        XCTAssertEqual(TopicMemoryQuery.parse("Search my journal for that thing"), .clarify)
        XCTAssertEqual(TopicMemoryQuery.parse("Find entries about one two three four"), .clarify)
        XCTAssertEqual(TopicMemoryQuery.parse("Find entries about " + String(repeating: "x", count: 400)), .clarify)
        let q = try query("find entries about guitar%,work")
        XCTAssertEqual(q.terms, ["guitar", "work"])
        XCTAssertFalse(q.filter.contains("%")); XCTAssertTrue(q.filter.hasPrefix("and(or("))
    }
    func testSDKCandidateRequestContainsOwnerFilterMetadataProjectionAndHardLimit() async throws {
        TopicHTTP.requests = []; TopicHTTP.rows = [["record_key": "2026-04-12", "day_key": "2026-04-12"]]
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [TopicHTTP.self]
        let session = URLSession(configuration: configuration); defer { session.invalidateAndCancel() }
        let client = SupabaseClient(supabaseURL: URL(string: "https://topic-fixture.invalid")!, supabaseKey: "synthetic", options: .init(auth: .init(storage: TopicAuthStorage(), emitLocalSessionAsInitialSession: true), global: .init(session: session)))
        let owner = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
        let q = try query("search my journal for guitar practice")
        let dates = try await TopicMemoryCandidates.read(client: client, owner: owner, query: q)
        XCTAssertEqual(dates, ["2026-04-12"])
        let request = try XCTUnwrap(TopicHTTP.requests.first)
        let items = try XCTUnwrap(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems)
        func value(_ key: String) -> String? { items.first { $0.name == key }?.value }
        XCTAssertEqual(request.httpMethod, "GET"); XCTAssertEqual(request.url?.path, "/rest/v1/journal_entries")
        XCTAssertEqual(value("select"), "record_key,day_key")
        XCTAssertEqual(value("user_id")?.lowercased(), "eq." + owner.uuidString.lowercased())
        XCTAssertEqual(value("limit"), "3"); XCTAssertEqual(value("order"), "day_key.desc.nullslast")
        XCTAssertEqual(value("day_key"), "lt." + DateKeys.dayKey(for: .now))
        XCTAssertEqual(value("or"), "(" + q.filter + ")")
        TopicHTTP.rows = [["record_key": "bad", "day_key": "bad"]]
        do { _ = try await TopicMemoryCandidates.read(client: client, owner: owner, query: q); XCTFail("Invalid date must fail") } catch { }
    }
    func testTwoDatedResultsExactEvidenceBoundsRepetitionsAndRepeatedCache() async throws {
        var reads: [String] = [], searches = 0
        let memory = TopicMemory(candidates: { _ in searches += 1; return ["2026-04-14", "2026-04-13", "2026-04-12"] }, read: { day in
            reads.append(day); return self.day(day, "Guitar practice. Guitar practice. " + String(repeating: "🙂", count: 1000))
        }, scope: { "A" })
        let q = try query("find entries about guitar practice")
        let result = try await memory.reply(q)
        XCTAssertEqual(reads, ["2026-04-14", "2026-04-13"])
        XCTAssertTrue(result.contains("2026-04-14:journal_entries:2026-04-14:journal"))
        XCTAssertTrue(result.contains("Guitar practice. Guitar practice."))
        XCTAssertTrue(result.contains("Additional matching dates were not inspected"))
        XCTAssertTrue(result.contains("Do not treat historical facts as today's new journal evidence"))
        XCTAssertLessThanOrEqual(result.utf8.count, 6000)
        let repeated = try await memory.reply(q)
        XCTAssertEqual(repeated, result); XCTAssertEqual(searches, 1); XCTAssertEqual(reads.count, 2)
        _ = try await memory.reply(try query("find entries about guitar practice again"))
        XCTAssertEqual(searches, 2)
    }
    func testNoMatchesDoesNotReadDaysOrInventAbsence() async throws {
        var reads = 0
        let memory = TopicMemory(candidates: { _ in [] }, read: { day in reads += 1; return self.day(day, "unrelated") }, scope: { "A" })
        let text = try await memory.reply(try query("find entries about guitar"))
        XCTAssertEqual(reads, 0); XCTAssertTrue(text.contains("do not establish that an event never happened"))
    }
    func testChangedCandidateAndUnreadableEvidenceCannotBecomeHistoricalFacts() async throws {
        let memory = TopicMemory(candidates: { _ in ["2026-04-12"] }, read: { self.day($0, "A changed row without the requested topic") }, scope: { "A" })
        let changed = try await memory.reply(try query("find entries about guitar"))
        XCTAssertTrue(changed.contains("evidence changed or did not fit"))
        let wrongDay = TopicMemory(candidates: { _ in ["2026-04-12"] }, read: { _ in self.day("2026-04-13", "guitar") }, scope: { "A" })
        do { _ = try await wrongDay.reply(try query("find entries about guitar")); XCTFail("Wrong day") } catch { }
    }
    func testSignoutOwnerChangeAndLateCandidateAreRejected() async throws {
        var owner: String? = nil, searches = 0
        let memory = TopicMemory(candidates: { _ in searches += 1; return [] }, read: { self.day($0, "guitar") }, scope: { owner })
        let q = try query("find entries about guitar")
        do { _ = try await memory.reply(q); XCTFail("Signed out") } catch { }
        XCTAssertEqual(searches, 0)
        owner = "A"; _ = try await memory.reply(q)
        owner = "B"
        do { _ = try await memory.reply(q); XCTFail("Changed account cached access") } catch { }
        var continuation: CheckedContinuation<[String], Never>?
        owner = "A"
        let late = TopicMemory(candidates: { _ in await withCheckedContinuation { continuation = $0 } }, read: { self.day($0, "guitar") }, scope: { owner })
        let task = Task { try await late.reply(q) }
        await settle(); XCTAssertNotNil(continuation); owner = "B"
        continuation?.resume(returning: ["2026-04-12"])
        do { _ = try await task.value; XCTFail("Late owner change") } catch { }
    }
    func testCancelledReadAndSupersededQueryCannotReturnStaleEvidence() async throws {
        var continuation: CheckedContinuation<DayMemory, Never>?
        let memory = TopicMemory(candidates: { _ in ["2026-04-12"] }, read: { _ in await withCheckedContinuation { continuation = $0 } }, scope: { "A" })
        let q = try query("find entries about guitar")
        let task = Task { try await memory.reply(q) }
        await settle(); XCTAssertNotNil(continuation); task.cancel(); memory.cancel()
        continuation?.resume(returning: day("2026-04-12", "guitar"))
        do { _ = try await task.value; XCTFail("Cancelled result") } catch { }
        var candidateContinuation: CheckedContinuation<[String], Never>?
        let concurrent = TopicMemory(candidates: { query in
            if query.terms == ["guitar"] { return await withCheckedContinuation { candidateContinuation = $0 } }
            return []
        }, read: { self.day($0, "guitar") }, scope: { "A" })
        let old = Task { try await concurrent.reply(q) }
        await settle(); XCTAssertNotNil(candidateContinuation)
        _ = try await concurrent.reply(try query("find entries about piano"))
        candidateContinuation?.resume(returning: ["2026-04-12"])
        do { _ = try await old.value; XCTFail("Superseded") } catch { }
    }
    func testExactDateRoutingPreservedAndTopicFollowupNeverReusesOldSelectedDay() async throws {
        var dates: [String] = []
        let memory = SingleDayMemory(read: { day in dates.append(day); return self.day(day, "Dated guitar record") }, answer: { _,_,_,_ in "exact date answer" })
        memory.topic = TopicMemory(candidates: { _ in ["2026-04-11"] }, read: { self.day($0, "guitar practice") }, scope: { "fixture" })
        let exact = try await memory.reply(to: "What happened on April 12 2026?")
        XCTAssertTrue(exact.contains("2026-04-12"))
        let topic = try await memory.reply(to: "find entries about guitar")
        XCTAssertTrue(topic.contains("2026-04-11"))
        let followup = try await memory.reply(to: "what else?")
        XCTAssertTrue(followup.contains("which exact date")); XCTAssertEqual(dates, ["2026-04-12"])
        _ = try await memory.reply(to: "What happened on April 13 2026?")
        XCTAssertEqual(dates, ["2026-04-12", "2026-04-13"])
    }
    func testJournalOnlyReaderDoesNotDownloadSessionsFragmentsFindingsOrArchive() async throws {
        var calls: [String] = []
        let result = try await DayMemoryReader.read(day: "2026-04-12", journalOnly: true) { table, _, day, _ in
            calls.append(table); return self.day(day, "guitar").records
        }
        XCTAssertEqual(calls, ["journal_entries"])
        XCTAssertEqual(result.records.count, 1)
        XCTAssertFalse(result.issues.contains { $0.contains("No recorded voice session") })
    }
    func testDistantTermsEachAppearInDeliveredExactWindowsWithoutClaimingRelationship() async throws {
        let q = try query("find entries about guitar headache")
        let text = "Guitar practice. " + String(repeating: "Unrelated diary notes. ", count: 100) + "A headache on another occasion."
        let original = DayMemorySource(id: "journal_entries:2026-04-12:journal", kind: "user journal field", text: text)
        let selected = TopicMemory.excerpts(query: q, fields: [original], day: "2026-04-12")
        XCTAssertTrue(selected.missing.isEmpty); XCTAssertEqual(selected.citations.count, 2)
        for term in q.terms { XCTAssertTrue(selected.citations.contains { $0.quote.range(of: term, options: .caseInsensitive) != nil }) }
        XCTAssertTrue(selected.citations.allSatisfy { text.contains($0.quote) && $0.quote.utf8.count <= 400 })
        let memory = TopicMemory(candidates: { _ in ["2026-04-12"] }, read: { self.day($0, text) }, scope: { "A" })
        let result = try await memory.reply(q)
        XCTAssertTrue(result.contains("do not establish a relationship"))
        XCTAssertTrue(result.contains("Partial source windows only"))
    }
    func testThreeFieldsRetainAllThreeTermsAndKeepFieldAttribution() throws {
        let q = try query("find entries about guitar headache travel")
        let fields = zip(["journal", "learned", "forTomorrow"], ["Guitar practice.", "Headache notes.", "Travel next week."]).map {
            DayMemorySource(id: "journal_entries:2026-04-12:" + $0.0, kind: "user journal field", text: $0.1)
        }
        let selected = TopicMemory.excerpts(query: q, fields: fields, day: "2026-04-12")
        XCTAssertTrue(selected.missing.isEmpty); XCTAssertEqual(selected.citations.count, 3)
        XCTAssertEqual(Set(selected.citations.map(\.sourceID)), Set(fields.map { "2026-04-12:" + $0.id }))
        XCTAssertNoThrow(try DayMemoryAnswerer.validate(.init(citations: selected.citations), sources: selected.sources))
    }
    func testMultibytePrefixCannotConsumeMatchedTermAndMissingCoverageIsExplicit() throws {
        let q = try query("find entries about guitar headache travel")
        let text = String(repeating: "🙂", count: 1000) + "guitar " + String(repeating: "你好", count: 1000) + "headache " + String(repeating: "🌍", count: 1000) + "travel"
        let field = DayMemorySource(id: "journal_entries:2026-04-12:journal", kind: "user journal field", text: text)
        let selected = TopicMemory.excerpts(query: q, fields: [field], day: "2026-04-12")
        XCTAssertTrue(selected.missing.isEmpty); XCTAssertEqual(selected.citations.count, 3)
        for term in q.terms { XCTAssertTrue(selected.citations.contains { $0.quote.contains(term) }) }
        XCTAssertTrue(selected.citations.allSatisfy { text.contains($0.quote) && $0.quote.utf8.count <= 400 && !$0.quote.contains("�") })
        let partial = TopicMemory.excerpts(query: q, fields: [.init(id: field.id, kind: field.kind, text: "guitar only")], day: "2026-04-12")
        XCTAssertEqual(partial.missing, ["headache", "travel"])
    }

}
