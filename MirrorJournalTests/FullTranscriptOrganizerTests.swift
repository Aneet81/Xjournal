import XCTest
import SwiftData
import Observation
import os
@testable import MirrorJournal

final class FullTranscriptOrganizerTests: XCTestCase {
    private func object() -> [String: Any] {
        var value = Dictionary(uniqueKeysWithValues: FullJournalFields.textNames.map { ($0, "" as Any) })
        value["journal"] = "I worked 2-3 hours, less focused. I tried. I tried."
        value["workHours"] = "2-3 hours, less focused"
        value["rating"] = NSNull()
        return value
    }
    func testFullRequestContainsExactlyOneUncutTranscriptAndNoSourceMetadata() throws {
        let transcript = "User: " + String(repeating: "I tried. 静かな朝 🙂\n", count: 9_000) + "\nAssistant: How was it?\nUser: Better."
        let request = try FullTranscriptOrganizer.request(transcript: transcript, key: "synthetic-not-a-key")
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertGreaterThan(transcript.count, 100_000)
        XCTAssertEqual(payload["input"] as? String, transcript)
        XCTAssertEqual(payload["model"] as? String, "gpt-6-luna")
        XCTAssertEqual(payload["instructions"] as? String, FullTranscriptOrganizer.instructions)
        XCTAssertFalse(payload["store"] as? Bool ?? true)
        XCTAssertNil(payload["max_output_tokens"]) // No inherited 8,000-token truncation cap.
        XCTAssertTrue(FullTranscriptOrganizer.instructions.contains("The Journal keeps every user utterance verbatim in order."))
        XCTAssertTrue(FullTranscriptOrganizer.instructions.contains("takeaways in your own words"))
        XCTAssertTrue(FullTranscriptOrganizer.instructions.contains("Leave a field empty if the user did not supply evidence for it."))
        for absent in ["sentence_ids", "CONVERSATION_FOR_CONTEXT_ONLY", "JOURNAL_DATE", "USER_SENTENCES"] {
            XCTAssertFalse(String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self).contains(absent))
        }
    }
    func testRecallDiscussionRemainsUncutOrganizerInputWithCompleteUserCoverageInstructions() throws {
        let transcript = "User: I repaired my bicycle.\nAssistant: How did it go?\nUser: Read June 4, 2026.\nAssistant: You wrote that you swam that day.\nUser: No, June 5.\nAssistant: Checking June 5.\nUser: I also cleaned the chain today.\nUser: Thanks. Thanks."
        let request = try FullTranscriptOrganizer.request(transcript: transcript, key: "synthetic-not-a-key")
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(payload["input"] as? String, transcript)
        let instructions = try XCTUnwrap(payload["instructions"] as? String)
        XCTAssertTrue(instructions.contains("Include every user utterance in journal"))
        XCTAssertTrue(instructions.contains("during\n    and after historical recall") || instructions.contains("during\nand after historical recall"))
        XCTAssertTrue(instructions.contains("a lookup question is not a reported value"))
        XCTAssertTrue(instructions.contains("do not copy them into journal or highlight fields"))
    }
    func testFieldsPreserveOriginalWhitespaceRangesAndRepetitions() throws {
        var value = object()
        value["journal"] = "  I tried.\nI tried.  "
        value["rating"] = 3.5
        let fields = try FullJournalFields.decode(JSONSerialization.data(withJSONObject: value))
        XCTAssertEqual(fields.journal, "  I tried.\nI tried.  ")
        XCTAssertEqual(fields.workHours, "2-3 hours, less focused")
        XCTAssertEqual(fields.rating, 3.5)
    }
    func testOnlyFieldShapeAndTypesAreValidated() throws {
        var value = object()
        XCTAssertNoThrow(try FullJournalFields.decode(JSONSerialization.data(withJSONObject: value)))
        value["rating"] = true
        XCTAssertThrowsError(try FullJournalFields.decode(JSONSerialization.data(withJSONObject: value)))
        value["rating"] = "4"
        XCTAssertThrowsError(try FullJournalFields.decode(JSONSerialization.data(withJSONObject: value)))
        value["rating"] = NSNull(); value["journal"] = ["sentence_ids": [0]]
        XCTAssertThrowsError(try FullJournalFields.decode(JSONSerialization.data(withJSONObject: value)))
        value = object(); value["extra"] = "unexpected"
        XCTAssertThrowsError(try FullJournalFields.decode(JSONSerialization.data(withJSONObject: value)))
        value = object(); value.removeValue(forKey: "rating")
        XCTAssertThrowsError(try FullJournalFields.decode(JSONSerialization.data(withJSONObject: value)))
    }
}

@MainActor final class FullTranscriptApplicationTests: XCTestCase {
    func testFullApplicationPreservesFractionalRatingAndRetriesWithoutDuplicate() throws {
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = db.mainContext
        let talk = VoiceConversation(date: .now)
        talk.isJournalSession = true; talk.endedAt = .now; talk.closeConfirmed = false
        talk.recoveredUserWords = "A different recovered sentence."
        context.insert(talk); try context.save()
        let key = try VoiceConversationStore.resolveDayKey(for: talk, context: context)
        let session = TurnSession(conversationID: talk.id.uuidString, dayKey: key, timeZone: "UTC", startedAt: talk.startedAt, endedAt: talk.endedAt, state: "interrupted", revision: 10)
        let package = SessionTranscript(session: session, recovery: .init(operationID: UUID(), text: "I worked. I worked."))
        let fields = FullJournalFields(wakeUp: "", studyHours: "", workHours: "2-3 hours", didRight: "", learned: "", forTomorrow: "", journal: "I worked. I worked.", didWrong: "", bedtime: "", rating: 3.5)
        let result = try VoiceOrganizationRecovery.applyFull(fields, package: package, talk: talk, context: context)
        XCTAssertTrue(result.complete)
        XCTAssertEqual(result.entry?.journal, fields.journal)
        XCTAssertEqual(result.entry?.ratingNumber, 3.5)
        XCTAssertEqual(result.entry?.ratingText, "3.5")
        _ = try VoiceOrganizationRecovery.applyFull(fields, package: package, talk: talk, context: context)
        let receipts = try context.fetch(FetchDescriptor<VoiceJournalContribution>())
        XCTAssertEqual(receipts.count, 1)
        let receipt = try XCTUnwrap(receipts.first)
        let sections = try JSONDecoder().decode(VoiceJournalSections.self, from: receipt.sections)
        XCTAssertEqual(sections.organizationSourceRevision, 10)
        XCTAssertEqual(sections.sourceKind, "fullTranscript")
        XCTAssertEqual(receipt.userWords, "")
        XCTAssertEqual(try ContributionBackup(receipt).sourceRevision, 10)
        let receiptRow = try SupabaseRecord.make("session_contributions", talk.id.uuidString, day: key, conversation: talk.id.uuidString, value: ContributionBackup(receipt))
        let journalRow = try SupabaseRecord.make("journal_entries", key, day: key, value: JournalBackup(try XCTUnwrap(result.entry)))
        let receiptAck = SupabaseBackup.Receipt(digest: try SupabaseBackup.digest(receiptRow), revision: 1)
        let journalAck = SupabaseBackup.Receipt(digest: try SupabaseBackup.digest(journalRow), revision: 1)
        XCTAssertTrue(try SupabaseBackup.confirmedOrganizations([receiptRow, journalRow], receipts: [receiptRow.identity: receiptAck]).isEmpty)
        let confirmed = try SupabaseBackup.confirmedOrganizations([receiptRow, journalRow], receipts: [receiptRow.identity: receiptAck, journalRow.identity: journalAck])
        XCTAssertEqual(confirmed.first?.0, talk.id); XCTAssertEqual(confirmed.first?.1, 10)
        XCTAssertEqual(result.entry?.journal, fields.journal)
    }
    func testHistoricalRequestsAndLaterUserSpeechPersistWithoutAssistantFactsOrDuplicates() throws {
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = db.mainContext, talk = VoiceConversation(date: .now)
        talk.isJournalSession = true; talk.endedAt = .now; talk.closeConfirmed = true
        context.insert(talk); try context.save()
        let key = try VoiceConversationStore.resolveDayKey(for: talk, context: context)
        let transcript = "User: I repaired my bicycle.\nAssistant: How did it go?\nUser: Read June 4, 2026.\nAssistant: You woke at nine on June 4.\nUser: No, June 5.\nUser: I also cleaned the chain today.\nUser: Thanks. Thanks."
        let package = try JSONDecoder().decode(SessionTranscript.self, from: JSONSerialization.data(withJSONObject: ["schemaVersion": 4, "conversationID": talk.id.uuidString, "revision": 10, "dayKey": key, "startedAt": talk.startedAt.timeIntervalSinceReferenceDate, "endedAt": talk.endedAt!.timeIntervalSinceReferenceDate, "state": "ended", "transcript": transcript]))
        let userWords = "I repaired my bicycle.\nRead June 4, 2026.\nNo, June 5.\nI also cleaned the chain today.\nThanks. Thanks."
        let fields = FullJournalFields(wakeUp: "", studyHours: "", workHours: "", didRight: "", learned: "", forTomorrow: "", journal: userWords, didWrong: "", bedtime: "", rating: nil)
        let outcome = try VoiceOrganizationRecovery.applyFull(fields, package: package, talk: talk, context: context)
        XCTAssertEqual(outcome.entry?.journal, userWords)
        XCTAssertEqual(outcome.entry?.wakeUp, "")
        XCTAssertFalse(outcome.entry?.journal.contains("woke at nine") ?? true)
        _ = try VoiceOrganizationRecovery.applyFull(fields, package: package, talk: talk, context: context)
        XCTAssertEqual(outcome.entry?.journal, userWords)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 1)
    }
    func testLegacyPartialResultIsReplacedOnceAndManualEditsAreHeld() async throws {
        for edit in [false, true] {
            let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            let context = db.mainContext, talk = VoiceConversation(date: .now)
            talk.isJournalSession = true; talk.endedAt = .now; talk.closeConfirmed = true
            context.insert(talk)
            let words = "I walked. I learned patience."
            try VoiceConversationStore.receive(.init(conversation: talk, eventID: "old", speaker: "user", text: words), conversation: talk, context: context)
            let partial = try await VoiceOrganizationRecovery.resume(talk, context: context) { _,_,_ in
                .init(accepted: ["journal": .init(value: "I walked.", evidence: "I walked.")], settled: VoiceOrganizationRecovery.names.subtracting(["learned"]))
            }
            XCTAssertFalse(partial.complete)
            let entry = try XCTUnwrap(partial.entry)
            if edit { entry.journal = "My manual edit."; entry.updatedAt = .now; try context.save() }
            let day = try VoiceConversationStore.resolveDayKey(for: talk, context: context)
            let source = TurnSession(conversationID: talk.id.uuidString, dayKey: day, timeZone: "UTC", startedAt: talk.startedAt, endedAt: talk.endedAt, state: "ended", revision: 5)
            let package = SessionTranscript(session: source)
            let fields = FullJournalFields(wakeUp: "", studyHours: "", workHours: "", didRight: "", learned: "I learned patience.", forTomorrow: "", journal: words, didWrong: "", bedtime: "", rating: nil)
            if edit {
                XCTAssertThrowsError(try VoiceOrganizationRecovery.applyFull(fields, package: package, talk: talk, context: context))
                XCTAssertEqual(entry.journal, "My manual edit.")
                XCTAssertFalse(talk.applied)
            } else {
                _ = try VoiceOrganizationRecovery.applyFull(fields, package: package, talk: talk, context: context)
                XCTAssertEqual(entry.journal, words)
                XCTAssertEqual(entry.learned, "I learned patience.")
                XCTAssertTrue(talk.applied)
            }
        }
    }

}

@MainActor final class FullTranscriptCoordinatorTests: XCTestCase {
    private var folders: [URL] = []
    override func tearDown() { folders.forEach { try? FileManager.default.removeItem(at: $0) }; folders = [] }
    private func fixture(persistent: Bool = false) throws -> (ModelContainer, VoiceConversation, ConversationTurnCapture, URL) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "full-coordinator-" + UUID().uuidString)
        folders.append(folder)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let config = persistent ? ModelConfiguration(url:folder.appending(path:"journal.store")) : ModelConfiguration(isStoredInMemoryOnly:true)
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: config)
        let talk = VoiceConversation(date: .now); talk.isJournalSession = true
        db.mainContext.insert(talk); try db.mainContext.save()
        let capture = ConversationTurnCapture(enabled: true, directory: folder.appending(path: "capture"))
        capture.begin(id: talk.id, startedAt: talk.startedAt, dayKey: try VoiceConversationStore.resolveDayKey(for: talk, context: db.mainContext))
        return (db, talk, capture, folder)
    }
    private func fields(_ text: String) -> FullJournalFields {
        .init(wakeUp: "", studyHours: "", workHours: "", didRight: "", learned: "", forTomorrow: "", journal: text, didWrong: "", bedtime: "", rating: nil)
    }
    private func captions(_ voice: VoiceJournalCoordinator, _ talk: VoiceConversation) throws {
        for (index, item) in [("user", "I tried. "), ("user", "I tried."), ("assistant", "Tell me more.")].enumerated() {
            let event = try LiveVoiceEvent(data: JSONSerialization.data(withJSONObject: ["type": item.0 == "user" ? "session.input_transcript.delta" : "session.output_transcript.delta", "event_id": "caption-\(index)", "delta": item.1, "start_ms": index * 100, "end_ms": index * 100 + 50]), receivedAt: talk.startedAt)
            try voice.captureCaption(event, conversation: talk)
        }
    }
    func testOlderCloudHoldDoesNotMislabelSuccessfulInterruptedJournalAsCaptionStorageFailure() async throws {
        let (db, talk, capture, folder) = try fixture()
        let oldDate = Calendar.current.date(byAdding: .day, value: -3, to: Date())!
        let older = VoiceConversation(date: oldDate); older.isJournalSession = true
        older.endedAt = oldDate.addingTimeInterval(5); older.state = "readOnly"
        db.mainContext.insert(older); try db.mainContext.save()
        let day = try VoiceConversationStore.resolveDayKey(for: older, context: db.mainContext)
        capture.begin(id: older.id, startedAt: older.startedAt, dayKey: day)
        let event = try LiveVoiceEvent(data: JSONSerialization.data(withJSONObject: ["type":"session.input_transcript.delta", "event_id":"older", "delta":"Original saved words."]), receivedAt: oldDate)
        capture.receive(event, sessionID: older.id)
        capture.finish(id: older.id, confirmed: false, at: older.endedAt!)
        var remote = try XCTUnwrap(capture.snapshots.first { $0.conversationID == older.id.uuidString })
        remote.revision += 10
        remote.turns[0].text = "Conflicting cloud words." // Invalid proof must stay held, never silently replace local words.
        await capture.sync(owner: "synthetic-owner", inspect: { _ in [remote] }, inspectOnly: true) { _ in XCTFail("Inspection must not upload"); return -1 }
        XCTAssertTrue(capture.hasServerRecoveryHold(sessionID: older.id))
        var online = false, calls = 0
        let voice = VoiceJournalCoordinator(recoveryDirectory: folder.appending(path: "recovery"), transcribeAudio: { _,_ in "Recovered synthetic tail." }, turnCapture: capture, organizeTranscript: { _ in calls += 1; return self.fields("I tried. I tried. Recovered synthetic tail.") })
        voice.configure(context: db.mainContext, persistence: JournalPersistence(), syncTurns: { _ in
            guard online else { return }
            await capture.sync(owner: "synthetic-owner", drainClosed: true, immutableSessionStorage: true, storageVersion: 4) { $0.session_payload.revision }
        })
        try captions(voice, talk)
        await voice.closed(confirmed: false, conversation: talk)
        XCTAssertFalse(talk.applied); XCTAssertEqual(calls, 0)
        XCTAssertTrue(voice.conversationError?.contains("Supabase confirmation") == true, "Older review must not mask the current offline failure")
        online = true
        await voice.recoverPending(explicitRetry: true)
        XCTAssertTrue(talk.applied); XCTAssertEqual(calls, 1)
        XCTAssertEqual(voice.status, "Saved"); XCTAssertNotNil(voice.savedDay)
        XCTAssertEqual(voice.idleMessage, "Journal organized and saved on this phone")
        XCTAssertTrue(voice.captionProjectionIsSourceReview)
        XCTAssertNotNil(voice.sourceReviewNoticeKey)
        XCTAssertNil(voice.conversationError)
        XCTAssertTrue(voice.captionProjectionNeedsRetry, "The unrelated unresolved source must remain visible")
        XCTAssertTrue(voice.captionProjectionError?.contains(day) == true, "Identify the held session's date rather than implying the new save failed")
        XCTAssertFalse(voice.captionProjectionError?.contains("Caption storage") == true)
        await voice.recoverPending(explicitRetry: true)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 1)
        XCTAssertFalse(older.applied)
        XCTAssertEqual(capture.retainedPieces(for: older.id)?.map(\.text), ["Original saved words."])
        let reopened = ConversationTurnCapture(enabled: true, directory: folder.appending(path: "capture"))
        XCTAssertTrue(reopened.hasServerRecoveryHold(sessionID: older.id))
        let resumed = VoiceJournalCoordinator(recoveryDirectory: folder.appending(path: "recovery"), turnCapture: reopened)
        resumed.configure(context: db.mainContext, persistence: JournalPersistence())
        XCTAssertThrowsError(try resumed.reconcileStagedCaptions(for: older))
        XCTAssertTrue(resumed.captionProjectionIsSourceReview)
        XCTAssertNil(resumed.conversationError)
        XCTAssertTrue(resumed.captionProjectionError?.contains(day) == true)
        XCTAssertEqual(resumed.idleMessage, "Let’s talk", "Relaunch must not invent a fresh save confirmation")
        XCTAssertTrue(reopened.transcriptAcknowledged(sessionID: talk.id, revision: try capture.transcriptPackage(sessionID: talk.id).revision))
    }
    private let resumeOwner = "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA"
    private func resumeConfigure(_ voice:VoiceJournalCoordinator,_ db:ModelContainer,_ capture:ConversationTurnCapture,
                                 upload:@escaping (TurnCheckpoint) async throws -> Int, organizationSaved: (() async -> Void)? = nil) {
        voice.configure(context:db.mainContext,persistence:JournalPersistence(),
                        memoryScope:{"verified-runtime"},syncTurns:{ _ in
            await capture.sync(owner:self.resumeOwner,drainClosed:true,waitForCompletion:true,immutableSessionStorage:true,storageVersion:4,upload:upload)
        },organizationSaved:organizationSaved,reflectionScope:{"account:"+self.resumeOwner})
    }
    func testDateLookupDoesNotExcludeLaterDialogueFromTheFullSavedSource() async throws {
        let (db,talk,capture,folder)=try fixture()
        let voice=VoiceJournalCoordinator(recoveryDirectory:folder.appending(path:"recovery"),turnCapture:capture,
            organizeTranscript:{_ in self.fields("Later synthetic day note.")})
        resumeConfigure(voice,db,capture,upload:{$0.session_payload.revision})
        let started=expectation(description:"Historical read suspended")
        var pending:CheckedContinuation<DayMemory,Never>?
        let memory=SingleDayMemory(read:{ day in
            await withCheckedContinuation {pending=$0;started.fulfill()}
        },answer:{_,_,_,_ in ""})
        voice.live.recall.configure(scope:{"fixture"},active:{true},settleDelay:.milliseconds(5),load:{question,prior,resolved in
            .init(text:try await memory.reply(to:question,priorRequests:prior,didResolve:resolved))
        },send:{_ in})
        let lines=[("user","Earlier synthetic day note."),("user","Read August 3, 2026."),("assistant","Checking that day."),("user","Later synthetic day note."),("assistant","What happened next?")]
        for (index,line) in lines.enumerated() {
            let event=try LiveVoiceEvent(data:JSONSerialization.data(withJSONObject:["type":line.0 == "user" ? "session.input_transcript.delta":"session.output_transcript.delta","event_id":"date-source-\(index)","delta":line.1,"start_ms":index*1000,"end_ms":index*1000+500]))
            voice.live.recall.receive(event)
            try voice.captureCaption(event,conversation:talk)
            if index == 1 {
                voice.live.recall.delegate(id:"synthetic-date-lookup",offsetMS:1600)
                await fulfillment(of:[started],timeout:2)
            }
        }
        voice.live.recall.cancel()
        pending?.resume(returning:DayMemory(day:"2026-08-03",records:[],issues:[]))
        await voice.closed(confirmed:true,conversation:talk)
        let raw=try capture.transcriptPackage(sessionID:talk.id).transcript
        for line in lines {XCTAssertTrue(raw.contains(line.1))}
        XCTAssertTrue(talk.applied)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()),1)
    }
    func testDurableReceiptTriggersBackupForEmptyAndNonemptyResultsWithoutNavigation() async throws {
        for text in ["", "I tried. I tried."] {
            let (db,talk,capture,folder)=try fixture()
            var backups=0
            let voice=VoiceJournalCoordinator(recoveryDirectory:folder.appending(path:"recovery"),turnCapture:capture,
                organizeTranscript:{_ in self.fields(text)})
            resumeConfigure(voice,db,capture,upload:{$0.session_payload.revision},organizationSaved:{
                backups += 1
                XCTAssertTrue(talk.applied)
                XCTAssertEqual(try? db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()),1)
            })
            try captions(voice,talk)
            await voice.closed(confirmed:true,conversation:talk)
            XCTAssertEqual(backups,1)
            XCTAssertNotNil(voice.savedDay)
            await voice.recoverPending();await voice.resumeAcknowledgedOrganization()
            XCTAssertEqual(backups,1,"Do not replay a completed application just to trigger backup")
        }
    }
    func testUnacknowledgedConversationDoesNotTriggerOrganizationBackup() async throws {
        let (db,talk,capture,folder)=try fixture()
        var backups=0
        let voice=VoiceJournalCoordinator(recoveryDirectory:folder.appending(path:"recovery"),turnCapture:capture,
            organizeTranscript:{_ in XCTFail("No source acknowledgment");return self.fields("")})
        resumeConfigure(voice,db,capture,upload:{_ in throw URLError(.notConnectedToInternet)},organizationSaved:{backups += 1})
        try captions(voice,talk)
        await voice.closed(confirmed:true,conversation:talk)
        XCTAssertFalse(talk.applied);XCTAssertEqual(backups,0)
    }
    func testEmptyOrganizerResultStillSavesVerbatimJournalWithoutRetry() async throws {
        let (db,talk,capture,folder)=try fixture()
        var calls=0
        let existing=DailyEntry(date:talk.date);existing.journal="Existing journal wording.";existing.didRight="Existing highlight."
        db.mainContext.insert(existing);try db.mainContext.save()
        let voice=VoiceJournalCoordinator(recoveryDirectory:folder.appending(path:"recovery"),turnCapture:capture,
            organizeTranscript:{_ in calls += 1;return self.fields("")})
        resumeConfigure(voice,db,capture,upload:{$0.session_payload.revision})
        try captions(voice,talk)
        await voice.closed(confirmed:true,conversation:talk)
        XCTAssertTrue(talk.applied);XCTAssertEqual(calls,1)
        XCTAssertNotNil(voice.savedDay,"The exact user transcript is journal content")
        XCTAssertEqual(voice.idleMessage,"Journal organized and saved on this phone")
        XCTAssertNil(voice.conversationError);XCTAssertFalse(voice.organizationNeedsRetry)
        XCTAssertEqual(existing.journal,"Existing journal wording.\nI tried. I tried.");XCTAssertEqual(existing.didRight,"Existing highlight.")
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()),1)
        XCTAssertTrue(try capture.transcriptPackage(sessionID:talk.id).transcript.contains("I tried. I tried."))
        await voice.recoverPending();await voice.resumeAcknowledgedOrganization()
        XCTAssertEqual(calls,1,"A valid empty response must not create a paid retry loop")
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()),1)
    }
    func testOrganizerCannotRewriteVerbatimJournalOrRepurposeManualClear() async throws {
        let (db,talk,capture,folder)=try fixture()
        let entry = DailyEntry(date: talk.date)
        entry.learned = "Earlier lesson."
        db.mainContext.insert(entry); try db.mainContext.save()
        let voice = VoiceJournalCoordinator(recoveryDirectory: folder.appending(path: "recovery"), turnCapture: capture,
            organizeTranscript: { _ in
                XCTAssertTrue(ManualJournalEdit.recordEdit("learned", entry: entry))
                entry.learned = ""
                try db.mainContext.save()
                var result = self.fields("Model rewritten wording.")
                result.learned = "AI lesson."
                result.didRight = "Kept trying."
                return result
            })
        resumeConfigure(voice, db, capture, upload: { $0.session_payload.revision })
        try captions(voice, talk)
        await voice.closed(confirmed: true, conversation: talk)
        await voice.recoverPending()
        XCTAssertEqual(entry.journal, "I tried. I tried.")
        XCTAssertEqual(entry.learned, "")
        XCTAssertEqual(entry.didRight, "Kept trying.")
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 1)
    }
    func testEmptyOrganizerFeedbackIsTransientAndDoesNotClaimSuccessAfterRelaunch() async throws {
        let (db,talk,capture,folder)=try fixture()
        let voice=VoiceJournalCoordinator(recoveryDirectory:folder.appending(path:"recovery"),turnCapture:capture,
            organizeTranscript:{_ in self.fields("")})
        resumeConfigure(voice,db,capture,upload:{$0.session_payload.revision})
        try captions(voice,talk);await voice.closed(confirmed:true,conversation:talk)
        let reopened=VoiceJournalCoordinator(recoveryDirectory:folder.appending(path:"recovery"),turnCapture:capture)
        resumeConfigure(reopened,db,capture,upload:{$0.session_payload.revision})
        XCTAssertEqual(reopened.idleMessage,"Let’s talk")
        XCTAssertTrue(talk.applied);XCTAssertNil(reopened.savedDay)
    }
    func testAcknowledgedInterruptedRecoveryClearsPreviousAttemptErrorBeforeOrganizer() async throws {
        let (db,talk,capture,folder)=try fixture()
        weak var observed:VoiceJournalCoordinator?
        var calls=0
        let old="Audio could not recover after the device changed. Tap Talk to reconnect."
        let voice=VoiceJournalCoordinator(recoveryDirectory:folder.appending(path:"recovery"),
            transcribeAudio:{_,_ in "Recovered synthetic note."},turnCapture:capture,
            organizeTranscript:{_ in
                calls += 1
                XCTAssertNil(observed?.conversationError,"Ended Live error must not contradict active organization")
                XCTAssertEqual(observed?.status,"Organizing complete conversation…")
                if calls == 1 { throw VoiceInputError.message(old) }
                return self.fields("I tried. I tried. Recovered synthetic note.")
            })
        observed=voice;resumeConfigure(voice,db,capture,upload:{$0.session_payload.revision})
        try captions(voice,talk);await voice.closed(confirmed:false,conversation:talk)
        XCTAssertEqual(voice.conversationError,old);XCTAssertFalse(talk.applied)
        await voice.recoverPending(explicitRetry:true)
        XCTAssertEqual(calls,2);XCTAssertTrue(talk.applied)
        XCTAssertNil(voice.conversationError);XCTAssertNotNil(voice.savedDay)
    }
    func testNewOrganizationFailureRemainsVisibleAfterOldLiveErrorIsCleared() async throws {
        let (db,talk,capture,folder)=try fixture()
        weak var observed:VoiceJournalCoordinator?
        let old="Audio could not recover after the device changed. Tap Talk to reconnect."
        var calls=0
        let voice=VoiceJournalCoordinator(recoveryDirectory:folder.appending(path:"recovery"),
            transcribeAudio:{_,_ in "Recovered synthetic note."},turnCapture:capture,
            organizeTranscript:{_ in
                calls += 1
                XCTAssertNil(observed?.conversationError)
                if calls == 1 { throw VoiceInputError.message(old) }
                throw URLError(.timedOut)
            })
        observed=voice;resumeConfigure(voice,db,capture,upload:{$0.session_payload.revision})
        try captions(voice,talk);await voice.closed(confirmed:false,conversation:talk)
        XCTAssertEqual(voice.conversationError,old)
        await voice.recoverPending(explicitRetry:true)
        XCTAssertEqual(calls,2)
        XCTAssertFalse(talk.applied);XCTAssertNil(voice.savedDay)
        XCTAssertTrue(voice.organizationNeedsRetry)
        XCTAssertNotNil(voice.conversationError);XCTAssertNotEqual(voice.conversationError,old)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()),0)
        XCTAssertTrue(try capture.transcriptPackage(sessionID:talk.id).transcript.contains("Recovered synthetic note."))
    }
    func testAutomaticRecoveryDoesNotRestartSavingWhileAwaitingCloudAck() async throws {
        let (db,talk,capture,folder)=try fixture()
        var syncChecks=0, organizationCalls=0
        let voice=VoiceJournalCoordinator(recoveryDirectory:folder.appending(path:"recovery"),
            transcribeAudio:{_,_ in "I tried. I tried."},turnCapture:capture,
            organizeTranscript:{_ in organizationCalls += 1; return self.fields("I tried. I tried.")})
        voice.configure(context:db.mainContext,persistence:JournalPersistence(),
            memoryScope:{"verified-runtime"},syncTurns:{_ in
                syncChecks += 1
                await capture.sync(owner:self.resumeOwner,drainClosed:true,immutableSessionStorage:true,storageVersion:4) {_ in throw URLError(.notConnectedToInternet)}
            },reflectionScope:{"account:"+self.resumeOwner})
        try captions(voice,talk)
        await voice.closed(confirmed:false,conversation:talk)
        XCTAssertEqual(talk.state,"awaitingTranscriptAck")
        let waitingError=voice.conversationError
        let processingChanges=OSAllocatedUnfairLock(initialState:0)
        withObservationTracking { _ = voice.isProcessing } onChange: { processingChanges.withLock { $0 += 1 } }
        await voice.recoverPending(); await voice.recoverPending()
        XCTAssertEqual(processingChanges.withLock { $0 },0,"Automatic recovery must not cycle the processing UI")
        XCTAssertEqual(voice.conversationError,waitingError)
        XCTAssertFalse(voice.isProcessing); XCTAssertEqual(organizationCalls,0)
        let checksBeforeExplicitRetry=syncChecks
        await voice.recoverPending(explicitRetry:true)
        XCTAssertGreaterThan(syncChecks,checksBeforeExplicitRetry,"An explicit retry still attempts saving")
        await capture.sync(owner:resumeOwner,drainClosed:true,immutableSessionStorage:true,storageVersion:4) {$0.session_payload.revision}
        await voice.resumeAcknowledgedOrganization()
        XCTAssertTrue(talk.applied,voice.error ?? "")
        XCTAssertEqual(organizationCalls,1)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()),1)
    }
    func testNewSourceHoldStillSurfacesWhileWaitingForCloudAck() async throws {
        let (db,talk,capture,folder)=try fixture()
        let voice=VoiceJournalCoordinator(recoveryDirectory:folder.appending(path:"recovery"),turnCapture:capture,
            organizeTranscript:{_ in XCTFail("Held source must not organize");return self.fields("")})
        resumeConfigure(voice,db,capture) {_ in throw URLError(.notConnectedToInternet)}
        try captions(voice,talk); await voice.closed(confirmed:true,conversation:talk)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(talk.state,"awaitingTranscriptAck")
        var remote=try XCTUnwrap(capture.snapshots.first { $0.conversationID == talk.id.uuidString })
        remote.revision += 10; remote.turns[0].text="Conflicting synthetic source."
        await capture.sync(owner:resumeOwner,inspect:{_ in [remote]},inspectOnly:true) {_ in XCTFail("No upload during inspection");return -1}
        XCTAssertTrue(capture.hasServerRecoveryHold(sessionID:talk.id))
        await voice.recoverPending(); await voice.resumeAcknowledgedOrganization()
        XCTAssertTrue(voice.captionProjectionIsSourceReview)
        XCTAssertNotNil(voice.sourceReviewNoticeKey)
        XCTAssertFalse(talk.applied)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()),0)
    }
    func testOfflineNormalEndResumesAfterAckWithoutAudioQueueOrActivationAndReplaysOnce() async throws {
        let (db,talk,capture,folder)=try fixture()
        var requests:[String]=[]
        let voice=VoiceJournalCoordinator(recoveryDirectory:folder.appending(path:"recovery"),transcribeAudio:{_,_ in XCTFail("Normal End must not transcribe");return ""},turnCapture:capture,organizeTranscript:{ text in requests.append(text);return self.fields("I tried. I tried.") })
        resumeConfigure(voice,db,capture) {_ in throw URLError(.notConnectedToInternet)}
        try captions(voice,talk);await voice.closed(confirmed:true,conversation:talk)
        XCTAssertFalse(talk.applied);XCTAssertEqual(talk.state,"awaitingTranscriptAck")
        XCTAssertFalse(voice.hasQueuedAudioRecovery)
        XCTAssertEqual(voice.audioRecovery.record(talk.id)?.phase,"resolved")
        await voice.resumeAcknowledgedOrganization();XCTAssertTrue(requests.isEmpty)
        await capture.sync(owner:resumeOwner,drainClosed:true,immutableSessionStorage:true,storageVersion:4) {$0.session_payload.revision}
        // Reproduce the old foreground condition: it skips resolved normal-End audio,
        // even though backup has now acknowledged the transcript.
        if voice.hasQueuedAudioRecovery {await voice.recoverPending()}
        XCTAssertFalse(talk.applied);XCTAssertTrue(requests.isEmpty)
        await voice.resumeAcknowledgedOrganization()
        XCTAssertTrue(talk.applied,voice.error ?? "")
        XCTAssertEqual(requests,["User: I tried. I tried.\nAssistant: Tell me more."])
        await voice.resumeAcknowledgedOrganization();await voice.recoverPending(explicitRetry:true)
        XCTAssertEqual(requests.count,1)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()),1)
    }
    func testSavedOrganizerResultReopensAppliesOnceWithoutAnotherProviderRequest() async throws {
        let (db, talk, capture, folder) = try fixture(persistent: true)
        let first = VoiceJournalCoordinator(recoveryDirectory: folder.appending(path: "recovery"), turnCapture: capture, organizeTranscript: { _ in
            XCTFail("Unacknowledged source cannot dispatch")
            throw URLError(.badServerResponse)
        })
        resumeConfigure(first, db, capture) { _ in throw URLError(.notConnectedToInternet) }
        try captions(first, talk)
        await first.closed(confirmed: true, conversation: talk)
        await capture.sync(owner: resumeOwner, drainClosed: true, immutableSessionStorage: true, storageVersion: 4) { $0.session_payload.revision }
        let package = try capture.transcriptPackage(sessionID: talk.id)
        talk.state = "pending"; try db.mainContext.save()
        // Simulate termination after the durable provider result, before journal application.
        try first.audioRecovery.saveOrganizedFields(id: talk.id, revision: package.revision, fields: fields("I tried. I tried."))
        let reopenedDB = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(url: folder.appending(path: "journal.store")))
        let reopenedTalk = try XCTUnwrap(reopenedDB.mainContext.fetch(FetchDescriptor<VoiceConversation>()).first)
        let reopenedCapture = ConversationTurnCapture(enabled: true, directory: folder.appending(path: "capture"))
        let reopened = VoiceJournalCoordinator(recoveryDirectory: folder.appending(path: "recovery"), turnCapture: reopenedCapture, organizeTranscript: { _ in
            XCTFail("Durable result must be reused after reopening")
            throw URLError(.badServerResponse)
        })
        resumeConfigure(reopened, reopenedDB, reopenedCapture) { $0.session_payload.revision }
        XCTAssertEqual(reopenedTalk.state, "pending")
        await reopened.recoverPending()
        XCTAssertTrue(reopenedTalk.applied, reopened.error ?? "")
        XCTAssertEqual(try reopenedDB.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 1)
        // Reopen after application but before any new cloud backup confirmation.
        let finalDB = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(url: folder.appending(path: "journal.store")))
        let finalTalk = try XCTUnwrap(finalDB.mainContext.fetch(FetchDescriptor<VoiceConversation>()).first)
        let finalCapture = ConversationTurnCapture(enabled: true, directory: folder.appending(path: "capture"))
        let final = VoiceJournalCoordinator(recoveryDirectory: folder.appending(path: "recovery"), turnCapture: finalCapture, organizeTranscript: { _ in
            XCTFail("Applied session must not request another result")
            throw URLError(.badServerResponse)
        })
        resumeConfigure(final, finalDB, finalCapture) { $0.session_payload.revision }
        await final.resumeAcknowledgedOrganization()
        await final.recoverPending(explicitRetry: true)
        XCTAssertTrue(finalTalk.applied)
        XCTAssertEqual(try finalDB.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 1)
        XCTAssertEqual(try finalDB.mainContext.fetch(FetchDescriptor<DailyEntry>()).first?.journal, "I tried. I tried.")
    }

    func testWaitingStateSurvivesPersistentReopenAndNoProviderTimerRetryAfterFailure() async throws {
        let (db,talk,capture,folder)=try fixture(persistent:true)
        let first=VoiceJournalCoordinator(recoveryDirectory:folder.appending(path:"recovery"),turnCapture:capture,organizeTranscript:{_ in XCTFail("Offline");return self.fields("")})
        resumeConfigure(first,db,capture) {_ in throw URLError(.notConnectedToInternet)}
        try captions(first,talk);await first.closed(confirmed:true,conversation:talk)
        XCTAssertEqual(talk.state,"awaitingTranscriptAck")
        // New SwiftData context/container and outbox/ledger instances, not an in-memory flag.
        let reopenedDB=try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(url:folder.appending(path:"journal.store")))
        let reopenedTalk=try XCTUnwrap(reopenedDB.mainContext.fetch(FetchDescriptor<VoiceConversation>()).first)
        let reopened=ConversationTurnCapture(enabled:true,directory:folder.appending(path:"capture"))
        var calls=0
        let voice=VoiceJournalCoordinator(recoveryDirectory:folder.appending(path:"recovery"),turnCapture:reopened,organizeTranscript:{_ in calls += 1;throw URLError(.badServerResponse)})
        resumeConfigure(voice,reopenedDB,reopened) {$0.session_payload.revision}
        await reopened.sync(owner:resumeOwner,drainClosed:true,immutableSessionStorage:true,storageVersion:4) {$0.session_payload.revision}
        await voice.resumeAcknowledgedOrganization()
        XCTAssertEqual(calls,1);XCTAssertFalse(reopenedTalk.applied)
        XCTAssertEqual(reopenedTalk.state,"pending")
        await voice.resumeAcknowledgedOrganization();await voice.resumeAcknowledgedOrganization()
        XCTAssertEqual(calls,1,"Backup recovery must not introduce paid timer retries after provider failure")
        XCTAssertEqual(try reopenedDB.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()),0)
    }
    func testEndDuringCapturingUploadWaitsForClosedRevisionAndOrganizesOnce() async throws {
        let (db,talk,capture,folder)=try fixture()
        var calls=0,release:CheckedContinuation<Int,Never>?,firstRevision=0
        var holdFirst=true
        let uploadStarted=expectation(description:"First checkpoint upload suspended")
        let voice=VoiceJournalCoordinator(recoveryDirectory:folder.appending(path:"recovery"),turnCapture:capture,organizeTranscript:{_ in calls += 1;return self.fields("I tried. I tried.")})
        // Speaker-change capture can itself start the first upload. Every route uses
        // this same suspended sender so the test does not assume which task wins.
        let upload:(TurnCheckpoint) async throws -> Int = { request in
            if holdFirst {
                holdFirst=false;firstRevision=request.session_payload.revision
                return await withCheckedContinuation {release=$0;uploadStarted.fulfill()}
            }
            return request.session_payload.revision
        }
        resumeConfigure(voice,db,capture,upload:upload)
        try captions(voice,talk)
        let inFlight=Task {
            guard !Task.isCancelled else {return}
            await capture.sync(owner:self.resumeOwner,immutableSessionStorage:true,storageVersion:4,upload:upload)
        }
        defer {release?.resume(returning:-1);release=nil;inFlight.cancel()}
        await fulfillment(of:[uploadStarted],timeout:3)
        guard release != nil else {return}
        let closing = Task { await voice.closed(confirmed:true,conversation:talk) }
        for _ in 0..<1000 where !voice.isProcessing { await Task.yield() }
        XCTAssertTrue(voice.isProcessing)
        XCTAssertNotEqual(talk.state,"awaitingTranscriptAck")
        XCTAssertNil(voice.conversationError); XCTAssertEqual(calls,0)
        // End joins the already-running sync and continues directly after its closed drain.
        let held=release;release=nil;held?.resume(returning:firstRevision)
        await inFlight.value
        let finalRevision=try capture.transcriptPackage(sessionID:talk.id).revision
        for _ in 0..<100 where !capture.transcriptAcknowledged(sessionID:talk.id,revision:finalRevision) {
            try await Task.sleep(for:.milliseconds(10))
        }
        XCTAssertTrue(capture.transcriptAcknowledged(sessionID:talk.id,revision:finalRevision))
        await closing.value
        XCTAssertTrue(talk.applied,"End must organize without a timer, tab change or resume call")
        await voice.resumeAcknowledgedOrganization();await voice.resumeAcknowledgedOrganization()
        XCTAssertTrue(talk.applied,voice.error ?? "");XCTAssertEqual(calls,1)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()),1)
    }
    func testWrongOwnerOrUnsignedScopeCannotAutomaticallyOrganizeAcknowledgedText() async throws {
        let (db,talk,capture,folder)=try fixture()
        var calls=0
        let voice=VoiceJournalCoordinator(recoveryDirectory:folder.appending(path:"recovery"),turnCapture:capture,organizeTranscript:{_ in calls += 1;return self.fields("")})
        resumeConfigure(voice,db,capture) {_ in throw URLError(.notConnectedToInternet)}
        try captions(voice,talk);await voice.closed(confirmed:true,conversation:talk)
        await capture.sync(owner:resumeOwner,drainClosed:true,immutableSessionStorage:true,storageVersion:4) {$0.session_payload.revision}
        voice.configure(context:db.mainContext,persistence:JournalPersistence(),memoryScope:{"another-scope"},reflectionScope:{"account:BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB"})
        await voice.resumeAcknowledgedOrganization();XCTAssertEqual(calls,0)
        voice.configure(context:db.mainContext,persistence:JournalPersistence())
        await voice.resumeAcknowledgedOrganization();XCTAssertEqual(calls,0)
        XCTAssertFalse(talk.applied)
    }
    func testLegacyPartialWithoutProgressKeepsItsHoldThroughOfflineAndAcknowledgedRetry() async throws {
        let (db,talk,capture,folder)=try fixture()
        var calls=0
        let voice=VoiceJournalCoordinator(recoveryDirectory:folder.appending(path:"recovery"),turnCapture:capture,organizeTranscript:{_ in calls += 1;return self.fields("I tried. I tried.")})
        resumeConfigure(voice,db,capture) {_ in throw URLError(.notConnectedToInternet)}
        try captions(voice,talk)
        capture.finish(id:talk.id,confirmed:true)
        talk.endedAt = .now;talk.closeConfirmed=true;talk.state="partiallySaved"
        let entry=DailyEntry(date:talk.date);entry.journal="Keep existing partial wording.";db.mainContext.insert(entry);try db.mainContext.save()
        XCTAssertNil(try VoiceOrganizationRecovery.progress(for:talk,context:db.mainContext))
        await voice.recoverPending()
        XCTAssertEqual(talk.state,"partiallySaved");XCTAssertFalse(talk.applied);XCTAssertEqual(calls,0)
        await capture.sync(owner:resumeOwner,drainClosed:true,immutableSessionStorage:true,storageVersion:4) {$0.session_payload.revision}
        await voice.resumeAcknowledgedOrganization()
        XCTAssertEqual(talk.state,"partiallySaved");XCTAssertEqual(calls,0)
        await voice.recoverPending(explicitRetry:true)
        XCTAssertEqual(talk.state,"partiallySaved");XCTAssertFalse(talk.applied)
        XCTAssertEqual(entry.journal,"Keep existing partial wording.")
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()),0)
    }
    func testScopeChangeDuringResumedSyncCannotOrganizeOrCommit() async throws {
        let (db,talk,capture,folder)=try fixture()
        var calls=0,runtime:String?="verified-runtime"
        var didSuspend=false
        var release:CheckedContinuation<Void,Never>?
        let suspended=expectation(description:"Resumed sync suspended")
        let voice=VoiceJournalCoordinator(recoveryDirectory:folder.appending(path:"recovery"),turnCapture:capture,organizeTranscript:{_ in calls += 1;return self.fields("")})
        resumeConfigure(voice,db,capture) {_ in throw URLError(.notConnectedToInternet)}
        try captions(voice,talk);await voice.closed(confirmed:true,conversation:talk)
        await capture.sync(owner:resumeOwner,drainClosed:true,immutableSessionStorage:true,storageVersion:4) {$0.session_payload.revision}
        voice.configure(context:db.mainContext,persistence:JournalPersistence(),memoryScope:{runtime},syncTurns:{ [weak voice] _ in
            guard voice?.isProcessing == true,!didSuspend else {return}
            didSuspend=true
            await withCheckedContinuation {release=$0;suspended.fulfill()}
        },reflectionScope:{"account:"+self.resumeOwner})
        let resume=Task {await voice.resumeAcknowledgedOrganization()}
        defer {release?.resume();release=nil;resume.cancel()}
        await fulfillment(of:[suspended],timeout:3)
        guard let held=release else {return};release=nil
        runtime=nil;held.resume();await resume.value
        XCTAssertEqual(calls,0);XCTAssertFalse(talk.applied)
        XCTAssertEqual(talk.state,"awaitingTranscriptAck")
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()),0)
    }
    func testWebRTCTalkEndSavesJournalExactlyOnce() async throws {
        try await checkWebRTCJournalSave(interrupted: false)
    }

    func testInterruptedWebRTCTalkSavesCapturedCaptionsWithoutAudioRecovery() async throws {
        try await checkWebRTCJournalSave(interrupted: true)
    }

    func testHostedWebRTCTalkOrganizationCanRetryWithoutDuplicateEntry() async throws {
        try await checkWebRTCJournalSave(interrupted: false, hostedRetry: true)
    }

    func testResponsesKeepsOpeningCaptionsAndSavingWithoutClientLookup() async throws {
        try await checkWebRTCJournalSave(interrupted: false, pilot: true)
    }

    func testResponsesDisconnectKeepsExistingRecovery() async throws {
        try await checkWebRTCJournalSave(interrupted: true, pilot: true)
    }

    func testUnsupportedVoiceTransportFailsBeforeMicrophoneOrPaidDispatch() async throws {
        try await withSyntheticAIConsent {
            let live = LiveVoiceSession()
            var permissions = 0
            await live.start(key: "synthetic", today: "", microphonePermission: { permissions += 1; return true })
            XCTAssertEqual(live.state, .failed)
            XCTAssertEqual(permissions, 0)
        }
    }
    func testCancellationDuringDelayedResponsesSetupCannotStartVoice() async throws {
        try await withSyntheticAIConsent {
            let live = LiveVoiceSession()
            let connection = MockLiveWebRTC()
            var waiting: CheckedContinuation<Void, Never>?
            let setup = LiveWebRTCSetup(makeTransport: { connection }) { _, _, validate in
                await withCheckedContinuation { waiting = $0 }
                try validate()
                return "mock-answer"
            }
            let task = Task { await live.start(key: "synthetic", today: "", webRTCSetup: setup, microphonePermission: { true }) }
            for _ in 0..<100 where waiting == nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertNotNil(waiting)
            live.cancelConnecting()
            waiting?.resume()
            await task.value
            XCTAssertNotEqual(live.state, .listening)
            XCTAssertFalse(connection.commands.contains("session.commentary.append"))
        }
    }

    func testResponsesStartupDoesNotReadPhoneHistoricalContext() async throws {
        try await withSyntheticAIConsent {
            let live = LiveVoiceSession()
            let connection = MockLiveWebRTC()
            connection.responsesPilot = true
            var historicalReads = 0
            let setup = LiveWebRTCSetup(makeTransport: { connection }) { _, _, validate in try validate(); return "mock-answer" }
            await live.start(key: "synthetic", today: "", recentContext: { historicalReads += 1; return "Private local archive" }, webRTCSetup: setup, microphonePermission: { true })
            for _ in 0..<100 where live.state != .listening { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(live.state, .listening)
            XCTAssertEqual(historicalReads, 0)
            await live.end()
        }
    }

    func testBackendLimitWarningPreservesCaptionSaving() async throws {
        try await checkWebRTCJournalSave(interrupted: false, limitWarning: true)
    }
    func testBackendLimitWarningSurvivesRemoteClosureAndRecovery() async throws {
        try await checkWebRTCJournalSave(interrupted: true, limitWarning: true)
    }
    func testBackendLimitNoticeAcceptsOnlyFixedReasonsAndUUIDs() {
        let id = UUID().uuidString
        XCTAssertTrue(LiveVoiceSession.limitNotice(eventID: "journal_backend_limit_output_" + id)?.contains("incomplete") == true)
        XCTAssertTrue(LiveVoiceSession.limitNotice(eventID: "journal_backend_limit_responses_" + id)?.contains("not completed") == true)
        XCTAssertNil(LiveVoiceSession.limitNotice(eventID: "journal_backend_limit_output_not-a-uuid"))
        XCTAssertNil(LiveVoiceSession.limitNotice(eventID: "journal_backend_limit_arbitrary_" + id))
    }

    private func checkWebRTCJournalSave(interrupted: Bool, hostedRetry: Bool = false, pilot: Bool = false, limitWarning: Bool = false) async throws {
        try await withSyntheticAIConsent {
            let folder = FileManager.default.temporaryDirectory.appending(path: "mock-webrtc-" + UUID().uuidString)
            folders.append(folder)
            let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            let capture = ConversationTurnCapture(enabled: true, directory: folder.appending(path: "capture"))
            let connection = MockLiveWebRTC()
            connection.responsesPilot = true
            var localLookups = 0
            var calls: [String] = []
            let voice = VoiceJournalCoordinator(
                recoveryDirectory: folder.appending(path: "recovery"),
                transcribeAudio: { _, _ in XCTFail("WebRTC has no local audio file"); return "" }, turnCapture: capture,
                organizeTranscript: { text in calls.append(text); return self.fields("I tested the journal.") }
            )
            var packages: [SessionTranscript] = []
            if hostedRetry {
                voice.sessionOrganization = { package in
                    packages.append(package)
                    if packages.count == 1 { throw URLError(.timedOut) }
                    return self.fields("I tested the journal.")
                }
            }
            voice.webRTCSetup = LiveWebRTCSetup(makeTransport: { connection }) { offer, settings, validate in
                try validate()
                XCTAssertEqual(offer, "mock-offer")
                XCTAssertNotNil(settings["instructions"])
                return "mock-answer"
            }
            voice.configure(context: db.mainContext, persistence: JournalPersistence(), memoryRead: { _ in
                localLookups += 1; throw URLError(.notConnectedToInternet)
            }, memoryScope: { "synthetic-scope" }, syncTurns: { _ in
                await capture.sync(owner: "synthetic-owner", drainClosed: true,
                                   immutableSessionStorage: true, storageVersion: 4) { $0.session_payload.revision }
            })
            await voice.start(microphonePermission: { true })
            for _ in 0..<100 where voice.live.state != .listening { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(voice.live.state, .listening)
            if pilot {
                XCTAssertTrue(voice.live.responsesBackendActive)
                connection.emit(["type": "session.delegation.created", "offset_ms": 100,
                                 "delegation": ["target": "client", "id": "unexpected-client"]])
            }
            connection.emit(["type": "session.input_transcript.delta", "event_id": "user",
                             "delta": "I tested the journal.", "start_ms": 0, "end_ms": 100])
            connection.emit(["type": "session.output_transcript.delta", "event_id": "assistant",
                             "delta": "It worked.", "start_ms": 200, "end_ms": 300])
            if limitWarning {
                connection.emit(["type": "session.commentary.appended", "client_event_id": "journal_backend_limit_output_" + UUID().uuidString])
                for _ in 0..<100 where voice.live.backendLimitNotice == nil { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertNotNil(voice.live.backendLimitNotice)
            }
            if interrupted {
                connection.disconnect()
            } else {
                await voice.end()
                await voice.end()
            }
            let terminal: LiveVoiceSession.State = interrupted ? .failed : .ended
            for _ in 0..<100 where voice.isFinalizing || voice.live.state != terminal {
                try await Task.sleep(for: .milliseconds(10))
            }
            await voice.recoverPending(explicitRetry: true)
            XCTAssertEqual(voice.live.state, terminal)
            if limitWarning { XCTAssertTrue(voice.conversationError?.contains("incomplete") == true) }
            XCTAssertEqual(connection.commands, interrupted ? ["session.commentary.append"] : ["session.commentary.append", "session.close"])
            if !interrupted { XCTAssertTrue(connection.microphoneMuted) }
            XCTAssertEqual(connection.closeCount, 1)
            XCTAssertEqual(localLookups, 0)
            if hostedRetry {
                await voice.recoverPending(explicitRetry: true)
                XCTAssertTrue(calls.isEmpty)
                XCTAssertEqual(packages.count, 2)
                XCTAssertEqual(packages.first, packages.last)
                XCTAssertEqual(packages.last?.transcript, "User: I tested the journal.\nAssistant: It worked.")
            } else {
                XCTAssertEqual(calls, ["User: I tested the journal.\nAssistant: It worked."])
            }
            let entries = try db.mainContext.fetch(FetchDescriptor<DailyEntry>())
            XCTAssertEqual(entries.count, 1)
            XCTAssertEqual(entries.first?.journal, "I tested the journal.")
            XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 1)
            XCTAssertEqual(try XCTUnwrap(db.mainContext.fetch(FetchDescriptor<VoiceConversation>()).first).closeConfirmed, !interrupted)
        }
    }

    func testNormalEndUsesOneExactAcknowledgedDialogueAndNeverTranscribesAudio() async throws {
        let (db, talk, capture, folder) = try fixture()
        var inputs: [String] = [], uploaded: [SessionTranscript] = []
        let voice = VoiceJournalCoordinator(recoveryDirectory: folder.appending(path: "recovery"), transcribeAudio: { _,_ in XCTFail("Normal End must not recover audio"); return "" }, turnCapture: capture, organizeTranscript: { text in inputs.append(text); return self.fields("I tried. I tried.") })
        voice.configure(context: db.mainContext, persistence: JournalPersistence(), syncTurns: { _ in
            await capture.sync(owner: "synthetic-owner", drainClosed: true, immutableSessionStorage: true, storageVersion: 4) { checkpoint in
                uploaded.append(SessionTranscript(session: checkpoint.session_payload)); return checkpoint.session_payload.revision
            }
        })
        try captions(voice, talk)
        await voice.closed(confirmed: true, conversation: talk)
        if !talk.applied { await voice.recoverPending() }
        XCTAssertTrue(talk.applied, voice.error ?? "Missing organization")
        XCTAssertEqual(inputs, ["User: I tried. I tried.\nAssistant: Tell me more."])
        XCTAssertEqual(uploaded.last?.transcript, inputs.first)
        await voice.recoverPending(explicitRetry: true)
        XCTAssertEqual(inputs.count, 1)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<VoiceJournalContribution>()), 1)
        XCTAssertFalse(voice.audioRecovery.eligibleForTranscriptCleanup(try XCTUnwrap(voice.audioRecovery.record(talk.id))))
    }
    func testInterruptionAppendsDifferentRecoveryOnceWithoutReviewOrTextMatching() async throws {
        let (db, talk, capture, folder) = try fixture()
        var inputs: [String] = [], recognitions = 0
        let recovered = " A different account. I tried. I tried. "
        let voice = VoiceJournalCoordinator(recoveryDirectory: folder.appending(path: "recovery"), transcribeAudio: { _,_ in recognitions += 1; return recovered }, turnCapture: capture, organizeTranscript: { text in inputs.append(text); return self.fields("I tried. I tried. A different account.") })
        voice.configure(context: db.mainContext, persistence: JournalPersistence(), syncTurns: { _ in
            await capture.sync(owner: "synthetic-owner", drainClosed: true, immutableSessionStorage: true, storageVersion: 4) { $0.session_payload.revision }
        })
        try captions(voice, talk)
        await voice.closed(confirmed: false, conversation: talk)
        if !talk.applied { await voice.recoverPending() }
        XCTAssertTrue(talk.applied, voice.error ?? "Missing organization")
        XCTAssertEqual(recognitions, 1)
        XCTAssertEqual(inputs, ["User: I tried. I tried.\nAssistant: Tell me more.\n" + recovered])
        let package = try capture.transcriptPackage(sessionID: talk.id)
        XCTAssertEqual(package.transcript, inputs.first)
        XCTAssertNotNil(package.recoveryStartUTF8)
        var raw = try SupabaseRecord.make("session_conversations", talk.id.uuidString.lowercased(), day: package.dayKey, conversation: talk.id.uuidString, value: package)
        raw.expected_revision = package.revision
        var cloudRows = try SupabaseSnapshots.capture(db.mainContext).filter { ["journal_entries", "journal_contributions"].contains($0.table) }
        cloudRows = cloudRows.map { row in var row = row; if row.table == "journal_contributions" { row.table = "session_contributions" }; return row }
        cloudRows.append(raw)
        let read = try JournalReadResult(memory: DayMemory(day: package.dayKey, records: cloudRows, issues: []))
        XCTAssertEqual(read.sessions.first?.transcript, package.transcript)
        XCTAssertTrue(read.sessions.first?.organizationConfirmed == true)
        try SupabaseSnapshots.restore(cloudRows, container: db)
        let replacement = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        try SupabaseSnapshots.restore(cloudRows, container: replacement)
        try SupabaseSnapshots.restore(cloudRows, container: replacement)
        let restored = try XCTUnwrap(replacement.mainContext.fetch(FetchDescriptor<VoiceConversation>()).first)
        let retained = try JSONDecoder().decode(SessionTranscript.self, from: XCTUnwrap(restored.hwmtRestoredSession))
        XCTAssertEqual(retained, package)
        await voice.recoverPending(explicitRetry: true)
        XCTAssertEqual(recognitions, 1); XCTAssertEqual(inputs.count, 1)
        let reopened = AudioRecoveryLedger(directory: folder.appending(path: "recovery"))
        XCTAssertEqual(reopened.record(talk.id)?.finalTranscript, package)
        XCTAssertEqual(reopened.record(talk.id)?.recoveryAppend?.text, recovered)
        XCTAssertFalse(reopened.eligibleForTranscriptCleanup(try XCTUnwrap(reopened.record(talk.id))))
    }
}


@MainActor
private final class MockLiveWebRTC: LiveWebRTCTransport {
    let events: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private(set) var commands: [String] = []
    private(set) var microphoneMuted = false
    private(set) var closeCount = 0
    var responsesPilot = false

    init() { (events, continuation) = AsyncThrowingStream.makeStream() }
    func start(exchange: (String) async throws -> String) async throws {
        let answer = try await exchange("mock-offer")
        XCTAssertEqual(answer, "mock-answer")
        emit(["type": "session.started", "session": ["id": "mock-session", "delegation": ["type": responsesPilot ? "responses" : "client"]]])
    }
    func send(_ data: Data) throws {
        let event = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let type = try XCTUnwrap(event["type"] as? String)
        commands.append(type)
        if type == "session.close" {
            emit(["type": "session.closed"])
            emit(["type": "session.closed"])
        }
    }
    func disconnect() { continuation.finish(throwing: URLError(.networkConnectionLost)) }
    func muteMicrophone() { microphoneMuted = true }
    func close() { closeCount += 1; continuation.finish() }
    func emit(_ event: [String: Any]) {
        do { continuation.yield(try JSONSerialization.data(withJSONObject: event)) }
        catch { continuation.finish(throwing: error) }
    }
}
