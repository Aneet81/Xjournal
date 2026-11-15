import XCTest
@testable import MirrorJournal

final class SessionTranscriptTests: XCTestCase {
    private func session() -> TurnSession {
        let id = UUID().uuidString, date = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var value = TurnSession(conversationID: id, dayKey: "2026-05-09", timeZone: "UTC", startedAt: date)
        value.turns = [("user", "I worked late. I worked late."), ("assistant", "How do you feel?"), ("user", "Tired, but glad I finished.")].enumerated().map { index, item in
            CapturedTurn(id: "\(id):turn:\(index)", sessionID: id, speaker: item.0, startMS: nil, endMS: nil, receivedAt: date, text: item.1, sourceEventIDs: ["private-\(index)"], interrupted: false, completion: "provisional", changedAtRevision: 1)
        }
        return value
    }
    func testOneScriptPreservesWordingAndDoesNotExportTurnEvidence() throws {
        let value = SessionTranscript(session: session())
        try value.validate()
        XCTAssertEqual(value.transcript, "User: I worked late. I worked late.\nAssistant: How do you feel?\nUser: Tired, but glad I finished.")
        let bytes = try JSONEncoder().encode(value)
        XCTAssertEqual(try JSONDecoder().decode(SessionTranscript.self, from: bytes), value)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertNil(object["turns"])
        for word in ["private-", "sourceEventIDs", "startMS", "interruptionStatus", "turn:"] {
            XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains(word))
        }
    }
    func testRecoveryAppendsUnchangedIncludingRepetitionAndWhitespace() {
        XCTAssertEqual(SessionTranscript.assemble(live: "User: Again. ", recovery: " Again.\nAgain."), "User: Again. \n Again.\nAgain.")
        XCTAssertEqual(SessionTranscript.assemble(live: "", recovery: "Only recovered."), "Only recovered.")
    }
    func testRecoveryBoundaryIsOutsideTextAndCountsUTF8WithoutChangingEitherSource() throws {
        var source = session(); source.turns[0].text = "静かな朝 🙂"
        let live = SessionTranscript(session: source)
        let package = SessionTranscript(session: source, recovery: .init(operationID: UUID(), text: "I felt better."))
        try package.validate()
        XCTAssertEqual(package.transcript, live.transcript + "\nI felt better.")
        XCTAssertEqual(package.recoveryStartUTF8, live.transcript.utf8.count + 1)
        let adapter = try JSONDecoder().decode(StoredConversation.self, from: JSONEncoder().encode(package))
        try adapter.validate()
        XCTAssertEqual(adapter.turns.last?.speaker, "user")
        XCTAssertEqual(adapter.turns.last?.text, "I felt better.")
        XCTAssertEqual(try JSONDecoder().decode(SessionTranscript.self, from: JSONEncoder().encode(adapter)), package)
        let offset = try XCTUnwrap(package.recoveryStartUTF8)
        XCTAssertEqual(String(bytes: package.transcript.utf8.dropFirst(offset), encoding: .utf8), "I felt better.")
    }
    func testLargeUnicodeTranscriptRoundTripsWithoutTruncation() throws {
        var source = session()
        source.turns[0].text = String(repeating: "A full day. 静かな朝 🙂\n", count: 8_000)
        let package = SessionTranscript(session: source)
        XCTAssertGreaterThan(package.transcript.count, 100_000)
        XCTAssertEqual(try JSONDecoder().decode(SessionTranscript.self, from: JSONEncoder().encode(package)), package)
        XCTAssertTrue(package.transcript.contains(source.turns[0].text))
    }
    func testRestartKeepsUnknownInterruptedEndTimeWithoutInventingAClockTime() throws {
        var source = session(); source.state = "interrupted"; source.endedAt = nil
        XCTAssertNoThrow(try SessionTranscript(session: source).validate())
        source.state = "ended"
        XCTAssertThrowsError(try SessionTranscript(session: source).validate())
    }
    func testEmptyRecoveryDoesNotInventAnOutOfRangeBoundary() throws {
        let original = SessionTranscript(session: session())
        let empty = SessionTranscript(session: session(), recovery: .init(operationID: UUID(), text: ""))
        XCTAssertEqual(empty.transcript, original.transcript)
        XCTAssertNil(empty.recoveryStartUTF8)
        XCTAssertNoThrow(try empty.validate())
    }

}

@MainActor final class FullTranscriptUpgradeTests: XCTestCase {
    func testLostOldFormatAcknowledgmentReplaysBeforeFullTranscriptWithoutChangingWords() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "transcript-upgrade-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let id = UUID(), date = Date.now
        let old = ConversationTurnCapture(enabled: true, directory: folder)
        old.begin(id: id, startedAt: date, dayKey: DateKeys.dayKey(for: date))
        let event = try LiveVoiceEvent(data: Data(#"{"type":"session.input_transcript.delta","event_id":"original","delta":"Again. Again."}"#.utf8), receivedAt: date)
        old.receive(event, sessionID: id); old.finish(id: id, confirmed: true)
        await old.sync(owner: "synthetic", drainClosed: true, immutableSessionStorage: true, storageVersion: 3) { _ in throw URLError(.networkConnectionLost) }
        let reopened = ConversationTurnCapture(enabled: true, directory: folder)
        try reopened.prepareFullTranscriptUpload(sessionID: id)
        let revision = try reopened.transcriptPackage(sessionID: id).revision
        try reopened.prepareFullTranscriptUpload(sessionID: id)
        XCTAssertEqual(try reopened.transcriptPackage(sessionID: id).revision, revision)
        var formats: [Int] = [], texts: [String] = []
        await reopened.sync(owner: "synthetic", drainClosed: true, immutableSessionStorage: true, storageVersion: 4) { request in
            formats.append(request.storageVersion ?? 3)
            texts.append(SessionTranscript(session: request.session_payload).transcript)
            let wire = try SupabaseBackup.TurnUpload(request)
            let bytes = try JSONEncoder().encode(wire.session_payload)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            XCTAssertEqual(object["schemaVersion"] as? Int, request.storageVersion ?? 3)
            return request.session_payload.revision
        }
        XCTAssertEqual(formats, [3, 4]); XCTAssertEqual(texts, ["User: Again. Again.", "User: Again. Again."])
        XCTAssertTrue(reopened.transcriptAcknowledged(sessionID: id, revision: revision))
        let final = ConversationTurnCapture(enabled: true, directory: folder)
        XCTAssertTrue(final.transcriptAcknowledged(sessionID: id, revision: revision))
        XCTAssertFalse(final.hasPending)
    }
}
