import XCTest
import SwiftData
@testable import MirrorJournal

final class AppDiagnosticsTests:XCTestCase {
    final class Gate:@unchecked Sendable {
        let lock=NSLock();var fail=false;var date=Date(timeIntervalSince1970:1_800_000_000)
        func current()->Date {lock.lock();defer{lock.unlock()};return date}
        func advance(_ seconds:Double){lock.lock();date=date.addingTimeInterval(seconds);lock.unlock()}
        func write()throws {lock.lock();let value=fail;lock.unlock();if value {throw CocoaError(.fileWriteOutOfSpace)}}
        func failing(_ value:Bool){lock.lock();fail=value;lock.unlock()}
    }
    var folders:[URL]=[],suites:[String]=[]
    override func tearDown(){for folder in folders{try? FileManager.default.removeItem(at:folder)};for suite in suites{UserDefaults.standard.removePersistentDomain(forName:suite)};super.tearDown()}
    func fixture(clock:Gate = Gate(),beforeWrite:(@Sendable ()throws->Void)? = nil)->(AppDiagnostics,UserDefaults,URL) {
        let folder=FileManager.default.temporaryDirectory.appending(path:"diagnostics-"+UUID().uuidString),name="diagnostics-"+UUID().uuidString
        folders.append(folder);suites.append(name)
        let defaults=UserDefaults(suiteName:name)!
        return(AppDiagnostics(directory:folder,defaults:defaults,now:{clock.current()},beforeWrite:beforeWrite),defaults,folder)
    }
    func testLinkageAndReopenOfflineWithoutNetworkOrContent() async throws {
        let (log,defaults,folder)=fixture(),id=UUID(),attempt=UUID(),trace=try XCTUnwrap(log.context(traceID:attempt))
        log.record(.talkTapped,context:trace)
        let session=trace.linked(to:id)
        log.record(.sessionCreated,context:session)
        log.record(.captionSaved,context:session,count:1)
        log.record(.organizationStarted,context:session)
        log.record(.organizationSaved,context:session,elapsed:2.1)
        log.record(.checkpointAccepted,context:session,revision:4)
        log.record(.checkpointReceiptPersisted,context:session,revision:4)
        let snapshot=await log.snapshot(owner:"device")
        XCTAssertEqual(snapshot.records.count,7);XCTAssertEqual(Set(snapshot.records.map(\.traceID)),[attempt])
        XCTAssertEqual(snapshot.records.last?.sessionID,id);XCTAssertEqual(snapshot.records[4].elapsedMS,2100)
        let reopened=AppDiagnostics(directory:folder,defaults:defaults,now:{Date(timeIntervalSince1970:1_800_000_000)})
        let read=await reopened.snapshot(owner:"device")
        XCTAssertEqual(read.records.map(\.id),snapshot.records.map(\.id));XCTAssertNotNil(read.file)
        let attachment=XCTAttachment(data:try Data(contentsOf:XCTUnwrap(read.file)),uniformTypeIdentifier:"public.json")
        attachment.name="Synthetic technical log";attachment.lifetime = .keepAlways;add(attachment)
    }
    func testFailureRedactionAndAccountIsolationIncludingLateWork() async throws {
        let (log,_,_)=fixture(),a="account:"+UUID().uuidString,b="account:"+UUID().uuidString
        log.bindOwner(a);let trace=try XCTUnwrap(log.context(sessionID:UUID()))
        let secret="PRIVATE JOURNAL sk-secret https://example.invalid/?key=secret"
        let error=NSError(domain:NSCocoaErrorDomain,code:512,userInfo:[NSLocalizedDescriptionKey:secret,NSFilePathErrorKey:secret])
        log.record(.captionSaveFailed,context:trace,failure:.category(error))
        let first=await log.snapshot(owner:a);let raw=try String(contentsOf:XCTUnwrap(first.file),encoding:.utf8)
        XCTAssertFalse(raw.contains(secret));XCTAssertFalse(raw.contains(a));XCTAssertFalse(raw.contains("NSLocalizedDescription"))
        XCTAssertEqual(first.records.first?.failure,.storage)
        log.bindOwner(b);log.record(.checkpointAccepted,context:trace,revision:1)
        let wrong=await log.snapshot(owner:a),own=await log.snapshot(owner:b),signedOut=await log.snapshot(owner:nil)
        XCTAssertTrue(wrong.records.isEmpty);XCTAssertNil(wrong.file);XCTAssertTrue(own.records.isEmpty);XCTAssertNil(signedOut.file)
        log.bindOwner(a);let restored=await log.snapshot(owner:a);XCTAssertEqual(restored.records.count,1)
    }
    func testRetentionCountSizeAndFourPartitionRotation() async throws {
        let clock=Gate(),(log,_,folder)=fixture(clock:clock)
        for batch in 0..<23 {
            for i in 0..<100 {log.record(.captionSaved,context:log.context(),count:batch*100+i)}
            _ = await log.snapshot(owner:"device")
        }
        let bounded=await log.snapshot(owner:"device")
        XCTAssertEqual(bounded.records.count,AppDiagnostics.maxRecords)
        XCTAssertLessThanOrEqual(try Data(contentsOf:XCTUnwrap(bounded.file)).count,AppDiagnostics.maxBytes)
        clock.advance(AppDiagnostics.retention+1)
        let expired=await log.snapshot(owner:"device");XCTAssertTrue(expired.records.isEmpty)
        for _ in 0..<5 {
            let owner="account:"+UUID().uuidString;log.bindOwner(owner);log.record(.talkTapped,context:log.context());_ = await log.snapshot(owner:owner)
        }
        let files=try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)
        XCTAssertLessThanOrEqual(files.count,AppDiagnostics.maxPartitions)
    }
    func testBoundedProducerDoesNotWaitForBlockedDiskAndReportsDrops() async throws {
        let entered=expectation(description:"background writer entered"),release=DispatchSemaphore(value:0)
        entered.assertForOverFulfill=false
        let (log,_,_)=fixture(beforeWrite:{entered.fulfill();release.wait()})
        log.record(.talkTapped,context:log.context())
        await fulfillment(of:[entered],timeout:3)
        for _ in 0..<1000 {log.record(.captionSaved,context:log.context())}
        XCTAssertLessThanOrEqual(log.bufferedCount,AppDiagnostics.maxPending)
        // Enough permits for initial, batched and explicit snapshot writes.
        for _ in 0..<5 {release.signal()}
        let snapshot=await log.snapshot(owner:"device")
        XCTAssertGreaterThan(snapshot.dropped,0);XCTAssertTrue(snapshot.records.contains{$0.event == .eventsDropped})
    }
    func testDisableClearWriteFailureAndCorruptPreservation() async throws {
        let clock=Gate(),(log,defaults,folder)=fixture(clock:clock,beforeWrite:{try clock.write()})
        clock.failing(true);log.record(.talkTapped,context:log.context())
        let failed=await log.snapshot(owner:"device");XCTAssertNotNil(failed.warning)
        clock.failing(false);log.record(.captionSaved,context:log.context())
        let recovered=await log.snapshot(owner:"device");XCTAssertNil(recovered.warning);XCTAssertGreaterThan(recovered.dropped,0)
        log.setEnabled(false);log.record(.endRequested,context:log.context())
        let disabled=await log.snapshot(owner:"device");XCTAssertEqual(disabled.records.count,recovered.records.count)
        let reopened=AppDiagnostics(directory:folder,defaults:defaults,now:{clock.current()});XCTAssertFalse(reopened.enabled)
        await log.clear(owner:"device");let cleared=await log.snapshot(owner:"device");XCTAssertTrue(cleared.records.isEmpty)
        log.setEnabled(true);log.record(.talkTapped,context:log.context())
        let good=await log.snapshot(owner:"device"),file=try XCTUnwrap(good.file)
        let corrupt=Data("not a valid log".utf8);try corrupt.write(to:file)
        log.record(.endRequested,context:log.context());let held=await log.snapshot(owner:"device")
        XCTAssertNotNil(held.warning);XCTAssertNil(held.file);XCTAssertEqual(try Data(contentsOf:file),corrupt)
    }
    func testErrorCategoriesNeverNeedDescriptions() {
        XCTAssertEqual(AppDiagnostics.Failure.category(URLError(.timedOut)),.timeout)
        XCTAssertEqual(AppDiagnostics.Failure.category(URLError(.notConnectedToInternet)),.network)
        XCTAssertEqual(AppDiagnostics.Failure.category(CancellationError()),.cancelled)
        XCTAssertEqual(AppDiagnostics.Failure.category(NSError(domain:"secret",code:1,userInfo:[NSLocalizedDescriptionKey:"secret"])),.operation)
    }
    @MainActor func testActualCaptionFailureRetryCloseAndOrganizationFailureStayLinked() async throws {
        let (log,_,_)=fixture(),db=try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(isStoredInMemoryOnly:true)),context=db.mainContext
        let talk=VoiceConversation(date:Date().addingTimeInterval(-40*86400));talk.isJournalSession=true;context.insert(talk);try context.save()
        let captureDirectory=FileManager.default.temporaryDirectory.appending(path:UUID().uuidString);folders.append(captureDirectory)
        let capture=ConversationTurnCapture(enabled:true,directory:captureDirectory)
        capture.begin(id:talk.id,startedAt:talk.startedAt,dayKey:try VoiceConversationStore.resolveDayKey(for:talk,context:context))
        var fail=true
        let voice=VoiceJournalCoordinator(recoveryDirectory:captureDirectory.appending(path:"Recovery"),turnCapture:capture,saveCaption:{c in if fail{fail=false;throw CocoaError(.fileWriteOutOfSpace)};try c.save()},diagnostics:log)
        voice.configure(context:context,cloud:CloudSyncCoordinator(),persistence:JournalPersistence())
        func event(_ id:String)throws->LiveVoiceEvent {try LiveVoiceEvent(data:JSONSerialization.data(withJSONObject:["type":"session.input_transcript.delta","event_id":id,"delta":"PRIVATE TEST WORDS"]))}
        XCTAssertThrowsError(try voice.captureCaption(event("a"),conversation:talk))
        try voice.captureCaption(event("b"),conversation:talk)
        await voice.closed(confirmed:true,conversation:talk)
        let snapshot=await log.snapshot(owner:"device"),records=snapshot.records.filter{$0.sessionID==talk.id}
        XCTAssertTrue(records.contains{$0.event == .captionSaveFailed});XCTAssertTrue(records.contains{$0.event == .captionSaved})
        XCTAssertTrue(records.contains{$0.event == .captureClosed});XCTAssertTrue(records.contains{$0.event == .captureCloseSaved})
        XCTAssertTrue(records.contains{$0.event == .organizationFailed});XCTAssertEqual(Set(records.map(\.traceID)).count,1)
        let raw=try String(contentsOf:XCTUnwrap(snapshot.file));XCTAssertFalse(raw.contains("PRIVATE TEST WORDS"))
    }
    @MainActor func testBlockedStartIsLoggedBeforeAnyProviderOrKeyAccess() async {
        let (log,_,_)=fixture()
        // No configured context: this never attempts microphone, Keychain or a provider request.
        let isolated=VoiceJournalCoordinator(diagnostics:log)
        await isolated.start()
        let result=await log.snapshot(owner:"device")
        XCTAssertEqual(result.records.map(\.event),[.talkTapped,.startBlocked])
        XCTAssertEqual(Set(result.records.map(\.traceID)).count,1)
    }

    func testUnknownFileFieldsAreHeldWithoutOverwriteOrExport() async throws {
        let (log,_,_)=fixture();log.record(.talkTapped,context:log.context())
        let snapshot=await log.snapshot(owner:"device"),file=try XCTUnwrap(snapshot.file)
        var object=try JSONSerialization.jsonObject(with:Data(contentsOf:file)) as! [String:Any]
        object["unexpectedContent"]="PRIVATE CONTENT"
        let original=try JSONSerialization.data(withJSONObject:object);try original.write(to:file)
        log.record(.endRequested,context:log.context())
        let held=await log.snapshot(owner:"device")
        XCTAssertNil(held.file);XCTAssertNotNil(held.warning);XCTAssertEqual(try Data(contentsOf:file),original)
    }

    func testWriterWarningCannotCrossOwnerBoundary() async {
        let clock=Gate(),(log,_,_)=fixture(clock:clock,beforeWrite:{try clock.write()})
        let a="account:"+UUID().uuidString,b="account:"+UUID().uuidString
        log.bindOwner(a);clock.failing(true);log.record(.talkTapped,context:log.context())
        let failed=await log.snapshot(owner:a);XCTAssertNotNil(failed.warning)
        clock.failing(false);log.bindOwner(b)
        let other=await log.snapshot(owner:b)
        XCTAssertNil(other.warning);XCTAssertTrue(other.records.isEmpty)
    }

}
