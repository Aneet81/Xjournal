import Foundation
import SwiftData
import Supabase
import XCTest
@testable import MirrorJournal

private final class NativeAuthStorage: AuthLocalStorage, @unchecked Sendable {
    let url: URL
    private let lock = NSLock()
    init(_ url: URL) { self.url = url }
    private func values() throws -> [String: Data] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        return try JSONDecoder().decode([String: Data].self, from: Data(contentsOf: url))
    }
    func store(key: String, value: Data) throws {
        lock.lock(); defer { lock.unlock() }
        var map = try values(); map[key] = value
        try JSONEncoder().encode(map).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    func retrieve(key: String) throws -> Data? {
        lock.lock(); defer { lock.unlock() }
        return try values()[key]
    }
    func remove(key: String) throws {
        lock.lock(); defer { lock.unlock() }
        var map = try values(); map.removeValue(forKey: key)
        try JSONEncoder().encode(map).write(to: url, options: .atomic)
    }
}

/// Opt-in real-network gate. The ordinary suite skips it unless a disposable local fixture is supplied.
@MainActor final class NativeSupabaseIntegrationTests: XCTestCase {
    private struct Fixture: Decodable {
        var baseURL: URL; var anonKey: String; var ownerID: UUID
        var accessToken: String; var refreshToken: String; var restoreRecordsPath: String
        var reconciliationParamsPath: String?
        var raceFixturesPath: String?
    }
    private struct Metrics: Decodable { var requests: [String: Int] }
    private var directories: [URL] = []
    private var suites: [String] = []
    override func tearDown() {
        directories.forEach { try? FileManager.default.removeItem(at: $0) }
        suites.forEach { UserDefaults.standard.removePersistentDomain(forName: $0) }
    }
    private func fixture() throws -> Fixture {
        guard let path = ProcessInfo.processInfo.environment["JOURNAL_NATIVE_FIXTURE"] else {
            throw XCTSkip("Requires an explicitly disposable local Auth/REST stack; no hosted fallback")
        }
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard url.path.hasPrefix("/private/tmp/") || url.path.hasPrefix("/tmp/") else { throw SupabaseBackupError.configuration }
        let result = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        guard result.baseURL.scheme == "http", ["127.0.0.1", "localhost", "::1"].contains(result.baseURL.host ?? "") else {
            throw SupabaseBackupError.configuration
        }
        return result
    }
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "native-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        directories.append(url); return url
    }
    private func database(_ url: URL? = nil) throws -> ModelContainer {
        let configuration = url.map { ModelConfiguration(url: $0) } ?? ModelConfiguration(isStoredInMemoryOnly: true)
        let result = try ModelContainer(for: VoiceDatabase.schema, configurations: configuration)
        result.mainContext.autosaveEnabled = false
        return result
    }
    private func defaults(_ owner: UUID) throws -> UserDefaults {
        let name = "journal.native." + UUID().uuidString; suites.append(name)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.set(true, forKey: "supabase.approved." + owner.uuidString)
        return defaults
    }
    private func client(_ fixture: Fixture, storageURL: URL) -> SupabaseClient {
        SupabaseClient(supabaseURL: fixture.baseURL, supabaseKey: fixture.anonKey,
            options: .init(auth: .init(storage: NativeAuthStorage(storageURL), storageKey: "native-integration",
                autoRefreshToken: false, emitLocalSessionAsInitialSession: true)))
    }
    private func authorize(_ client: SupabaseClient, fixture: Fixture) async throws {
        let session = try await client.auth.setSession(accessToken: fixture.accessToken, refreshToken: fixture.refreshToken)
        XCTAssertEqual(session.user.id, fixture.ownerID)
    }
    private func checkpointRequests(_ fixture: Fixture, path: String = "/rest/v1/rpc/checkpoint_daily_conversation") async throws -> Int {
        let (data, response) = try await URLSession.shared.data(from: fixture.baseURL.appendingPathComponent("_journal_test_metrics"))
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try JSONDecoder().decode(Metrics.self, from: data).requests[path] ?? 0
    }
    private func session(in row: SupabaseBackup.RemoteRow, day: String, id: String) throws -> TurnSession {
        // Daily rows legitimately mix legacy and v2 sessions; decode the exact requested v2 session only.
        struct Document: Decodable { var sessions: [[String: AnyJSON]] }
        let document = try SupabaseRecord(table: "daily_conversations", record_key: day, day_key: day,
            payload: row.payload).decode(Document.self)
        let value = try XCTUnwrap(document.sessions.first { $0["conversationID"] == .string(id) })
        return try JSONDecoder().decode(TurnSession.self, from: JSONEncoder().encode(value))
    }
    func testCoordinatorEndThroughRealSDKPersistsReceiptAndRelaunchDoesNotResend() async throws {
        let fixture = try fixture(), folder = try directory()
        let storeURL = folder.appending(path: "sdk.store"), db = try database(storeURL)
        let storageURL = folder.appending(path: "auth.json")
        let sdk = client(fixture, storageURL: storageURL); try await authorize(sdk, fixture: fixture)
        let defaults = try defaults(fixture.ownerID)
        let backup = SupabaseBackup(defaults: defaults, client: sdk)
        let captureFolder = folder.appending(path: "capture")
        let capture = ConversationTurnCapture(enabled: true, directory: captureFolder)
        backup.turnCapture = capture; await backup.configure(db)
        XCTAssertTrue(backup.enabled); XCTAssertTrue(backup.signedIn)
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-04-12T16:00:00Z"))
        let talk = VoiceConversation(date: date); talk.isJournalSession = true
        db.mainContext.insert(talk); try db.mainContext.save()
        let day = try VoiceConversationStore.resolveDayKey(for: talk, context: db.mainContext)
        capture.begin(id: talk.id, startedAt: talk.startedAt, dayKey: day)
        let voice = VoiceJournalCoordinator(recoveryDirectory: folder.appending(path: "recovery"), turnCapture: capture)
        let uploaded = expectation(description: "End receives an actual PostgREST acknowledgment")
        voice.configure(context: db.mainContext, cloud: CloudSyncCoordinator(), persistence: JournalPersistence(), syncTurns: { drain in
            await backup.syncTurnCheckpoints(drainClosed: drain)
            uploaded.fulfill()
        })
        func event(_ id: String, _ text: String, _ offset: Double) throws -> LiveVoiceEvent {
            try LiveVoiceEvent(data: JSONSerialization.data(withJSONObject: ["type": "session.input_transcript.delta",
                "event_id": id, "delta": text, "start_ms": offset, "end_ms": offset + 100]), receivedAt: date.addingTimeInterval(offset / 1000))
        }
        let first = try event("repeat-one", "Again. ", 0)
        try voice.captureCaption(first, conversation: talk)
        try voice.captureCaption(event("repeat-two", "Again. ", 200), conversation: talk)
        try voice.captureCaption(first, conversation: talk) // Same transport event retries; distinct repeated speech remains.
        let before = try await checkpointRequests(fixture)
        await voice.closed(confirmed: true, conversation: talk)
        await fulfillment(of: [uploaded], timeout: 15)
        XCTAssertNil(capture.syncError); XCTAssertNil(capture.localError); XCTAssertFalse(capture.hasPending)
        let uploadedCount = try await checkpointRequests(fixture)
        XCTAssertEqual(uploadedCount, before + 1)
        await backup.sync() // Real native-shaped metadata/fragments accompany the authoritative caption row.
        XCTAssertEqual(backup.status, "Backed up to Supabase")
        let rows: [SupabaseBackup.RemoteRow] = try await sdk.from("daily_conversations")
            .select("record_key,day_key,conversation_key,payload,revision")
            .eq("user_id", value: fixture.ownerID.uuidString).eq("record_key", value: day).execute().value
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(try session(in: row, day: day, id: talk.id.uuidString), capture.snapshots.first)
        XCTAssertEqual(capture.snapshots.first?.turns.map(\.text).joined(), "Again. Again. ")
        let disk = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: captureFolder.appending(path: "outbox.json"))) as? [String: Any])
        let record = try XCTUnwrap((disk["records"] as? [[String: Any]])?.first)
        XCTAssertEqual(record["acknowledgedRevision"] as? Int, capture.snapshots.first?.revision)
        XCTAssertEqual(Set(try XCTUnwrap(record["acknowledgedSourceIDs"] as? [String])), ["repeat-one", "repeat-two"])
        XCTAssertNil(record["inFlight"])
        let reopenedCapture = ConversationTurnCapture(enabled: true, directory: captureFolder)
        let reopenedSDK = client(fixture, storageURL: storageURL) // Auth SDK reloads its own durable synthetic session.
        let reopenedDefaults = try XCTUnwrap(UserDefaults(suiteName: try XCTUnwrap(suites.last)))
        let reopenedDB = try database(storeURL)
        let reopenedBackup = SupabaseBackup(defaults: reopenedDefaults, client: reopenedSDK)
        reopenedBackup.turnCapture = reopenedCapture; await reopenedBackup.configure(reopenedDB)
        XCTAssertTrue(reopenedBackup.enabled); XCTAssertFalse(reopenedCapture.hasPending)
        let acknowledgedCount = try await checkpointRequests(fixture)
        await reopenedBackup.syncTurnCheckpoints()
        let relaunchedCount = try await checkpointRequests(fixture)
        XCTAssertEqual(relaunchedCount, acknowledgedCount)
        let legacyBefore = try await checkpointRequests(fixture, path: "/rest/v1/rpc/sync_journal_records")
        await reopenedBackup.sync()
        let legacyAfter = try await checkpointRequests(fixture, path: "/rest/v1/rpc/sync_journal_records")
        XCTAssertEqual(legacyAfter, legacyBefore, "Legacy snapshot receipts reload too")
        XCTAssertEqual(reopenedBackup.status, "Backed up to Supabase")
        let reopenedTalk = try XCTUnwrap(reopenedDB.mainContext.fetch(FetchDescriptor<VoiceConversation>()).first)
        XCTAssertEqual(try VoiceConversationStore.userWords(for: reopenedTalk, context: reopenedDB.mainContext), "Again. Again. ")
        XCTAssertEqual(try reopenedDB.mainContext.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), 2)
    }
    func testNarrowDayReviewUsesRealSDKDespiteUnrelatedFullRestoreConflict() async throws {
        let fixture = try fixture(), folder = try directory(), db = try database()
        let sdk = client(fixture, storageURL: folder.appending(path: "auth.json")); try await authorize(sdk, fixture: fixture)
        let backup = SupabaseBackup(defaults: try defaults(fixture.ownerID), client: sdk); await backup.configure(db)
        struct Key: Decodable { var record_key: String }
        let existing: [Key] = try await sdk.from("journal_entries").select("record_key")
            .eq("user_id", value: fixture.ownerID.uuidString).execute().value
        let keys = Set(existing.map(\.record_key))
        var journalDate = try XCTUnwrap(ISO8601DateFormatter().date(from: "1990-01-02T16:00:00Z"))
        var checked = 0
        while keys.contains(DateKeys.dayKey(for: journalDate)), checked < 10_000 {
            journalDate = journalDate.addingTimeInterval(86400); checked += 1
        }
        guard checked < 10_000 else { throw SupabaseBackupError.configuration }
        let date = journalDate.addingTimeInterval(-86400)
        let talk = VoiceConversation(date: date); talk.isJournalSession = true; talk.journalDayKey = nil
        let entry = DailyEntry(date: journalDate); entry.journal = "Local journal stays."
        db.mainContext.insert(talk); db.mainContext.insert(entry); try db.mainContext.save()
        let day = DateKeys.dayKey(for: talk.date)
        let cloudEntry = DailyEntry(date: entry.date); cloudEntry.journal = "Cloud journal stays."
        let records = [try SupabaseRecord.make("journal_entries", entry.dayKey, day: entry.dayKey, value: JournalBackup(cloudEntry)),
            try SupabaseRecord.make("conversations", talk.id.uuidString, day: day, value: ConversationBackup(talk))]
        let _: [SupabaseBackup.Acknowledgement] = try await sdk.rpc("sync_journal_records", params: SupabaseBackup.Upload(records: records)).execute().value
        await backup.prepareRestore()
        XCTAssertNotNil(backup.dayIdentityWarning, "Settings must expose date review without attempting an upload first")
        await backup.restore()
        XCTAssertTrue(backup.status.contains("differ"), backup.status)
        XCTAssertNil(talk.journalDayKey); XCTAssertEqual(entry.journal, "Local journal stays.")
        entry.journal = "Unsaved local edit stays."
        let before = try await checkpointRequests(fixture)
        let syncBefore = try await checkpointRequests(fixture, path: "/rest/v1/rpc/sync_journal_records")
        await backup.prepareDayReview()
        XCTAssertEqual(backup.dayReview?.candidates.count, 1)
        await backup.applyDayReview()
        XCTAssertEqual(talk.journalDayKey, day); XCTAssertNil(backup.dayIdentityWarning)
        XCTAssertEqual(entry.journal, "Unsaved local edit stays.")
        let fresh = ModelContext(db)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<DailyEntry>()).first?.journal, "Local journal stays.")
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<VoiceConversation>()).first?.journalDayKey, day)
        let checkpointAfterReview = try await checkpointRequests(fixture)
        let syncAfterReview = try await checkpointRequests(fixture, path: "/rest/v1/rpc/sync_journal_records")
        XCTAssertEqual(checkpointAfterReview, before); XCTAssertEqual(syncAfterReview, syncBefore)
    }
    func testReviewedLegacyCatchupThroughRealSDKReplaysAndReadsExactRepairedSession() async throws {
        let fixture = try fixture(), folder = try directory()
        guard let file = fixture.reconciliationParamsPath else {
            throw XCTSkip("Requires the completed disposable legacy catch-up fixture")
        }
        let path = URL(fileURLWithPath: file).resolvingSymlinksInPath()
        guard path.path.hasPrefix("/private/tmp/") || path.path.hasPrefix("/tmp/") else { throw SupabaseBackupError.configuration }
        struct Parameters: Codable {
            var session_payload: [String: AnyJSON]
            var expected_revision: Int
            var expected_legacy_revision: Int
        }
        struct Receipt: Decodable { var revision: Int }
        let parameters = try JSONDecoder().decode(Parameters.self, from: Data(contentsOf: path))
        let expected = try JSONDecoder().decode(TurnSession.self, from: JSONEncoder().encode(parameters.session_payload))
        let sdk = client(fixture, storageURL: folder.appending(path: "auth.json")); try await authorize(sdk, fixture: fixture)
        let receipt: Receipt = try await sdk.rpc("reconcile_daily_conversation_sources", params: parameters).execute().value
        XCTAssertEqual(receipt.revision, expected.revision)
        let rows: [SupabaseBackup.RemoteRow] = try await sdk.from("daily_conversations")
            .select("record_key,day_key,conversation_key,payload,revision")
            .eq("user_id", value: fixture.ownerID.uuidString).eq("record_key", value: expected.dayKey).execute().value
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(try session(in: row, day: expected.dayKey, id: expected.conversationID), expected)
        XCTAssertGreaterThan(expected.sourceHashes.count, 1)
    }
    func testFullNativeLegacyConcurrencyFixtureRestoresAndReplaysWithoutDuplicates() throws {
        let fixture = try fixture()
        struct Race: Decodable {
            var name: String
            var records: [SupabaseRecord]
            var raceRecords: [SupabaseRecord]
            var observedLockWait: Bool
            var finalCheckpointRevision: Int
        }
        struct Races: Decodable { var cases: [Race] }
        let racePath = URL(fileURLWithPath: try XCTUnwrap(fixture.raceFixturesPath,
            "Export the exact native concurrency snapshots before running this gate")).resolvingSymlinksInPath()
        guard racePath.path.hasPrefix("/private/tmp/") || racePath.path.hasPrefix("/tmp/") else { throw SupabaseBackupError.configuration }
        let races = try JSONDecoder().decode(Races.self, from: Data(contentsOf: racePath))
        XCTAssertEqual(Set(races.cases.map(\.name)), ["legacy-first", "checkpoint-first"])
        for race in races.cases {
            XCTAssertTrue(race.observedLockWait, race.name)
            XCTAssertEqual(race.finalCheckpointRevision, 2, race.name)
            let incomplete = try database()
            XCTAssertThrowsError(try SupabaseSnapshots.restore(race.raceRecords, container: incomplete), race.name)
            XCTAssertEqual(try incomplete.mainContext.fetchCount(FetchDescriptor<VoiceConversation>()), 0, race.name)
            try assertExactRestore(race.records)
        }
        let path = URL(fileURLWithPath: fixture.restoreRecordsPath).resolvingSymlinksInPath()
        guard path.path.hasPrefix("/private/tmp/") || path.path.hasPrefix("/tmp/") else { throw SupabaseBackupError.configuration }
        let records = try JSONDecoder().decode([SupabaseRecord].self, from: Data(contentsOf: path))
        try assertExactRestore(records)
    }
    private func assertExactRestore(_ records: [SupabaseRecord]) throws {
        XCTAssertTrue(records.contains { $0.table == "daily_conversations" })
        let expected = records.filter { $0.table != "daily_conversations" }
        XCTAssertTrue(expected.contains { $0.table == "transcript_fragments" })
        for source in [records, records.filter { $0.table != "transcript_fragments" }] {
            let db = try database()
            for _ in 0..<2 {
                try SupabaseSnapshots.restore(source, container: db)
                let captured = try SupabaseSnapshots.capture(ModelContext(db))
                for row in expected {
                    let actual = try XCTUnwrap(captured.first { $0.identity == row.identity }, row.table)
                    XCTAssertEqual(actual.payload, row.payload, row.table)
                    XCTAssertEqual(actual.day_key, row.day_key); XCTAssertEqual(actual.conversation_key, row.conversation_key)
                }
                XCTAssertEqual(captured.count, expected.count)
            }
        }
    }
}
