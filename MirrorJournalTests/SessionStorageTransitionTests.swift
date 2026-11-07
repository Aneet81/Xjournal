import XCTest
@testable import MirrorJournal

@MainActor final class SessionStorageTransitionTests:XCTestCase {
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
