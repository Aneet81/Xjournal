import Foundation
import Supabase
import SwiftData
import XCTest
@testable import MirrorJournal

private final class PrivacyAuthStorage: AuthLocalStorage, @unchecked Sendable {
    private let lock=NSLock()
    private var values:[String:Data]=[:]
    private var storageUnavailable = false
    var unavailable: Bool {
        get { lock.lock(); defer { lock.unlock() }; return storageUnavailable }
        set { lock.lock(); defer { lock.unlock() }; storageUnavailable = newValue }
    }
    func store(key:String,value:Data) throws { lock.lock(); defer { lock.unlock() }; values[key]=value }
    func retrieve(key:String) throws -> Data? { lock.lock(); defer { lock.unlock() }; if storageUnavailable { throw NSError(domain: NSOSStatusErrorDomain, code: -25308) }; return values[key] }
    func remove(key:String) throws { lock.lock(); defer { lock.unlock() }; values[key]=nil }
}
private final class PrivacyHTTP: URLProtocol {
    private static let pendingLock=NSLock()
    private static var pending:PrivacyHTTP?
    private static var pendingRefresh:PrivacyHTTP?
    private static var pendingCheckpoint:PrivacyHTTP?
    private static var pendingLogout:PrivacyHTTP?
    static var zoneWrites: [[String: String]] = []
    static var lastZoneURL: URL?
    static var competingZoneRow: [String: Any]?
    static var failZoneUpdate = false
    static var loseZoneAcknowledgment = false
    static var holdZoneUpdate = false
    private static var pendingZoneUpdate: PrivacyHTTP?
    private static var zoneReply: [[String: Any]] = []
    static var zoneUpdatePending: Bool { pendingLock.lock(); defer { pendingLock.unlock() }; return pendingZoneUpdate != nil }
    static func releaseZoneUpdate() {
        pendingLock.lock(); let held = pendingZoneUpdate; let reply = zoneReply; pendingZoneUpdate = nil; pendingLock.unlock()
        held?.respond(reply)
    }
    static var layoutWrites = 0
    static var layoutRows: [[String: Any]] = []
    static var scheduleEnableRequests: [Bool] = []
    static var holdScheduleSave = false
    private static var pendingScheduleSave: PrivacyHTTP?
    private static var savedScheduleReply: [String: Any] = [:]
    static var scheduleSavePending: Bool { pendingLock.lock(); defer { pendingLock.unlock() }; return pendingScheduleSave != nil }
    static func releaseScheduleSave() {
        pendingLock.lock(); let held = pendingScheduleSave; let reply = savedScheduleReply; pendingScheduleSave = nil; pendingLock.unlock()
        held?.respond(reply)
    }
    static var failScheduleSave = false
    static var holdSchedule = false
    private static var pendingSchedule: PrivacyHTTP?
    private static var heldSchedule: [[String: Any]] = []
    static var scheduleRows: [[String: Any]] = []
    static var schedulePending: Bool { pendingLock.lock(); defer { pendingLock.unlock() }; return pendingSchedule != nil }
    static func releaseSchedule() {
        pendingLock.lock(); let held = pendingSchedule; let rows = heldSchedule; pendingSchedule = nil; pendingLock.unlock()
        held?.respond(rows)
    }
    static var holdLogout=false
    static var logoutPending:Bool {pendingLock.lock();defer {pendingLock.unlock()};return pendingLogout != nil}
    static func releaseLogout(fail:Bool=false) {pendingLock.lock();let held=pendingLogout;pendingLogout=nil;pendingLock.unlock();if fail {held?.respond(["code":"validation_failed","message":"Synthetic logout rejected"],status:422)}else{held?.respond([:])}}
    static var retirementIDs:[String]=[]
    static var holdRefresh=false
    static var holdCheckpoint=false
    static var checkpointRevision=0
    static var refreshPending:Bool { pendingLock.lock();defer { pendingLock.unlock() };return pendingRefresh != nil }
    static var checkpointPending:Bool { pendingLock.lock();defer { pendingLock.unlock() };return pendingCheckpoint != nil }
    static func releaseRefresh() {
        pendingLock.lock();let held=pendingRefresh;pendingRefresh=nil;pendingLock.unlock()
        held?.respond(refreshResponse)
    }
    static func releaseCheckpoint() {
        pendingLock.lock();let held=pendingCheckpoint;pendingCheckpoint=nil;pendingLock.unlock()
        held?.respondCheckpoint()
    }
    private static var refreshResponse:[String:Any]=[:]
    static var holdUpload=false
    static var uploadAck:[[String:Any]]=[]
    static var uploadPending:Bool { pendingLock.lock(); defer { pendingLock.unlock() }; return pending != nil }
    static func releaseUpload() {
        pendingLock.lock(); let request=pending; pending=nil; pendingLock.unlock()
        request?.respond(uploadAck)
    }
    static var verificationResponse: [String: Any]?
    static var owner=UUID()
    static var calls:[String]=[]
    static var lastJournalURL: URL?
    static var journalRows:[[String:Any]]=[]
    override class func canInit(with request:URLRequest)->Bool { true }
    override class func canonicalRequest(for request:URLRequest)->URLRequest { request }
    override func startLoading() {
        let path=request.url!.path
        Self.calls.append(path)
        if path.hasSuffix("/verify"), let value = Self.verificationResponse { respond(value); return }
        if path.hasSuffix("/personal_layouts") {
            if request.httpMethod != "GET" {
                Self.layoutWrites += 1
                let body = request.httpBody ?? request.httpBodyStream.map { stream -> Data in
                    stream.open(); defer { stream.close() }; var data = Data(); var bytes = [UInt8](repeating: 0, count: 1024)
                    while stream.hasBytesAvailable { let count = stream.read(&bytes, maxLength: bytes.count); if count <= 0 { break }; data.append(contentsOf: bytes.prefix(count)) }; return data
                } ?? Data()
                if let current = Self.layoutRows.first,
                   let changes = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                    Self.layoutRows = [current.merging(changes) { _, changed in changed }]
                }
            }
            respond(Self.layoutRows); return
        }
        if path.hasSuffix("/logout"), Self.holdLogout {
            Self.pendingLock.lock(); Self.pendingLogout = self; Self.pendingLock.unlock(); return
        }
        if path.hasSuffix("/hwmt_backend_settings"), request.httpMethod == "PATCH" {
            let body = request.httpBody ?? request.httpBodyStream.map { stream -> Data in
                stream.open(); defer { stream.close() }; var data = Data(); var bytes = [UInt8](repeating:0,count:1024)
                while stream.hasBytesAvailable { let count = stream.read(&bytes,maxLength:bytes.count); if count <= 0 { break }; data.append(contentsOf:bytes.prefix(count)) }; return data
            } ?? Data()
            let changes = (try? JSONSerialization.jsonObject(with: body)) as? [String: String] ?? [:]
            Self.zoneWrites.append(changes); Self.lastZoneURL = request.url
            if Self.failZoneUpdate { respond(["message":"Synthetic offline zone update"], status:503); return }
            let query = URLComponents(url:request.url!,resolvingAgainstBaseURL:false)?.queryItems ?? []
            let zone = query.first { $0.name == "time_zone" }?.value
            let stamp = query.first { $0.name == "updated_at" }?.value
            if let competing = Self.competingZoneRow { Self.scheduleRows = [competing]; Self.competingZoneRow = nil }
            var result: [[String: Any]] = []
            if var row = Self.scheduleRows.first, zone == "eq." + (row["time_zone"] as? String ?? ""),
               stamp == "eq." + (row["updated_at"] as? String ?? "") {
                changes.forEach { row[$0.key] = $0.value }; Self.scheduleRows = [row]; result = [row]
            }
            if Self.loseZoneAcknowledgment { respond(["message":"Synthetic lost zone acknowledgment"],status:503); return }
            if Self.holdZoneUpdate {
                Self.pendingLock.lock(); Self.pendingZoneUpdate = self; Self.zoneReply = result; Self.pendingLock.unlock(); return
            }
            respond(result); return
        }
        if path.hasSuffix("/hwmt_backend_settings") {
            if Self.holdSchedule {
                Self.pendingLock.lock(); Self.pendingSchedule = self; Self.heldSchedule = Self.scheduleRows; Self.pendingLock.unlock(); return
            }
            respond(Self.scheduleRows); return
        }
        if path.hasSuffix("/prepare_journal_recovery") {
            let saved: [String: Any] = ["enabled":false,"managed":false,"local_recovery_pending":true,"minute_of_day":1439,"time_zone":"UTC","word_threshold":1200,"first_day":"2026-11-28","ai_consent_version":1,"ai_consent_at":"2026-11-28T00:00:00Z","ai_consent_id":"77777777-7777-4777-8777-777777777777"]
            Self.scheduleRows = [saved]; respond(saved); return
        }
        if path.hasSuffix("/complete_journal_recovery") {
            var saved = Self.scheduleRows.first ?? [:]
            saved["enabled"] = true; saved["managed"] = true; saved["local_recovery_pending"] = false
            Self.scheduleRows = [saved]
            if Self.holdScheduleSave {
                Self.pendingLock.lock(); Self.pendingScheduleSave = self; Self.savedScheduleReply = saved; Self.pendingLock.unlock(); return
            }
            respond(saved); return
        }
        if path.hasSuffix("/set_hwmt_schedule_consent") {
            if Self.failScheduleSave { respond(["message":"Synthetic offline failure"], status:503); return }
            let body = request.httpBody ?? request.httpBodyStream.map { stream -> Data in
                stream.open(); defer { stream.close() }; var data = Data(); var bytes = [UInt8](repeating:0,count:1024)
                while stream.hasBytesAvailable { let count = stream.read(&bytes,maxLength:bytes.count); if count <= 0 { break }; data.append(contentsOf:bytes.prefix(count)) }; return data
            } ?? Data()
            let params = (try? JSONSerialization.jsonObject(with:body)) as? [String:Any] ?? [:]
            let enabled = params["p_enabled"] as? Bool ?? false
            Self.scheduleEnableRequests.append(enabled)
            var saved: [String: Any] = ["enabled":enabled,"managed":true,"minute_of_day":params["p_minute"] ?? 1320,"time_zone":"America/New_York","word_threshold":1200,"first_day":"2026-11-09"]
            if enabled { saved["ai_consent_version"] = 1; saved["ai_consent_at"] = "2026-11-26T12:00:00Z"; saved["ai_consent_id"] = UUID().uuidString }
            if !enabled && Self.scheduleRows.first?["local_recovery_pending"] as? Bool == true {
                saved["managed"] = false; saved["local_recovery_pending"] = false
            }
            Self.scheduleRows = [saved]
            if Self.holdScheduleSave {
                Self.pendingLock.lock(); Self.pendingScheduleSave = self; Self.savedScheduleReply = saved; Self.pendingLock.unlock(); return
            }
            respond(saved); return
        }
        if path.hasSuffix("/journal_entries") { Self.lastJournalURL = request.url }
        if path.hasSuffix("sync_journal_records"), Self.holdUpload {
            Self.pendingLock.lock(); Self.pending=self; Self.pendingLock.unlock(); return
        }
        if path.hasSuffix("/logout"), Self.holdLogout {Self.pendingLock.lock();Self.pendingLogout=self;Self.pendingLock.unlock();return}
        if path.hasSuffix("/token"), Self.holdRefresh {
            let user:[String:Any] = ["id":Self.owner.uuidString,"aud":"authenticated","role":"authenticated","email":"synthetic@example.invalid","app_metadata":[:],"user_metadata":[:],"created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z"]
            let jwt=try! JSONSerialization.data(withJSONObject:["sub":Self.owner.uuidString,"exp":Date.now.timeIntervalSince1970+3600])
            let token="eyJhbGciOiJub25lIn0." + jwt.base64EncodedString().replacingOccurrences(of:"=",with:"").replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_") + ".synthetic"
            Self.pendingLock.lock()
            Self.refreshResponse=["access_token":token,"token_type":"bearer","expires_in":3600,"expires_at":Date.now.timeIntervalSince1970+3600,"refresh_token":"refreshed-synthetic","user":user]
            Self.pendingRefresh=self;Self.pendingLock.unlock();return
        }
        if path.hasSuffix("checkpoint_session_conversation") {
            if Self.holdCheckpoint { Self.pendingLock.lock();Self.pendingCheckpoint=self;Self.pendingLock.unlock();return }
            respondCheckpoint();return
        }
        let value:Any
        if path.hasSuffix("/user") {
            value=["id":Self.owner.uuidString,"aud":"authenticated","role":"authenticated","email":"synthetic@example.invalid","app_metadata":[:],"user_metadata":[:],"created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z"] as [String:Any]
        } else if path.hasSuffix("is_journal_owner") { value=true }
        else if path.hasSuffix("retired_voice_session_ids") { value=Self.retirementIDs }
        else if path.hasSuffix("journal_entries") { value=Self.journalRows }
        else { value=[] }
        respond(value)
    }
    private func respondCheckpoint() {
        var data = request.httpBody
        if data == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var bytes = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                bytes.append(contentsOf: buffer.prefix(count))
            }
            data = bytes
        }
        let object = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let payload = object?["session_payload"] as? [String: Any]
        respond(["revision": Self.checkpointRevision, "conversationID": payload?["conversationID"] as? String ?? "missing"])
    }
    private func respond(_ value:Any,status:Int=200) {
        let data=try! JSONSerialization.data(withJSONObject:value,options:.fragmentsAllowed)
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:nil,headerFields:["Content-Type":"application/json"])!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}
@MainActor final class BackupOwnerPrivacyTests:XCTestCase {
    private func session(_ client:SupabaseClient,owner:UUID,expiresIn:Double = 3600) async throws {
        PrivacyHTTP.owner=owner
        let body=try JSONSerialization.data(withJSONObject:["sub":owner.uuidString,"exp":Date.now.timeIntervalSince1970+expiresIn])
        let token="eyJhbGciOiJub25lIn0." + body.base64EncodedString().replacingOccurrences(of:"=",with:"").replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_") + ".synthetic"
        _ = try await client.auth.setSession(accessToken:token,refreshToken:"synthetic")
    }

    private func explicitLogin(_ backup: SupabaseBackup, client: SupabaseClient, owner: UUID) async throws {
        try await session(client, owner: owner)
        let encoder = JSONEncoder(); encoder.keyEncodingStrategy = .convertToSnakeCase; encoder.dateEncodingStrategy = .iso8601
        PrivacyHTTP.verificationResponse = try JSONSerialization.jsonObject(with: encoder.encode(try await client.auth.session)) as? [String: Any]
        await backup.verifyCode("synthetic", email: "synthetic@example.invalid")
    }

    @discardableResult private func approveCombinedServices(_ backup: SupabaseBackup) throws -> AISharingConsent {
        let folder = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at:folder) }
        let consent = AISharingConsent(url:folder.appending(path:"consent.json"))
        backup.aiSharingConsent = consent
        try consent.choose(true,journalServices:true)
        return consent
    }

    private func fixture(diagnostics:AppDiagnostics = .shared) async throws -> (SupabaseClient,SupabaseBackup,ModelContainer,UserDefaults,URLSession,UUID) {
        PrivacyHTTP.zoneWrites = []; PrivacyHTTP.lastZoneURL = nil; PrivacyHTTP.competingZoneRow = nil
        PrivacyHTTP.failZoneUpdate = false; PrivacyHTTP.loseZoneAcknowledgment = false
        PrivacyHTTP.holdZoneUpdate = false; PrivacyHTTP.releaseZoneUpdate()
        PrivacyHTTP.holdSchedule = false; PrivacyHTTP.releaseSchedule(); PrivacyHTTP.scheduleRows = []
        PrivacyHTTP.scheduleEnableRequests = []; PrivacyHTTP.layoutWrites = 0; PrivacyHTTP.layoutRows = []
        PrivacyHTTP.retirementIDs=[]; PrivacyHTTP.holdLogout=false; PrivacyHTTP.releaseLogout()
        PrivacyHTTP.verificationResponse=nil
        PrivacyHTTP.calls=[]; PrivacyHTTP.holdUpload=false; PrivacyHTTP.uploadAck=[]; PrivacyHTTP.holdRefresh=false;PrivacyHTTP.holdCheckpoint=false
        let config=URLSessionConfiguration.ephemeral; config.protocolClasses=[PrivacyHTTP.self]
        let transport=URLSession(configuration:config)
        let client=SupabaseClient(supabaseURL:URL(string:"https://privacy-fixture.invalid")!,supabaseKey:"synthetic",options:.init(auth:.init(storage:PrivacyAuthStorage(),autoRefreshToken:false,emitLocalSessionAsInitialSession:true),global:.init(session:transport)))
        let defaults=try XCTUnwrap(UserDefaults(suiteName:"privacy-"+UUID().uuidString))
        let db=try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        let source=DailyEntry(date:.now); source.journal="Synthetic owner A cloud journal."
        let record=try SupabaseRecord.make("journal_entries",source.dayKey,day:source.dayKey,value:JournalBackup(source))
        let payload=try JSONSerialization.jsonObject(with:JSONEncoder().encode(record.payload))
        PrivacyHTTP.journalRows=[["record_key":source.dayKey,"day_key":source.dayKey,"payload":payload,"revision":1]]
        let owner=UUID(); try await session(client,owner:owner)
        let backup=SupabaseBackup(defaults:defaults,client:client,diagnostics:diagnostics); await backup.configure(db)
        try approveCombinedServices(backup)
        return (client,backup,db,defaults,transport,owner)
    }
    private func travelSchedule(enabled: Bool = true) -> [String: Any] {
        var row: [String: Any] = ["enabled":enabled,"managed":true,"minute_of_day":1320,
            "time_zone":"America/New_York","word_threshold":1500,"first_day":"2026-11-09",
            "updated_at":"2026-11-26T12:00:00.123456+00:00"]
        if enabled {
            row["ai_consent_version"] = 1; row["ai_consent_at"] = "2026-11-26T12:00:00Z"
            row["ai_consent_id"] = "77777777-7777-4777-8777-777777777777"
        }
        return row
    }
    func testTravelUpdatesOnlyZoneAndKeepsChosenClockConsentAndPausedState() async throws {
        let (_,backup,db,_,transport,owner) = try await fixture()
        defer { transport.invalidateAndCancel(); withExtendedLifetime(db) {} }
        for enabled in [true,false] {
            let original = travelSchedule(enabled:enabled); PrivacyHTTP.scheduleRows = [original]
            backup.hwmtCurrentTimeZone = { "America/Los_Angeles" }
            await backup.refreshHWMTBackend()
            XCTAssertEqual(backup.hwmtSchedule?.time_zone,"America/Los_Angeles")
            XCTAssertEqual(backup.hwmtSchedule?.minute_of_day,1320)
            XCTAssertEqual(backup.hwmtSchedule?.enabled,enabled)
            XCTAssertEqual(backup.hwmtSchedule?.word_threshold,1500)
            XCTAssertEqual(backup.hwmtSchedule?.first_day,"2026-11-09")
            XCTAssertEqual(backup.hwmtSchedule?.ai_consent_id,original["ai_consent_id"] as? String)
            XCTAssertEqual(Set(PrivacyHTTP.zoneWrites.last!.keys),["time_zone","updated_at"])
            let query = URLComponents(url:try XCTUnwrap(PrivacyHTTP.lastZoneURL),resolvingAgainstBaseURL:false)?.queryItems ?? []
            XCTAssertEqual(query.first {$0.name == "user_id"}?.value,"eq." + owner.uuidString)
            XCTAssertEqual(query.first {$0.name == "updated_at"}?.value,"eq." + (original["updated_at"] as! String))
            let count = PrivacyHTTP.zoneWrites.count
            await backup.refreshHWMTBackend(); XCTAssertEqual(PrivacyHTTP.zoneWrites.count,count)
        }
        XCTAssertFalse(PrivacyHTTP.calls.contains { $0.hasSuffix("set_hwmt_schedule_consent") })
    }
    func testTravelOfflineAndLostAcknowledgmentRetryWithoutReenablingOrDuplicating() async throws {
        let (_,backup,db,_,transport,_) = try await fixture()
        defer { transport.invalidateAndCancel(); withExtendedLifetime(db) {} }
        PrivacyHTTP.scheduleRows = [travelSchedule()]; backup.hwmtCurrentTimeZone = {"Asia/Kathmandu"}
        PrivacyHTTP.failZoneUpdate = true; await backup.refreshHWMTBackend()
        XCTAssertEqual(PrivacyHTTP.scheduleRows.first?["time_zone"] as? String,"America/New_York")
        PrivacyHTTP.failZoneUpdate = false; PrivacyHTTP.loseZoneAcknowledgment = true
        await backup.refreshHWMTBackend()
        XCTAssertEqual(PrivacyHTTP.scheduleRows.first?["time_zone"] as? String,"Asia/Kathmandu")
        let writes = PrivacyHTTP.zoneWrites.count; PrivacyHTTP.loseZoneAcknowledgment = false
        await backup.refreshHWMTBackend()
        XCTAssertEqual(backup.hwmtSchedule?.time_zone,"Asia/Kathmandu")
        XCTAssertEqual(PrivacyHTTP.zoneWrites.count,writes)
        XCTAssertEqual(backup.hwmtSchedule?.minute_of_day,1320)
    }
    func testTravelMissingScheduleSameZoneAndDeniedConsentNeverWrite() async throws {
        let (_,backup,db,_,transport,_) = try await fixture()
        defer { transport.invalidateAndCancel(); withExtendedLifetime(db) {} }
        backup.hwmtCurrentTimeZone = {"America/New_York"}; PrivacyHTTP.scheduleRows = [travelSchedule()]
        await backup.refreshHWMTBackend(); XCTAssertTrue(PrivacyHTTP.zoneWrites.isEmpty)
        PrivacyHTTP.scheduleRows = []; await backup.refreshHWMTBackend(); XCTAssertTrue(PrivacyHTTP.zoneWrites.isEmpty)
        PrivacyHTTP.scheduleRows = [travelSchedule()]; backup.hwmtCurrentTimeZone = {"Europe/London"}
        try backup.aiSharingConsent?.choose(false)
        await backup.refreshHWMTBackend(); XCTAssertTrue(PrivacyHTTP.zoneWrites.isEmpty)
    }
    func testOrdinaryBackgroundSyncReportsTravelWithoutOpeningScheduleSettings() async throws {
        let (_,backup,db,_,transport,_) = try await fixture()
        defer { transport.invalidateAndCancel(); withExtendedLifetime(db) {} }
        PrivacyHTTP.scheduleRows = [travelSchedule()]; backup.hwmtCurrentTimeZone = {"Asia/Kathmandu"}
        await backup.sync(scope:.background)
        XCTAssertEqual(backup.hwmtSchedule?.time_zone,"Asia/Kathmandu")
        XCTAssertEqual(backup.hwmtSchedule?.minute_of_day,1320)
        XCTAssertEqual(PrivacyHTTP.zoneWrites.count,1)
        XCTAssertFalse(PrivacyHTTP.calls.contains { $0.hasSuffix("set_hwmt_schedule_consent") })
    }

    func testTravelConditionalUpdateCannotUndoAConcurrentChosenTimeChange() async throws {
        let (_,backup,db,_,transport,_) = try await fixture()
        defer { transport.invalidateAndCancel(); withExtendedLifetime(db) {} }
        PrivacyHTTP.scheduleRows = [travelSchedule()]; backup.hwmtCurrentTimeZone = {"Asia/Kathmandu"}
        var competing = travelSchedule(); competing["minute_of_day"] = 1275
        competing["updated_at"] = "2026-11-26T12:01:00.000001+00:00"
        PrivacyHTTP.competingZoneRow = competing
        await backup.refreshHWMTBackend()
        XCTAssertEqual(PrivacyHTTP.scheduleRows.first?["minute_of_day"] as? Int,1275)
        XCTAssertEqual(PrivacyHTTP.scheduleRows.first?["time_zone"] as? String,"America/New_York")
        await backup.refreshHWMTBackend()
        XCTAssertEqual(backup.hwmtSchedule?.minute_of_day,1275)
        XCTAssertEqual(backup.hwmtSchedule?.time_zone,"Asia/Kathmandu")
    }
    func testTravelSDKAccountSwitchDiscardsHeldZoneReply() async throws {
        let (client,backup,db,_,transport,_) = try await fixture()
        defer { PrivacyHTTP.holdZoneUpdate = false; PrivacyHTTP.releaseZoneUpdate(); transport.invalidateAndCancel(); withExtendedLifetime(db) {} }
        PrivacyHTTP.scheduleRows = [travelSchedule()]; backup.hwmtCurrentTimeZone = {"Europe/London"}
        PrivacyHTTP.holdZoneUpdate = true
        let read = Task { await backup.refreshHWMTBackend() }
        try await waitFor { PrivacyHTTP.zoneUpdatePending }
        try await session(client,owner:UUID())
        PrivacyHTTP.releaseZoneUpdate(); await read.value
        XCTAssertFalse(backup.signedIn)
        XCTAssertNil(backup.hwmtSchedule)
        XCTAssertFalse(PrivacyHTTP.scheduleEnableRequests.contains(true))
    }

    func testTravelLateReplyCannotRestoreConsentOrOverwriteNewSchedule() async throws {
        let (_,backup,db,_,transport,_) = try await fixture()
        defer { PrivacyHTTP.holdZoneUpdate = false; PrivacyHTTP.releaseZoneUpdate(); transport.invalidateAndCancel(); withExtendedLifetime(db) {} }
        PrivacyHTTP.scheduleRows = [travelSchedule()]; backup.hwmtCurrentTimeZone = {"Europe/London"}
        PrivacyHTTP.holdZoneUpdate = true
        let read = Task { await backup.refreshHWMTBackend() }
        try await waitFor { PrivacyHTTP.zoneUpdatePending }
        try backup.aiSharingConsent?.choose(false)
        let stop = Task { await backup.stopJournalAI() }
        try await waitFor { backup.hwmtSchedule?.enabled == false }
        PrivacyHTTP.releaseZoneUpdate(); await read.value; _ = await stop.value
        XCTAssertFalse(backup.aiSharingConsent?.journalServicesAccepted == true)
        XCTAssertEqual(backup.hwmtSchedule?.enabled,false)
        XCTAssertEqual(PrivacyHTTP.scheduleEnableRequests,[false])
    }

    func testLocalJournalAccessUsesSameAccountCacheAndPersistentSignOut() async throws {
        let (client, backup, db, defaults, transport, owner) = try await fixture()
        defer { transport.invalidateAndCancel() }
        XCTAssertEqual(backup.journalAccessScope, "account:" + owner.uuidString)
        defaults.removeObject(forKey: "supabase.localOwner")
        let cold = SupabaseBackup(defaults: defaults, client: client)
        XCTAssertNil(cold.journalAccessScope)
        defaults.set(owner.uuidString, forKey: "supabase.localOwner")
        XCTAssertEqual(cold.journalAccessScope, "account:" + owner.uuidString)
        defaults.set(UUID().uuidString, forKey: "supabase.localOwner")
        XCTAssertNil(cold.journalAccessScope)
        defaults.set(owner.uuidString, forKey: "supabase.localOwner")
        let entry = DailyEntry(date: .now); entry.journal = "Synthetic retained local-only entry."
        db.mainContext.insert(entry); try db.mainContext.save()
        await backup.signOut()
        XCTAssertNil(backup.journalAccessScope)
        XCTAssertNil(SupabaseBackup(defaults: defaults, client: client).journalAccessScope)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 1)
        XCTAssertEqual(entry.journal, "Synthetic retained local-only entry.")
    }

    func testFirstSignInBindsBeforeBackupAndAnotherAccountCannotReadLocalOnlyJournal() async throws {
        let (client, backup, db, defaults, transport, owner) = try await fixture()
        defer { transport.invalidateAndCancel() }
        XCTAssertEqual(defaults.string(forKey: "supabase.localOwner"), owner.uuidString)
        XCTAssertFalse(backup.enabled)
        let entry = DailyEntry(date: .now); entry.journal = "Only account A owns this synthetic entry."
        db.mainContext.insert(entry); try db.mainContext.save()
        await backup.signOut()
        try await session(client, owner: UUID())
        let encoder = JSONEncoder(); encoder.keyEncodingStrategy = .convertToSnakeCase; encoder.dateEncodingStrategy = .iso8601
        PrivacyHTTP.verificationResponse = try JSONSerialization.jsonObject(with: encoder.encode(try await client.auth.session)) as? [String: Any]
        let membershipChecks = PrivacyHTTP.calls.filter { $0.hasSuffix("is_journal_owner") }.count
        let other = SupabaseBackup(defaults: defaults, client: client)
        await other.verifyCode("synthetic", email: "synthetic@example.invalid")
        XCTAssertGreaterThan(PrivacyHTTP.calls.filter { $0.hasSuffix("is_journal_owner") }.count, membershipChecks)
        XCTAssertFalse(other.signedIn)
        XCTAssertNil(other.journalAccessScope)
        XCTAssertFalse(other.enabled)
        XCTAssertEqual(defaults.string(forKey: "supabase.localOwner"), owner.uuidString)
        XCTAssertEqual(entry.journal, "Only account A owns this synthetic entry.")
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 1)
    }

    func testSignOutDuringColdSDKRefreshCannotRestoreAccountAuthority() async throws {
        let (client, _, db, defaults, transport, owner) = try await fixture()
        defer { PrivacyHTTP.holdRefresh = false; PrivacyHTTP.releaseRefresh(); transport.invalidateAndCancel() }
        try await session(client, owner: owner, expiresIn: 10)
        PrivacyHTTP.holdRefresh = true
        let cold = SupabaseBackup(defaults: defaults, client: client)
        let configuring = Task { await cold.configure(db) }
        try await waitFor { PrivacyHTTP.refreshPending }
        // Persistent marker is the first synchronous action of sign-out; hold the old refresh.
        defaults.set(true, forKey: "offlineRecording.signedOut")
        PrivacyHTTP.releaseRefresh(); await configuring.value
        XCTAssertFalse(cold.signedIn); XCTAssertFalse(cold.enabled)
        XCTAssertNil(cold.journalAccessScope); XCTAssertNil(cold.memoryScope)
    }

    func testPersistentSignOutCannotAutoRestoreStaleSDKCredentials() async throws {
        let (client, _, db, defaults, transport, owner) = try await fixture()
        defer { transport.invalidateAndCancel() }
        defaults.set(true, forKey: "offlineRecording.signedOut")
        defaults.set(true, forKey: "supabase.approved." + owner.uuidString)
        let cold = SupabaseBackup(defaults: defaults, client: client)
        await cold.configure(db)
        XCTAssertFalse(cold.signedIn); XCTAssertFalse(cold.enabled)
        XCTAssertNil(cold.journalAccessScope); XCTAssertNil(cold.memoryScope)
        do { _ = try await cold.aiGatewayToken(); XCTFail("Signed-out account authorized AI") } catch {}
    }

    func testWakeUpBridgeCannotWriteWhileSignedOut() async throws {
        let (_, backup, db, _, transport, _) = try await fixture()
        defer { transport.invalidateAndCancel() }
        WakeUpLogging.install(container: db, canAccess: { backup.journalAccessScope != nil }, scope: { backup.offlineRecordingScope })
        await backup.signOut()
        let save = try XCTUnwrap(WakeUpBridge.save)
        do { try await save(.now, .current); XCTFail("Signed-out wake action wrote a journal") } catch {}
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 0)
    }

    func testSignInThenDeclineKeepsAccountBoundLocalJournalAndRecordingAcrossReopen() async throws {
        let (client, backup, db, defaults, transport, owner) = try await fixture()
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { transport.invalidateAndCancel(); try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "consent.json"), scope = "account:" + owner.uuidString
        let consent = AISharingConsent(url: url); backup.aiSharingConsent = consent
        XCTAssertTrue(backup.signedIn)
        XCTAssertTrue(consent.needsJournalServiceChoice(for: scope))
        XCTAssertFalse(backup.localJournalReady); XCTAssertFalse(backup.enabled); XCTAssertFalse(consent.allowed)
        let keptLocal = await backup.keepJournalLocal(); XCTAssertTrue(keptLocal)
        XCTAssertFalse(consent.needsJournalServiceChoice(for: scope))
        XCTAssertTrue(backup.localJournalReady); XCTAssertFalse(backup.enabled); XCTAssertFalse(consent.allowed)
        let day = DailyEntry(date: .now); day.journal = "Synthetic local-only day."
        let recording = OfflineRecording(owner: try XCTUnwrap(backup.offlineRecordingScope))
        db.mainContext.insert(day); db.mainContext.insert(recording); try db.mainContext.save()
        await backup.sync()
        XCTAssertEqual(defaults.string(forKey: "supabase.localOwner"), owner.uuidString)
        XCTAssertEqual(recording.owner, scope)
        XCTAssertFalse(PrivacyHTTP.calls.contains { $0.hasSuffix("sync_journal_records") || $0.hasSuffix("checkpoint_session_conversation") })
        let reopened = SupabaseBackup(defaults: defaults, client: client)
        reopened.aiSharingConsent = AISharingConsent(url: url)
        await reopened.configure(db)
        XCTAssertTrue(reopened.signedIn); XCTAssertTrue(reopened.localJournalReady)
        XCTAssertFalse(reopened.enabled)
        XCTAssertEqual(try db.mainContext.fetch(FetchDescriptor<DailyEntry>()).first?.journal, day.journal)
        XCTAssertEqual(try db.mainContext.fetch(FetchDescriptor<OfflineRecording>()).first?.owner, scope)
    }

    func testLocalOnlyCanBeRememberedOfflineWithBoundCachedLogin() async throws {
        let (client, _, _, defaults, transport, owner) = try await fixture()
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { transport.invalidateAndCancel(); try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "consent.json")
        let cold = SupabaseBackup(defaults: defaults, client: client)
        cold.aiSharingConsent = AISharingConsent(url: url)
        XCTAssertFalse(cold.signedIn)
        XCTAssertNotNil(cold.journalAccessScope)
        let keptLocal = await cold.keepJournalLocal(); XCTAssertTrue(keptLocal)
        XCTAssertTrue(cold.localJournalReady)
        XCTAssertNil(cold.aiSharingScope); XCTAssertFalse(cold.aiSharingConsent!.allowed)
        XCTAssertFalse(AISharingConsent(url: url).needsJournalServiceChoice(for: "account:" + owner.uuidString))
    }

    func testColdRuntimeWiresRememberedLocalChoiceBeforeAnyBootstrap() async throws {
        let (client, _, _, defaults, transport, owner) = try await fixture()
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { transport.invalidateAndCancel(); try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "consent.json"), scope = "account:" + owner.uuidString
        let choice = AISharingConsent(url: url); choice.bind(scope); try choice.choose(false)
        let cold = SupabaseBackup(defaults: defaults, client: client)
        XCTAssertFalse(cold.localJournalReady)
        let organizer = JournalOrganizationService()
        let runtime = JournalAppRuntime(voice: VoiceJournalCoordinator(organizationService: organizer),
            supabase: cold, consent: AISharingConsent(url: url), organizer: organizer, profile: PersonalProfileStore(directory: folder.appending(path: "profile")))
        XCTAssertFalse(cold.signedIn)
        XCTAssertTrue(runtime.supabase.localJournalReady)
        XCTAssertNil(cold.aiSharingScope)
        defaults.set(true, forKey: "offlineRecording.signedOut")
        XCTAssertFalse(cold.localJournalReady)
    }

    func testLocalOnlyDuringInitialSetupAuthenticationCannotBeOverridden() async throws {
        let (client, backup, _, _, transport, owner) = try await fixture()
        defer { PrivacyHTTP.holdRefresh = false; PrivacyHTTP.releaseRefresh(); transport.invalidateAndCancel() }
        backup.preparePreview()
        try await session(client, owner: owner, expiresIn: 10)
        PrivacyHTTP.failScheduleSave = false; PrivacyHTTP.holdRefresh = true
        let setup = Task { await backup.enableJournalServices(minute: 1439, threshold: 1200) }
        try await waitFor { PrivacyHTTP.refreshPending }
        let keptLocal = await backup.keepJournalLocal(); XCTAssertTrue(keptLocal)
        PrivacyHTTP.holdRefresh = false; PrivacyHTTP.releaseRefresh()
        let setupResult = await setup.value; XCTAssertFalse(setupResult)
        try await waitFor { !backup.journalSetupBusy && !backup.journalWithdrawalPending }
        XCTAssertFalse(PrivacyHTTP.scheduleEnableRequests.contains(true))
        XCTAssertFalse(backup.enabled); XCTAssertFalse(backup.aiSharingConsent!.allowed)
        XCTAssertTrue(backup.localJournalReady)
    }

    func testUnifiedApprovalRemembersAllServicesAndIsolatesAnotherAccount() async throws {
        let (client, backup, db, defaults, transport, owner) = try await fixture()
        defer { transport.invalidateAndCancel() }
        PrivacyHTTP.failScheduleSave = false
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let url = folder.appending(path:"consent.json")
        let consent = AISharingConsent(url:url); backup.aiSharingConsent = consent
        backup.preparePreview()
        let enabled = await backup.enableJournalServices(minute:1439,threshold:1200)
        XCTAssertTrue(enabled)
        XCTAssertTrue(backup.enabled)
        XCTAssertTrue(consent.journalServicesApproved)
        XCTAssertEqual(backup.hwmtSchedule?.minute_of_day,1439)
        XCTAssertTrue(backup.hwmtSchedule?.hasAIConsent == true)
        let reopened = SupabaseBackup(defaults:defaults,client:client)
        reopened.aiSharingConsent = AISharingConsent(url:url)
        await reopened.configure(db)
        XCTAssertTrue(reopened.enabled)
        XCTAssertTrue(reopened.aiSharingConsent?.journalServicesApproved == true)
        reopened.aiSharingConsent?.bind("account:" + UUID().uuidString)
        XCTAssertFalse(reopened.aiSharingConsent?.journalServicesApproved == true)
        XCTAssertEqual(defaults.string(forKey:"supabase.localOwner"), owner.uuidString)
    }

    func testUnifiedSetupNetworkFailureRetainsApprovalForRetryAndStopSurvivesReopen() async throws {
        let (client, backup, db, defaults, transport, _) = try await fixture()
        defer { transport.invalidateAndCancel(); PrivacyHTTP.failScheduleSave = false }
        let folder = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let url = folder.appending(path:"consent.json")
        let consent = AISharingConsent(url:url); backup.aiSharingConsent = consent
        backup.preparePreview()
        PrivacyHTTP.failScheduleSave = true
        let failedSetup = await backup.enableJournalServices(minute:1439,threshold:1200)
        XCTAssertFalse(failedSetup)
        XCTAssertTrue(consent.journalServicesAccepted)
        XCTAssertFalse(consent.allowed)
        XCTAssertFalse(backup.enabled)
        PrivacyHTTP.failScheduleSave = false
        let retried = await backup.enableJournalServices(minute:1439,threshold:1200)
        XCTAssertTrue(retried)
        let paused = await backup.saveHWMTSchedule(enabled: false, minute: 800, threshold: 1200)
        XCTAssertTrue(paused)
        let requestsBeforeReopen = PrivacyHTTP.scheduleEnableRequests
        let afterPause = SupabaseBackup(defaults: defaults, client: client)
        afterPause.aiSharingConsent = AISharingConsent(url: url)
        await afterPause.configure(db)
        XCTAssertEqual(PrivacyHTTP.scheduleEnableRequests, requestsBeforeReopen)
        XCTAssertEqual(afterPause.hwmtSchedule?.enabled, false)
        XCTAssertEqual(afterPause.hwmtSchedule?.minute_of_day, 800)
        PrivacyHTTP.failScheduleSave = true
        let stoppedOffline = await backup.stopJournalAI()
        XCTAssertFalse(stoppedOffline)
        XCTAssertFalse(consent.allowed)
        XCTAssertTrue(backup.journalWithdrawalPending)
        let reopened = SupabaseBackup(defaults:defaults,client:client)
        reopened.aiSharingConsent = AISharingConsent(url:url); await reopened.configure(db)
        XCTAssertFalse(reopened.aiSharingConsent?.allowed == true)
        XCTAssertTrue(reopened.journalWithdrawalPending)
        PrivacyHTTP.failScheduleSave = false
        let stopped = await reopened.stopJournalAI()
        XCTAssertTrue(stopped)
        XCTAssertFalse(reopened.journalWithdrawalPending)
        XCTAssertFalse(reopened.enabled)
    }

    func testWithdrawalDuringSuspendedSetupCannotReenableVoiceOrBackup() async throws {
        let (_, backup, _, _, transport, _) = try await fixture()
        defer { transport.invalidateAndCancel(); PrivacyHTTP.holdScheduleSave = false; PrivacyHTTP.failScheduleSave = false }
        let folder = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let consent = AISharingConsent(url:folder.appending(path:"consent.json")); backup.aiSharingConsent = consent
        backup.preparePreview()
        PrivacyHTTP.failScheduleSave = false; PrivacyHTTP.holdScheduleSave = true
        let setup = Task { await backup.enableJournalServices(minute:1439,threshold:1200) }
        try await waitFor { PrivacyHTTP.scheduleSavePending }
        XCTAssertTrue(consent.journalServicesAccepted)
        XCTAssertFalse(consent.allowed)
        let stopped = await backup.stopJournalAI()
        XCTAssertFalse(stopped)
        XCTAssertFalse(consent.journalServicesAccepted)
        XCTAssertTrue(backup.journalWithdrawalPending)
        PrivacyHTTP.holdScheduleSave = false; PrivacyHTTP.releaseScheduleSave()
        let completed = await setup.value
        XCTAssertFalse(completed)
        try await waitFor { !backup.journalWithdrawalPending }
        XCTAssertFalse(consent.allowed)
        XCTAssertFalse(backup.enabled)
        XCTAssertEqual(backup.hwmtSchedule?.enabled,false)
    }

    func testCloudSavingCannotResumeAfterCombinedConsentWithdrawal() async throws {
        let (_, backup, _, _, transport, _) = try await fixture()
        defer { transport.invalidateAndCancel() }
        PrivacyHTTP.failScheduleSave = false
        let folder = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let consent = AISharingConsent(url:folder.appending(path:"consent.json")); backup.aiSharingConsent = consent
        backup.preparePreview()
        let enabled = await backup.enableJournalServices(minute:1439,threshold:1200)
        XCTAssertTrue(enabled)
        let stopped = await backup.stopJournalAI()
        XCTAssertTrue(stopped)
        backup.pause()
        let saves = PrivacyHTTP.calls.filter { $0.hasSuffix("set_hwmt_schedule_consent") }.count
        await backup.resumeJournalBackup()
        XCTAssertFalse(backup.enabled)
        XCTAssertFalse(consent.allowed)
        XCTAssertEqual(backup.hwmtSchedule?.enabled,false)
        XCTAssertEqual(PrivacyHTTP.calls.filter { $0.hasSuffix("set_hwmt_schedule_consent") }.count,saves)
    }

    func testUnifiedApprovalRequiresPreparedAccountPreview() async throws {
        let (_, backup, _, _, transport, _) = try await fixture()
        defer { transport.invalidateAndCancel() }
        let folder = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let consent = AISharingConsent(url:folder.appending(path:"consent.json")); backup.aiSharingConsent = consent
        let allowed = await backup.enableJournalServices(minute:1439,threshold:1200)
        XCTAssertFalse(allowed)
        XCTAssertFalse(consent.journalServicesAccepted)
        XCTAssertFalse(backup.enabled)
    }

    func testLegacyBackupAndPhoneAIFlagsCannotAuthorizeCloudOrAI() async throws {
        let (_, backup, db, defaults, transport, owner) = try await fixture()
        defer { transport.invalidateAndCancel() }
        defaults.set(owner.uuidString, forKey:"supabase.localOwner")
        defaults.set(true, forKey:"supabase.approved." + owner.uuidString)
        defaults.set(true, forKey:"journalServices.backupApproved." + owner.uuidString)
        let folder = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let consent = AISharingConsent(url:folder.appending(path:"legacy.json")); backup.aiSharingConsent = consent
        try consent.choose(true) // The older, narrower phone permission is deliberately insufficient.
        let entry = DailyEntry(date:.now); entry.journal = "Existing saved journal must survive."
        db.mainContext.insert(entry); try db.mainContext.save()
        PrivacyHTTP.calls = []
        await backup.sync(); await backup.syncTurnCheckpoints(); await backup.resumeJournalBackup()
        XCTAssertFalse(backup.enabled)
        XCTAssertFalse(backup.canResumeJournalBackup)
        XCTAssertFalse(consent.allowed)
        XCTAssertThrowsError(try consent.requirePermission())
        let layout = LayoutCloudRow(user_id:owner, revision:UUID(), version:1, layout:PersonalLayout())
        _ = try await backup.exchangeLayout(owner:owner,pending:layout,bases:[])
        XCTAssertEqual(PrivacyHTTP.layoutWrites,0)
        XCTAssertFalse(PrivacyHTTP.calls.contains { $0.hasSuffix("sync_journal_records") || $0.hasSuffix("checkpoint_session_conversation") || $0.hasSuffix("set_hwmt_schedule_consent") })
        XCTAssertEqual(try db.mainContext.fetch(FetchDescriptor<DailyEntry>()).first?.journal,entry.journal)
    }

    func testWithdrawalBlocksUploadAndResumeAcrossReopenWithoutErasingJournal() async throws {
        let (client, backup, db, defaults, transport, owner) = try await fixture()
        defer { transport.invalidateAndCancel(); PrivacyHTTP.failScheduleSave = false }
        defaults.set(owner.uuidString, forKey:"supabase.localOwner")
        defaults.set(true, forKey:"supabase.approved." + owner.uuidString)
        let entry = DailyEntry(date:.now); entry.journal = "Preserve pending text."
        db.mainContext.insert(entry); try db.mainContext.save()
        let consent = try XCTUnwrap(backup.aiSharingConsent)
        PrivacyHTTP.failScheduleSave = true
        let stopped = await backup.stopJournalAI()
        XCTAssertFalse(stopped)
        XCTAssertTrue(backup.journalWithdrawalPending)
        XCTAssertFalse(backup.enabled)
        let reopened = SupabaseBackup(defaults:defaults,client:client)
        reopened.aiSharingConsent = consent; await reopened.configure(db)
        PrivacyHTTP.calls = []
        await reopened.sync(); await reopened.syncTurnCheckpoints(); await reopened.resumeJournalBackup()
        XCTAssertFalse(reopened.enabled)
        XCTAssertFalse(reopened.canResumeJournalBackup)
        XCTAssertFalse(PrivacyHTTP.calls.contains { $0.hasSuffix("sync_journal_records") || $0.hasSuffix("checkpoint_session_conversation") })
        XCTAssertEqual(try db.mainContext.fetch(FetchDescriptor<DailyEntry>()).first?.journal,entry.journal)
    }

    func testDirectScheduleSaveCannotRegrantAfterWithdrawalDuringAuth() async throws {
        let (client, backup, _, _, transport, owner) = try await fixture()
        defer { PrivacyHTTP.releaseRefresh(); transport.invalidateAndCancel() }
        try await session(client,owner:owner,expiresIn:10)
        PrivacyHTTP.holdRefresh = true
        let saving = Task { await backup.saveHWMTSchedule(enabled:true,minute:1439,threshold:1200,consentVersion:1) }
        try await waitFor { PrivacyHTTP.refreshPending }
        _ = await backup.stopJournalAI()
        PrivacyHTTP.holdRefresh = false; PrivacyHTTP.releaseRefresh()
        let saved = await saving.value
        XCTAssertFalse(saved)
        try await waitFor { !backup.journalWithdrawalPending }
        XCTAssertFalse(PrivacyHTTP.scheduleEnableRequests.contains(true))
        XCTAssertFalse(backup.enabled)
        XCTAssertFalse(backup.aiSharingConsent?.allowed == true)
    }

    func testDirectDispatchedScheduleSaveIsFollowedByWithdrawal() async throws {
        let (_, backup, _, _, transport, _) = try await fixture()
        defer { transport.invalidateAndCancel(); PrivacyHTTP.holdScheduleSave = false }
        PrivacyHTTP.holdScheduleSave = true
        let saving = Task { await backup.saveHWMTSchedule(enabled:true,minute:1439,threshold:1200,consentVersion:1) }
        try await waitFor { PrivacyHTTP.scheduleSavePending }
        _ = await backup.stopJournalAI()
        PrivacyHTTP.holdScheduleSave = false; PrivacyHTTP.releaseScheduleSave()
        let saved = await saving.value
        XCTAssertFalse(saved)
        try await waitFor { !backup.journalWithdrawalPending }
        XCTAssertEqual(PrivacyHTTP.scheduleEnableRequests,[true,false])
        XCTAssertEqual(backup.hwmtSchedule?.enabled,false)
        XCTAssertFalse(backup.enabled)
    }

    func testConsentBlockedLayoutEditSurvivesSyncReopenAndRetry() async throws {
        let (_, backup, _, _, transport, owner) = try await fixture()
        defer { transport.invalidateAndCancel() }
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cloud = LayoutCloudRow(user_id: owner, revision: UUID(), version: 1, layout: PersonalLayout())
        PrivacyHTTP.layoutRows = [try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(cloud)) as? [String: Any])]
        let store = PersonalLayoutStore(directory: directory)
        store.bind(owner)
        try await store.synchronize(using: backup.exchangeLayout)
        XCTAssertFalse(store.hasPendingWrite)
        let stopped = await backup.stopJournalAI()
        XCTAssertTrue(stopped)
        store.preview(.green); store.apply()
        for _ in 0..<2 { try await store.synchronize(using: backup.exchangeLayout) }
        XCTAssertEqual(store.displayed.micAccent, .green)
        XCTAssertTrue(store.hasPendingWrite)
        XCTAssertEqual(PrivacyHTTP.layoutWrites, 0)

        let reopened = PersonalLayoutStore(directory: directory)
        reopened.bind(owner)
        XCTAssertEqual(reopened.displayed.micAccent, .green)
        XCTAssertTrue(reopened.hasPendingWrite)
        try await reopened.synchronize(using: backup.exchangeLayout)
        XCTAssertEqual(reopened.displayed.micAccent, .green)
        XCTAssertTrue(reopened.hasPendingWrite)
        backup.preparePreview()
        backup.preparePreview()
        let enabled = await backup.enableJournalServices(minute: 1439, threshold: 1200)
        XCTAssertTrue(enabled)
        try await reopened.synchronize(using: backup.exchangeLayout)
        XCTAssertEqual(PrivacyHTTP.layoutWrites, 1)
        XCTAssertFalse(reopened.hasPendingWrite)
        XCTAssertEqual(reopened.displayed.micAccent, .green)
        let restored = PersonalLayoutStore(directory: directory.appending(path: "second-device"))
        restored.bind(owner)
        try await restored.synchronize(using: backup.exchangeLayout)
        XCTAssertEqual(restored.displayed.micAccent, .green)
    }

    func testLayoutSyncRetainsItsOwnQueueButRequiresCombinedConsent() async throws {
        let (_, backup, _, _, transport, owner) = try await fixture()
        defer { transport.invalidateAndCancel() }
        XCTAssertFalse(backup.enabled) // The separate journal queue has not been enabled.
        let pending = LayoutCloudRow(user_id:owner,revision:UUID(),version:1,layout:PersonalLayout())
        _ = try await backup.exchangeLayout(owner:owner,pending:pending,bases:[])
        XCTAssertEqual(PrivacyHTTP.layoutWrites,1)
        try backup.aiSharingConsent?.choose(false)
        _ = try await backup.exchangeLayout(owner:owner,pending:pending,bases:[])
        XCTAssertEqual(PrivacyHTTP.layoutWrites,1)
    }

    func testOldPhonePermissionDoesNotBecomeCombinedApproval() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let consent = AISharingConsent(url:folder.appending(path:"consent.json"))
        consent.bind("account:" + UUID().uuidString); try consent.choose(true)
        XCTAssertFalse(consent.allowed)
        XCTAssertFalse(consent.journalServicesApproved)
    }

    func testOfflineCaptureUsesPinnedCachedAccountAndHonorsPersistentSignOut() async throws {
        let (client, _, db, defaults, transport, owner) = try await fixture()
        defer { transport.invalidateAndCancel() }
        defaults.set(owner.uuidString, forKey: "supabase.localOwner")
        let cold = SupabaseBackup(defaults: defaults, client: client)
        XCTAssertEqual(cold.offlineRecordingScope, "account:" + owner.uuidString)
        defaults.set(UUID().uuidString, forKey: "supabase.localOwner")
        XCTAssertNil(cold.offlineRecordingScope)
        defaults.set(owner.uuidString, forKey: "supabase.localOwner")
        defaults.set(true, forKey: "offlineRecording.signedOut")
        await cold.configure(db)
        XCTAssertNil(cold.offlineRecordingScope)
    }

    func testUnavailableCredentialStoragePreservesPendingJournalAndRestoresSameOwnerAccess() async throws {
        let (_, _, db, defaults, transport, owner) = try await fixture()
        defer { transport.invalidateAndCancel() }
        let storage = PrivacyAuthStorage()
        func makeClient() -> SupabaseClient {
            SupabaseClient(supabaseURL: URL(string: "https://privacy-fixture.invalid")!, supabaseKey: "synthetic",
                options: .init(auth: .init(storage: storage, autoRefreshToken: false, emitLocalSessionAsInitialSession: true), global: .init(session: transport)))
        }
        let seeded = makeClient(); try await session(seeded, owner: owner)
        defaults.set(owner.uuidString, forKey: "supabase.localOwner")
        defaults.set(true, forKey: "supabase.approved." + owner.uuidString)
        let entry = DailyEntry(date: .now); entry.journal = "Synthetic unsynced credential-failure note."
        db.mainContext.insert(entry); try db.mainContext.save()
        storage.unavailable = true
        let blocked = SupabaseBackup(defaults: defaults, client: makeClient())
        await blocked.configure(db)
        PrivacyHTTP.calls = []
        await blocked.sync(); await blocked.syncTurnCheckpoints()
        XCTAssertFalse(blocked.signedIn)
        XCTAssertNil(blocked.memoryScope)
        XCTAssertFalse(PrivacyHTTP.calls.contains { $0.hasSuffix("sync_journal_records") || $0.hasSuffix("checkpoint_session_conversation") })
        XCTAssertEqual(entry.journal, "Synthetic unsynced credential-failure note.")
        XCTAssertTrue(defaults.bool(forKey: "supabase.approved." + owner.uuidString))
        storage.unavailable = false
        let restored = SupabaseBackup(defaults: defaults, client: makeClient())
        await restored.configure(db)
        XCTAssertTrue(restored.signedIn)
        XCTAssertEqual(restored.profileScope, "account:" + owner.uuidString)
        XCTAssertEqual(entry.journal, "Synthetic unsynced credential-failure note.")
    }

    func testColdBackgroundThenForegroundRecoversPendingResultExactlyOnce() async throws {
        let (client, _, _, defaults, transport, owner) = try await fixture()
        defer { transport.invalidateAndCancel() }
        let folder = FileManager.default.temporaryDirectory.appending(path: "runtime-handoff-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        defaults.set(owner.uuidString, forKey: "supabase.localOwner")
        defaults.set(true, forKey: "supabase.approved." + owner.uuidString)
        // Prevent journal snapshot upload from claiming coverage; checkpoint transport remains real SDK + isolated HTTP.
        PrivacyHTTP.journalRows = []
        let storeURL = folder.appending(path: "journal.store")
        let initial = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(url: storeURL))
        let talk = VoiceConversation(date: .now); talk.isJournalSession = true; talk.endedAt = .now; talk.closeConfirmed = true
        initial.mainContext.insert(talk)
        let day = try VoiceConversationStore.resolveDayKey(for: talk, context: initial.mainContext)
        let captureURL = folder.appending(path: "capture")
        let capture = ConversationTurnCapture(enabled: true, directory: captureURL)
        capture.begin(id: talk.id, startedAt: talk.startedAt, dayKey: day)
        let event = try LiveVoiceEvent(data: Data(#"{"type":"session.input_transcript.delta","event_id":"handoff","delta":"Synthetic handoff note.","start_ms":0,"end_ms":100}"#.utf8))
        capture.receive(event, sessionID: talk.id); capture.finish(id: talk.id, confirmed: true)
        try capture.prepareFullTranscriptUpload(sessionID: talk.id)
        let package = try capture.transcriptPackage(sessionID: talk.id)
        PrivacyHTTP.checkpointRevision = package.revision
        talk.state = "pending"; talk.hwmtRestoredSession = try JSONEncoder().encode(package)
        try initial.mainContext.save()
        let recoveryURL = folder.appending(path: "recovery")
        let ledger = AudioRecoveryLedger(directory: recoveryURL)
        try ledger.register(id: talk.id, audioName: talk.audioName)
        try ledger.freezeTranscript(id: talk.id, package: package)
        let fields = FullJournalFields(wakeUp:"",studyHours:"",workHours:"",didRight:"",learned:"",forTomorrow:"",journal:"Synthetic handoff note.",didWrong:"",bedtime:"",rating:nil)
        try ledger.saveOrganizedFields(id: talk.id, revision: package.revision, fields: fields)
        // Cold graph and reopened stores, with normal runtime startup enabled despite the unit-host flag.
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(url: storeURL))
        let reopenedCapture = ConversationTurnCapture(enabled: true, directory: captureURL)
        var providerCalls = 0
        let organizer = JournalOrganizationService { _ in providerCalls += 1; throw URLError(.badServerResponse) }
        let voice = VoiceJournalCoordinator(recoveryDirectory: recoveryURL, turnCapture: reopenedCapture, organizationService: organizer)
        let consent = AISharingConsent(url: folder.appending(path: "consent.json"))
        consent.bind("account:" + owner.uuidString); try consent.choose(true,journalServices:true)
        let coldBackup = SupabaseBackup(defaults: defaults, client: client)
        XCTAssertFalse(coldBackup.signedIn)
        let runtime = JournalAppRuntime(voice: voice, supabase: coldBackup, consent: consent, organizer: organizer,
                                       profile: PersonalProfileStore(directory: folder.appending(path: "profile")))
        await runtime.runBackground(container: db, persistence: JournalPersistence())
        let retained = try XCTUnwrap(db.mainContext.fetch(FetchDescriptor<VoiceConversation>()).first)
        XCTAssertFalse(retained.applied)
        XCTAssertNotNil(voice.audioRecovery.record(talk.id)?.organizedFields)
        XCTAssertEqual(providerCalls, 0)
        XCTAssertTrue(coldBackup.signedIn)
        XCTAssertFalse(reopenedCapture.transcriptAcknowledged(sessionID: talk.id, revision: package.revision))
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()), 0)
        let foreground = Task { await runtime.runForeground() }
        let deadline = ContinuousClock.now + .seconds(5)
        while !retained.applied && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        foreground.cancel(); await foreground.value
        XCTAssertTrue(retained.applied, voice.error ?? "")
        XCTAssertTrue(reopenedCapture.transcriptAcknowledged(sessionID: talk.id, revision: package.revision))
        XCTAssertEqual(providerCalls, 0)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 1)
        let again = Task { await runtime.runForeground() }
        try await Task.sleep(for: .milliseconds(100))
        again.cancel(); await again.value
        XCTAssertEqual(providerCalls, 0)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 1)
        XCTAssertEqual(try db.mainContext.fetch(FetchDescriptor<DailyEntry>()).first(where: { $0.dayKey == day })?.journal, "Synthetic handoff note.")
    }

    func testConsentStopsBeforeSuspendedLogoutAndOldLeaseCannotReturnOnSameOwnerLogin() async throws {
        let (client, backup, _, _, transport, owner) = try await fixture()
        let dir = FileManager.default.temporaryDirectory.appending(path: "consent-auth-" + UUID().uuidString)
        defer { PrivacyHTTP.releaseLogout(); transport.invalidateAndCancel(); try? FileManager.default.removeItem(at: dir) }
        let consent = AISharingConsent(url: dir.appending(path: "permission.json")); backup.aiSharingConsent = consent
        try consent.choose(true, journalServices: true); let old = try consent.requirePermission()
        PrivacyHTTP.holdLogout = true
        let pending = Task { await backup.signOut() }; try await waitFor { PrivacyHTTP.logoutPending }
        XCTAssertFalse(consent.allowed); XCTAssertNil(backup.aiSharingScope); XCTAssertThrowsError(try consent.validate(old))
        PrivacyHTTP.releaseLogout(); await pending.value
        try await explicitLogin(backup, client: client, owner: owner)
        XCTAssertTrue(consent.allowed); XCTAssertThrowsError(try consent.validate(old))
    }
    func testServerWithdrawalBypassesLocalPendingHandoverWithoutDiscardingIt() async throws {
        let (_, backup, db, _, transport, owner) = try await fixture(); defer { transport.invalidateAndCancel() }
        let day = DateKeys.dayKey(for: .now)
        var state = HWMT.State(owner: "account:" + owner.uuidString, legacy: HWMT.empty)
        state.pending = .init(id: "synthetic-pending", day: day, owner: state.owner, epoch: 0, createdAt: .now, reason: "threshold", userWords: 1200, excerpts: [], prior: [], retryAt: nil)
        let f = AIFinding(dayKey: day, date: .now, payload: HWMT.empty); let bytes = try JSONEncoder().encode(state); f.hwmtState = bytes
        db.mainContext.insert(f); try db.mainContext.save()
        let enabled = await backup.saveHWMTSchedule(enabled: true, minute: 1320, threshold: 1200, consentVersion: 1)
        XCTAssertTrue(enabled); XCTAssertFalse(backup.hwmtSchedule?.enabled ?? true); XCTAssertTrue(backup.hwmtSchedule?.local_recovery_pending == true)
        let saved = await backup.saveHWMTSchedule(enabled: false, minute: 1320, threshold: 1200)
        XCTAssertTrue(saved); XCTAssertTrue(PrivacyHTTP.calls.contains { $0.hasSuffix("/set_hwmt_schedule_consent") })
        XCTAssertEqual(f.hwmtState, bytes)
    }
    #if DEBUG && targetEnvironment(simulator)
    func testSyntheticAccountHostCanAcknowledgeLocalChoiceAndReallow() async throws {
        let keys = ["JOURNAL_SYNTHETIC_AUTH", "JOURNAL_SIGN_IN_PREVIEW", "JOURNAL_UI_TEST_ID"]
        let previous = keys.map { ProcessInfo.processInfo.environment[$0] }
        defer { for (key, value) in zip(keys, previous) { if let value { setenv(key, value, 1) } else { unsetenv(key) } } }
        setenv(keys[0], "1", 1); setenv(keys[1], "1", 1); setenv(keys[2], UUID().uuidString, 1)
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let backup = try XCTUnwrap(AccountUITestFixture.backup())
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "/consent.json")
        let consent = AISharingConsent(url: url); backup.aiSharingConsent = consent
        await backup.configure(db); await backup.verifyCode("123456", email: "tester@example.invalid")
        XCTAssertTrue(backup.signedIn, backup.status)
        let local = await backup.keepJournalLocal(); XCTAssertTrue(local)
        XCTAssertFalse(backup.journalWithdrawalPending, backup.journalSetupStatus ?? "No setup status")
        backup.preparePreview()
        let allowed = await backup.enableJournalServices(minute: 1320, threshold: 1200)
        XCTAssertTrue(allowed, (backup.journalSetupStatus ?? "") + " / " + backup.hwmtScheduleStatus)
        XCTAssertTrue(consent.journalServicesApproved)
    }
    #endif
    func testJournalSetupJoinsAdmissionScheduleReadBeforeUsingSelectedTime() async throws {
        let (_, backup, _, _, transport, _) = try await fixture()
        defer { PrivacyHTTP.holdSchedule = false; PrivacyHTTP.releaseSchedule(); transport.invalidateAndCancel() }
        PrivacyHTTP.scheduleRows = [["enabled":false,"managed":true,"minute_of_day":1320,
            "time_zone":"America/New_York","word_threshold":1200,"first_day":"2026-11-09"]]
        PrivacyHTTP.holdSchedule = true
        let admission = Task { await backup.refreshHWMTBackend() }
        try await waitFor { PrivacyHTTP.schedulePending }
        var completed = false
        let setup = Task { await backup.refreshJournalSetup(); completed = true }
        await Task.yield()
        XCTAssertFalse(completed)
        XCTAssertTrue(backup.journalScheduleBusy)
        PrivacyHTTP.holdSchedule = false; PrivacyHTTP.releaseSchedule()
        await admission.value; await setup.value
        XCTAssertTrue(completed)
        XCTAssertEqual(backup.hwmtSchedule?.minute_of_day, 1320)
        XCTAssertFalse(backup.journalScheduleBusy)
    }
    func testWithdrawalRejectsSuspendedOldScheduleAndRunsFreshRead() async throws {
        let (_, backup, _, _, transport, _) = try await fixture()
        defer { PrivacyHTTP.holdSchedule = false; PrivacyHTTP.releaseSchedule(); transport.invalidateAndCancel() }
        PrivacyHTTP.scheduleRows = [["enabled":true,"managed":true,"minute_of_day":1320,
            "time_zone":"America/New_York","word_threshold":1200,"first_day":"2026-11-09",
            "ai_consent_version":1,"ai_consent_at":"2026-11-09T00:00:00Z","ai_consent_id":UUID().uuidString]]
        PrivacyHTTP.holdSchedule = true
        let oldRead = Task { await backup.refreshHWMTBackend() }
        try await waitFor { PrivacyHTTP.schedulePending }
        let readsBefore = PrivacyHTTP.calls.filter { $0.hasSuffix("/hwmt_backend_settings") }.count
        let saving = Task { await backup.saveHWMTSchedule(enabled: false, minute: 1320, threshold: 1200) }
        try await waitFor { backup.hwmtSchedule?.enabled == false }
        XCTAssertEqual(backup.hwmtSchedule?.enabled, false)
        XCTAssertEqual(backup.hwmtSchedule?.hasAIConsent, false)
        PrivacyHTTP.holdSchedule = false; PrivacyHTTP.releaseSchedule()
        await oldRead.value
        let saved = await saving.value; XCTAssertTrue(saved)
        try await waitFor { PrivacyHTTP.calls.filter { $0.hasSuffix("/hwmt_backend_settings") }.count > readsBefore }
        try await waitFor { PrivacyHTTP.calls.contains { $0.hasSuffix("/hwmt_backend_jobs") } }
        XCTAssertEqual(backup.hwmtSchedule?.enabled, false)
        XCTAssertEqual(backup.hwmtSchedule?.hasAIConsent, false)
        XCTAssertEqual(backup.hwmtScheduleStatus, "Server analysis paused")
    }
    private func checkpoint(_ backup:SupabaseBackup,defaults:UserDefaults,owner:UUID) throws -> (ConversationTurnCapture,URL) {
        defaults.set(owner.uuidString,forKey:"supabase.localOwner");defaults.set(true,forKey:"supabase.approved."+owner.uuidString)
        let folder=FileManager.default.temporaryDirectory.appending(path:"checkpoint-auth-"+UUID().uuidString)
        let capture=ConversationTurnCapture(enabled:true,directory:folder), id=UUID(), date=Date.now
        capture.begin(id:id,startedAt:date,dayKey:DateKeys.dayKey(for:date))
        capture.receive(try LiveVoiceEvent(data:Data(#"{"type":"session.input_transcript.delta","event_id":"auth-held","delta":"Durable synthetic words.","start_ms":0,"end_ms":100}"#.utf8)),sessionID:id)
        backup.turnCapture=capture;PrivacyHTTP.checkpointRevision=capture.snapshots[0].revision
        return (capture,folder)
    }
    private func waitFor(_ ready:()->Bool) async throws {
        let deadline=ContinuousClock.now.advanced(by:.seconds(3))
        while !ready() && ContinuousClock.now < deadline { try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertTrue(ready())
    }
    func testSignOutInvalidatesImmediatelyAndPreservesPendingSourcesOnRemoteFailure() async throws {
        let (client,backup,db,defaults,transport,owner)=try await fixture()
        let (capture,folder)=try checkpoint(backup,defaults:defaults,owner:owner)
        defer {PrivacyHTTP.releaseLogout();transport.invalidateAndCancel();try? FileManager.default.removeItem(at:folder)}
        let entry=DailyEntry(date:.now);entry.journal="Unsynced synthetic journal.";db.mainContext.insert(entry);try db.mainContext.save()
        let before=capture.snapshots
        PrivacyHTTP.holdLogout=true;let signingOut=Task {await backup.signOut()}
        try await waitFor {PrivacyHTTP.logoutPending}
        XCTAssertFalse(backup.signedIn);XCTAssertFalse(backup.enabled);XCTAssertNil(backup.memoryScope)
        XCTAssertNil(client.auth.currentSession)
        do {_ = try await backup.aiGatewayToken();XCTFail("Signed-out authority escaped")}catch{}
        PrivacyHTTP.releaseLogout(fail:true);await signingOut.value
        XCTAssertTrue(backup.status.contains("not confirmed"));XCTAssertEqual(entry.journal,"Unsynced synthetic journal.")
        XCTAssertTrue(capture.hasPending);XCTAssertEqual(capture.snapshots,before)
        let reopened=ConversationTurnCapture(directory:folder)
        XCTAssertEqual(reopened.snapshots.first?.turns.map(\.text),before.first?.turns.map(\.text));XCTAssertEqual(reopened.snapshots.first?.sourcePieces,before.first?.sourcePieces);XCTAssertEqual(reopened.snapshots.first?.sourceHashes,before.first?.sourceHashes);XCTAssertEqual(reopened.snapshots.first?.state,"interrupted");XCTAssertTrue(reopened.hasPending)
        XCTAssertEqual(defaults.string(forKey:"supabase.localOwner"),owner.uuidString)
    }
    func testOldLogoutCompletionCannotClearNewVerifiedOwnerView() async throws {
        let (client,backup,_,_,transport,owner)=try await fixture()
        defer {PrivacyHTTP.releaseLogout();transport.invalidateAndCancel()}
        PrivacyHTTP.holdLogout=true;let pending=Task {await backup.signOut()};try await waitFor {PrivacyHTTP.logoutPending}
        try await explicitLogin(backup, client: client, owner: owner);let newScope=backup.memoryScope
        XCTAssertTrue(backup.signedIn)
        PrivacyHTTP.releaseLogout(fail:true);await pending.value
        XCTAssertTrue(backup.signedIn);XCTAssertEqual(backup.memoryScope,newScope)
        XCTAssertFalse(backup.status.contains("not confirmed"))
    }
    func testSignOutDuringDispatchedBackupKeepsUnsyncedJournalAfterStaleAck() async throws {
        let (_,backup,db,defaults,transport,owner)=try await fixture()
        defer {PrivacyHTTP.releaseUpload();PrivacyHTTP.releaseLogout();transport.invalidateAndCancel()}
        defaults.set(true,forKey:"supabase.approved."+owner.uuidString)
        defaults.set(try JSONEncoder().encode(["unrelated":SupabaseBackup.Receipt(digest:"old",revision:1)]),forKey:"supabase.receipts."+owner.uuidString)
        let entry=DailyEntry(date:.now);entry.journal="Pending synthetic words.";db.mainContext.insert(entry);try db.mainContext.save()
        PrivacyHTTP.uploadAck=[["table":"journal_entries","record_key":entry.dayKey,"revision":1]];PrivacyHTTP.holdUpload=true
        let upload=Task {await backup.sync()};try await waitFor {PrivacyHTTP.uploadPending}
        PrivacyHTTP.holdLogout=true;let logout=Task {await backup.signOut()};try await waitFor {PrivacyHTTP.logoutPending}
        XCTAssertFalse(backup.signedIn);PrivacyHTTP.releaseUpload();await upload.value
        XCTAssertEqual(entry.journal,"Pending synthetic words.");XCTAssertFalse(backup.journalIsAcknowledged(entry));XCTAssertTrue(backup.status.hasPrefix("Signed out"))
        PrivacyHTTP.releaseLogout();await logout.value
    }
    func testGatewayTokenUsesSDKOwnerAndRejectsScopeChangeDuringRefresh() async throws {
        let (client,backup,db,_,transport,owner)=try await fixture()
        defer { PrivacyHTTP.releaseRefresh();transport.invalidateAndCancel() }
        let token=try await backup.aiGatewayToken()
        XCTAssertFalse(token.isEmpty)
        let current=try await client.auth.session
        XCTAssertEqual(token,current.accessToken)
        try await session(client,owner:owner,expiresIn:10)
        PrivacyHTTP.holdRefresh=true
        let pending=Task { try await backup.aiGatewayToken() }
        try await waitFor { PrivacyHTTP.refreshPending }
        await backup.signOut()
        PrivacyHTTP.releaseRefresh()
        do { _ = try await pending.value;XCTFail("Signed-out token escaped") } catch {}
        XCTAssertFalse(backup.signedIn)
        XCTAssertNil(client.auth.currentSession)
        await backup.configure(db)
        XCTAssertFalse(backup.signedIn)
    }
    func testInvalidRetirementResponseHoldsUploadsWithoutLosingPendingTextThenRetries() async throws {
        let (_,backup,_,defaults,transport,owner)=try await fixture()
        let (capture,folder)=try checkpoint(backup,defaults:defaults,owner:owner)
        defer { transport.invalidateAndCancel();try? FileManager.default.removeItem(at:folder) }
        PrivacyHTTP.retirementIDs=["invalid identity"]
        PrivacyHTTP.calls=[]
        await backup.syncTurnCheckpoints()
        XCTAssertTrue(capture.hasPending)
        XCTAssertEqual(capture.snapshots.first?.turns.first?.text,"Durable synthetic words.")
        XCTAssertFalse(PrivacyHTTP.calls.contains { $0.hasSuffix("checkpoint_session_conversation") })
        XCTAssertEqual(backup.status,"Conversation retirement status unavailable · local text kept")
        PrivacyHTTP.retirementIDs=[]
        await backup.syncTurnCheckpoints()
        XCTAssertFalse(capture.hasPending);XCTAssertNil(capture.syncError)
    }

    func testUnifiedReaderRejectsChangedSDKOwnerBeforeSessionOrDayDispatch() async throws {
        let (client,backup,_,_,transport,_) = try await fixture()
        defer { transport.invalidateAndCancel() }
        try await session(client,owner:UUID())
        PrivacyHTTP.calls=[]
        do { _ = try await backup.readJournal(.session(UUID())); XCTFail("Changed owner read") } catch {}
        XCTAssertFalse(PrivacyHTTP.calls.contains { $0.contains("/rest/v1/session_conversations") || $0.contains("/rest/v1/conversations") })
        do { _ = try await backup.readJournal(.day("2026-11-05")); XCTFail("Changed owner day read") } catch {}
        XCTAssertFalse(PrivacyHTTP.calls.contains { $0.contains("/rest/v1/journal_entries") })
    }
    func testManualRatingOnlyConfirmsMatchingAcknowledgementAndQueuesNewerTap() async throws {
        let (_, backup, db, settings, transport, owner) = try await fixture()
        defer { transport.invalidateAndCancel() }
        settings.set(true, forKey: "supabase.approved." + owner.uuidString)
        settings.set(try JSONEncoder().encode(["unrelated": SupabaseBackup.Receipt(digest: "old", revision: 1)]),
                     forKey: "supabase.receipts." + owner.uuidString)
        let entry = DailyEntry(date: .now)
        entry.journal = "Unchanged synthetic journal."
        entry.rating = 2
        db.mainContext.insert(entry)
        try db.mainContext.save()
        XCTAssertFalse(backup.journalIsAcknowledged(entry))
        PrivacyHTTP.uploadAck = [["table": "journal_entries", "record_key": entry.dayKey, "revision": 1]]
        PrivacyHTTP.holdUpload = true
        let first = Task { await backup.sync() }
        defer { PrivacyHTTP.releaseUpload(); first.cancel() }
        try await waitFor { PrivacyHTTP.uploadPending }
        entry.rating = 5
        entry.updatedAt = .now
        try db.mainContext.save()
        await backup.sync() // Queue the newer tap behind the in-flight request.
        PrivacyHTTP.releaseUpload()
        await first.value
        XCTAssertFalse(backup.journalIsAcknowledged(entry), "An older rating receipt must not trigger confirmation")
        try await waitFor { PrivacyHTTP.uploadPending }
        PrivacyHTTP.uploadAck = [["table": "journal_entries", "record_key": entry.dayKey, "revision": 2]]
        PrivacyHTTP.releaseUpload()
        try await waitFor { !backup.isBusy }
        XCTAssertTrue(backup.journalIsAcknowledged(entry))
        XCTAssertEqual(entry.journal, "Unchanged synthetic journal.")
        XCTAssertEqual(entry.rating, 5)
        let count = PrivacyHTTP.calls.filter { $0.hasSuffix("sync_journal_records") }.count
        await backup.sync()
        XCTAssertEqual(PrivacyHTTP.calls.filter { $0.hasSuffix("sync_journal_records") }.count, count)
    }

    func testBackgroundSyncDoesNotEnrollAttachedProfileDecisions() async throws {
        let (_, backup, db, settings, transport, owner) = try await fixture()
        defer { transport.invalidateAndCancel() }
        settings.set(true, forKey: "supabase.approved." + owner.uuidString)
        settings.set(try JSONEncoder().encode(["unrelated": SupabaseBackup.Receipt(digest: "old", revision: 1)]), forKey: "supabase.receipts." + owner.uuidString)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let profile = PersonalProfileStore(directory: folder)
        profile.configure(container: db, scope: { backup.profileScope }); backup.profile = profile
        try profile.setAutomaticEnabled(false)
        PrivacyHTTP.calls = []
        await backup.sync(scope: .background)
        XCTAssertFalse(PrivacyHTTP.calls.contains { $0.hasSuffix("sync_journal_records") })
        PrivacyHTTP.uploadAck = [["table": "profile_decisions", "record_key": "profile", "revision": 1]]
        await backup.sync()
        XCTAssertTrue(PrivacyHTTP.calls.contains { $0.hasSuffix("sync_journal_records") })
    }

    func testProfileChoiceMadeDuringUploadRemainsPendingAfterOlderAcknowledgement() async throws {
        let (_,backup,db,settings,transport,owner)=try await fixture()
        defer { transport.invalidateAndCancel() }
        settings.set(true,forKey:"supabase.approved."+owner.uuidString)
        let folder=FileManager.default.temporaryDirectory.appending(path:"profile-pending-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let profile=PersonalProfileStore(directory:folder);profile.configure(container:db,scope:{backup.profileScope});backup.profile=profile
        try profile.setAutomaticEnabled(false)
        let original=try SupabaseRecord.make("profile_decisions","profile",value:XCTUnwrap(profile.decisionBackup()))
        // Unrelated existing receipt means this fixture needs no cloud-bootstrap response.
        settings.set(try JSONEncoder().encode(["unrelated":SupabaseBackup.Receipt(digest:"old",revision:1)]),forKey:"supabase.receipts."+owner.uuidString)
        PrivacyHTTP.uploadAck=[["table":"profile_decisions","record_key":"profile","revision":1]]
        PrivacyHTTP.holdUpload=true
        let task=Task { await backup.sync() }
        defer { PrivacyHTTP.releaseUpload();task.cancel() }
        try await waitFor { PrivacyHTTP.uploadPending }
        try profile.setUseInTalk(true)
        PrivacyHTTP.releaseUpload();await task.value
        let data=try XCTUnwrap(settings.data(forKey:"supabase.receipts."+owner.uuidString))
        let receipts=try JSONDecoder().decode([String:SupabaseBackup.Receipt].self,from:data)
        XCTAssertEqual(receipts[original.identity]?.digest,try SupabaseBackup.digest(original))
        XCTAssertTrue(profile.useInTalk)
        XCTAssertEqual(backup.status,"New changes waiting to back up")
        let current=try SupabaseRecord.make("profile_decisions","profile",value:XCTUnwrap(profile.decisionBackup()))
        XCTAssertNotEqual(receipts[original.identity]?.digest,try SupabaseBackup.digest(current))
    }
    func testOrganizationReceiptWaitsForDurableClosedSessionAndSurvivesReopen() async throws {
        let (_, backup, db, defaults, transport, owner) = try await fixture()
        defer { transport.invalidateAndCancel() }
        defaults.set(owner.uuidString, forKey: "supabase.localOwner")
        defaults.set(true, forKey: "supabase.approved." + owner.uuidString)
        let folder = FileManager.default.temporaryDirectory.appending(path: "receipt-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var capture = ConversationTurnCapture(enabled: true, directory: folder); backup.turnCapture = capture
        let talk = VoiceConversation(date: .now); talk.isJournalSession = true; talk.endedAt = .now; talk.closeConfirmed = true
        db.mainContext.insert(talk); try db.mainContext.save()
        let day = try VoiceConversationStore.resolveDayKey(for: talk, context: db.mainContext)
        capture.begin(id: talk.id, startedAt: talk.startedAt, dayKey: day)
        let event = try LiveVoiceEvent(data: Data(#"{"type":"session.input_transcript.delta","event_id":"user","delta":"User words.","start_ms":0,"end_ms":100}"#.utf8))
        capture.receive(event, sessionID: talk.id)
        try VoiceConversationStore.materialize(try XCTUnwrap(capture.retainedPieces(for: talk.id)), conversation: talk, context: db.mainContext)
        _ = try VoiceConversationStore.apply(.init(organization: .empty, journal: .init(value: "User words.", evidence: "User words.")), conversation: talk, context: db.mainContext)
        capture.finish(id: talk.id, confirmed: true); try capture.setUploadsPaused(true)
        backup.preparePreview()
        XCTAssertEqual(backup.deferredReceiptCount, 1)
        XCTAssertTrue(backup.preview.contains { $0.table == "journal_entries" })
        XCTAssertFalse(backup.preview.contains { $0.table == "journal_contributions" || $0.table == "session_contributions" })
        capture = ConversationTurnCapture(enabled: true, directory: folder); backup.turnCapture = capture
        backup.preparePreview(); XCTAssertEqual(backup.deferredReceiptCount, 1)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 1)
        try capture.setUploadsPaused(false)
        await capture.sync(owner: owner.uuidString, drainClosed: true, immutableSessionStorage: true) { $0.session_payload.revision }
        try capture.setUploadsPaused(true) // A later pause must not hide an already acknowledged source.
        backup.preparePreview()
        XCTAssertEqual(backup.deferredReceiptCount, 0)
        XCTAssertEqual(backup.preview.filter { $0.table == "session_contributions" }.count, 1)
        XCTAssertFalse(backup.preview.contains { $0.table == "conversations" || $0.table == "transcript_fragments" })
    }

    func testGlobalPauseDuringSDKAuthPreventsJournalAndReceiptDispatch() async throws {
        let (client, backup, db, defaults, transport, owner) = try await fixture()
        defer { PrivacyHTTP.releaseRefresh(); transport.invalidateAndCancel() }
        defaults.set(owner.uuidString, forKey: "supabase.localOwner"); defaults.set(true, forKey: "supabase.approved." + owner.uuidString)
        let entry = DailyEntry(date: .now); entry.journal = "Pending synthetic journal."; db.mainContext.insert(entry); try db.mainContext.save()
        try await session(client, owner: owner, expiresIn: 10); PrivacyHTTP.holdRefresh = true
        let pending = Task { await backup.sync() }
        try await waitFor { PrivacyHTTP.refreshPending }
        backup.pause(); PrivacyHTTP.releaseRefresh(); await pending.value
        XCTAssertFalse(PrivacyHTTP.calls.contains { $0.hasSuffix("sync_journal_records") })
        XCTAssertTrue(backup.status.contains("paused"))
    }

    func testFirstUploadPreviewIncludesRawSessionBeforeAnyOrganizedJournalExists() async throws {
        let (_, backup, _, defaults, transport, owner) = try await fixture()
        let (_, folder) = try checkpoint(backup, defaults: defaults, owner: owner)
        defer { transport.invalidateAndCancel(); try? FileManager.default.removeItem(at: folder) }
        backup.preparePreview()
        XCTAssertEqual(backup.preview.filter { $0.table == "session_conversations" }.count, 1)
        XCTAssertFalse(backup.preview.contains { $0.table == "transcript_fragments" || $0.table == "conversations" })
    }

    func testCheckpointDispatchRechecksPauseAndScopeAfterSuspendedSDKAuth() async throws {
        for change in ["global-pause","consent-withdrawal","checkpoint-pause","sign-out","replace-owner","reverify-owner"] {
            let (client,backup,_,defaults,transport,owner)=try await fixture()
            let (capture,folder)=try checkpoint(backup,defaults:defaults,owner:owner)
            defer { PrivacyHTTP.releaseRefresh();transport.invalidateAndCancel();try? FileManager.default.removeItem(at:folder) }
            // Future exp passes setSession; within the SDK's 30-second margin forces the
            // real auth.session getter to await a controllably held refresh response.
            try await session(client,owner:owner,expiresIn:10)
            PrivacyHTTP.holdRefresh=true
            let upload=Task { await backup.syncTurnCheckpoints() }
            try await waitFor { PrivacyHTTP.refreshPending }
            XCTAssertFalse(PrivacyHTTP.calls.contains { $0.hasSuffix("checkpoint_session_conversation") })
            if change == "global-pause" { backup.pause() }
            else if change == "consent-withdrawal" { try backup.aiSharingConsent?.choose(false) }
            else if change == "checkpoint-pause" { try capture.setUploadsPaused(true) }
            else {
                let priorScope=backup.memoryScope
                await backup.signOut()
                if change != "sign-out" {
                    try await explicitLogin(backup, client: client, owner: change == "replace-owner" ? UUID() : owner)
                    XCTAssertNotEqual(backup.memoryScope,priorScope)
                }
            }
            PrivacyHTTP.releaseRefresh();await upload.value
            XCTAssertFalse(PrivacyHTTP.calls.contains { $0.hasSuffix("checkpoint_session_conversation") },change)
            XCTAssertTrue(capture.hasPending,change)
            if change == "reverify-owner" { XCTAssertTrue(backup.signedIn);XCTAssertTrue(backup.enabled) }
            if change == "replace-owner" { XCTAssertFalse(backup.signedIn) }
            XCTAssertEqual(defaults.string(forKey:"supabase.localOwner"),owner.uuidString)
            XCTAssertEqual(capture.snapshots.first?.turns.first?.text,"Durable synthetic words.")
            let reopened=ConversationTurnCapture(enabled:true,directory:folder)
            XCTAssertTrue(reopened.hasPending);XCTAssertEqual(reopened.snapshots.first?.turns.first?.text,"Durable synthetic words.")
        }
    }
    func testGlobalPauseAfterCheckpointDispatchStillRecordsVerifiedReceipt() async throws {
        let (_,backup,_,defaults,transport,owner)=try await fixture()
        let (capture,folder)=try checkpoint(backup,defaults:defaults,owner:owner)
        defer { PrivacyHTTP.releaseCheckpoint();transport.invalidateAndCancel();try? FileManager.default.removeItem(at:folder) }
        PrivacyHTTP.holdCheckpoint=true
        let upload=Task { await backup.syncTurnCheckpoints() }
        try await waitFor { PrivacyHTTP.checkpointPending }
        backup.pause();PrivacyHTTP.releaseCheckpoint();await upload.value
        XCTAssertFalse(backup.enabled);XCTAssertFalse(capture.hasPending)
        XCTAssertEqual(capture.rows.first?.status,"Synced")
        // Close locally only after receipt; its new revision is correctly pending, not discarded.
        let id=try XCTUnwrap(capture.snapshots.first.flatMap { UUID(uuidString:$0.conversationID) })
        capture.finish(id:id,confirmed:true)
        let reopened=ConversationTurnCapture(enabled:true,directory:folder)
        XCTAssertTrue(reopened.hasPending);XCTAssertEqual(reopened.snapshots.first?.turns.first?.text,"Durable synthetic words.")
    }

    func testChangedSDKOwnerCannotApplyCachedRestoreOrBindLocalJournal() async throws {
        let (client,backup,db,defaults,transport,owner)=try await fixture(); defer { transport.invalidateAndCancel() }
        await backup.prepareRestore(); XCTAssertEqual(backup.restorePreview.count,1,backup.status)
        try await session(client,owner:UUID())
        await backup.restore()
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()),0)
        XCTAssertEqual(defaults.string(forKey:"supabase.localOwner"),owner.uuidString); XCTAssertFalse(backup.signedIn); XCTAssertTrue(backup.restorePreview.isEmpty)
    }
    func testSameSDKOwnerCanRestoreAndReplayWithoutOverwriting() async throws {
        let (_,backup,db,defaults,transport,owner)=try await fixture(); defer { transport.invalidateAndCancel() }
        await backup.prepareRestore(); await backup.restore()
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()),1,backup.status)
        XCTAssertEqual(defaults.string(forKey:"supabase.localOwner"),owner.uuidString)
        await backup.prepareRestore(); await backup.restore()
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()),1)
        XCTAssertEqual(try db.mainContext.fetch(FetchDescriptor<DailyEntry>()).first?.journal,"Synthetic owner A cloud journal.")
    }
    func testSDKOwnerChangeCannotApproveUploadOrSendAlreadyApprovedPendingData() async throws {
        for priorApproval in [false,true] {
            let (client,backup,db,defaults,transport,owner)=try await fixture(); defer { transport.invalidateAndCancel() }
            let row=DailyEntry(date:.now); row.journal="Synthetic local-only pending journal."; db.mainContext.insert(row); try db.mainContext.save()
            if priorApproval {
                defaults.set(owner.uuidString,forKey:"supabase.localOwner")
                defaults.set(true,forKey:"supabase.approved."+owner.uuidString)
                defaults.set(try JSONSerialization.data(withJSONObject:["old-receipt":["digest":"synthetic","revision":1]]),forKey:"supabase.receipts."+owner.uuidString)
            } else { backup.preparePreview(); XCTAssertFalse(backup.preview.isEmpty) }
            try await session(client,owner:UUID())
            if priorApproval { await backup.sync() } else { _ = await backup.enableJournalServices(minute:1439,threshold:1200) }
            XCTAssertFalse(PrivacyHTTP.calls.contains { $0.hasSuffix("sync_journal_records") })
            XCTAssertFalse(backup.signedIn)
            XCTAssertEqual(try db.mainContext.fetch(FetchDescriptor<DailyEntry>()).first?.journal,row.journal)
            if !priorApproval { XCTAssertEqual(defaults.string(forKey:"supabase.localOwner"),owner.uuidString) }
        }
    }
    func testOwnerChangeWhileUploadResponseIsHeldCannotSaveReceiptToEitherAccount() async throws {
        for replaceOwnerView in [false,true] {
            let (client,backup,db,defaults,transport,owner)=try await fixture(); defer { transport.invalidateAndCancel() }
            let row=DailyEntry(date:.now); row.journal="Synthetic pending journal."; db.mainContext.insert(row); try db.mainContext.save()
            defaults.set(owner.uuidString,forKey:"supabase.localOwner"); defaults.set(true,forKey:"supabase.approved."+owner.uuidString)
            let receipts=try JSONSerialization.data(withJSONObject:["old-receipt":["digest":"synthetic","revision":1]])
            let key="supabase.receipts."+owner.uuidString; defaults.set(receipts,forKey:key)
            PrivacyHTTP.holdUpload=true
            PrivacyHTTP.uploadAck=[["table":"journal_entries","record_key":row.dayKey,"revision":1]]
            let upload=Task { await backup.sync() }
            defer { PrivacyHTTP.releaseUpload(); upload.cancel() }
            let deadline=ContinuousClock.now.advanced(by:.seconds(3))
            while !PrivacyHTTP.uploadPending && ContinuousClock.now < deadline { try await Task.sleep(for:.milliseconds(10)) }
            XCTAssertTrue(PrivacyHTTP.uploadPending)
            let other=UUID(); try await session(client,owner:other)
            if replaceOwnerView {
                await backup.configure(db) // Account B is denied by the established local-owner binding.
                try await session(client,owner:owner)
                await backup.configure(db) // A fresh, independently checked generation for A.
                XCTAssertTrue(backup.signedIn)
            }
            PrivacyHTTP.releaseUpload(); await upload.value
            XCTAssertEqual(backup.signedIn,replaceOwnerView,"An old callback must not clear a newly verified owner generation")
            XCTAssertEqual(defaults.data(forKey:key),receipts)
            XCTAssertNil(defaults.data(forKey:"supabase.receipts."+other.uuidString))
            XCTAssertEqual(try db.mainContext.fetch(FetchDescriptor<DailyEntry>()).first?.journal,row.journal)
        }
    }

    func testRealSDKCheckpointLogsDispatchServerAckAndDurablePhoneReceipt() async throws {
        let folder=FileManager.default.temporaryDirectory.appending(path:"diagnostic-sdk-"+UUID().uuidString)
        let defaults=UserDefaults(suiteName:"diagnostic-sdk-"+UUID().uuidString)!
        let diagnostics=AppDiagnostics(directory:folder,defaults:defaults)
        let (_,backup,_,prefs,transport,owner)=try await fixture(diagnostics:diagnostics)
        let (capture,outbox)=try checkpoint(backup,defaults:prefs,owner:owner)
        defer {transport.invalidateAndCancel();try? FileManager.default.removeItem(at:folder);try? FileManager.default.removeItem(at:outbox)}
        await backup.syncTurnCheckpoints()
        let result=await diagnostics.snapshot(owner:"account:"+owner.uuidString)
        XCTAssertEqual(result.records.map(\.event),[.checkpointDispatch,.checkpointAccepted,.checkpointReceiptPersisted])
        XCTAssertEqual(Set(result.records.map(\.sessionID)).count,1)
        XCTAssertEqual(result.records.last?.sessionID?.uuidString,capture.snapshots.first?.conversationID)
        XCTAssertFalse(capture.hasPending)
        let raw=try String(contentsOf:XCTUnwrap(result.file))
        XCTAssertFalse(raw.contains("Durable synthetic words"));XCTAssertFalse(raw.contains(owner.uuidString))
    }

    func testActualNoChangeSyncSyntheticArchiveRuntimeAndNoDispatch() async throws {
        let (_,backup,db,defaults,transport,owner)=try await fixture()
        defer {transport.invalidateAndCancel()}
        try BackupArchiveFixture.populate(db)
        defaults.set(owner.uuidString,forKey:"supabase.localOwner");defaults.set(true,forKey:"supabase.approved."+owner.uuidString)
        let rows=try BackupArchiveFixture.snapshotWork(db,selection:.activeBackup)
        var receipts:[String:SupabaseBackup.Receipt]=[:]
        for row in rows {receipts[row.identity] = .init(digest:try SupabaseBackup.digest(row),revision:1)}
        defaults.set(try JSONEncoder().encode(receipts),forKey:"supabase.receipts."+owner.uuidString)
        var samples:[Double]=[]
        for _ in 0..<5 {
            let start=ProcessInfo.processInfo.systemUptime;await backup.sync();samples.append((ProcessInfo.processInfo.systemUptime-start)*1000)
            XCTAssertEqual(backup.status,"Backed up to Supabase")
        }
        XCTAssertFalse(PrivacyHTTP.calls.contains{$0.hasSuffix("sync_journal_records")})
        let summary=try JSONSerialization.data(withJSONObject:["actualSyncWithMockedAuthNoChangeMS":BackupArchiveFixture.measurements(samples)],options:.sortedKeys)
        print("HANG_SYNC_BENCHMARK "+String(decoding:summary,as:UTF8.self))
    }

    func testMonthReaderUsesActualSDKOwnerAndDateBoundsAndRejectsWrongMonth() async throws {
        let (_, backup, _, defaults, transport, owner) = try await fixture()
        defer { transport.invalidateAndCancel() }
        _ = defaults
        PrivacyHTTP.journalRows = [["record_key":"2026-06-15", "day_key":"2026-06-15", "payload":["wakeUp":"6 then sleep at 8"], "revision":1]]
        let rows = try await backup.readJournalMonth("2026-06")
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(try JournalMonthRequest.context(month: "2026-06", question: "wake up", days: rows).contains("6 then sleep at 8"))
        let url = try XCTUnwrap(PrivacyHTTP.lastJournalURL)
        let items = try XCTUnwrap(URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems)
        XCTAssertTrue(items.contains { $0.name == "user_id" && $0.value == "eq." + owner.uuidString })
        XCTAssertTrue(items.contains { $0.name == "day_key" && $0.value == "gte.2026-06-01" })
        XCTAssertTrue(items.contains { $0.name == "day_key" && $0.value == "lt.2026-07-01" })
        XCTAssertTrue(items.contains { $0.name == "limit" && $0.value == "32" })
        PrivacyHTTP.journalRows[0]["day_key"] = "2026-07-01"
        do { _ = try await backup.readJournalMonth("2026-06"); XCTFail("Wrong month escaped") } catch {}
        await backup.signOut()
        do { _ = try await backup.readJournalMonth("2026-06"); XCTFail("Signed out read") } catch {}
    }

    func testRetainedRecoveryConsentDoesNotDeadlockAndHandoverWaitsForExactBackup() async throws {
        let (_, backup, db, defaults, transport, owner) = try await fixture()
        defer { transport.invalidateAndCancel() }
        let entry = DailyEntry(date: .now); entry.journal = "Synthetic retained original."
        db.mainContext.insert(entry); try db.mainContext.save()
        PrivacyHTTP.journalRows = []
        var pending = true
        backup.unfinishedLocalAnalysis = { pending }
        backup.beginLocalAnalysisHandover = {}; backup.endLocalAnalysisHandover = {}; backup.localAnalysisHandoverSources = { [] }
        backup.preparePreview()
        let enabled = await backup.enableJournalServices(minute: 1439, threshold: 1200)
        XCTAssertTrue(enabled)
        XCTAssertTrue(backup.aiSharingConsent?.allowed == true)
        XCTAssertTrue(backup.hwmtSchedule?.hasAIConsent == true)
        XCTAssertTrue(backup.hwmtSchedule?.local_recovery_pending == true)
        XCTAssertFalse(backup.hwmtSchedule?.managed ?? true)
        await backup.completeRetainedAnalysisHandover()
        XCTAssertFalse(PrivacyHTTP.calls.contains { $0.hasSuffix("complete_journal_recovery") })
        pending = false
        await backup.completeRetainedAnalysisHandover()
        XCTAssertFalse(PrivacyHTTP.calls.contains { $0.hasSuffix("complete_journal_recovery") })
        let record = try SupabaseRecord.make("journal_entries", entry.dayKey, day: entry.dayKey, value: JournalBackup(entry))
        let receipts = [record.identity: SupabaseBackup.Receipt(digest: try SupabaseBackup.digest(record), revision: 1)]
        defaults.set(try JSONEncoder().encode(receipts), forKey: "supabase.receipts." + owner.uuidString)
        await backup.completeRetainedAnalysisHandover()
        XCTAssertTrue(backup.hwmtSchedule?.managed == true)
        XCTAssertTrue(backup.hwmtSchedule?.enabled == true)
        XCTAssertTrue(backup.hwmtSchedule?.local_recovery_pending == false)
        XCTAssertEqual(entry.journal, "Synthetic retained original.")
    }
    func testStopAIStillWithdrawsDuringPausedRecovery() async throws {
        let (_, backup, db, _, transport, _) = try await fixture()
        defer { transport.invalidateAndCancel(); withExtendedLifetime(db) {} }
        backup.unfinishedLocalAnalysis = { true }
        backup.preparePreview()
        let enabled = await backup.enableJournalServices(minute: 1439, threshold: 1200)
        XCTAssertTrue(enabled)
        XCTAssertTrue(backup.hwmtSchedule?.local_recovery_pending == true)
        let stopped = await backup.stopJournalAI()
        XCTAssertTrue(stopped)
        XCTAssertFalse(backup.aiSharingConsent?.allowed ?? true)
        XCTAssertNil(backup.hwmtSchedule?.ai_consent_id)
        XCTAssertTrue(backup.hwmtSchedule?.local_recovery_pending == false)
    }

    func testLocalAnalysisAdmissionStaysFrozenDuringTheServerCompletionAwait() async throws {
        let (_, backup, db, _, transport, _) = try await fixture()
        defer { PrivacyHTTP.holdScheduleSave = false; PrivacyHTTP.releaseScheduleSave(); transport.invalidateAndCancel(); withExtendedLifetime(db) {} }
        var pending = true, frozen = false
        backup.unfinishedLocalAnalysis = { pending }
        backup.beginLocalAnalysisHandover = { frozen = true }; backup.endLocalAnalysisHandover = { frozen = false }; backup.localAnalysisHandoverSources = { [] }
        backup.preparePreview()
        let enabled = await backup.enableJournalServices(minute: 1439, threshold: 1200)
        XCTAssertTrue(enabled); pending = false
        PrivacyHTTP.holdScheduleSave = true
        let completion = Task { await backup.completeRetainedAnalysisHandover() }
        try await waitFor { PrivacyHTTP.scheduleSavePending }
        XCTAssertTrue(frozen)
        PrivacyHTTP.holdScheduleSave = false; PrivacyHTTP.releaseScheduleSave()
        await completion.value
        XCTAssertFalse(frozen); XCTAssertTrue(backup.hwmtSchedule?.managed == true)
    }

}
