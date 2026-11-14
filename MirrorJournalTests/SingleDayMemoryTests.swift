import XCTest
import Supabase
@testable import MirrorJournal

@MainActor final class SingleDayMemoryTests: XCTestCase {
    func testCompletedEmptyDateAndBlankPlaceholderAreNotReadFailures() async throws {
        for records in [[],[row("journal_entries","blank",text:"")]] {
            let memory=SingleDayMemory(read:{day in DayMemory(day:day,records:records,issues:[])},answer:{_,_,_,_ in XCTFail("No model needed for an empty result");return ""})
            let result=try await memory.reply(to:"Read April 12 2026",now:now,timeZone:ny)
            XCTAssertTrue(result.contains("no saved entry for 2026-04-12"))
            XCTAssertFalse(result.contains("could not read"))
        }
    }
    func testEmptyLocalPlaceholderChecksCloudAndFindsExistingContent() async throws {
        var reads=0
        let memory=SingleDayMemory(read:{day in reads += 1;return DayMemory(day:day,records:[self.row("journal_entries",day,text:"Existing cloud entry.")],issues:[])},journalRead:{day in DayMemory(day:day,records:[self.row("journal_entries",day,text:"")],issues:[])},answer:{_,sources,_,_ in sources.map(\.text).joined()})
        let result=try await memory.reply(to:"Remember April 12 2026",now:now,timeZone:ny)
        XCTAssertEqual(reads,1);XCTAssertTrue(result.contains("Existing cloud entry."))
    }
    func testCloudFailureAfterEmptyLocalIsNeverReportedAsNoEntry() async throws {
        let memory=SingleDayMemory(read:{_ in throw URLError(.notConnectedToInternet)},journalRead:{day in DayMemory(day:day,records:[],issues:[])},answer:{_,_,_,_ in XCTFail();return ""})
        do { _ = try await memory.reply(to:"Remember April 12 2026",now:now,timeZone:ny);XCTFail("Failure must propagate") }
        catch { XCTAssertTrue(error is URLError) }
    }
    func testIncompleteResultDoesNotClaimNoEntry() async throws {
        let memory=SingleDayMemory(read:{day in DayMemory(day:day,records:[],issues:["Source could not be validated"])},answer:{_,_,_,_ in XCTFail();return ""})
        let result=try await memory.reply(to:"Remember April 12 2026",now:now,timeZone:ny)
        XCTAssertFalse(result.contains("no saved entry for"));XCTAssertTrue(result.contains("could not read"))
    }
    func testEmptyDateIsRecheckedAfterEntryArrives() async throws {
        var available=false,reads=0
        let memory=SingleDayMemory(read:{day in reads += 1;return DayMemory(day:day,records:available ? [self.row("journal_entries",day,text:"New saved entry.")]:[],issues:[])},answer:{_,sources,_,_ in sources.map(\.text).joined()})
        _ = try await memory.reply(to:"Remember April 12 2026",now:now,timeZone:ny)
        available=true
        let result=try await memory.reply(to:"Check April 12 2026",now:now,timeZone:ny)
        XCTAssertEqual(reads,2);XCTAssertTrue(result.contains("New saved entry."))
    }
    func testActualReaderEmptyAndMetadataOnlyRowsForDiscussionAndReadback() async throws {
        for question in ["Remember April 12 2026","Read April 12 2026"] {
            let empty=SingleDayMemory(read:{day in try await DayMemoryReader.read(day:day) {_,_,_,_ in []}},answer:{_,_,_,_ in XCTFail();return ""})
            let emptyResult=try await empty.reply(to:question,now:now,timeZone:ny)
            XCTAssertTrue(emptyResult.contains("no saved entry for 2026-04-12"))
            let broken=SupabaseRecord(table:"journal_entries",record_key:"bad",day_key:"2026-04-12",conversation_key:nil,payload:["dayKey":.string("2026-04-12")])
            let malformed=SingleDayMemory(read:{day in try await DayMemoryReader.read(day:day) {table,_,_,_ in table == "journal_entries" ? [broken]:[]}},answer:{_,_,_,_ in XCTFail();return ""})
            let result=try await malformed.reply(to:question,now:now,timeZone:ny)
            XCTAssertFalse(result.contains("no saved entry for"));XCTAssertTrue(result.contains("could not read"))
        }
    }
    func testLocalJournalDiscussionAndReadbackSkipCloudAndSelector() async throws {
        let row = DailyEntry(date: DateKeys.date(forDayKey: "2020-07-05")!)
        row.journal = "I visited the park."
        let record = try SupabaseRecord.make("journal_entries", "2020-07-05", day: "2020-07-05", value: JournalBackup(row))
        var cloud = 0, selector = 0
        let memory = SingleDayMemory(read: { day in
            cloud += 1
            return DayMemory(day: day, records: [record], issues: [])
        }, journalRead: { day in DayMemory(day: day, records: [record], issues: []) }, answer: { _,_,_,_ in selector += 1; return "cloud evidence" })
        let response = try await memory.reply(to: "What happened on July 5 2020?")
        XCTAssertTrue(response.contains("visited the park"))
        XCTAssertEqual(cloud, 0); XCTAssertEqual(selector, 0)
        let original = try await memory.reply(to: "Read the journal exactly")
        XCTAssertTrue(original.contains("visited the park"))
        XCTAssertEqual(cloud, 0); XCTAssertEqual(selector, 0)
        _ = try await memory.reply(to: "What did we talk about in that conversation?")
        XCTAssertEqual(cloud, 1); XCTAssertEqual(selector, 1)
    }
    let ny=TimeZone(identifier:"America/New_York")!
    var now:Date { ISO8601DateFormatter().date(from:"2026-11-03T02:30:00Z")! } // Nov 2 locally
    func row(_ table:String,_ key:String,day:String?="2026-04-12",parent:String?=nil,text:String="Cloud only") -> SupabaseRecord {
        .init(table:table,record_key:key,day_key:day,conversation_key:parent,payload:["journal":.string(text)])
    }
    func testDatesUseLocalCalendarDSTAndConversationalYear() {
        XCTAssertEqual(MemoryDateResolver.resolve("yesterday",now:now,timeZone:ny),.day("2026-11-01"))
        XCTAssertEqual(MemoryDateResolver.resolve("today",now:now,timeZone:ny),.day("2026-11-02"))
        XCTAssertEqual(MemoryDateResolver.resolve("last Friday",now:now,timeZone:ny),.day("2026-10-30"))
        let friday=ISO8601DateFormatter().date(from:"2026-11-06T18:00:00Z")!
        XCTAssertEqual(MemoryDateResolver.resolve("last Friday",now:friday,timeZone:ny),.day("2026-10-30"))
        XCTAssertEqual(MemoryDateResolver.resolve("March third twenty twenty-six",now:now,timeZone:ny),.day("2026-03-03"))
        let pending=MemoryDateResolver.Pending(month:4,day:12)
        XCTAssertEqual(MemoryDateResolver.resolve("What happened on April 12th?",now:now,timeZone:ny),.day("2026-04-12"))
        XCTAssertEqual(MemoryDateResolver.resolve("April 12th",now:now,timeZone:ny,selected:"2025-08-08"),.day("2025-04-12"))
        XCTAssertEqual(MemoryDateResolver.resolve("2026",now:now,timeZone:ny,pending:pending),.day("2026-04-12"))
        XCTAssertEqual(MemoryDateResolver.resolve("12th of April last year",now:now,timeZone:ny),.day("2025-04-12"))
        XCTAssertEqual(MemoryDateResolver.resolve("2024",now:now,timeZone:ny,pending:.init(month:2,day:29)),.day("2024-02-29"))
        for text in ["02/03/26","Friday","February 30th 2026","April 12th or May 15th 2026","yesterday or today","April 12th 2026 versus April 13th","April 12th and 13th 2026"] {
            guard case .clarify=MemoryDateResolver.resolve(text,now:now,timeZone:ny) else { return XCTFail("Must clarify \(text)") }
        }
    }
    func testReaderUsesOnlyRetainedCloudTablesAndPaginates() async throws {
        var calls:[String]=[]
        let memory=try await DayMemoryReader.read(day:"2026-04-12") { table,field,value,offset in
            calls.append("\(table):\(field):\(value):\(offset)")
            XCTAssertTrue(SupabaseRecord.cloudReadTables.contains(table))
            if table != "journal_entries" { return [] }
            return (offset..<offset+(offset==0 ? 500:7)).map { self.row(table,"entry\($0)") }
        }
        XCTAssertEqual(memory.records.count,507)
        XCTAssertTrue(calls.contains("journal_entries:day_key:2026-04-12:500"))
        XCTAssertEqual(Set(calls.map {String($0.split(separator:":")[0])}),Set(SupabaseRecord.cloudReadTables))
        XCTAssertFalse(calls.contains(where:{$0.contains("transcript_fragments") || $0.hasPrefix("conversations:") || $0.hasPrefix("daily_conversations:")}))
    }
    func testFailureIsNotEmptyAndWrongDateRowsAreRejected() async throws {
        do {
            _ = try await DayMemoryReader.read(day:"2026-04-12") { _,_,_,_ in throw URLError(.notConnectedToInternet) }
            XCTFail("Network failure must propagate")
        } catch { XCTAssertTrue(error is URLError) }
        do {
            _ = try await DayMemoryReader.read(day:"2026-04-12") { table,_,_,_ in [self.row(table,"wrong",day:"2026-04-13")] }
            XCTFail("Must not mix days")
        } catch {}
    }
    func testFollowupsCacheSameDayButRefreshReadsAgainAndNoLocalFallback() async throws {
        var reads:[String]=[], questions:[String]=[]
        let memory=SingleDayMemory(read:{ day in
            reads.append(day)
            return DayMemory(day:day,records:[self.row("journal_entries",day,day:day)],issues:[])
        },answer:{ question,sources,_,prior in
            questions.append(question)
            XCTAssertEqual(sources.first?.text,"Cloud only")
            if question.contains("What else") || question.contains("What did I learn?") { XCTAssertTrue(prior.contains("Verified cloud answer")) }
            return "Verified cloud answer"
        })
        _ = try await memory.reply(to:"Remember April 12th?",now:now,timeZone:ny)
        XCTAssertEqual(reads,["2026-04-12"])
        _ = try await memory.reply(to:"2026",now:now,timeZone:ny)
        _ = try await memory.reply(to:"What else did we talk about?",now:now,timeZone:ny)
        _ = try await memory.reply(to:"What did I learn?",now:now,timeZone:ny)
        XCTAssertEqual(reads,["2026-04-12"])
        XCTAssertTrue(questions.first!.contains("Remember April 12th?"))
        // A refresh deliberately resets prior spoken context as well as the cached records.
        let refresher=SingleDayMemory(read:{ day in reads.append(day);return DayMemory(day:day,records:[self.row("journal_entries",day,day:day)],issues:[]) },answer:{ _,_,_,_ in "Verified cloud answer" })
        _ = try await refresher.reply(to:"2026-04-12",now:now,timeZone:ny)
        _ = try await refresher.reply(to:"check again",now:now,timeZone:ny)
        XCTAssertEqual(reads.count,3)
    }
    func testSignoutBlocksCachedMemoryAndOldAsyncLookupCannotReplaceNewDay() async throws {
        var scope:String?="owner"
        let memory=SingleDayMemory(read:{ day in DayMemory(day:day,records:[self.row("journal_entries",day,day:day)],issues:[]) },scope:{scope},answer:{ _,_,_,_ in "Answer" })
        _ = try await memory.reply(to:"2026-04-12",now:now,timeZone:ny)
        scope=nil
        do { _ = try await memory.reply(to:"what else?",now:now,timeZone:ny); XCTFail("Signed-out cache access") } catch {}
        scope="other-owner"
        do { _ = try await memory.reply(to:"2026-04-12",now:now,timeZone:ny); XCTFail("A different sign-in must require a new conversation") } catch {}
        var resume:CheckedContinuation<DayMemory,Never>?
        var requested:[String]=[]
        let concurrent=SingleDayMemory(read:{ day in
            requested.append(day)
            if day=="2026-04-12" { return await withCheckedContinuation {resume=$0} }
            return DayMemory(day:day,records:[self.row("journal_entries",day,day:day)],issues:[])
        },answer:{ _,_,_,_ in "Answer" })
        let old=Task { try await concurrent.reply(to:"2026-04-12",now:now,timeZone:ny) }
        while resume==nil { await Task.yield() }
        _ = try await concurrent.reply(to:"2026-05-03",now:now,timeZone:ny)
        resume?.resume(returning:DayMemory(day:"2026-04-12",records:[],issues:[]))
        do { _=try await old.value;XCTFail("Old lookup must be stale") } catch is CancellationError {} catch { XCTFail("Unexpected \(error)") }
        let next=try await concurrent.reply(to:"what else?",now:now,timeZone:ny)
        XCTAssertTrue(next.contains("2026-05-03"));XCTAssertEqual(requested.count,2)
    }
    func testYearClarificationCanPrecedeFirstDelegationAndFailedLookupCanRetrySameDay() async throws {
        var attempts=0
        let memory=SingleDayMemory(read:{ day in
            attempts += 1
            if attempts==1 { throw URLError(.timedOut) }
            return DayMemory(day:day,records:[self.row("journal_entries",day,day:day)],issues:[])
        },answer:{ question,_,_,_ in
            XCTAssertTrue(question.contains("What did I learn on April 12th?"))
            return "Answer"
        })
        do {
            _ = try await memory.reply(to:"2026",now:now,timeZone:ny,priorRequests:["What did I learn on April 12th?"])
            XCTFail("Expected network failure")
        } catch {}
        let result=try await memory.reply(to:"try again",now:now,timeZone:ny)
        XCTAssertTrue(result.contains("2026-04-12"));XCTAssertEqual(attempts,2)
    }

    func testRepeatedDateSwitchesAndYearCorrectionsAfterFirstLookup() async throws {
        var reads:[String]=[],questionLog:[String]=[]
        let memory=SingleDayMemory(read:{ day in
            reads.append(day)
            return DayMemory(day:day,records:[self.row("journal_entries",day,day:day,text:day)],issues:[])
        },answer:{ question,sources,_,prior in
            questionLog.append(question)
            if !question.lowercased().contains("what else") { XCTAssertTrue(prior.isEmpty) }
            return sources[0].text
        })
        for (question,expected) in [
            ("Remember April 12th?","2026-04-12"),
            ("What about August 8th 2025?","2025-08-08"),
            ("What did I learn on September 15th?","2025-09-15"),
            ("No, 2026","2026-09-15"),
            ("What else?","2026-09-15"),
            ("yesterday","2026-11-01"),
            ("Remember March 3rd?","2026-03-03")
        ] {
            let answer=try await memory.reply(to:question,now:now,timeZone:ny)
            XCTAssertTrue(answer.contains(expected),question)
        }
        XCTAssertEqual(reads,["2026-04-12","2025-08-08","2025-09-15","2026-09-15","2026-11-01","2026-03-03"])
        // The voice model may ask a year on the SECOND date before handing it off.
        let result=try await memory.reply(to:"2025",now:now,timeZone:ny,
            priorRequests:["Remember March 3rd?","What happened on October 20th?"])
        XCTAssertTrue(result.contains("2025-10-20"))
        XCTAssertTrue(questionLog.last!.contains("October 20th"))
    }
    func testLateCaptionsAndBackchannelsDoNotMixDifferentDateRequests() throws {
        var buffer=MemoryDialogue()
        func event(_ id:String,_ type:String,_ text:String,_ start:Int,_ end:Int) throws -> LiveVoiceEvent {
            try LiveVoiceEvent(data:JSONSerialization.data(withJSONObject:["type":type,"event_id":id,"delta":text,"start_ms":start,"end_ms":end]))
        }
        let input="session.input_transcript.delta",output="session.output_transcript.delta"
        let events = [
            try event("u1",input,"Remember April ",0,1000),
            try event("a1",output,"I'll check.",2100,2600),
            try event("u2",input,"12th 2026?",1000,1900), // delayed first request tail
            try event("u3",input,"What about August ",5000,6000),
            try event("a2",output,"Mm-hm",5500,5700), // overlapping backchannel
            try event("u4",input,"8th?",6000,6500),
            try event("a3",output,"August's note.",7000,8000),
            try event("u5",input,"What did I learn on October 20th?",10000,12000)
        ]
        for e in events {buffer.receive(e)}
        buffer.receive(events[2])
        XCTAssertEqual(buffer.window()?.question,"What did I learn on October 20th?")
        XCTAssertEqual(buffer.window()?.prior,["Remember April 12th 2026?","What about August 8th?"])
        var paused=MemoryDialogue()
        paused.receive(try event("p1",input,"Remember April ",0,1000))
        paused.receive(try event("p2",input,"12th 2026?",7000,8000))
        XCTAssertEqual(paused.window()?.question,"Remember April 12th 2026?")
    }

    func testReceivedDialogueFragmentsAssembleWithoutDuplicates() throws {
        var buffer=MemoryDialogue()
        let a=try LiveVoiceEvent(data:Data(#"{"type":"session.input_transcript.delta","event_id":"a","delta":"Remember April "}"#.utf8))
        let b=try LiveVoiceEvent(data:Data(#"{"type":"session.input_transcript.delta","event_id":"b","delta":"12th 2026?"}"#.utf8))
        buffer.receive(a);buffer.receive(a);buffer.receive(b)
        XCTAssertEqual(buffer.window()?.question,"Remember April 12th 2026?")
    }
    func testDelegatedQuestionDoesNotIncludeAnEarlierUserTurn() throws {
        var dialogue = MemoryDialogue()
        func event(_ id: String, _ speaker: String, _ text: String, _ start: Int, _ end: Int) throws -> LiveVoiceEvent {
            try LiveVoiceEvent(data: JSONSerialization.data(withJSONObject: ["type": speaker == "user" ? "session.input_transcript.delta" : "session.output_transcript.delta", "event_id": id, "delta": text, "start_ms": start, "end_ms": end]))
        }
        dialogue.receive(try event("old", "user", "What happened June 15 2026?", 0, 900))
        dialogue.receive(try event("answer", "assistant", "That day's note.", 1000, 2000))
        dialogue.receive(try event("new", "user", "Read August 3 2026.", 3000, 4000))
        XCTAssertEqual(dialogue.window()?.question, "Read August 3 2026.")
        dialogue.receive(try event("tail", "user", " An earlier delayed word.", 800, 950))
        let next = try event("next", "user", "Now read November 1 2026.", 6000, 7000)
        dialogue.receive(next)
        let floor = try XCTUnwrap(dialogue.arrival(of: next))
        XCTAssertEqual(dialogue.window(startingAt: floor)?.question, "Now read November 1 2026.")
    }
    func testDateOnlyFollowupRecognizesWholeWordsWithoutEatingNovemberPrefix() {
        for text in ["November 1, 2026.","No, 2026.","August third 2026","Yesterday"] { XCTAssertTrue(MemoryDateResolver.isDateOnly(text),text) }
        for text in ["No, I went home.","November was busy."] { XCTAssertFalse(MemoryDateResolver.isDateOnly(text),text) }
    }
    func testRepeatingTheSameNamedDateDoesNotInventTwoRequestedDays() {
        XCTAssertEqual(MemoryDateResolver.resolve("Read August 3, 2026. Yes, August 3, 2026.", now: now, timeZone: ny), .day("2026-08-03"))
        XCTAssertEqual(MemoryDateResolver.resolve("Read 2026-08-03. Yes, August 03, 2026.", now: now, timeZone: ny), .day("2026-08-03"))
        if case .clarify = MemoryDateResolver.resolve("Read August 3 and November 1, 2026.", now: now, timeZone: ny) {} else { XCTFail("Different dates must still clarify") }
        if case .clarify = MemoryDateResolver.resolve("Read 2026-08-03 and November 1, 2026.", now: now, timeZone: ny) {} else { XCTFail("Different date formats must still clarify") }
    }
    func testAllSourcesKeepSpeakerAndInterpretationLabelsAndEvidence() throws {
        let date=Date.now,day=DateKeys.dayKey(for:date)
        let conversation=VoiceConversation(date:date);conversation.isJournalSession=true;conversation.closeConfirmed=true;conversation.applied=true;conversation.nextSequence=3
        let user=VoiceTranscriptFragment(conversation:conversation,eventID:"u",speaker:"user",text:"I finished the project.");user.sequence=0
        let user2=VoiceTranscriptFragment(conversation:conversation,eventID:"u2",speaker:"user",text:" I was tired.");user2.sequence=1
        let bot=VoiceTranscriptFragment(conversation:conversation,eventID:"a",speaker:"assistant",text:"Maybe celebrate tomorrow.");bot.sequence=2
        let sections=VoiceJournalSections(organization:JournalOrganization(learned:.init(value:"Planning helped",evidence:"Planning helped")))
        let receipt=VoiceJournalContribution(conversation:conversation,sections:try JSONEncoder().encode(sections),userWords:"Planning helped")
        let records:[SupabaseRecord]=[
            .init(table:"journal_entries",record_key:day,day_key:day,payload:["rating":.integer(0),"journal":.string("Day note")]),
            .init(table:"daily_findings",record_key:day,day_key:day,payload:["mood":.string("AI interpretation")]),
            try .make("conversations",conversation.id.uuidString,day:day,value:ConversationBackup(conversation)),
            try .make("transcript_fragments",user.id,conversation:conversation.id.uuidString,value:FragmentBackup(user)),
            try .make("transcript_fragments",user2.id,conversation:conversation.id.uuidString,value:FragmentBackup(user2)),
            try .make("transcript_fragments",bot.id,conversation:conversation.id.uuidString,value:FragmentBackup(bot)),
            try .make("journal_contributions",conversation.id.uuidString,day:day,conversation:conversation.id.uuidString,value:ContributionBackup(receipt))]
        let (sources,issues)=DayMemory(day:day,records:records,issues:[]).sources()
        XCTAssertTrue(issues.isEmpty)
        XCTAssertTrue(sources.contains {$0.kind=="dialogue user" && $0.text=="I finished the project. I was tired."})
        XCTAssertTrue(sources.contains {$0.kind=="dialogue assistant" && $0.text==bot.text})
        XCTAssertTrue(sources.contains {$0.kind=="AI interpretation" && $0.text=="AI interpretation"})
        XCTAssertTrue(sources.contains {$0.kind=="user explicit rating" && $0.text=="0"})
        XCTAssertTrue(sources.contains {$0.text=="Planning helped"})
    }

    func testFullSessionDialogueUsesAudioChronologyAcrossLateCaptionsAndSessions() throws {
        let now=Date.now, day=DateKeys.dayKey(for:now)
        var records:[SupabaseRecord]=[]
        for offset in [200.0,100.0] {
            let session=VoiceConversation(date:now)
            session.startedAt=now.addingTimeInterval(offset);session.nextSequence=3
            session.applied=true;session.closeConfirmed=true
            records.append(try .make("conversations",session.id.uuidString,day:day,value:ConversationBackup(session)))
            for (sequence,speaker,text,start) in [(0,"user","Hello ",10.0),(1,"assistant","Hi",20.0),(2,"user","world",11.0)] {
                let part=VoiceTranscriptFragment(conversation:session,eventID:String(sequence),speaker:speaker,text:text,startMS:start)
                part.sequence=sequence
                records.append(try .make("transcript_fragments",part.id,conversation:session.id.uuidString,value:FragmentBackup(part)))
            }
        }
        let (sources,issues)=DayMemory(day:day,records:records,issues:[]).sources()
        XCTAssertTrue(issues.isEmpty)
        XCTAssertEqual(sources.filter {$0.kind.hasPrefix("dialogue")}.map(\.text),["Hello world","Hi","Hello world","Hi"])
        XCTAssertEqual(sources.filter {$0.kind=="recorded session metadata"}.first?.id,"conversations:"+records[4].record_key+":timing")
    }
    func testNoSilentTruncationAndInvalidEvidenceRejected() throws {
        let text=String(repeating:"A source sentence. ",count:5000)
        let sources=[DayMemorySource(id:"long",kind:"dialogue user",text:text)]
        let batches=DayMemoryAnswerer.batches(sources)
        XCTAssertGreaterThan(batches.count,1)
        XCTAssertEqual(batches.flatMap {$0}.map(\.text).joined(),text)
        let invalid=DayMemoryAnswerer.Result(citations:[.init(sourceID:"long",quote:"never said")])
        XCTAssertThrowsError(try DayMemoryAnswerer.validate(invalid,sources:sources))
        let fabricated=Data(#"{"answer":"You must have felt unfulfilled","citations":[{"sourceID":"long","quote":"A source sentence."}]}"#.utf8)
        let decoded=try JSONDecoder().decode(DayMemoryAnswerer.Result.self,from:fabricated)
        let rendered=try DayMemoryAnswerer.render(decoded,sources:sources,question:"Why was my rating low?",issues:[])
        XCTAssertFalse(rendered.contains("You must have felt unfulfilled"))
        XCTAssertTrue(rendered.contains("Do not speculate"))
        let pieces=LiveMemoryContext.pieces(String(repeating:"你好🙂",count:500))
        XCTAssertTrue(pieces.allSatisfy {$0.utf8.count<=300})
        XCTAssertEqual(pieces.joined(),String(repeating:"你好🙂",count:500))
    }
}
