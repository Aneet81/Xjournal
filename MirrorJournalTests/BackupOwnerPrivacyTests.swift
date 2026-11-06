import Foundation
import Supabase
import SwiftData
import XCTest
@testable import MirrorJournal

private final class PrivacyAuthStorage: AuthLocalStorage, @unchecked Sendable {
    private let lock=NSLock()
    private var values:[String:Data]=[:]
    func store(key:String,value:Data) throws { lock.lock(); defer { lock.unlock() }; values[key]=value }
    func retrieve(key:String) throws -> Data? { lock.lock(); defer { lock.unlock() }; return values[key] }
    func remove(key:String) throws { lock.lock(); defer { lock.unlock() }; values[key]=nil }
}
private final class PrivacyHTTP: URLProtocol {
    private static let pendingLock=NSLock()
    private static var pending:PrivacyHTTP?
    static var holdUpload=false
    static var uploadAck:[[String:Any]]=[]
    static var uploadPending:Bool { pendingLock.lock(); defer { pendingLock.unlock() }; return pending != nil }
    static func releaseUpload() {
        pendingLock.lock(); let request=pending; pending=nil; pendingLock.unlock()
        request?.respond(uploadAck)
    }
    static var owner=UUID()
    static var calls:[String]=[]
    static var journalRows:[[String:Any]]=[]
    override class func canInit(with request:URLRequest)->Bool { true }
    override class func canonicalRequest(for request:URLRequest)->URLRequest { request }
    override func startLoading() {
        let path=request.url!.path
        Self.calls.append(path)
        if path.hasSuffix("sync_journal_records"), Self.holdUpload {
            Self.pendingLock.lock(); Self.pending=self; Self.pendingLock.unlock(); return
        }
        let value:Any
        if path.hasSuffix("/user") {
            value=["id":Self.owner.uuidString,"aud":"authenticated","role":"authenticated","email":"synthetic@example.invalid","app_metadata":[:],"user_metadata":[:],"created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z"] as [String:Any]
        } else if path.hasSuffix("is_journal_owner") { value=true }
        else if path.hasSuffix("journal_entries") { value=Self.journalRows }
        else { value=[] }
        respond(value)
    }
    private func respond(_ value:Any) {
        let data=try! JSONSerialization.data(withJSONObject:value,options:.fragmentsAllowed)
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:nil,headerFields:["Content-Type":"application/json"])!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}
@MainActor final class BackupOwnerPrivacyTests:XCTestCase {
    private func session(_ client:SupabaseClient,owner:UUID) async throws {
        PrivacyHTTP.owner=owner
        let body=try JSONSerialization.data(withJSONObject:["sub":owner.uuidString,"exp":Date.now.timeIntervalSince1970+3600])
        let token="eyJhbGciOiJub25lIn0." + body.base64EncodedString().replacingOccurrences(of:"=",with:"").replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_") + ".synthetic"
        _ = try await client.auth.setSession(accessToken:token,refreshToken:"synthetic")
    }

    private func fixture() async throws -> (SupabaseClient,SupabaseBackup,ModelContainer,UserDefaults,URLSession,UUID) {
        PrivacyHTTP.calls=[]; PrivacyHTTP.holdUpload=false; PrivacyHTTP.uploadAck=[]
        let config=URLSessionConfiguration.ephemeral; config.protocolClasses=[PrivacyHTTP.self]
        let transport=URLSession(configuration:config)
        let client=SupabaseClient(supabaseURL:URL(string:"https://privacy-fixture.invalid")!,supabaseKey:"synthetic",options:.init(auth:.init(storage:PrivacyAuthStorage(),emitLocalSessionAsInitialSession:true),global:.init(session:transport)))
        let defaults=try XCTUnwrap(UserDefaults(suiteName:"privacy-"+UUID().uuidString))
        let db=try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        let source=DailyEntry(date:.now); source.journal="Synthetic owner A cloud journal."
        let record=try SupabaseRecord.make("journal_entries",source.dayKey,day:source.dayKey,value:JournalBackup(source))
        let payload=try JSONSerialization.jsonObject(with:JSONEncoder().encode(record.payload))
        PrivacyHTTP.journalRows=[["record_key":source.dayKey,"day_key":source.dayKey,"payload":payload,"revision":1]]
        let owner=UUID(); try await session(client,owner:owner)
        let backup=SupabaseBackup(defaults:defaults,client:client); await backup.configure(db)
        return (client,backup,db,defaults,transport,owner)
    }
    func testChangedSDKOwnerCannotApplyCachedRestoreOrBindLocalJournal() async throws {
        let (client,backup,db,defaults,transport,_)=try await fixture(); defer { transport.invalidateAndCancel() }
        await backup.prepareRestore(); XCTAssertEqual(backup.restorePreview.count,1,backup.status)
        try await session(client,owner:UUID())
        await backup.restore()
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()),0)
        XCTAssertNil(defaults.string(forKey:"supabase.localOwner")); XCTAssertFalse(backup.signedIn); XCTAssertTrue(backup.restorePreview.isEmpty)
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
            if priorApproval { await backup.sync() } else { await backup.approveAndUpload() }
            XCTAssertFalse(PrivacyHTTP.calls.contains { $0.hasSuffix("sync_journal_records") })
            XCTAssertFalse(backup.signedIn)
            XCTAssertEqual(try db.mainContext.fetch(FetchDescriptor<DailyEntry>()).first?.journal,row.journal)
            if !priorApproval { XCTAssertNil(defaults.string(forKey:"supabase.localOwner")) }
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

}
