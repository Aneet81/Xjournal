import Foundation
import CryptoKit

/// App-only, fixed-schema technical metadata. No provider/user strings enter this API.
final class AppDiagnostics: @unchecked Sendable {
    enum Event: String, Codable { case voiceSendFailed, voiceReceiveFailed, voiceCommandRejected, voiceRemoteClosed, audioRouteObserved, audioRouteChannels, audioRouteChanged, audioRouteRecovered, audioRouteFailed, startupContextPrepared, startupContextSent, startupContextAccepted, startupContextFailed, lookupReadCompleted, lookupReadFailed, lookupStarted, lookupAppendAccepted, lookupLoaded, lookupDelivered, lookupFailed, lookupTimedOut, contextAppendRejected, playbackQueueEmpty, playbackStarted, playbackInterrupted, journalCacheHit, appOpened, appActive, appBackground, talkTapped, startBlocked, sessionCreated, startFailed, voiceState, captionSaved, captionSaveFailed, outboxSaveFailed, endRequested, captureClosed, captureCloseSaved, finalizationFailed, organizationStarted, organizationSaved, organizationPartial, organizationFailed, hwmtStarted, hwmtSaved, hwmtFailed, checkpointDispatch, checkpointAccepted, checkpointFailed, checkpointReceiptPersisted, checkpointReceiptSaveFailed, backupPaused, journalBackupStarted, journalBackupCompleted, journalBackupFailed, contributionAccepted, wakeTimeEditOpened, sleepTimeEditOpened, wakeTimeEditBlocked, sleepTimeEditBlocked, wakeTimeSaved, sleepTimeSaved, eventsDropped }
    enum State: String, Codable { case idle, connecting, listening, closing, ended, failed, unknown }
    enum Failure: String, Codable {
        case cancelled, network, timeout, storage, conflict, permission, validation, audio, paused, operation
        static func category(_ error: Error) -> Self {
            if error is CancellationError { return .cancelled }
            if let e=error as? SupabaseBackupError {switch e {case .conflict:return .conflict;case .differentOwner:return .permission;case .invalidRecord,.unresolvedDayIdentity:return .validation;case .configuration:return .operation}}
            if let e=error as? ConversationTurnCapture.CaptureError {switch e {case .conflict:return .conflict;case .owner:return .permission;case .invalid:return .validation;case .paused:return .paused;case .busy:return .operation}}
            if let e=error as? URLError {return e.code == .timedOut ? .timeout : e.code == .cancelled ? .cancelled : .network}
            let e=error as NSError
            if e.domain == NSCocoaErrorDomain {return .storage}
            if e.domain == "AVFoundationErrorDomain" {return .audio}
            return .operation // Never serialize descriptions, userInfo, URLs or arbitrary domains.
        }
    }
    struct Context: Sendable { fileprivate let scope: String; let traceID: UUID; var sessionID: UUID?
        func linked(to id: UUID) -> Self {var copy=self;copy.sessionID=id;return copy}
    }
    struct Record: Codable, Identifiable, Sendable {
        let id: UUID; let launchID: UUID; let traceID: UUID; let sessionID: UUID?
        let at: Date; let event: Event; let state: State?; let failure: Failure?
        let elapsedMS: Int?; let count: Int?; let revision: Int?; let confirmed: Bool?
    }
    struct Snapshot: Sendable {
        let records: [Record]; let dropped: Int; let enabled: Bool; let warning: String?; let file: URL?
    }
    private struct Archive: Codable {var version=1;var scope: String;var records:[Record]=[];var dropped=0}
    private struct Pending {let scope:String;let record:Record}
    static let shared=AppDiagnostics()
    static let maxRecords=2000, maxBytes=1_048_576, maxPending=128, maxPartitions=4
    static let retention: TimeInterval=7*86400
    let directory:URL
    private let queue=DispatchQueue(label:"com.aneet.mirrorjournal.diagnostics",qos:.utility)
    private let lock=NSLock(),defaults:UserDefaults
    private let now:@Sendable ()->Date
    private let beforeWrite:(@Sendable () throws->Void)?
    private let launchID=UUID()
    private var owner=AppDiagnostics.key("device"),pending:[Pending]=[],overflow=0,working=false,collecting:Bool
    private var warning:String? // utility queue only
    private var warningScope:String?
    private var failedCounts:[String:Int]=[:]

    init(directory:URL = URL.applicationSupportDirectory.appending(path:"Diagnostics",directoryHint:.isDirectory),
         defaults:UserDefaults = .standard,now:@escaping @Sendable ()->Date = { .now },
         beforeWrite:(@Sendable () throws->Void)? = nil) {
        var path=directory
        #if DEBUG
        if directory == URL.applicationSupportDirectory.appending(path:"Diagnostics",directoryHint:.isDirectory),
           ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil {
            path=directory.appending(path:"Tests-"+UUID().uuidString)
        } else if let id=ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"] {
            path=directory.appending(path:"UITests/"+id)
        }
        #endif
        self.directory=path;self.defaults=defaults;self.now=now;self.beforeWrite=beforeWrite
        collecting=defaults.object(forKey:"journal.diagnostics.enabled") as? Bool ?? true
    }
    private func locked<T>(_ action:()->T)->T {lock.lock();defer{lock.unlock()};return action()}
    private static func key(_ scope:String?) -> String? {
        guard let scope else {return nil}
        let canonical:String
        if scope == "device" {canonical=scope}
        else if scope.hasPrefix("account:"),let id=UUID(uuidString:String(scope.dropFirst(8))) {canonical="account:"+id.uuidString}
        else {return nil}
        return SHA256.hash(data:Data(canonical.utf8)).map{String(format:"%02x",$0)}.joined()
    }
    var enabled:Bool {locked{collecting}}
    func bindOwner(_ scope:String?) {locked{let key=Self.key(scope);if owner != key {pending=[];overflow=0};owner=key}}
    func context(sessionID:UUID? = nil,traceID:UUID = UUID())->Context? {locked{owner.map{Context(scope:$0,traceID:traceID,sessionID:sessionID)}}}
    func setEnabled(_ value:Bool) {locked{collecting=value;if !value {pending=[];overflow=0}};defaults.set(value,forKey:"journal.diagnostics.enabled")}
    var bufferedCount:Int {locked{pending.count}}
    func record(_ event:Event,context:Context?,state:State? = nil,failure:Failure? = nil,
                elapsed:Double? = nil,count:Int? = nil,revision:Int? = nil,confirmed:Bool? = nil) {
        guard let context else {return}
        let ms=elapsed.flatMap{$0.isFinite ? Int(min(86_400_000,max(0,$0*1000))) : nil}
        let item=Record(id:UUID(),launchID:launchID,traceID:context.traceID,sessionID:context.sessionID,at:now(),event:event,state:state,failure:failure,
                        elapsedMS:ms,count:count.map{min(1_000_000,max(0,$0))},revision:revision.flatMap{$0>=0 ? $0:nil},confirmed:confirmed)
        let start=locked {()->Bool in
            guard collecting,owner==context.scope else{return false}
            guard pending.count<Self.maxPending else{overflow=min(Int.max-1,overflow)+1;return false}
            pending.append(.init(scope:context.scope,record:item))
            guard !working else{return false};working=true;return true
        }
        if start {queue.async{self.drain()}}
    }
    private func file(_ key:String)->URL {directory.appending(path:"scope-"+key+".json")}
    private func load(_ key:String)throws->Archive {
        let url=file(key)
        guard FileManager.default.fileExists(atPath:url.path) else{return Archive(scope:key)}
        let size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        guard size<=Self.maxBytes else{throw CocoaError(.fileReadCorruptFile)}
        let data=try Data(contentsOf:url)
        let allowed:Set<String>=["id","launchID","traceID","sessionID","at","event","state","failure","elapsedMS","count","revision","confirmed"]
        guard let object=try JSONSerialization.jsonObject(with:data) as? [String:Any],Set(object.keys)==["version","scope","records","dropped"],
              let rows=object["records"] as? [[String:Any]],rows.allSatisfy({Set($0.keys).isSubset(of:allowed)}) else {throw CocoaError(.fileReadCorruptFile)}
        let archive=try JSONDecoder().decode(Archive.self,from:data)
        guard archive.version==1,archive.scope==key,archive.records.count<=Self.maxRecords else{throw CocoaError(.fileReadCorruptFile)}
        return archive
    }
    private func prune(_ archive:inout Archive) {
        let cutoff=now().addingTimeInterval(-Self.retention)
        archive.records.removeAll{$0.at<cutoff}
        if archive.records.count>Self.maxRecords {archive.records.removeFirst(archive.records.count-Self.maxRecords)}
    }
    private func write(_ archive:inout Archive)throws {
        prune(&archive)
        var data=try JSONEncoder().encode(archive)
        while data.count>Self.maxBytes && !archive.records.isEmpty {archive.records.removeFirst();data=try JSONEncoder().encode(archive)}
        try beforeWrite?()
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication])
        try data.write(to:file(archive.scope),options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        var url=file(archive.scope),values=URLResourceValues();values.isExcludedFromBackup=true;try url.setResourceValues(values)
        // Only this store's fixed-format diagnostic partitions are eligible for rotation.
        let files=try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:[.contentModificationDateKey]).filter{
            $0.lastPathComponent.range(of:#"^scope-[0-9a-f]{64}\.json$"#,options:.regularExpression) != nil
        }.sorted{((try? $0.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast)>((try? $1.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast)}
        let others=files.filter{$0 != file(archive.scope)}
        for (index,old) in others.enumerated() {
            let modified=(try? old.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if index>=Self.maxPartitions-1 || modified<now().addingTimeInterval(-Self.retention) {try FileManager.default.removeItem(at:old)}
        }
    }
    private func drain() {
        while true {
            let work=locked {()->([Pending],Int) in
                guard !pending.isEmpty else{working=false;return([],0)}
                let batch=pending;pending=[];let lost=overflow;overflow=0;return(batch,lost)
            }
            guard let first=work.0.first else{return}
            guard locked({collecting && owner==first.scope}) else{continue}
            do {
                var archive=try load(first.scope);archive.records += work.0.map(\.record)
                let missed=work.1+(failedCounts[first.scope] ?? 0)
                archive.dropped=min(Int.max-missed,archive.dropped)+missed
                if missed>0 {let last=work.0.last!.record;archive.records.append(.init(id:UUID(),launchID:launchID,traceID:last.traceID,sessionID:last.sessionID,at:now(),event:.eventsDropped,state:nil,failure:nil,elapsedMS:nil,count:missed,revision:nil,confirmed:nil))}
                try write(&archive);failedCounts[first.scope]=nil;if warningScope==first.scope {warning=nil;warningScope=nil}
            } catch {
                if failedCounts.count>=Self.maxPartitions,let old=failedCounts.keys.first,old != first.scope {failedCounts[old]=nil}
                failedCounts[first.scope]=min(1_000_000,(failedCounts[first.scope] ?? 0)+work.0.count+work.1)
                warningScope=first.scope
                warning="Technical log could not be saved. Recent events may be missing; journal capture is independent."
            }
        }
    }
    func snapshot(owner scope:String?) async->Snapshot {
        let key=Self.key(scope)
        return await withCheckedContinuation { continuation in queue.async {
            guard let key,self.locked({self.owner==key}) else{continuation.resume(returning:.init(records:[],dropped:0,enabled:self.enabled,warning:"Logs are held for their journal owner.",file:nil));return}
            do {
                var archive=try self.load(key);self.prune(&archive)
                // Persist age expiry when inspecting; collection off still permits retention/explicit clear.
                if FileManager.default.fileExists(atPath:self.file(key).path) {try self.write(&archive)}
                guard self.locked({self.owner==key}) else{continuation.resume(returning:.init(records:[],dropped:0,enabled:self.enabled,warning:"The log owner changed. Refresh to inspect.",file:nil));return}
                continuation.resume(returning:.init(records:archive.records,dropped:archive.dropped,enabled:self.enabled,warning:self.warningScope==key ? self.warning:nil,file:FileManager.default.fileExists(atPath:self.file(key).path) ? self.file(key):nil))
            } catch {continuation.resume(returning:.init(records:[],dropped:0,enabled:self.enabled,warning:"Technical log is unavailable. Existing files are preserved; do not assume complete coverage.",file:nil))}
        }}
    }
    func clear(owner scope:String?) async {
        let key=Self.key(scope)
        locked {if owner==key {pending=[];overflow=0}}
        await withCheckedContinuation { (continuation:CheckedContinuation<Void,Never>) in queue.async {
            defer{continuation.resume()};guard let key,self.locked({self.owner==key}) else{return}
            do {if FileManager.default.fileExists(atPath:self.file(key).path){try FileManager.default.removeItem(at:self.file(key))};self.failedCounts[key]=nil;if self.warningScope==key {self.warning=nil;self.warningScope=nil}}
            catch {self.warningScope=key;self.warning="Technical log could not be cleared."}
        }}
    }
}
