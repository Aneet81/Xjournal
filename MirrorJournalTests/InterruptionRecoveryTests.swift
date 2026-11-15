import Foundation
import SwiftData
import XCTest
@testable import MirrorJournal

@MainActor
final class InterruptionRecoveryTests: XCTestCase {
    private var folders: [URL] = []
    override func tearDown() { folders.forEach { try? FileManager.default.removeItem(at: $0) }; folders = [] }
    private func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        folders.append(url); return url
    }
    private func fixture(_ text: String = "I tried. I tried.") throws -> (ModelContainer, VoiceConversation) {
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        // Held historical day prevents any paid organization request in these offline tests.
        let talk = VoiceConversation(date: Date.now.addingTimeInterval(-4 * 86400))
        talk.isJournalSession = true; db.mainContext.insert(talk)
        try VoiceConversationStore.receive(.init(conversation: talk, eventID: "u", speaker: "user", text: text), conversation: talk, context: db.mainContext)
        try VoiceConversationStore.receive(.init(conversation: talk, eventID: "a", speaker: "assistant", text: "Tell me more."), conversation: talk, context: db.mainContext)
        return (db, talk)
    }
    private func coordinator(_ db: ModelContainer, directory: URL, recover: @escaping (String, URL) async throws -> String) -> VoiceJournalCoordinator {
        let voice = VoiceJournalCoordinator(recoveryDirectory: directory, transcribeAudio: recover)
        voice.configure(context: db.mainContext, cloud: CloudSyncCoordinator(), persistence: JournalPersistence())
        return voice
    }
    func testUnexpectedServerCloseIsInterruptedAndNotifiesOnlyOnce() {
        let live = LiveVoiceSession(); var notifications: [Bool] = []
        live.onClosed = { notifications.append($0) }
        live.receivedServerClose()
        live.receivedServerClose()
        XCTAssertEqual(live.state, .failed)
        XCTAssertEqual(notifications, [false])
    }
    func testStoppedInterruptionImmediatelyAttemptsRecoveryAndPreservesBothSpeakers() async throws {
        let (db, talk) = try fixture(); var calls = 0
        let voice = coordinator(db, directory: folder()) { _, _ in calls += 1; return "I tried. I tried. More words." }
        await voice.closed(confirmed: false, conversation: talk)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(voice.audioRecovery.record(talk.id)?.phase, "review")
        XCTAssertNil(talk.recoveredUserWords)
        XCTAssertEqual(try VoiceConversationStore.userWords(for: talk, context: db.mainContext), "I tried. I tried.")
        let parts = try VoiceConversationStore.fragments(for: talk, context: db.mainContext)
        XCTAssertEqual(parts.map(\.speaker), ["user", "assistant"])
        XCTAssertEqual(parts.last?.text, "Tell me more.")
    }
    func testExactMatchKeepsCaptionSourceAndRepeatedSentences() async throws {
        let (db, talk) = try fixture()
        let voice = coordinator(db, directory: folder()) { _, _ in "I tried. I tried." }
        await voice.recoverPending()
        XCTAssertEqual(voice.audioRecovery.record(talk.id)?.phase, "resolved")
        XCTAssertNil(talk.recoveredUserWords)
        XCTAssertFalse(AudioRecoveryLedger.agrees(captions: "I tried. I tried.", recovered: "I tried."))
        XCTAssertFalse(AudioRecoveryLedger.agrees(captions: "Words.", recovered: "words."))
    }
    func testUnavailableRecognitionWaitsForExplicitRetryAndRetainsAttemptHistory() async throws {
        let (db, talk) = try fixture(); var calls = 0
        let voice = coordinator(db, directory: folder()) { _, _ in
            calls += 1
            if calls == 1 { throw JournalRecordingError.message("Unavailable synthetic recognizer") }
            return "Different recovered words."
        }
        await voice.recoverPending()
        XCTAssertEqual(voice.audioRecovery.record(talk.id)?.phase, "failed")
        await voice.recoverPending()
        XCTAssertEqual(calls, 1)
        await voice.retryAudioRecovery(talk.id)
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(voice.audioRecovery.record(talk.id)?.attempts.count, 2)
        XCTAssertEqual(voice.audioRecovery.record(talk.id)?.phase, "review")
        XCTAssertNil(talk.recoveredUserWords)
    }
    func testCancellationQueuesAndRelaunchRetriesBeforeDayLock() async throws {
        let (db, talk) = try fixture(); let directory = folder()
        let voice = coordinator(db, directory: directory) { _, _ in throw CancellationError() }
        await voice.recoverPending()
        XCTAssertEqual(voice.audioRecovery.record(talk.id)?.phase, "queued")
        var calls = 0
        let reopened = coordinator(db, directory: directory) { _, _ in calls += 1; return "New recovery." }
        await reopened.recoverPending()
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(reopened.audioRecovery.record(talk.id)?.phase, "review")
    }
    func testKilledRunningAttemptReopensQueued() throws {
        let directory = folder(), id = UUID()
        let ledger = AudioRecoveryLedger(directory: directory)
        try ledger.register(id: id, audioName: "live-test.caf")
        try ledger.stopped(id: id, audioName: "live-test.caf", at: .now, interrupted: true)
        try ledger.update(id) { $0.phase = "running" }
        XCTAssertEqual(AudioRecoveryLedger(directory: directory).record(id)?.phase, "queued")
    }
    func testExplicitChoiceRetainsCaptionsAndRerunDoesNotReplaceChosenSource() async throws {
        let (db, talk) = try fixture(); var calls = 0
        let voice = coordinator(db, directory: folder()) { _, _ in calls += 1; return calls == 1 ? "Recovered first." : "Recovered second." }
        await voice.recoverPending()
        await voice.chooseRecovery(talk.id, useRecovered: true)
        XCTAssertEqual(talk.recoveredUserWords, "Recovered first.")
        await voice.retryAudioRecovery(talk.id)
        XCTAssertEqual(talk.recoveredUserWords, "Recovered first.")
        XCTAssertEqual(voice.audioRecovery.record(talk.id)?.latestText, "Recovered second.")
        XCTAssertEqual(voice.audioRecovery.record(talk.id)?.attempts.count, 2)
        XCTAssertEqual(try VoiceConversationStore.fragments(for: talk, context: db.mainContext).first?.text, "I tried. I tried.")
    }
    func testAlreadySavedJournalCanRerunWithoutChangingItsSource() async throws {
        let (db, talk) = try fixture(); let directory = folder()
        talk.applied = true; talk.recoveredUserWords = "Previously accepted words."
        let voice = coordinator(db, directory: directory) { _, _ in "New uncertain recovery." }
        try voice.audioRecovery.stopped(id: talk.id, audioName: talk.audioName, at: .now, interrupted: true)
        try voice.audioRecovery.update(talk.id) { $0.phase = "resolved" }
        await voice.retryAudioRecovery(talk.id)
        XCTAssertEqual(voice.audioRecovery.record(talk.id)?.phase, "review")
        XCTAssertEqual(talk.recoveredUserWords, "Previously accepted words.")
        await voice.chooseRecovery(talk.id, useRecovered: true)
        XCTAssertEqual(talk.recoveredUserWords, "Previously accepted words.")
        await voice.chooseRecovery(talk.id, useRecovered: false)
        XCTAssertEqual(voice.audioRecovery.record(talk.id)?.phase, "resolved")
    }
    func testLegacyRecoveredSourceCanBeExplicitlyRerun() async throws {
        let (db, talk) = try fixture(); var calls = 0
        talk.recoveredUserWords = "Historical recovered source."
        let voice = coordinator(db, directory: folder()) { _, _ in calls += 1; return "A new candidate." }
        await voice.recoverPending()
        XCTAssertEqual(calls, 0)
        await voice.retryAudioRecovery(talk.id)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(talk.recoveredUserWords, "Historical recovered source.")
        XCTAssertEqual(voice.audioRecovery.record(talk.id)?.phase, "review")
    }
    func testPartialOrganizationCannotHaveItsSourceReplaced() async throws {
        let (db, talk) = try fixture()
        let voice = coordinator(db, directory: folder()) { _, _ in "Different source." }
        await voice.recoverPending()
        talk.state = "partiallySaved" // A restored partial session with a missing ledger must also be held.
        try db.mainContext.save()
        await voice.chooseRecovery(talk.id, useRecovered: true)
        XCTAssertNil(talk.recoveredUserWords)
        XCTAssertEqual(voice.audioRecovery.record(talk.id)?.phase, "review")
        XCTAssertNotNil(voice.error)
    }
    func testExpiryOnlyDeletesNewResolvedAppliedFilesAfter48Hours() throws {
        let directory = folder(), ledger = AudioRecoveryLedger(directory: folder())
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stop = Date(timeIntervalSince1970: 10000)
        let managed = UUID(), pending = UUID(), legacy = UUID()
        for id in [managed, pending, legacy] {
            let name = "live-\(id).caf"
            try Data("synthetic".utf8).write(to: directory.appending(path: name))
            if id != legacy { try ledger.register(id: id, audioName: name) }
            try ledger.stopped(id: id, audioName: name, at: stop, interrupted: id == pending)
        }
        let applied: Set<UUID> = [managed, legacy]
        try ledger.expire(appliedIDs: applied, directory: directory, now: stop.addingTimeInterval(48 * 3600 - 1))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 3)
        try ledger.expire(appliedIDs: applied, directory: directory, now: stop.addingTimeInterval(48 * 3600))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 2)
        XCTAssertEqual(ledger.record(managed)?.phase, "expired")
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appending(path: "live-\(legacy).caf").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appending(path: "live-\(pending).caf").path))
    }
    func testCorruptLedgerCannotOverwriteEvidence() throws {
        let directory = folder()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "recovery.json"), original = Data("broken evidence".utf8)
        try original.write(to: url)
        let ledger = AudioRecoveryLedger(directory: directory)
        XCTAssertThrowsError(try ledger.register(id: UUID(), audioName: "live-test.caf"))
        XCTAssertEqual(try Data(contentsOf: url), original)
    }
    func testRestoredCaptionsCanBeExplicitlyChosenWhenAudioWasNeverBackedUp() async throws {
        let (db, talk) = try fixture()
        talk.audioName = "" // Cloud restoration deliberately has no local audio file.
        let voice = coordinator(db, directory: folder()) { _, _ in throw JournalRecordingError.message("No local recording") }
        await voice.recoverPending()
        XCTAssertEqual(voice.audioRecovery.record(talk.id)?.phase, "failed")
        XCTAssertFalse(talk.applied)
        await voice.chooseRecovery(talk.id, useRecovered: false)
        XCTAssertEqual(voice.audioRecovery.record(talk.id)?.phase, "resolved")
        XCTAssertEqual(try VoiceConversationStore.userWords(for: talk, context: db.mainContext), "I tried. I tried.")
        XCTAssertNil(talk.recoveredUserWords)
    }
    func testFailedRecoveryWithoutSavedUserWordsCannotBeMarkedResolved() async throws {
        let (db, talk) = try fixture("")
        let voice = coordinator(db, directory: folder()) { _, _ in throw JournalRecordingError.message("No local recording") }
        await voice.recoverPending()
        await voice.chooseRecovery(talk.id, useRecovered: false)
        XCTAssertEqual(voice.audioRecovery.record(talk.id)?.phase, "failed")
        XCTAssertNotNil(voice.error)
    }

    func testFailedRecoveryMutationDoesNotAppearSavedOrBecomeExpiryEligible() throws {
        let directory=folder(), ledger=AudioRecoveryLedger(directory:directory)
        let id=UUID(); try ledger.register(id:id,audioName:"live-test.caf")
        try ledger.stopped(id:id,audioName:"live-test.caf",at:Date(timeIntervalSince1970:0),interrupted:true)
        let saved=try Data(contentsOf:ledger.url)
        // Replace only this disposable test directory with a file to force a write failure.
        try FileManager.default.removeItem(at:directory); try Data().write(to:directory)
        XCTAssertThrowsError(try ledger.update(id) { $0.phase="resolved"; $0.choice="captions" })
        let record=try XCTUnwrap(ledger.record(id)); XCTAssertEqual(record.phase,"queued"); XCTAssertNil(record.choice)
        XCTAssertFalse(ledger.eligibleForExpiry(record,applied:true,now:.now))
        XCTAssertThrowsError(try ledger.register(id:UUID(),audioName:"live-new.caf")); XCTAssertEqual(ledger.records.count,1)
        try FileManager.default.removeItem(at:directory); try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        try saved.write(to:ledger.url)
        let reopened=AudioRecoveryLedger(directory:directory); XCTAssertEqual(reopened.record(id)?.phase,"queued")
    }

    func testExpiryRejectsUnexpectedSymlinkAndPreservesRecoveryRecord() throws {
        let directory=folder(), ledger=AudioRecoveryLedger(directory:folder())
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let target=directory.appending(path:"original.caf"), link=directory.appending(path:"live-link.caf")
        let saved=Data("synthetic original".utf8); try saved.write(to:target)
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:target)
        let id=UUID(); try ledger.register(id:id,audioName:link.lastPathComponent)
        try ledger.stopped(id:id,audioName:link.lastPathComponent,at:Date(timeIntervalSince1970:0),interrupted:false)
        XCTAssertThrowsError(try ledger.expire(appliedIDs:[id],directory:directory))
        XCTAssertEqual(try Data(contentsOf:target),saved); XCTAssertEqual(ledger.record(id)?.phase,"resolved")
        try FileManager.default.removeItem(at:link); try saved.write(to:link)
        let alias=folder(); try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:directory)
        XCTAssertThrowsError(try ledger.expire(appliedIDs:[id],directory:alias))
        XCTAssertEqual(try Data(contentsOf:link),saved); XCTAssertEqual(ledger.record(id)?.phase,"resolved")
    }

    func testCoordinatorLedgerFailureCannotPersistUnconfirmedRecoveredChoice() async throws {
        let (db,talk)=try fixture(); let directory=folder()
        let voice=coordinator(db,directory:directory) { _,_ in "A separate recovered candidate." }
        await voice.recoverPending()
        let saved=try Data(contentsOf:voice.audioRecovery.url)
        try FileManager.default.removeItem(at:directory); try Data().write(to:directory)
        await voice.chooseRecovery(talk.id,useRecovered:true)
        let read=ModelContext(db); read.autosaveEnabled=false
        XCTAssertNil(try read.fetch(FetchDescriptor<VoiceConversation>()).first?.recoveredUserWords)
        XCTAssertFalse(try XCTUnwrap(voice.audioRecovery.record(talk.id)).resolved)
        XCTAssertNotNil(voice.error)
        try FileManager.default.removeItem(at:directory); try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true); try saved.write(to:voice.audioRecovery.url)
        let reopened=coordinator(db,directory:directory) { _,_ in "Unused candidate." }
        await reopened.chooseRecovery(talk.id,useRecovered:false)
        XCTAssertNil(talk.recoveredUserWords)
        XCTAssertEqual(try VoiceConversationStore.userWords(for:talk,context:db.mainContext),"I tried. I tried.")
        XCTAssertEqual(reopened.audioRecovery.record(talk.id)?.latestText,"A separate recovered candidate.")
    }

    private func exerciseChoiceFailure(_ stage: String, keepExisting: Bool, priorRecovered: String? = nil) async throws {
        let store=folder(); try FileManager.default.createDirectory(at:store,withIntermediateDirectories:true)
        let storeURL=store.appending(path:"synthetic.store")
        let db=try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(url:storeURL))
        db.mainContext.autosaveEnabled=false
        let talk=VoiceConversation(); talk.isJournalSession=true; talk.audioName="live-\(talk.id).caf"; db.mainContext.insert(talk)
        for (id,speaker,text) in [("u","user","I tried. I tried."),("a","assistant","Original agent reply.")] {
            try VoiceConversationStore.receive(.init(conversation:talk,eventID:id,speaker:speaker,text:text),conversation:talk,context:db.mainContext)
        }
        talk.recoveredUserWords=priorRecovered; try db.mainContext.save()
        let directory=folder(); var armed=false, saves=0, organized:[String]=[]
        let ledger=AudioRecoveryLedger(directory:directory) { data,url in
            let rows=try JSONSerialization.jsonObject(with:data) as! [[String:Any]]
            if armed && ((stage == "confirm" && rows.first?["phase"] as? String == "choiceConfirmed") || (stage == "final" && rows.first?["phase"] as? String == "resolved")) {
                throw NSError(domain:"SyntheticChoiceLedgerFailure",code:1)
            }
            try data.write(to:url,options:.atomic)
        }
        let voice=VoiceJournalCoordinator(recoveryLedger:ledger,saveRecoveryChoice:{ context in
            saves += 1
            if armed && ((stage == "projection" && saves == 1) || (stage == "clear" && saves == 2)) { throw NSError(domain:"SyntheticChoiceStoreFailure",code:1) }
            try context.save()
        },organizeOverride:{ value in organized.append(try VoiceConversationStore.userWords(for:value,context:db.mainContext)) })
        // Configure the existing recognizer dependency without requesting an actual microphone/model.
        // Exercise the retained legacy-choice recovery contract; production full-transcript conversion is covered separately.
        let recovering=VoiceJournalCoordinator(transcribeAudio:{ _,_ in "A recovered candidate." },recoveryLedger:ledger,organizeOverride:{ _ in })
        recovering.configure(context:db.mainContext,cloud:CloudSyncCoordinator(configuration:{nil}),persistence:JournalPersistence())
        try ledger.register(id:talk.id,audioName:talk.audioName)
        await recovering.recoverPending()
        if priorRecovered != nil { await recovering.retryAudioRecovery(talk.id) }
        try ledger.update(talk.id) { $0.stoppedAt=Date.now.addingTimeInterval(-3 * 86400) }
        voice.configure(context:db.mainContext,cloud:CloudSyncCoordinator(configuration:{nil}),persistence:JournalPersistence())
        armed=true
        await voice.chooseRecovery(talk.id,useRecovered:true)
        let pending=try XCTUnwrap(ledger.record(talk.id)); XCTAssertNotNil(pending.pendingChoice,stage); XCTAssertFalse(pending.resolved,stage)
        XCTAssertFalse(ledger.eligibleForExpiry(pending,applied:true,now:.now),stage); XCTAssertTrue(organized.isEmpty,stage)
        XCTAssertEqual(pending.latestText,"A recovered candidate.")
        let reopenedDB=try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(url:storeURL)); reopenedDB.mainContext.autosaveEnabled=false
        let restored=try XCTUnwrap(reopenedDB.mainContext.fetch(FetchDescriptor<VoiceConversation>()).first)
        XCTAssertEqual(restored.recoveredUserWords,stage == "projection" ? priorRecovered : "A recovered candidate.",stage)
        restored.closeConfirmed=true; try reopenedDB.mainContext.save() // Normal-close flags cannot bypass the choice hold.
        let reopenedLedger=AudioRecoveryLedger(directory:directory)
        let reopened=VoiceJournalCoordinator(transcribeAudio:{ _,_ in XCTFail("Pending choice must not rerun recognition"); return "Unexpected." },recoveryLedger:reopenedLedger,organizeOverride:{ value in organized.append(try VoiceConversationStore.userWords(for:value,context:reopenedDB.mainContext)) })
        reopened.configure(context:reopenedDB.mainContext,cloud:CloudSyncCoordinator(configuration:{nil}),persistence:JournalPersistence())
        await reopened.recoverPending(); XCTAssertTrue(organized.isEmpty,stage)
        await reopened.retryAudioRecovery(talk.id); XCTAssertTrue(organized.isEmpty,stage); XCTAssertNotNil(reopenedLedger.record(talk.id)?.pendingChoice)
        await reopened.chooseRecovery(talk.id,useRecovered:!keepExisting)
        XCTAssertEqual(organized,[keepExisting ? (priorRecovered ?? "I tried. I tried.") : "A recovered candidate."],stage)
        XCTAssertEqual(restored.recoveredUserWords,keepExisting ? priorRecovered : "A recovered candidate.",stage)
        let resolved=try XCTUnwrap(reopenedLedger.record(talk.id)); XCTAssertTrue(resolved.resolved,stage); XCTAssertNil(resolved.pendingChoice)
        XCTAssertEqual(resolved.latestText,"A recovered candidate."); XCTAssertFalse(resolved.choiceHistory?.isEmpty ?? true)
        XCTAssertEqual(try VoiceConversationStore.fragments(for:restored,context:reopenedDB.mainContext).map(\.speaker),["user","assistant"])
        let after=AudioRecoveryLedger(directory:directory); XCTAssertTrue(try XCTUnwrap(after.record(talk.id)).resolved)
    }
    func testChoiceWriteFailuresRemainHeldAcrossReopenUntilRecoveredRetry() async throws {
        for stage in ["projection","confirm","clear","final"] { try await exerciseChoiceFailure(stage,keepExisting:false) }
    }
    func testKeepingExistingAfterPartialChoiceRestoresPriorSourceAndKeepsCandidate() async throws {
        for stage in ["projection","confirm","clear","final"] { try await exerciseChoiceFailure(stage,keepExisting:true) }
    }
    func testLegacyUnconfirmedRecoveredSourceCannotBeBlessedByAnExactCaptionRerun() async throws {
        let (db,talk)=try fixture(); talk.date=DateKeys.startOfDay(for:.now); talk.journalDayKey=DateKeys.dayKey(for:.now); talk.recoveredUserWords="Unverified old projection."; talk.closeConfirmed=true; try db.mainContext.save()
        var organized=0, calls=0
        let voice=VoiceJournalCoordinator(recoveryDirectory:folder(),transcribeAudio:{ _,_ in calls += 1; return "I tried. I tried." },organizeOverride:{ _ in organized += 1 })
        voice.configure(context:db.mainContext,cloud:CloudSyncCoordinator(configuration:{nil}),persistence:JournalPersistence())
        await voice.recoverPending(); XCTAssertEqual(calls,0); XCTAssertEqual(organized,0)
        await voice.retryAudioRecovery(talk.id); XCTAssertEqual(calls,1); XCTAssertEqual(organized,0)
        XCTAssertFalse(try XCTUnwrap(voice.audioRecovery.record(talk.id)).resolved)
        XCTAssertEqual(talk.recoveredUserWords,"Unverified old projection.")
    }
    func testRestoredHoldMarkerWithoutLocalLedgerNeedsExplicitReview() async throws {
        let source=try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        let original=VoiceConversation(); original.isJournalSession=true; original.recoveredUserWords="A projected candidate from a prior phone."
        original.failure=AudioRecoveryLedger.choiceHoldMessage; original.closeConfirmed=true; original.endedAt = .now; source.mainContext.insert(original)
        try VoiceConversationStore.receive(.init(conversation:original,eventID:"u",speaker:"user",text:"Original saved caption."),conversation:original,context:source.mainContext)
        let records=try SupabaseSnapshots.capture(source.mainContext)
        let db=try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(isStoredInMemoryOnly:true))
        try SupabaseSnapshots.restore(records,container:db)
        let talk=try XCTUnwrap(db.mainContext.fetch(FetchDescriptor<VoiceConversation>()).first)
        var organized=0
        let voice=VoiceJournalCoordinator(recoveryDirectory:folder(),transcribeAudio:{ _,_ in XCTFail("Held restore must not auto-recognize"); return "Unused." },organizeOverride:{ _ in organized += 1 })
        voice.configure(context:db.mainContext,cloud:CloudSyncCoordinator(configuration:{nil}),persistence:JournalPersistence())
        await voice.recoverPending(); XCTAssertEqual(organized,0); XCTAssertEqual(talk.failure,AudioRecoveryLedger.choiceHoldMessage)
        XCTAssertTrue(try XCTUnwrap(voice.audioRecovery.record(talk.id)).needsReview)
        await voice.chooseRecovery(talk.id,useRecovered:false)
        XCTAssertEqual(organized,1); XCTAssertNotEqual(talk.failure,AudioRecoveryLedger.choiceHoldMessage)
        XCTAssertEqual(talk.recoveredUserWords,"A projected candidate from a prior phone.")
        XCTAssertEqual(try VoiceConversationStore.fragments(for:talk,context:db.mainContext).first?.text,"Original saved caption.")
    }
    func testKeepingExistingAfterFailurePreservesEarlierRecoveredSourceToo() async throws {
        for stage in ["confirm","final"] { try await exerciseChoiceFailure(stage,keepExisting:true,priorRecovered:"Previously selected recovered words.") }
    }

    func testConfirmedReceiptAndRolledBackProjectionAreHeldUntilExplicitRetry() async throws {
        let (db,talk)=try fixture(); talk.date=DateKeys.startOfDay(for:.now); talk.journalDayKey=DateKeys.dayKey(for:.now); try db.mainContext.save()
        let directory=folder(); var organized=0
        let first=VoiceJournalCoordinator(recoveryDirectory:directory,transcribeAudio:{ _,_ in "A recovered candidate." },organizeOverride:{ _ in organized += 1 })
        first.configure(context:db.mainContext,cloud:CloudSyncCoordinator(configuration:{nil}),persistence:JournalPersistence())
        await first.recoverPending(); await first.chooseRecovery(talk.id,useRecovered:true); XCTAssertEqual(organized,1)
        talk.recoveredUserWords=nil; try db.mainContext.save() // Simulate independently restored older SQL with newer JSON.
        let reopened=VoiceJournalCoordinator(recoveryDirectory:directory,transcribeAudio:{ _,_ in XCTFail("Mismatched choice must stay held"); return "Unused." },organizeOverride:{ _ in organized += 1 })
        reopened.configure(context:db.mainContext,cloud:CloudSyncCoordinator(configuration:{nil}),persistence:JournalPersistence())
        await reopened.recoverPending(); XCTAssertEqual(organized,1)
        XCTAssertNotNil(reopened.audioRecovery.record(talk.id)?.pendingChoice)
        XCTAssertFalse(try XCTUnwrap(reopened.audioRecovery.record(talk.id)).resolved)
        await reopened.chooseRecovery(talk.id,useRecovered:false)
        XCTAssertEqual(organized,2); XCTAssertNil(talk.recoveredUserWords)
        XCTAssertEqual(reopened.audioRecovery.record(talk.id)?.latestText,"A recovered candidate.")
    }

}
