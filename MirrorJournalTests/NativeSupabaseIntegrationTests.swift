import Foundation
import CryptoKit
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
        var otherOwnerID: UUID?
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
    private func approveCombinedServices(_ backup: SupabaseBackup) throws {
        guard backup.signedIn else { return }
        let consent = AISharingConsent(url:try directory().appending(path:"consent.json"))
        backup.aiSharingConsent = consent
        try consent.choose(true,journalServices:true)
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
    /// Run again on a fresh installation with JOURNAL_NATIVE_RESTORE_ONLY=1 to check the
    /// already-backed-up day. That run must never seed or upload data before reading it.
    func testOfflineNoteBackupAndFreshRestore() async throws {
        let fixture = try fixture()
        let folder = try directory()
        let day = "2001-02-03"
        let earlier = "Earlier synthetic Saturday entry."
        let note = "Synthetic offline note for Saturday."
        let combined = earlier + "\n" + note

        if ProcessInfo.processInfo.environment["JOURNAL_NATIVE_RESTORE_ONLY"] != "1" {
            let source = try database(folder.appending(path: "source.store"))
            let sdk = client(fixture, storageURL: folder.appending(path: "source-auth.json"))
            try await authorize(sdk, fixture: fixture)
            let backup = SupabaseBackup(defaults: try defaults(fixture.ownerID), client: sdk)
            await backup.configure(source)
            let owner = try XCTUnwrap(backup.offlineRecordingScope)
            XCTAssertEqual(owner, "account:" + fixture.ownerID.uuidString)
            let date = try XCTUnwrap(DateKeys.date(forDayKey: day))
            let entry = DailyEntry(date: date)
            entry.journal = earlier
            source.mainContext.insert(entry)
            try source.mainContext.save()
            await backup.sync()
            XCTAssertEqual(backup.status, "Backed up to Supabase")
            source.mainContext.insert(OfflineRecording(owner: owner, date: date))
            try source.mainContext.save()
            let queue = OfflineRecordingQueue()
            await queue.process(container: source, owner: { backup.offlineRecordingScope }, connected: { true }) { _ in note }
            XCTAssertEqual(entry.journal, combined)
            await backup.sync()
            XCTAssertEqual(backup.status, "Backed up to Supabase")
        }

        let storeURL = folder.appending(path: "restore.store")
        let restored = try database(storeURL)
        XCTAssertEqual(try restored.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 0)
        let sdk = client(fixture, storageURL: folder.appending(path: "restore-auth.json"))
        try await authorize(sdk, fixture: fixture)
        let backup = SupabaseBackup(defaults: try defaults(fixture.ownerID), client: sdk)
        await backup.configure(restored)
        for _ in 0..<2 {
            await backup.prepareRestore()
            let days = backup.restorePreview.filter { $0.table == "journal_entries" && $0.record_key == day }
            XCTAssertEqual(days.count, 1, backup.status)
            XCTAssertEqual(days.first?.payload["journal"], .string(combined))
            await backup.restore()
            XCTAssertTrue(backup.status.hasPrefix("Restored"), backup.status)
        }
        let reopened = try database(storeURL)
        let entries = try reopened.mainContext.fetch(FetchDescriptor<DailyEntry>())
        let matches = entries.filter { $0.dayKey == day || $0.journal.contains(earlier) || $0.journal.contains(note) }
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches.first?.dayKey, day)
        XCTAssertEqual(matches.first?.journal, combined)
        XCTAssertEqual(try reopened.mainContext.fetchCount(FetchDescriptor<OfflineRecording>()), 0)
    }

    func testPersonalLayoutTwoDevicesAndLostAcknowledgment() async throws {
        let fixture = try fixture()
        let firstDirectory = try directory()
        let secondDirectory = try directory()

        let firstSettings = try defaults(fixture.ownerID)
        func signedInDevice(_ directory: URL, settings: UserDefaults) async throws -> SupabaseBackup {
            let sdk = client(fixture, storageURL: directory.appending(path: "auth.json"))
            try await authorize(sdk, fixture: fixture)
            let backup = SupabaseBackup(defaults: settings, client: sdk)
            await backup.configure(try database()); try approveCombinedServices(backup)
            XCTAssertEqual(backup.layoutOwner, fixture.ownerID)
            return backup
        }

        let firstBackend = try await signedInDevice(firstDirectory, settings: firstSettings)
        let secondBackend = try await signedInDevice(secondDirectory, settings: try defaults(fixture.ownerID))
        let first = PersonalLayoutStore(directory: firstDirectory.appending(path: "layout"))
        let second = PersonalLayoutStore(directory: secondDirectory.appending(path: "layout"))
        first.bind(firstBackend.layoutOwner)
        second.bind(secondBackend.layoutOwner)
        try await first.synchronize(using: firstBackend.exchangeLayout)
        if let expected = ProcessInfo.processInfo.environment["JOURNAL_LAYOUT_RESTORE_REVISION"] {
            XCTAssertEqual(first.revision.uuidString.lowercased(), expected.lowercased())
            XCTAssertEqual(first.displayed.micAccent, .purple)
            XCTAssertEqual(first.displayed.glow, true)
        }
        first.preview(try LayoutRequest.parse("Make my mic green and add a subtle effect", current: first.displayed))
        first.apply()
        do {
            try await first.synchronize { owner, pending, bases in
                let stored = try await firstBackend.exchangeLayout(owner: owner, pending: pending, bases: bases)
                XCTAssertEqual(stored?.revision, pending?.revision)
                throw URLError(.networkConnectionLost)
            }
            XCTFail("Expected lost acknowledgment")
        } catch is URLError {}
        let reopened = PersonalLayoutStore(directory: firstDirectory.appending(path: "layout"))
        let coldBackend = SupabaseBackup(defaults: firstSettings, client: client(fixture, storageURL: firstDirectory.appending(path: "auth.json")))
        XCTAssertFalse(coldBackend.signedIn)
        XCTAssertEqual(coldBackend.layoutOwner, fixture.ownerID)
        let runtime = JournalAppRuntime(voice: VoiceJournalCoordinator(), supabase: coldBackend,
                                        consent: AISharingConsent(url: firstDirectory.appending(path: "consent.json")),
                                        organizer: JournalOrganizationService(),
                                        profile: PersonalProfileStore(directory: firstDirectory.appending(path: "profile")),
                                        layout: reopened)
        await runtime.retryLayoutInBackground()
        XCTAssertFalse(coldBackend.signedIn)
        XCTAssertFalse(reopened.hasPendingWrite)
        try await second.synchronize(using: secondBackend.exchangeLayout)
        XCTAssertEqual(second.displayed, reopened.displayed)
        XCTAssertEqual(second.displayed.glow, true)
        XCTAssertEqual(second.revision, reopened.revision)

        reopened.preview(.purple)
        reopened.apply()
        second.preview(.blue)
        second.apply()
        try await reopened.synchronize(using: firstBackend.exchangeLayout)
        try await second.synchronize(using: secondBackend.exchangeLayout)
        XCTAssertEqual(second.displayed.micAccent, .purple)
        XCTAssertEqual(second.revision, reopened.revision)
        second.undo()
        XCTAssertEqual(second.displayed.micAccent, .blue)
    }

    func testProfileDecisionsBackupRestoreLostReceiptAndCompetingChoice() async throws {
        let fixture=try fixture(),folder=try directory(),db=try database()
        let sdk=client(fixture,storageURL:folder.appending(path:"profile-auth.json"));try await authorize(sdk,fixture:fixture)
        let settings=try defaults(fixture.ownerID),backup=SupabaseBackup(defaults:settings,client:sdk)
        await backup.configure(db); try approveCombinedServices(backup)
        let local=PersonalProfileStore(directory:folder.appending(path:"profile"))
        local.configure(container:db,scope:{backup.profileScope});backup.profile=local
        try local.setAutomaticEnabled(false)
        let initial=try XCTUnwrap(local.decisionBackup())
        await backup.sync()
        func read() async throws -> SupabaseBackup.RemoteRow {
            let rows:[SupabaseBackup.RemoteRow]=try await sdk.from("profile_decisions").select("record_key,day_key,conversation_key,payload,revision")
                .eq("user_id",value:fixture.ownerID.uuidString).execute().value
            XCTAssertEqual(rows.count,1);return try XCTUnwrap(rows.first)
        }
        var stored=try await read();XCTAssertEqual(stored.revision,1)
        XCTAssertEqual(try SupabaseRecord(table:"profile_decisions",record_key:"profile",payload:stored.payload).decode(PersonalProfileStore.DecisionBackup.self),initial)
        // Lose the local acknowledgement, reopen, and retry without advancing cloud revision.
        settings.removeObject(forKey:"supabase.receipts."+fixture.ownerID.uuidString)
        let reopened=SupabaseBackup(defaults:settings,client:sdk);reopened.profile=local;await reopened.configure(db); try approveCombinedServices(reopened);await reopened.sync()
        stored=try await read();XCTAssertEqual(stored.revision,1)
        let freshDB=try database(),freshSettings=try defaults(fixture.ownerID)
        let fresh=SupabaseBackup(defaults:freshSettings,client:sdk);await fresh.configure(freshDB); try approveCombinedServices(fresh)
        let restored=PersonalProfileStore(directory:folder.appending(path:"restored-profile"))
        restored.configure(container:freshDB,scope:{fresh.profileScope});fresh.profile=restored
        await fresh.restoreProfileDecisions();XCTAssertEqual(try restored.decisionBackup(),initial)
        try local.setUseInTalk(true);await reopened.sync()
        stored=try await read();XCTAssertEqual(stored.revision,2)
        // Other device has revision one; its new choice must remain local, not replace revision two.
        try restored.setAutomaticEnabled(true)
        let pending=try restored.decisionBackup()
        await fresh.sync();XCTAssertTrue(fresh.status.lowercased().contains("conflict"))
        stored=try await read();XCTAssertEqual(stored.revision,2)
        XCTAssertEqual(try restored.decisionBackup(),pending)
        await fresh.restoreProfileDecisions();XCTAssertEqual(fresh.status,"Supabase: " + SupabaseBackupError.conflict.localizedDescription)
        XCTAssertEqual(try restored.decisionBackup(),pending)
        // Returning to an identical acknowledged remote state can restore its baseline safely.
        let blank=PersonalProfileStore(directory:folder.appending(path:"blank-again"));blank.configure(container:freshDB,scope:{fresh.profileScope});fresh.profile=blank
        await fresh.restoreProfileDecisions();XCTAssertEqual(try blank.decisionBackup(),try local.decisionBackup())
        await fresh.sync();stored=try await read();XCTAssertEqual(stored.revision,2)
    }
    func testAuthenticatedTopicFilterThroughPostgRESTReturnsAllKeywordEvidenceAndCaches() async throws {
        let fixture = try fixture(), folder = try directory(), db = try database()
        let authURL = folder.appending(path: "topic-auth.json")
        let sdk = client(fixture, storageURL: authURL); try await authorize(sdk, fixture: fixture)
        let backup = SupabaseBackup(defaults: try defaults(fixture.ownerID), client: sdk)
        await backup.configure(db); try approveCombinedServices(backup)
        XCTAssertTrue(backup.signedIn)
        struct Key: Decodable { let record_key: String }
        let rows: [Key] = try await sdk.from("journal_entries").select("record_key")
            .eq("user_id", value: fixture.ownerID.uuidString).execute().value
        let occupied = Set(rows.map(\.record_key))
        var date = try XCTUnwrap(ISO8601DateFormatter().date(from: "1992-01-01T16:00:00Z"))
        var dates: [Date] = [], checked = 0
        while dates.count < 2, checked < 1000 {
            if !occupied.contains(DateKeys.dayKey(for: date)) { dates.append(date) }
            date = date.addingTimeInterval(86400); checked += 1
        }
        guard dates.count == 2 else { throw SupabaseBackupError.configuration }
        let token = "topic" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
        let distant = DailyEntry(date: dates[0])
        distant.journal = token + String(repeating: "🙂 unrelated notes. ", count: 100) + "guitar " + String(repeating: "你好 unrelated notes. ", count: 100) + "headache"
        let separate = DailyEntry(date: dates[1])
        separate.journal = token; separate.learned = "guitar"; separate.forTomorrow = "headache"
        let records = try [distant, separate].map {
            try SupabaseRecord.make("journal_entries", $0.dayKey, day: $0.dayKey, value: JournalBackup($0))
        }
        let receipts: [SupabaseBackup.Acknowledgement] = try await sdk.rpc("sync_journal_records", params: SupabaseBackup.Upload(records: records)).execute().value
        XCTAssertEqual(receipts.count, 2)
        guard case .query(let query) = TopicMemoryQuery.parse("find entries about " + token + " guitar headache") else { throw SupabaseBackupError.invalidRecord }
        let days = try await backup.searchTopicDays(query)
        XCTAssertEqual(days, [separate.dayKey, distant.dayKey]) // Real Auth JWT, PostgREST raw JSON filter/parser, RLS and ordering.
        let memory = TopicMemory(candidates: { try await backup.searchTopicDays($0) },
            read: { try await backup.readDayMemory($0, journalOnly: true) }, scope: { backup.memoryScope })
        let result = try await memory.reply(query)
        for day in days { XCTAssertTrue(result.contains(day)) }
        for term in query.terms { XCTAssertTrue(result.contains(term)) }
        XCTAssertTrue(result.contains("do not establish a relationship"))
        XCTAssertTrue(result.contains("forTomorrow")); XCTAssertTrue(result.contains("learned"))
        XCTAssertLessThanOrEqual(result.utf8.count, 6000)
        let beforeRepeat = try await checkpointRequests(fixture, path: "/rest/v1/journal_entries")
        let repeated = try await memory.reply(query)
        let afterRepeat = try await checkpointRequests(fixture, path: "/rest/v1/journal_entries")
        XCTAssertEqual(result, repeated); XCTAssertEqual(beforeRepeat, afterRepeat)
        let reloadedSDK = client(fixture, storageURL: authURL)
        let reloadedBackup = SupabaseBackup(defaults: try defaults(fixture.ownerID), client: reloadedSDK)
        await reloadedBackup.configure(try database()); try approveCombinedServices(reloadedBackup)
        let reloadedDays = try await reloadedBackup.searchTopicDays(query)
        XCTAssertEqual(reloadedDays, days)
        let fullDay = try await reloadedBackup.readDayMemory(separate.dayKey)
        XCTAssertTrue(fullDay.sources().0.contains { $0.text == "guitar" })
        let anonymous = client(fixture, storageURL: folder.appending(path: "signed-out-auth.json"))
        do {
            _ = try await TopicMemoryCandidates.read(client: anonymous, owner: fixture.ownerID, query: query)
            XCTFail("Anonymous candidate query must not read owner metadata")
        } catch let error as PostgrestError {
            XCTAssertTrue(["42501", "PGRST301", "PGRST302"].contains(error.code ?? ""), "Expected an explicit server authentication/permission denial")
            print("Synthetic signed-out topic request denied by server code: " + (error.code ?? "missing"))
        } catch {
            XCTFail("A network/decoding failure does not establish signed-out access denial")
        }
    }

    func testLegacyClosedCompletionPromotesThroughActualSDKWithoutReviewOrHistoryRewrite() async throws {
        let f = try fixture(), folder = try directory(), db = try database(folder.appending(path: "legacy-promotion.store"))
        let sdk = client(f, storageURL: folder.appending(path: "auth.json")); try await authorize(sdk, fixture: f)
        let id = UUID(), day = "2001-02-03", date = ISO8601DateFormatter().date(from: "2001-02-03T12:00:00Z")!
        let captureFolder = folder.appending(path: "capture")
        var capture = ConversationTurnCapture(enabled: true, directory: captureFolder)
        capture.begin(id: id, startedAt: date, dayKey: day, timeZone: TimeZone(secondsFromGMT: 0)!)
        let event = try LiveVoiceEvent(data: JSONSerialization.data(withJSONObject: ["type":"session.output_transcript.delta", "event_id":"synthetic-a", "delta":"An exact synthetic greeting.","start_ms":0,"end_ms":100]), receivedAt: date)
        capture.receive(event, sessionID: id); capture.finish(id: id, confirmed: false, at: date.addingTimeInterval(2))
        let file = captureFolder.appending(path: "outbox.json")
        var archive = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var records = try XCTUnwrap(archive["records"] as? [[String: Any]])
        var session = try XCTUnwrap(records[0]["session"] as? [String: Any]); session.removeValue(forKey: "transcriptFinalized"); session.removeValue(forKey: "endedAt"); session["recoveryObservedAt"] = date.addingTimeInterval(2).timeIntervalSinceReferenceDate
        records[0]["session"] = session; archive["records"] = records
        try JSONSerialization.data(withJSONObject: archive).write(to: file)
        capture = ConversationTurnCapture(enabled: true, directory: captureFolder)
        struct Receipt: Decodable { var revision: Int }
        var fixtureFailure: String?
        await capture.sync(owner: f.ownerID.uuidString) { request in
            do {
                struct LegacyRequest: Encodable { var session_payload: [String: AnyJSON]; var expected_revision: Int }
                let payload = try SupabaseRecord.make("daily_conversations", day, day: day, value: request.session_payload).payload
                let ack: Receipt = try await sdk.rpc("checkpoint_daily_conversation", params: LegacyRequest(session_payload: payload, expected_revision: request.expected_revision)).execute().value
                return ack.revision
            } catch let error as PostgrestError {
                fixtureFailure = "Synthetic legacy fixture: \(error.code ?? "unknown") \(error.message)"; throw error
            }
        }
        XCTAssertFalse(capture.hasPending, fixtureFailure ?? capture.syncError ?? "Missing legacy acknowledgment")
        func daily() async throws -> [SupabaseBackup.RemoteRow] {
            let response: PostgrestResponse<[SupabaseBackup.RemoteRow]> = try await sdk.from("daily_conversations")
                .select("record_key,day_key,conversation_key,payload,revision")
                .eq("user_id", value: f.ownerID.uuidString).eq("record_key", value: day).execute()
            return response.value
        }
        let before = try await daily()
        XCTAssertEqual(before.count, 1, "The legacy daily fixture must exist before testing promotion")
        _ = try XCTUnwrap(before.first)
        try capture.completeTranscriptRecovery(sessionID: id, append: .init(operationID: UUID(), text: "Recovered synthetic words. Recovered synthetic words."))
        let expected = try capture.transcriptPackage(sessionID: id)
        let backup = SupabaseBackup(defaults: try defaults(f.ownerID), client: sdk); backup.turnCapture = capture; await backup.configure(db); try approveCombinedServices(backup)
        await backup.syncTurnCheckpoints()
        XCTAssertFalse(capture.hasServerRecoveryHold(sessionID: id), backup.status)
        XCTAssertTrue(capture.transcriptAcknowledged(sessionID: id, revision: expected.revision), capture.syncError ?? "Missing exact acknowledgment")
        let rows: [SupabaseBackup.RemoteRow] = try await sdk.from("session_conversations").select("record_key,day_key,conversation_key,payload,revision").eq("user_id",value:f.ownerID.uuidString).eq("record_key",value:id.uuidString.lowercased()).execute().value
        XCTAssertEqual(rows.count,1)
        let row = try XCTUnwrap(rows.first)
        let stored = try SupabaseRecord(table:"session_conversations",record_key:row.record_key,day_key:row.day_key,conversation_key:row.conversation_key,payload:row.payload).decode(StoredConversation.self)
        XCTAssertEqual(stored.transcriptPackage,expected)
        let after = try await daily(); XCTAssertEqual(after.map(\.payload),before.map(\.payload)); XCTAssertEqual(after.map(\.revision),before.map(\.revision))
        let reopened = ConversationTurnCapture(enabled:true,directory:captureFolder); backup.turnCapture = reopened
        await backup.syncTurnCheckpoints()
        XCTAssertTrue(reopened.transcriptAcknowledged(sessionID:id,revision:expected.revision))
    }
    func testFullTranscriptWaitsForRawAckThenBacksUpJournalReceiptAndRestores() async throws {
        let fixture = try fixture(), folder = try directory(), db = try database(folder.appending(path: "organization.store"))
        let sdk = client(fixture, storageURL: folder.appending(path: "organization-auth.json"))
        try await authorize(sdk, fixture: fixture)
        let settings = try defaults(fixture.ownerID), captureFolder = folder.appending(path: "capture")
        var capture = ConversationTurnCapture(enabled: true, directory: captureFolder)
        let backup = SupabaseBackup(defaults: settings, client: sdk); backup.turnCapture = capture; await backup.configure(db); try approveCombinedServices(backup)
        let date = Date.now, talk = VoiceConversation(date: date); talk.isJournalSession = true
        db.mainContext.insert(talk); try db.mainContext.save()
        let day = try VoiceConversationStore.resolveDayKey(for: talk, context: db.mainContext)
        capture.begin(id: talk.id, startedAt: talk.startedAt, dayKey: day); try capture.setUploadsPaused(true)
        func makeVoice() -> VoiceJournalCoordinator {
            let result = VoiceJournalCoordinator(recoveryDirectory: folder.appending(path: "recovery"), turnCapture: capture, organizeTranscript: { text in
                XCTAssertEqual(text, "User: Again. \nAssistant: Agent-only suggestion.\nUser: Again.")
                return FullJournalFields(wakeUp: "", studyHours: "", workHours: "", didRight: "", learned: "", forTomorrow: "", journal: "Again. Again.", didWrong: "", bedtime: "", rating: nil)
            })
            result.configure(context: db.mainContext, persistence: JournalPersistence(), syncTurns: { drain in
                await backup.syncTurnCheckpoints(drainClosed: drain)
            })
            backup.organizationConfirmed = { id, revision in try result.audioRecovery.confirmOrganization(id: id, revision: revision) }
            return result
        }
        var voice = makeVoice()
        for (id, role, text, start) in [("u1", "user", "Again. ", 0), ("a1", "assistant", "Agent-only suggestion.", 50), ("u2", "user", "Again.", 200)] {
            let type = role == "user" ? "session.input_transcript.delta" : "session.output_transcript.delta"
            let event = try LiveVoiceEvent(data: JSONSerialization.data(withJSONObject: ["type": type, "event_id": id, "delta": text, "start_ms": start, "end_ms": start + 100]), receivedAt: date)
            try voice.captureCaption(event, conversation: talk)
        }
        await voice.closed(confirmed: true, conversation: talk)
        XCTAssertFalse(talk.applied); XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 0)
        await backup.sync()
        XCTAssertEqual(backup.deferredReceiptCount, 0)
        struct Journal: Decodable { var payload: [String: AnyJSON] }
        let journals: [Journal] = try await sdk.from("journal_entries").select("payload")
            .eq("user_id", value: fixture.ownerID.uuidString).eq("record_key", value: day).execute().value
        XCTAssertTrue(journals.isEmpty)
        var receipts: [SupabaseBackup.RemoteRow] = try await sdk.from("session_contributions").select("record_key,day_key,conversation_key,payload,revision")
            .eq("user_id", value: fixture.ownerID.uuidString).eq("record_key", value: talk.id.uuidString).execute().value
        XCTAssertTrue(receipts.isEmpty)
        // Source and contribution survive a process-style reopen before the raw upload is resumed.
        capture = ConversationTurnCapture(enabled: true, directory: captureFolder); backup.turnCapture = capture
        XCTAssertTrue(capture.uploadsPaused)
        try capture.setUploadsPaused(false); await backup.syncTurnCheckpoints()
        XCTAssertNil(capture.syncError); XCTAssertFalse(capture.hasPending)
        voice = makeVoice(); await voice.recoverPending()
        XCTAssertTrue(talk.applied, voice.error ?? "Organization missing")
        await backup.sync(); XCTAssertEqual(backup.deferredReceiptCount, 0)
        XCTAssertTrue(voice.audioRecovery.eligibleForTranscriptCleanup(try XCTUnwrap(voice.audioRecovery.record(talk.id))))
        XCTAssertEqual(backup.status, "Backed up to Supabase")
        receipts = try await sdk.from("session_contributions").select("record_key,day_key,conversation_key,payload,revision")
            .eq("user_id", value: fixture.ownerID.uuidString).eq("record_key", value: talk.id.uuidString).execute().value
        XCTAssertEqual(receipts.count, 1)
        var alias = try XCTUnwrap(receipts.first)
        alias.record_key = talk.id.uuidString.lowercased(); alias.conversation_key = alias.record_key
        alias.payload["conversationID"] = .string(alias.record_key)
        let aliasedRecord = SupabaseRecord(table: "session_contributions", record_key: alias.record_key,
            day_key: day, conversation_key: alias.conversation_key, payload: alias.payload)
        do {
            _ = try await sdk.rpc("sync_journal_records", params: ["records": [aliasedRecord]]).execute()
            XCTFail("Same logical session must not acquire a second organization receipt")
        } catch let error as PostgrestError {
            XCTAssertEqual(error.code, "23505")
        }
        let afterAlias: [SupabaseBackup.RemoteRow] = try await sdk.from("session_contributions").select("record_key,day_key,conversation_key,payload,revision")
            .eq("user_id", value: fixture.ownerID.uuidString).eq("session_key", value: talk.id.uuidString.lowercased()).execute().value
        XCTAssertEqual(afterAlias.count, 1)
        XCTAssertEqual(afterAlias.first?.payload, receipts.first?.payload)
        XCTAssertEqual(afterAlias.first?.revision, receipts.first?.revision)
        let receipt = try SupabaseRecord(table: "session_contributions", record_key: talk.id.uuidString, payload: try XCTUnwrap(receipts.first).payload).decode(ContributionBackup.self)
        XCTAssertEqual(receipt.userWords, "")
        XCTAssertEqual(receipt.sourceRevision, capture.snapshots.first?.revision)
        let memory = try await backup.readDayMemory(day)
        XCTAssertTrue(memory.sources().0.contains { $0.id.hasPrefix("journal_entries:") && $0.text == "Again. Again." })
        XCTAssertFalse(memory.sources().1.contains { $0.contains("unreadable") || $0.contains("Incomplete contribution") })
        // The retired schema exposes no obsolete raw tables. Reads use only retained tables.
        for table in ["conversations", "transcript_fragments", "journal_contributions"] {
            do {
                _ = try await sdk.from(table).select("record_key").execute()
                XCTFail("Retired table remains exposed: \(table)")
            } catch let error as PostgrestError { XCTAssertEqual(error.code,"PGRST205") }
        }
        // HWMT uses the same captured source and daily row, with no paid AI in this integration gate.
        let hwmtDefaults = try defaults(fixture.ownerID)
        let analysisOwner = "account:" + fixture.ownerID.uuidString
        hwmtDefaults.set(Date.distantPast, forKey: "hwmt-start." + analysisOwner)
        let analysis = HWMTAnalysis(defaults: hwmtDefaults, analyze: { job in
            let evidence = try XCTUnwrap(job.excerpts.first { $0.source.isNew && $0.source.speaker == "user" })
            return .init(findings: [.init(pillar: .mood, text: "The user repeated their statement; no emotional cause is established.",
                evidence: [.init(sourceID: evidence.source.id, quote: evidence.text)], replaces: [])])
        })
        analysis.configure(container: db, scope: { analysisOwner }, permit: { backup.memoryScope },
            sources: { try capture.hwmtSnapshots(owner: fixture.ownerID.uuidString) })
        await analysis.pump(now: date.addingTimeInterval(3*86400)) // Delayed below-threshold day-end remainder.
        XCTAssertTrue(analysis.status.hasPrefix("HWMT checkpoint saved"), analysis.status)
        await backup.sync()
        let daily: [SupabaseBackup.RemoteRow] = try await sdk.from("daily_findings").select("record_key,day_key,conversation_key,payload,revision")
            .eq("user_id", value: fixture.ownerID.uuidString).eq("record_key", value: day).execute().value
        XCTAssertEqual(daily.count, 1)
        if let other=fixture.otherOwnerID {
            let foreign: [SupabaseBackup.RemoteRow] = try await sdk.from("daily_findings").select("record_key,day_key,conversation_key,payload,revision")
                .eq("user_id", value: other.uuidString).execute().value
            XCTAssertTrue(foreign.isEmpty, "A second authorized owner's existing findings must remain invisible")
        }
        let findingBackup = try SupabaseRecord(table: "daily_findings", record_key: day, payload: try XCTUnwrap(daily.first).payload).decode(FindingBackup.self)
        XCTAssertEqual(findingBackup.hwmt?.batches.count, 1); XCTAssertNil(findingBackup.hwmt?.pending)
        XCTAssertEqual(findingBackup.hwmt?.batches.first?.sourceRanges.first?.sessionID, talk.id.uuidString)
        let receiptRevision = daily.first?.revision
        await analysis.pump(now: date.addingTimeInterval(4*86400)); await backup.sync()
        let repeatFinding: [SupabaseBackup.RemoteRow] = try await sdk.from("daily_findings").select("record_key,day_key,conversation_key,payload,revision")
            .eq("user_id", value: fixture.ownerID.uuidString).eq("record_key", value: day).execute().value
        XCTAssertEqual(repeatFinding.first?.revision, receiptRevision)
        let restoredDB = try database(), restoredSDK = client(fixture, storageURL: folder.appending(path: "restored-auth.json"))
        try await authorize(restoredSDK, fixture: fixture)
        let restoredBackup = SupabaseBackup(defaults: try defaults(fixture.ownerID), client: restoredSDK)
        await restoredBackup.configure(restoredDB); await restoredBackup.prepareRestore(); XCTAssertFalse(restoredBackup.restorePreview.isEmpty)
        await restoredBackup.restore(); XCTAssertTrue(restoredBackup.status.hasPrefix("Restored"))
        let restoredTalk = try XCTUnwrap(restoredDB.mainContext.fetch(FetchDescriptor<VoiceConversation>()).first { $0.id == talk.id })
        XCTAssertTrue(restoredTalk.applied)
        XCTAssertNotNil(restoredTalk.hwmtRestoredSession)
        let restoredFinding = try XCTUnwrap(restoredDB.mainContext.fetch(FetchDescriptor<AIFinding>()).first { $0.dayKey == day })
        XCTAssertEqual(try JSONDecoder().decode(HWMT.State.self, from: XCTUnwrap(restoredFinding.hwmtState)).batches, findingBackup.hwmt?.batches)

        let restoreBefore = try await checkpointRequests(fixture, path: "/rest/v1/rpc/sync_journal_records")
        await restoredBackup.sync()
        let restoreAfter = try await checkpointRequests(fixture, path: "/rest/v1/rpc/sync_journal_records")
        XCTAssertEqual(restoreAfter, restoreBefore)
        XCTAssertEqual(restoredBackup.legacyReceiptHoldCount, 0)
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
        backup.turnCapture = capture; await backup.configure(db); try approveCombinedServices(backup)
        XCTAssertTrue(backup.enabled); XCTAssertTrue(backup.signedIn)
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-04-12T16:00:00Z"))
        let talk = VoiceConversation(date: date); talk.isJournalSession = true
        db.mainContext.insert(talk); try db.mainContext.save()
        let day = try VoiceConversationStore.resolveDayKey(for: talk, context: db.mainContext)
        capture.begin(id: talk.id, startedAt: talk.startedAt, dayKey: day)
        let voice = VoiceJournalCoordinator(recoveryDirectory: folder.appending(path: "recovery"), turnCapture: capture)
        let uploaded = expectation(description: "End receives an actual PostgREST acknowledgment")
        voice.configure(context: db.mainContext, persistence: JournalPersistence(), syncTurns: { drain in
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
        let before = try await checkpointRequests(fixture, path: "/rest/v1/rpc/checkpoint_session_conversation")
        await voice.closed(confirmed: true, conversation: talk)
        await fulfillment(of: [uploaded], timeout: 15)
        XCTAssertNil(capture.syncError); XCTAssertNil(capture.localError); XCTAssertFalse(capture.hasPending)
        let uploadedCount = try await checkpointRequests(fixture, path: "/rest/v1/rpc/checkpoint_session_conversation")
        XCTAssertEqual(uploadedCount, before + 1)
        await backup.sync() // Organized journal remains separate; no fragment/conversation rows are uploaded.
        XCTAssertEqual(backup.status, "Backed up to Supabase")
        let rows: [SupabaseBackup.RemoteRow] = try await sdk.from("session_conversations")
            .select("record_key,day_key,conversation_key,payload,revision")
            .eq("user_id", value: fixture.ownerID.uuidString).eq("record_key", value: talk.id.uuidString.lowercased()).execute().value
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(try SupabaseRecord(table: "session_conversations", record_key: row.record_key, payload: row.payload).decode(SessionTranscript.self), capture.snapshots.first.map { SessionTranscript(session: $0) })
        XCTAssertEqual(capture.snapshots.first?.turns.map(\.text).joined(), "Again. Again. ")
        let savedDay = try await backup.readDayMemory(day)
        XCTAssertTrue(savedDay.sources().0.contains { $0.text.contains("Again. Again.") })
        for table in ["conversations", "transcript_fragments"] {
            let missing: [SupabaseBackup.RemoteRow] = try await sdk.from(table)
                .select("record_key,day_key,conversation_key,payload,revision")
                .eq("user_id", value: fixture.ownerID.uuidString)
                .eq(table == "conversations" ? "record_key" : "conversation_key", value: talk.id.uuidString).execute().value
            XCTAssertTrue(missing.isEmpty, "Only the assembled session row should store this raw conversation")
        }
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
        let acknowledgedCount = try await checkpointRequests(fixture, path: "/rest/v1/rpc/checkpoint_session_conversation")
        await reopenedBackup.syncTurnCheckpoints()
        let relaunchedCount = try await checkpointRequests(fixture, path: "/rest/v1/rpc/checkpoint_session_conversation")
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
        let backup = SupabaseBackup(defaults: try defaults(fixture.ownerID), client: sdk); await backup.configure(db); try approveCombinedServices(backup)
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
    private struct ResponseGate: Decodable {
        var waiting: Bool; var observedSessionRevision: Int?; var timedOut: Bool
    }
    private func responseGate(_ fixture: Fixture, action: String, day: String? = nil) async throws -> ResponseGate {
        var request = URLRequest(url: fixture.baseURL.appendingPathComponent("_journal_test_gate/" + action))
        if action != "status" {
            request.httpMethod = "POST"; request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: day.map { ["dayKey": $0] } ?? [:])
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try JSONDecoder().decode(ResponseGate.self, from: data)
    }
    func testPendingAndAcknowledgedPhoneCopiesDiscoverReviewedServerRepairWithoutStaleReplay() async throws {
        try await exerciseServerRecovery(modes: ["pending", "acknowledged", "recovered"])
    }
    func testLaterServerRepairRacingFreshReadAcceptanceIsRediscoveredAndRetainedAfterRelaunch() async throws {
        try await exerciseServerRecovery(modes: ["racing-pending", "racing-organized", "racing-recovered"])
    }
    private func exerciseServerRecovery(modes: [String]) async throws {
        let fixture = try fixture()
        for mode in modes {
            let racing = mode.hasPrefix("racing-")
            let loseReceipt = mode.hasSuffix("pending")
            let organized = mode == "acknowledged" || mode == "racing-organized"
            let recovered = mode.hasSuffix("recovered")
            let folder = try directory(), db = try database()
            let storageURL = folder.appending(path: "auth.json")
            let sdk = client(fixture, storageURL: storageURL); try await authorize(sdk, fixture: fixture)
            let defaults = try defaults(fixture.ownerID)
            let captureURL = folder.appending(path: "capture")
            let capture = ConversationTurnCapture(enabled: true, directory: captureURL)
            let backup = SupabaseBackup(defaults: defaults, client: sdk); backup.turnCapture = capture; await backup.configure(db); try approveCombinedServices(backup)
            var date = try XCTUnwrap(ISO8601DateFormatter().date(from: racing ? "1997-02-03T16:00:00Z" : "1998-02-03T16:00:00Z"))
            if racing {
                struct Key: Decodable { var record_key: String }
                let existing: [Key] = try await sdk.from("daily_conversations").select("record_key")
                    .eq("user_id", value: fixture.ownerID.uuidString).execute().value
                let used = Set(existing.map(\.record_key))
                var days = 0
                while used.contains(DateKeys.dayKey(for: date)), days < 1000 { date = date.addingTimeInterval(86400); days += 1 }
                guard days < 1000 else { throw SupabaseBackupError.configuration }
            }
            let talk = VoiceConversation(date: date); talk.isJournalSession = true; db.mainContext.insert(talk); try db.mainContext.save()
            let day = try VoiceConversationStore.resolveDayKey(for: talk, context: db.mainContext)
            capture.begin(id: talk.id, startedAt: date, dayKey: day)
            let voice = VoiceJournalCoordinator(recoveryDirectory: folder.appending(path: "recovery"), turnCapture: capture)
            voice.configure(context: db.mainContext, persistence: JournalPersistence())
            for (index, id) in ["a", "c"].enumerated() {
                let event = try LiveVoiceEvent(data: JSONSerialization.data(withJSONObject: ["type": "session.input_transcript.delta",
                    "event_id": id, "delta": "Again. ", "start_ms": index * 20, "end_ms": index * 20 + 5]), receivedAt: date.addingTimeInterval(Double(index) + 0.125))
                try voice.captureCaption(event, conversation: talk)
            }
            capture.finish(id: talk.id, confirmed: true, at: date.addingTimeInterval(10))
            talk.endedAt = date.addingTimeInterval(10); talk.closeConfirmed = true; talk.state = "readOnly"; talk.durationSeconds = 10
            try db.mainContext.save()
            struct Receipt: Decodable { var revision: Int }
            await capture.sync(owner: fixture.ownerID.uuidString, drainClosed: true) { request in
                let receipt: Receipt = try await sdk.rpc("checkpoint_daily_conversation", params: request).execute().value
                if loseReceipt { throw URLError(.networkConnectionLost) }
                return receipt.revision
            }
            XCTAssertEqual(capture.hasPending, loseReceipt)
            let original = try XCTUnwrap(capture.snapshots.first)
            let originalArchive = try Data(contentsOf: captureURL.appending(path: "outbox.json"))
            let originalRows = try SupabaseSnapshots.capture(db.mainContext)
            let firstAcks: [SupabaseBackup.Acknowledgement] = try await sdk.rpc("sync_journal_records", params: SupabaseBackup.Upload(records: originalRows)).execute().value
            let parentRevision = try XCTUnwrap(firstAcks.first { $0.table == "conversations" }?.revision)
            let late = TurnPiece(id: "b", speaker: "assistant", text: "Okay.", startMS: 10, endMS: 15,
                sequence: 2, receivedAt: date.addingTimeInterval(2.125))
            let legacyFragment = VoiceTranscriptFragment(conversation: talk, eventID: late.id, speaker: late.speaker,
                text: late.text, startMS: late.startMS, endMS: late.endMS, receivedAt: late.receivedAt)
            var metadata = ConversationBackup(talk); metadata.nextSequence = 3
            var parent = try SupabaseRecord.make("conversations", talk.id.uuidString, day: day, value: metadata)
            parent.expected_revision = parentRevision
            let fragment = try SupabaseRecord.make("transcript_fragments", legacyFragment.id,
                conversation: talk.id.uuidString, value: FragmentBackup(legacyFragment))
            let acks: [SupabaseBackup.Acknowledgement] = try await sdk.rpc("sync_journal_records", params: SupabaseBackup.Upload(records: [parent, fragment])).execute().value
            var repaired = original; repaired.revision += 1
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let raw = try encoder.encode(late)
            repaired.sourcePieces?[late.id] = String(decoding: raw, as: UTF8.self)
            repaired.sourceHashes[late.id] = SHA256.hash(data: raw).map { String(format: "%02x", $0) }.joined()
            let pieces = try XCTUnwrap(repaired.sourcePieces).values.map { try JSONDecoder().decode(TurnPiece.self, from: Data($0.utf8)) }
                .sorted { ($0.startMS ?? Double($0.sequence)) < ($1.startMS ?? Double($1.sequence)) }
            repaired.turns = pieces.map { piece in
                CapturedTurn(id: talk.id.uuidString + ":" + piece.id, sessionID: talk.id.uuidString, speaker: piece.speaker,
                    startMS: piece.startMS, endMS: piece.endMS, receivedAt: piece.receivedAt, text: piece.text,
                    sourceEventIDs: [piece.id], interrupted: false, completion: "session_closed", changedAtRevision: repaired.revision)
            }
            struct Parameters: Encodable { var session_payload: [String: AnyJSON]; var expected_revision: Int; var expected_legacy_revision: Int }
            let body = try SupabaseRecord.make("daily_conversations", day, value: repaired).payload
            let repairReceipt: Receipt = try await sdk.rpc("reconcile_daily_conversation_sources", params: Parameters(session_payload: body,
                expected_revision: original.revision, expected_legacy_revision: try XCTUnwrap(acks.first { $0.table == "conversations" }?.revision))).execute().value
            XCTAssertEqual(repairReceipt.revision, repaired.revision)
            let before = try await checkpointRequests(fixture)
            await backup.syncTurnCheckpoints()
            let inspectedCount = try await checkpointRequests(fixture)
            XCTAssertEqual(inspectedCount, before)
            let review = try XCTUnwrap(capture.recoveryRows.first)
            XCTAssertTrue(review.canAccept); XCTAssertEqual(review.newCaptionCount, 1)
            XCTAssertTrue(capture.hasServerRecoveryHold(sessionID: talk.id))
            let headsBefore = try await checkpointRequests(fixture, path: "/rest/v1/daily_conversations")
            await backup.syncTurnCheckpoints()
            let headsAfter = try await checkpointRequests(fixture, path: "/rest/v1/daily_conversations")
            XCTAssertEqual(headsAfter, headsBefore + 1, "An unchanged day only needs its lightweight revision head, not another transcript download")
            if recovered {
                talk.recoveredUserWords = "Chosen recovered words stay."; try db.mainContext.save()
            }
            if organized {
                talk.applied = true; talk.state = "saved"
                let entry = DailyEntry(date: talk.date); entry.journal = "Already organized words stay."
                db.mainContext.insert(entry); try db.mainContext.save()
            }
            var later: TurnSession?
            let accepted: UUID?
            if racing {
                _ = try await responseGate(fixture, action: "arm", day: day)
                let accepting = Task { await backup.acceptCloudConversationRecovery(review.id) }
                var gate = try await responseGate(fixture, action: "status")
                for _ in 0..<200 where !gate.waiting {
                    try await Task.sleep(for: .milliseconds(20))
                    gate = try await responseGate(fixture, action: "status")
                }
                guard gate.waiting, !gate.timedOut, gate.observedSessionRevision == repaired.revision else {
                    _ = try? await responseGate(fixture, action: "release")
                    _ = await accepting.value
                    XCTFail("Controlled fresh read did not capture the reviewed revision before server advancement")
                    return
                }
                do {
                    let fourth = TurnPiece(id: "d", speaker: "user", text: "Later. ", startMS: 40, endMS: 45,
                        sequence: 3, receivedAt: date.addingTimeInterval(4.125))
                    let model = VoiceTranscriptFragment(conversation: talk, eventID: fourth.id, speaker: fourth.speaker,
                        text: fourth.text, startMS: fourth.startMS, endMS: fourth.endMS, receivedAt: fourth.receivedAt)
                    model.sequence = 3
                    var nextMetadata = metadata; nextMetadata.nextSequence = 4
                    var nextParent = try SupabaseRecord.make("conversations", talk.id.uuidString, day: day, value: nextMetadata)
                    nextParent.expected_revision = try XCTUnwrap(acks.first { $0.table == "conversations" }?.revision)
                    let nextFragment = try SupabaseRecord.make("transcript_fragments", model.id,
                        conversation: talk.id.uuidString, value: FragmentBackup(model))
                    let nextAcks: [SupabaseBackup.Acknowledgement] = try await sdk.rpc("sync_journal_records",
                        params: SupabaseBackup.Upload(records: [nextParent, nextFragment])).execute().value
                    var advanced = repaired; advanced.revision += 1
                    let data = try encoder.encode(fourth)
                    advanced.sourcePieces?[fourth.id] = String(decoding: data, as: UTF8.self)
                    advanced.sourceHashes[fourth.id] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    let last = try XCTUnwrap(advanced.turns.indices.last)
                    XCTAssertEqual(advanced.turns[last].speaker, "user")
                    advanced.turns[last].text += fourth.text
                    advanced.turns[last].sourceEventIDs.append(fourth.id)
                    advanced.turns[last].endMS = fourth.endMS
                    advanced.turns[last].changedAtRevision = advanced.revision
                    let nextBody = try SupabaseRecord.make("daily_conversations", day, value: advanced).payload
                    let nextReceipt: Receipt = try await sdk.rpc("reconcile_daily_conversation_sources", params: Parameters(
                        session_payload: nextBody, expected_revision: repaired.revision,
                        expected_legacy_revision: try XCTUnwrap(nextAcks.first { $0.table == "conversations" }?.revision))).execute().value
                    XCTAssertEqual(nextReceipt.revision, advanced.revision)
                    later = advanced
                } catch {
                    _ = try? await responseGate(fixture, action: "release")
                    _ = await accepting.value
                    throw error
                }
                let released = try await responseGate(fixture, action: "release")
                XCTAssertFalse(released.timedOut, "A deadline auto-release would invalidate the controlled race")
                accepted = await accepting.value
                let finishedGate = try await responseGate(fixture, action: "status")
                XCTAssertFalse(finishedGate.timedOut)
                XCTAssertEqual(finishedGate.observedSessionRevision, repaired.revision)
            } else { accepted = await backup.acceptCloudConversationRecovery(review.id) }
            XCTAssertEqual(accepted, talk.id)
            voice.saveAcceptedCloudRecovery(sessionID: talk.id)
            XCTAssertEqual(capture.snapshots.first, repaired)
            XCTAssertEqual(capture.retainedPieces(for: talk.id)?.count, 3)
            XCTAssertFalse(capture.hasPending)
            XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), loseReceipt ? 3 : 2)
            XCTAssertEqual(capture.recoveryRows.first?.needsProjection, !loseReceipt)
            if organized { XCTAssertEqual(try db.mainContext.fetch(FetchDescriptor<DailyEntry>()).first?.journal, "Already organized words stay.") }
            if recovered { XCTAssertEqual(talk.recoveredUserWords, "Chosen recovered words stay.") }
            if let later {
                await backup.syncTurnCheckpoints()
                XCTAssertEqual(capture.snapshots.first, repaired, "Inspection does not silently switch the accepted lineage")
                XCTAssertEqual(capture.recoveryRows.first?.remoteRevision, later.revision)
                XCTAssertTrue(capture.recoveryRows.first?.canAccept == true)
                XCTAssertTrue(capture.hasServerRecoveryHold(sessionID: talk.id))
                voice.saveAcceptedCloudRecovery(sessionID: talk.id)
                XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()), loseReceipt ? 3 : 2)
                if organized { XCTAssertEqual(try db.mainContext.fetch(FetchDescriptor<DailyEntry>()).first?.journal, "Already organized words stay.") }
                if recovered { XCTAssertEqual(talk.recoveredUserWords, "Chosen recovered words stay.") }
            }
            let reopened = ConversationTurnCapture(enabled: true, directory: captureURL)
            XCTAssertNil(reopened.localError); XCTAssertEqual(reopened.snapshots.first, repaired); XCTAssertFalse(reopened.hasPending)
            let next = SupabaseBackup(defaults: defaults, client: client(fixture, storageURL: storageURL))
            next.turnCapture = reopened; await next.configure(db); try approveCombinedServices(next); await next.syncTurnCheckpoints()
            let after = try await checkpointRequests(fixture); XCTAssertEqual(after, before)
            XCTAssertEqual(reopened.snapshots.first, repaired)
            if let later {
                XCTAssertEqual(reopened.recoveryRows.first?.remoteRevision, later.revision)
                XCTAssertTrue(reopened.hasServerRecoveryHold(sessionID: talk.id))
                let archive = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: captureURL.appending(path: "outbox.json"))) as? [String: Any])
                let copies = try XCTUnwrap(((archive["records"] as? [[String: Any]])?.first)?["serverCopies"] as? [[String: Any]])
                let sessions = try copies.map { try JSONDecoder().decode(TurnSession.self, from: JSONSerialization.data(withJSONObject: try XCTUnwrap($0["session"]))) }
                XCTAssertTrue(sessions.contains(repaired)); XCTAssertTrue(sessions.contains(later))
            }
            // Recovery references are additional lineage; original source and retry facts are never rewritten.
            func record(_ data: Data) throws -> [String: Any] {
                let archive = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                return try XCTUnwrap((archive["records"] as? [[String: Any]])?.first)
            }
            let old = try record(originalArchive), current = try record(Data(contentsOf: captureURL.appending(path: "outbox.json")))
            for key in ["session", "pieces", "inFlight"] {
                let a = try JSONSerialization.data(withJSONObject: old[key] ?? NSNull(), options: [.sortedKeys, .fragmentsAllowed])
                let b = try JSONSerialization.data(withJSONObject: current[key] ?? NSNull(), options: [.sortedKeys, .fragmentsAllowed])
                XCTAssertEqual(a, b, key)
            }
            XCTAssertEqual(old["acknowledgedRevision"] as? Int, current["acknowledgedRevision"] as? Int)
        }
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
    func testManyCaptionsTwoSameDaySessionsStayCompactAcrossCheckpointsEndAndOfflineRestart() async throws {
        let fixture=try fixture(),folder=try directory(),db=try database(folder.appending(path:"two-sessions.store"))
        let sdk=client(fixture,storageURL:folder.appending(path:"two-sessions-auth.json"));try await authorize(sdk,fixture:fixture)
        let prefs=try defaults(fixture.ownerID),outbox=folder.appending(path:"two-session-capture")
        var capture=ConversationTurnCapture(enabled:true,directory:outbox)
        let backup=SupabaseBackup(defaults:prefs,client:sdk);backup.turnCapture=capture;await backup.configure(db); try approveCombinedServices(backup)
        let date=try XCTUnwrap(ISO8601DateFormatter().date(from:"2026-03-18T12:00:00Z"))
        let talk=VoiceConversation(date:date);talk.isJournalSession=true;db.mainContext.insert(talk);try db.mainContext.save()
        let day=try VoiceConversationStore.resolveDayKey(for:talk,context:db.mainContext)
        capture.begin(id:talk.id,startedAt:date,dayKey:day)
        let voice=VoiceJournalCoordinator(recoveryDirectory:folder.appending(path:"two-session-recovery"),turnCapture:capture)
        voice.configure(context:db.mainContext,persistence:JournalPersistence())
        func piece(_ id:String,_ text:String,_ speaker:String,_ start:Double)throws->LiveVoiceEvent {
            try LiveVoiceEvent(data:JSONSerialization.data(withJSONObject:["type":speaker=="user" ? "session.input_transcript.delta":"session.output_transcript.delta","event_id":id,"delta":text,"start_ms":start,"end_ms":start+50]),receivedAt:date)
        }
        func rows(_ table:String)async throws->[SupabaseBackup.RemoteRow] {
            try await sdk.from(table).select("record_key,day_key,conversation_key,payload,revision").eq("user_id",value:fixture.ownerID.uuidString).eq("day_key",value:day).execute().value
        }
        for i in 0..<40 {try voice.captureCaption(piece("provider-caption-\(i)","word\(i) ","user",Double(i)*100),conversation:talk)}
        await backup.syncTurnCheckpoints(drainClosed:false)
        let active=try await rows("session_conversations");XCTAssertEqual(active.count,1)
        XCTAssertEqual(try SupabaseRecord(table:"session_conversations",record_key:active[0].record_key,payload:active[0].payload).decode(StoredConversation.self).state,"capturing")
        for i in 40..<120 {try voice.captureCaption(piece("provider-caption-\(i)",i==41 || i==42 ? "Again. ":"word\(i) ",i<60 ? "assistant":"user",Double(i)*100),conversation:talk)}
        try voice.captureCaption(piece("provider-caption-late","Late earlier words. ","user",50),conversation:talk)
        await voice.closed(confirmed:true,conversation:talk);await backup.syncTurnCheckpoints()
        let first=StoredConversation(try XCTUnwrap(capture.snapshots.first))
        XCTAssertEqual(first.state,"ended");XCTAssertFalse(capture.hasPending)
        let ended=try await rows("session_conversations");XCTAssertEqual(ended.count,1);XCTAssertGreaterThan(ended[0].revision,active[0].revision)
        XCTAssertEqual(try SupabaseRecord(table:"session_conversations",record_key:ended[0].record_key,payload:ended[0].payload).decode(SessionTranscript.self),SessionTranscript(session:try XCTUnwrap(capture.snapshots.first)))
        let second=VoiceConversation(date:date.addingTimeInterval(3600));second.isJournalSession=true;db.mainContext.insert(second);try db.mainContext.save()
        capture.begin(id:second.id,startedAt:second.startedAt,dayKey:day);try capture.setUploadsPaused(true)
        for i in 0..<70 {try voice.captureCaption(piece("provider-offline-\(i)","offline\(i) ",i<30 ? "user":"assistant",Double(i)*100),conversation:second)}
        await backup.syncTurnCheckpoints();let whileOffline=try await rows("session_conversations");XCTAssertEqual(whileOffline.count,1)
        // Simulated process restart while offline keeps exact local caption evidence and marks incomplete capture honestly.
        capture=ConversationTurnCapture(enabled:true,directory:outbox);backup.turnCapture=capture
        XCTAssertTrue(capture.uploadsPaused);XCTAssertEqual(capture.snapshots.first{$0.conversationID==second.id.uuidString}?.state,"interrupted")
        try capture.setUploadsPaused(false);await backup.syncTurnCheckpoints()
        XCTAssertNil(capture.syncError); XCTAssertFalse(capture.hasPending)
        let final=try await rows("session_conversations");XCTAssertEqual(final.count,2)
        for row in final {
            let source=try SupabaseRecord(table:"session_conversations",record_key:row.record_key,payload:row.payload).decode(StoredConversation.self)
            XCTAssertEqual(source.transcriptPackage,SessionTranscript(session:try XCTUnwrap(capture.snapshots.first{$0.conversationID.lowercased()==row.record_key})))
            let json=String(decoding:try JSONEncoder().encode(source),as:UTF8.self)
            for forbidden in ["provider-caption","provider-offline","fragmentIDs","sourceEventIDs","sourcePieces","sourceHashes"] {XCTAssertFalse(json.contains(forbidden),forbidden)}
        }
        XCTAssertTrue(first.turns.map(\.text).joined().contains("Again. Again."))
        let revisions=Dictionary(uniqueKeysWithValues:final.map{($0.record_key,$0.revision)})
        await backup.syncTurnCheckpoints();let replay=try await rows("session_conversations")
        XCTAssertEqual(Dictionary(uniqueKeysWithValues:replay.map{($0.record_key,$0.revision)}),revisions)
        let daily=try await rows("daily_conversations");XCTAssertTrue(daily.isEmpty)
        for table in ["transcript_fragments","conversations"] {
            let empty:[SupabaseBackup.RemoteRow]=try await sdk.from(table).select("record_key,day_key,conversation_key,payload,revision")
                .eq("user_id",value:fixture.ownerID.uuidString)
                .in(table=="conversations" ? "record_key":"conversation_key",values:[talk.id.uuidString,second.id.uuidString]).execute().value
            XCTAssertTrue(empty.isEmpty,table) // Fragment day_key may be NULL; check session identity instead.
        }
        let memory=try await backup.readDayMemory(day);XCTAssertTrue(memory.sources().0.contains{$0.text.contains("Late earlier words.")})
        let contract=try await backup.readJournal(.day(day))
        XCTAssertEqual(Set(contract.sessions.map(\.id)),Set([talk.id.uuidString,second.id.uuidString]))
        let selected=try await backup.readJournal(.session(talk.id))
        XCTAssertEqual(selected.sessions.count,1)
        XCTAssertEqual(selected.sessions[0].turns.map(\.text),first.turns.map(\.text))
        XCTAssertTrue(selected.localPendingState.contains("unknown"))
        do { _ = try await backup.readJournal(.session(UUID())); XCTFail("Missing source accepted") }
        catch { XCTAssertTrue(error.localizedDescription.contains("No saved addressable session")) }
        let restore=try database(folder.appending(path:"two-session-restored.store"))
        let documents=final.map{SupabaseRecord(table:"session_conversations",record_key:$0.record_key,day_key:$0.day_key,conversation_key:$0.conversation_key,payload:$0.payload,expected_revision:$0.revision)}
        try SupabaseSnapshots.restore(documents,container:restore)
        XCTAssertEqual(try restore.mainContext.fetchCount(FetchDescriptor<VoiceConversation>()),2)
        let restored=try restore.mainContext.fetch(FetchDescriptor<VoiceTranscriptFragment>()).sorted{$0.sequence<$1.sequence}
        XCTAssertEqual(restored.filter{$0.conversationID==talk.id}.map(\.text),first.turns.map(\.text))
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceTranscriptFragment>()),191)
    }

}
