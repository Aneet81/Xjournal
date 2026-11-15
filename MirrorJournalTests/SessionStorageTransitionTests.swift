import XCTest
import Supabase
@testable import MirrorJournal

@MainActor final class SessionStorageTransitionTests:XCTestCase {
    func testRepresentativeCompactSessionPayloadMeasurementsPreserveExactDialogue() throws {
        // Measure the actual SDK request format, using only synthetic dialogue.
        // Ratios vary with turn length: metadata is retained for its current consumers.
        for (name, turnCount, repeats, token) in [("short",6,2,"Again. "),("long",24,60,"A synthetic journal sentence. "),("multibyte",12,20,"静かな朝。 🙂 ")] {
            let folder=FileManager.default.temporaryDirectory.appending(path:"session-size-"+UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:folder) }
            let capture=ConversationTurnCapture(enabled:true,directory:folder),id=UUID()
            let date=Date(timeIntervalSinceReferenceDate:800_000_000)
            capture.begin(id:id,startedAt:date,dayKey:"2026-05-09",timeZone:TimeZone(secondsFromGMT:0)!)
            var expected:[String]=[]
            for turn in 0..<turnCount {
                let text=String(repeating:token,count:repeats);expected.append(text)
                // Three caption events per speaker turn; retry identity isn't exported.
                for part in 0..<3 {
                    let at=Double(turn*1000+part*100)
                    let event=try LiveVoiceEvent(data:JSONSerialization.data(withJSONObject:["type":turn.isMultiple(of:2) ? "session.input_transcript.delta":"session.output_transcript.delta","event_id":"private-caption-\(turn)-\(part)","delta":text,"start_ms":at,"end_ms":at+50]),receivedAt:date.addingTimeInterval(at/1000))
                    capture.receive(event,sessionID:id)
                }
            }
            capture.finish(id:id,confirmed:true,at:date.addingTimeInterval(Double(turnCount)))
            let snapshot=try XCTUnwrap(capture.snapshots.first),stored=StoredConversation(snapshot)
            try stored.validate()
            XCTAssertEqual(stored.turns.map(\.text),expected.map{String(repeating:$0,count:3)})
            let request=try SupabaseBackup.TurnUpload(.init(session_payload:snapshot,expected_revision:0,storageVersion:4))
            let bytes=try PostgrestClient.Configuration.jsonEncoder.encode(request)
            let object=try XCTUnwrap(JSONSerialization.jsonObject(with:bytes) as? [String:Any])
            let payload=try XCTUnwrap(object["session_payload"] as? [String:Any])
            // Stored payloads use Foundation numeric dates; the outer SDK row decoder
            // uses a different date strategy. Match SupabaseRecord.decode here.
            let decoded=try JSONDecoder().decode(SessionTranscript.self,from:JSONSerialization.data(withJSONObject:payload))
            XCTAssertEqual(decoded,SessionTranscript(session:snapshot))
            XCTAssertNil(payload["turns"])
            let encoded=String(decoding:bytes,as:UTF8.self)
            for forbidden in ["private-caption-","sourceEventIDs","sourcePieces","sourceHashes","fragmentIDs"] { XCTAssertFalse(encoded.contains(forbidden)) }
            let textBytes=stored.turns.reduce(0){$0+$1.text.utf8.count}
            let compactBytes=try PostgrestClient.Configuration.jsonEncoder.encode(request.session_payload).count
            let proofBytes=try JSONEncoder().encode(snapshot).count
            XCTAssertEqual(stored.turns.count,turnCount)
            XCTAssertLessThan(compactBytes,proofBytes)
            print("COMPACT_FORMAT fixture=\(name) captions=\(turnCount*3) turns=\(turnCount) dialogue_utf8=\(textBytes) compact_json=\(compactBytes) request_json=\(bytes.count) local_proof_json=\(proofBytes)")
        }
    }
    func testNewTurnIDsAreOpaqueStableAndDoNotExportProviderCaptionIDs() throws {
        let folder=FileManager.default.temporaryDirectory.appending(path:"logical-turn-"+UUID().uuidString);defer{try? FileManager.default.removeItem(at:folder)}
        let capture=ConversationTurnCapture(enabled:true,directory:folder),id=UUID(),date=Date.now
        capture.begin(id:id,startedAt:date,dayKey:DateKeys.dayKey(for:date))
        func event(_ key:String,_ text:String,_ role:String,_ at:Double)throws->LiveVoiceEvent {
            try LiveVoiceEvent(data:JSONSerialization.data(withJSONObject:["type":role=="user" ? "session.input_transcript.delta":"session.output_transcript.delta","event_id":key,"delta":text,"start_ms":at,"end_ms":at+20]),receivedAt:date)
        }
        capture.receive(try event("provider-caption-1","Again. ","user",0),sessionID:id)
        let first=try XCTUnwrap(capture.snapshots.first?.turns.first?.id)
        XCTAssertTrue(first.hasPrefix(id.uuidString+":turn:"));XCTAssertNotNil(UUID(uuidString:String(first.split(separator:":").last!)))
        capture.receive(try event("provider-caption-2","Again.","user",100),sessionID:id)
        XCTAssertEqual(capture.snapshots.first?.turns.first?.id,first)
        capture.receive(try event("provider-caption-3","How was it?","assistant",200),sessionID:id)
        capture.receive(try event("provider-caption-late","Earlier. ","user",50),sessionID:id)
        capture.finish(id:id,confirmed:true)
        let stored=StoredConversation(try XCTUnwrap(capture.snapshots.first));try stored.validate()
        XCTAssertEqual(stored.turns.map(\.text),["Again. Earlier. Again.","How was it?"])
        XCTAssertEqual(stored.turns.first?.id,first)
        let encoded=String(decoding:try JSONEncoder().encode(stored),as:UTF8.self)
        for forbidden in ["provider-caption","sourceEventIDs","sourcePieces","sourceHashes","fragmentIDs"] {XCTAssertFalse(encoded.contains(forbidden),forbidden)}
        let reopened=ConversationTurnCapture(enabled:true,directory:folder)
        XCTAssertEqual(reopened.snapshots.first.map(StoredConversation.init),stored)
        XCTAssertEqual(reopened.retainedPieces(for:id)?.count,4)
        // Older IDs are evidence links, not a migration target: preserve them on decode/rebuild.
        let url=folder.appending(path:"outbox.json")
        var archive=try JSONSerialization.jsonObject(with:Data(contentsOf:url)) as! [String:Any]
        var records=archive["records"] as! [[String:Any]],session=records[0]["session"] as! [String:Any],turns=session["turns"] as! [[String:Any]]
        turns[0]["id"]=id.uuidString+":provider-caption-1";session["turns"]=turns;records[0]["session"]=session;archive["records"]=records
        try JSONSerialization.data(withJSONObject:archive).write(to:url,options:.atomic)
        let old=ConversationTurnCapture(enabled:true,directory:folder)
        XCTAssertEqual(old.snapshots.first?.turns.first?.id,id.uuidString+":provider-caption-1")
        XCTAssertNil(old.localError)
    }
}
