import XCTest
import SwiftData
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
        XCTAssertTrue(FullTranscriptOrganizer.instructions.contains("Do not rewrite, paraphrase, summarize, correct grammar or omit details."))
        for absent in ["sentence_ids", "CONVERSATION_FOR_CONTEXT_ONLY", "JOURNAL_DATE", "USER_SENTENCES"] {
            XCTAssertFalse(String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self).contains(absent))
        }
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
    private func fixture() throws -> (ModelContainer, VoiceConversation, ConversationTurnCapture, URL) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "full-coordinator-" + UUID().uuidString)
        folders.append(folder)
        let db = try ModelContainer(for: VoiceDatabase.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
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
        voice.configure(context: db.mainContext, cloud: CloudSyncCoordinator(), persistence: JournalPersistence(), syncTurns: { _ in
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
        resumed.configure(context: db.mainContext, cloud: CloudSyncCoordinator(), persistence: JournalPersistence())
        XCTAssertThrowsError(try resumed.reconcileStagedCaptions(for: older))
        XCTAssertTrue(resumed.captionProjectionIsSourceReview)
        XCTAssertNil(resumed.conversationError)
        XCTAssertTrue(resumed.captionProjectionError?.contains(day) == true)
        XCTAssertEqual(resumed.idleMessage, "Let’s talk", "Relaunch must not invent a fresh save confirmation")
        XCTAssertTrue(reopened.transcriptAcknowledged(sessionID: talk.id, revision: try capture.transcriptPackage(sessionID: talk.id).revision))
    }
    func testNormalEndUsesOneExactAcknowledgedDialogueAndNeverTranscribesAudio() async throws {
        let (db, talk, capture, folder) = try fixture()
        var inputs: [String] = [], uploaded: [SessionTranscript] = []
        let voice = VoiceJournalCoordinator(recoveryDirectory: folder.appending(path: "recovery"), transcribeAudio: { _,_ in XCTFail("Normal End must not recover audio"); return "" }, turnCapture: capture, organizeTranscript: { text in inputs.append(text); return self.fields("I tried. I tried.") })
        voice.configure(context: db.mainContext, cloud: CloudSyncCoordinator(), persistence: JournalPersistence(), syncTurns: { _ in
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
        voice.configure(context: db.mainContext, cloud: CloudSyncCoordinator(), persistence: JournalPersistence(), syncTurns: { _ in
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
