import Foundation
import Supabase
import SwiftData
import XCTest
@testable import MirrorJournal

private final class EmailAuthStorage: AuthLocalStorage, @unchecked Sendable {
    private let lock=NSLock()
    private var values:[String:Data]=[:]
    func store(key:String,value:Data) throws { lock.lock();defer {lock.unlock()};values[key]=value }
    func retrieve(key:String) throws -> Data? { lock.lock();defer {lock.unlock()};return values[key] }
    func remove(key:String) throws { lock.lock();defer {lock.unlock()};values[key]=nil }
}
private final class EmailAuthHTTP: URLProtocol {
    static let owner=UUID(uuidString:"AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA")!
    static var allowed=true
    static var failOTP=false
    static var failToken=false
    static var offline=false
    static var holdOTP=false
    static var holdLogout=false
    static var pendingLogout:EmailAuthHTTP?
    static var pending:EmailAuthHTTP?
    static var requests:[URLRequest]=[]
    static var bodies:[[String:Any]]=[]
    static func reset() { allowed=true;failOTP=false;failToken=false;offline=false;holdOTP=false;holdLogout=false;pendingLogout=nil;pending=nil;requests=[];bodies=[] }
    static func releaseLogout() {let held=pendingLogout;pendingLogout=nil;held?.respond([:])}
    static func release() { let held=pending;pending=nil;held?.respond([:]) }
    override class func canInit(with request:URLRequest)->Bool { true }
    override class func canonicalRequest(for request:URLRequest)->URLRequest { request }
    override func startLoading() {
        if Self.offline {client?.urlProtocol(self,didFailWithError:URLError(.notConnectedToInternet));return}
        Self.requests.append(request)
        var data=request.httpBody
        if data == nil,let stream=request.httpBodyStream {
            stream.open();defer {stream.close()};var bytes=Data();var buffer=[UInt8](repeating:0,count:2048)
            while stream.hasBytesAvailable { let count=stream.read(&buffer,maxLength:buffer.count);if count<=0 {break};bytes.append(contentsOf:buffer.prefix(count)) };data=bytes
        }
        Self.bodies.append(data.flatMap { try? JSONSerialization.jsonObject(with:$0) as? [String:Any] } ?? [:])
        let path=request.url!.path
        if path.hasSuffix("/otp") {
            if Self.failOTP { respond(["code":"over_email_send_rate_limit","msg":"Never display private provider details"],status:429) }
            else if Self.holdOTP {Self.pending=self}
            else {respond([:])};return
        }
        if path.hasSuffix("/logout"), Self.holdLogout {Self.pendingLogout=self;return}
        if path.hasSuffix("/token") {if Self.failToken {respond(["code":"otp_expired","msg":"private-provider-detail"],status:400)} else {respond(Self.session())};return}
        if path.hasSuffix("is_journal_owner") {respond(Self.allowed);return}
        respond([])
    }
    static func session()->[String:Any] {
        let claims=try! JSONSerialization.data(withJSONObject:["sub":owner.uuidString,"exp":Date.now.timeIntervalSince1970+3600])
        let token="eyJhbGciOiJub25lIn0."+claims.base64EncodedString().replacingOccurrences(of:"=",with:"").replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_")+".synthetic"
        return ["access_token":token,"token_type":"bearer","expires_in":3600,"expires_at":Date.now.timeIntervalSince1970+3600,"refresh_token":"synthetic-refresh","user":["id":owner.uuidString,"aud":"authenticated","role":"authenticated","email":"synthetic@example.invalid","app_metadata":[:],"user_metadata":[:],"created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z"]]
    }
    private func respond(_ value:Any,status:Int=200) {
        let bytes=try! JSONSerialization.data(withJSONObject:value,options:.fragmentsAllowed)
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:nil,headerFields:["Content-Type":"application/json","X-Supabase-Api-Version":"2024-01-01"])!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:bytes);client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}
@MainActor final class EmailLinkSignInTests:XCTestCase {
    private func client(storage:EmailAuthStorage,transport:URLSession)->SupabaseClient {
        SupabaseClient(supabaseURL:URL(string:"https://email-auth.invalid")!,supabaseKey:"synthetic",options:.init(auth:.init(storage:storage,autoRefreshToken:false,emitLocalSessionAsInitialSession:true),global:.init(session:transport)))
    }
    private func fixture() throws -> (SupabaseBackup,UserDefaults,EmailAuthStorage,URLSession) {
        EmailAuthHTTP.reset()
        let config=URLSessionConfiguration.ephemeral;config.protocolClasses=[EmailAuthHTTP.self]
        let transport=URLSession(configuration:config),storage=EmailAuthStorage()
        let defaults=try XCTUnwrap(UserDefaults(suiteName:"email-link-"+UUID().uuidString))
        return (SupabaseBackup(defaults:defaults,client:client(storage:storage,transport:transport)),defaults,storage,transport)
    }
    func testRealSDKRequestsLinkWithPKCEAndNeverCreatesAccount() async throws {
        let (backup,_,_,transport)=try fixture();defer {transport.invalidateAndCancel()}
        await backup.sendCode("  synthetic@example.invalid \n")
        let request=try XCTUnwrap(EmailAuthHTTP.requests.first)
        XCTAssertEqual(request.url?.path,"/auth/v1/otp")
        XCTAssertEqual(URLComponents(url:request.url!,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{$0.name=="redirect_to"})?.value,"journalvoice://auth")
        let body=try XCTUnwrap(EmailAuthHTTP.bodies.first)
        XCTAssertEqual(body["create_user"] as? Bool,false)
        XCTAssertEqual(body["email"] as? String,"synthetic@example.invalid")
        XCTAssertFalse((body["code_challenge"] as? String ?? "").isEmpty)
        XCTAssertEqual((body["code_challenge_method"] as? String)?.lowercased(),"s256")
        XCTAssertFalse(backup.signedIn);XCTAssertFalse(backup.enabled)
        XCTAssertTrue(backup.status.contains("Open it on this iPhone"))
        await backup.sendCode("not an email")
        XCTAssertEqual(EmailAuthHTTP.requests.count,1)
    }
    func testLinkCompletesAcrossSDKInstancesWithoutApprovingUploadAndReplayIsIgnored() async throws {
        let (first,defaults,storage,transport)=try fixture();defer {transport.invalidateAndCancel()}
        await first.sendCode("synthetic@example.invalid")
        let backup=SupabaseBackup(defaults:defaults,client:client(storage:storage,transport:transport))
        let link=URL(string:"journalvoice://auth?code=synthetic-code")!
        await backup.handle(link)
        XCTAssertTrue(backup.signedIn);XCTAssertFalse(backup.enabled)
        XCTAssertEqual(backup.email,"synthetic@example.invalid")
        XCTAssertEqual(EmailAuthHTTP.bodies.first(where:{$0["auth_code"] != nil})?["code_verifier"] as? String == nil,false)
        let count=EmailAuthHTTP.requests.count
        await backup.handle(link);XCTAssertEqual(EmailAuthHTTP.requests.count,count)
        XCTAssertFalse(EmailAuthHTTP.requests.contains { $0.url!.path.contains("sync_journal_records") || $0.url!.path.contains("checkpoint_session") })
    }
    func testUnrelatedMalformedAndExpiredLinksNeverDispatchOrExposeSecrets() async throws {
        let (backup,_,_,transport)=try fixture();defer {transport.invalidateAndCancel()}
        for link in ["https://example.invalid/auth?code=secret", "journalvoice://auth/other?code=secret", "journalvoice://auth?code=secret&code=other", "journalvoice://auth?error=access_denied&error_description=private-secret", "journalvoice://auth#access_token=private-secret", "journalvoice://auth"] {
            await backup.handle(URL(string:link)!)
            XCTAssertFalse(backup.status.contains("private-secret"));XCTAssertFalse(backup.status.contains("code=secret"))
        }
        XCTAssertTrue(EmailAuthHTTP.requests.isEmpty);XCTAssertFalse(backup.signedIn)
    }
    func testNonownerOrDifferentPinnedOwnerCannotAdoptLocalJournal() async throws {
        for nonowner in [true,false] {
            let (backup,defaults,_,transport)=try fixture();defer {transport.invalidateAndCancel()}
            EmailAuthHTTP.allowed = !nonowner
            if !nonowner {defaults.set(UUID().uuidString,forKey:"supabase.localOwner")}
            let db=try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
            let entry=DailyEntry(date:.now);entry.journal="Retain this synthetic local journal.";db.mainContext.insert(entry);try db.mainContext.save()
            await backup.configure(db)
            await backup.sendCode("synthetic@example.invalid")
            await backup.handle(URL(string:"journalvoice://auth?code=synthetic-owner")!)
            XCTAssertFalse(backup.signedIn);XCTAssertFalse(backup.enabled)
            XCTAssertEqual(try db.mainContext.fetch(FetchDescriptor<DailyEntry>()).first?.journal,entry.journal)
            XCTAssertFalse(EmailAuthHTTP.requests.contains { $0.url!.path.contains("journal_entries") || $0.url!.path.contains("sync_journal_records") })
        }
    }
    func testCallbackDuringEmailRequestIsQueuedAndProcessedOnce() async throws {
        let (backup,_,_,transport)=try fixture();defer {transport.invalidateAndCancel()}
        EmailAuthHTTP.holdOTP=true
        let request=Task {await backup.sendCode("synthetic@example.invalid")}
        for _ in 0..<100 where EmailAuthHTTP.pending == nil {try await Task.sleep(for:.milliseconds(10))}
        XCTAssertNotNil(EmailAuthHTTP.pending)
        let link=URL(string:"journalvoice://auth?code=queued-synthetic")!
        await backup.handle(link);await backup.handle(link)
        EmailAuthHTTP.release();await request.value
        for _ in 0..<100 where !backup.signedIn {try await Task.sleep(for:.milliseconds(10))}
        XCTAssertTrue(backup.signedIn)
        XCTAssertEqual(EmailAuthHTTP.requests.filter {$0.url!.path.hasSuffix("/token")}.count,1)
    }
    func testCallbackDuringExplicitSignOutCannotSignBackIn() async throws {
        let (backup,_,_,transport)=try fixture();defer {transport.invalidateAndCancel()}
        await backup.sendCode("synthetic@example.invalid")
        await backup.handle(URL(string:"journalvoice://auth?code=initial-synthetic")!)
        XCTAssertTrue(backup.signedIn)
        EmailAuthHTTP.holdLogout=true
        let logout=Task {await backup.signOut()}
        for _ in 0..<100 where EmailAuthHTTP.pendingLogout == nil {try await Task.sleep(for:.milliseconds(10))}
        XCTAssertNotNil(EmailAuthHTTP.pendingLogout)
        let tokenCount=EmailAuthHTTP.requests.filter {$0.url!.path.hasSuffix("/token")}.count
        await backup.handle(URL(string:"journalvoice://auth?code=late-synthetic")!)
        EmailAuthHTTP.releaseLogout();await logout.value
        for _ in 0..<10 {await Task.yield()}
        XCTAssertFalse(backup.signedIn)
        XCTAssertEqual(backup.status,"Signed out · local journal kept")
        XCTAssertEqual(EmailAuthHTTP.requests.filter {$0.url!.path.hasSuffix("/token")}.count,tokenCount)
    }
    func testExpiredOrReusedCodeFromServerCannotAdoptAccountOrExposeProviderMessage() async throws {
        let (backup,_,_,transport)=try fixture();defer {transport.invalidateAndCancel()}
        await backup.sendCode("synthetic@example.invalid")
        EmailAuthHTTP.failToken=true
        await backup.handle(URL(string:"journalvoice://auth?code=expired-synthetic-secret")!)
        XCTAssertTrue(EmailAuthHTTP.requests.contains {$0.url!.path.hasSuffix("/token")})
        XCTAssertFalse(backup.signedIn);XCTAssertFalse(backup.enabled)
        XCTAssertFalse(backup.status.contains("private-provider-detail"))
        XCTAssertFalse(backup.status.contains("expired-synthetic-secret"))
        XCTAssertTrue(backup.status.contains("Request a new email link"))
    }
    func testOfflineRequestKeepsAccountAndBackupUnapproved() async throws {
        let (backup,_,_,transport)=try fixture();defer {transport.invalidateAndCancel()}
        EmailAuthHTTP.offline=true;await backup.sendCode("synthetic@example.invalid")
        XCTAssertFalse(backup.signedIn);XCTAssertFalse(backup.enabled)
        XCTAssertTrue(backup.status.contains("Check your connection"))
        XCTAssertTrue(EmailAuthHTTP.requests.isEmpty)
    }
    func testRateLimitIsActionableWithoutProviderMessage() async throws {
        let (backup,_,_,transport)=try fixture();defer {transport.invalidateAndCancel()}
        EmailAuthHTTP.failOTP=true;await backup.sendCode("synthetic@example.invalid")
        XCTAssertEqual(backup.status,"Please wait before requesting another sign-in email.")
        XCTAssertFalse(backup.status.contains("private"));XCTAssertFalse(backup.signedIn)
    }
}
