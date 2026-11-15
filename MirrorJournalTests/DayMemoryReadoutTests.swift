import XCTest
import Supabase
@testable import MirrorJournal

@MainActor final class DayMemoryReadoutTests:XCTestCase {
    func testFractionalRatingIsAvailableToBothHistoricalReaders() throws {
        let entry = DailyEntry(date: Date(timeIntervalSinceReferenceDate: 815000000))
        entry.ratingNumber = 3.5
        let localRecord = try SupabaseRecord.make("journal_entries", entry.dayKey, day: entry.dayKey, value: JournalBackup(entry))
        XCTAssertEqual(try DayMemoryReadout.make(day: entry.dayKey, fields: ["rating"], records: [localRecord]).sections.first?.text, entry.ratingText)
        XCTAssertTrue(DayMemory(day: entry.dayKey, records: [localRecord], issues: []).sources().0.contains { $0.text == entry.ratingText })
        for payload: [String: AnyJSON] in [
            ["ratingNumber": .double(3.5)],
            ["rating": .null, "ratingNumber": .double(3.5)],
            ["rating": .integer(2), "ratingNumber": .double(3.5)],
            ["rating": .double(3.5)]
        ] {
            let record = SupabaseRecord(table: "journal_entries", record_key: "2026-11-08", day_key: "2026-11-08", payload: payload)
            XCTAssertEqual(try DayMemoryReadout.make(day: "2026-11-08", fields: ["rating"], records: [record]).sections.first?.text, "3.5")
            let memory = DayMemory(day: "2026-11-08", records: [record], issues: [])
            XCTAssertTrue(memory.sources().0.contains { $0.kind == "user explicit rating" && $0.text == "3.5" })
        }
    }
    func testReadingIntentTargetsRequestedSectionAndKeepsDiscussionNatural() {
        let examples:[(String,DayMemoryReadout.Request)] = [
            ("Read my actual journal word for word",.read(["journal"])),
            ("Read what I learned that day",.read(["learned"])),
            ("What exactly did I write in my journal?",.read(["journal"])),
            ("Read exactly what I did right",.read(["didRight"])),
            ("Quote things I did wrong",.read(["didWrong"])),
            ("Read my journal, not what I learned or did wrong",.read(["journal"])),
            ("Don't summarize; read my journal, not Learned",.read(["journal"])),
            ("Read my full journal, not the summary",.read(["journal"])),
            ("Read my wake-up time",.read(["wakeUp"])),
            ("Read my study hours",.read(["studyHours"])),
            ("Read my work hours",.read(["workHours"])),
            ("Read what I wrote for tomorrow",.read(["forTomorrow"])),
            ("Read my bedtime and rating",.read(["bedtime","rating"])),
            ("Read my journal or learned section",.clarify),
            ("What happened that day?",.discuss),
            ("What exactly happened?",.discuss),
            ("What did I learn?",.discuss),
            ("What book did I read?",.discuss),
            ("Don't read it, summarize my journal",.discuss)
        ]
        for (text,expected) in examples {XCTAssertEqual(DayMemoryReadout.request(text),expected,text)}
        XCTAssertEqual(DayMemoryReadout.request("Read it exactly",focus:"learned"),.read(["learned"]))
        XCTAssertEqual(DayMemoryReadout.request("Read exactly what I wrote that day",focus:"learned"),.read(["journal"]))
    }
    func testEveryOriginalCharacterSurvivesFullTextHandoff() throws {
        let text="  Original ‘words’, numbers 1.25, spelling mistaks.\n"+String(repeating:"A long journal with café and 日本語.\n",count:1500)+"Final sentence.  "
        let record=SupabaseRecord(table:"journal_entries",record_key:"2026-07-03",day_key:"2026-07-03",payload:["journal":.string(text),"learned":.string("A different section")])
        let read=try DayMemoryReadout.make(day:"2026-07-03",fields:["journal"],records:[record])
        XCTAssertEqual(read.sections[0].text,text)
        XCTAssertEqual(LiveMemoryContext.pieces(read.context).joined(),read.context)
        let encoded=try XCTUnwrap(read.context.components(separatedBy:"Original sections (JSON data):\n").last)
        let decoded=try JSONDecoder().decode([DayMemoryReadout.Section].self,from:Data(encoded.utf8))
        XCTAssertEqual(decoded.first?.text,text)
        XCTAssertFalse(read.sections[0].text.contains("A different section"))
    }
    func testCachedReadingUsesNoQuoteModelOrRepeatedDatabaseReadAndCanReturnToDiscussion() async throws {
        var reads:[String]=[],answers=0
        let memory=SingleDayMemory(read:{ day in
            reads.append(day)
            return DayMemory(day:day,records:[SupabaseRecord(table:"journal_entries",record_key:day,day_key:day,payload:["journal":.string("Original journal"),"learned":.string("Original lesson"),"forTomorrow":.string("Original tomorrow plan")])],issues:[])
        },answer:{ _,_,_,_ in answers += 1;return "Natural short answer" })
        _ = try await memory.reply(to:"What did I learn on July 3rd 2026?")
        _ = try await memory.reply(to:"Read it exactly")
        XCTAssertEqual(memory.readout?.sections.first?.text,"Original lesson")
        _ = try await memory.reply(to:"Read my actual journal")
        XCTAssertEqual(memory.readout?.sections.first?.text,"Original journal")
        _ = try await memory.reply(to:"Read what I wrote for tomorrow")
        XCTAssertEqual(memory.readout?.sections.first?.text,"Original tomorrow plan")
        XCTAssertEqual(memory.readout?.day,"2026-07-03")
        XCTAssertEqual(reads,["2026-07-03"]);XCTAssertEqual(answers,1)
        _ = try await memory.reply(to:"What else happened?")
        XCTAssertNil(memory.readout);XCTAssertEqual(answers,2);XCTAssertEqual(reads.count,1)
        _ = try await memory.reply(to:"Read my journal on August 8th 2025")
        XCTAssertEqual(memory.readout?.day,"2025-08-08");XCTAssertEqual(reads.count,2);XCTAssertEqual(answers,2)
    }
    func testEmptyAndZeroAreTruthfulAndAuthChangeCannotReadCachedText() async throws {
        let r=SupabaseRecord(table:"journal_entries",record_key:"2026-07-03",day_key:"2026-07-03",payload:["rating":.integer(0),"learned":.string("")])
        XCTAssertEqual(try DayMemoryReadout.make(day:"2026-07-03",fields:["rating"],records:[r]).sections[0].text,"0")
        XCTAssertEqual(try DayMemoryReadout.make(day:"2026-07-03",fields:["learned"],records:[r]).sections[0].text,"")
        var scope:String?="owner"
        let memory=SingleDayMemory(read:{ day in DayMemory(day:day,records:[r],issues:[]) },scope:{scope},answer:{ _,_,_,_ in XCTFail("Exact read invoked quote model");return "" })
        _ = try await memory.reply(to:"Read my rating on July 3rd 2026")
        scope=nil
        do {_ = try await memory.reply(to:"Read it again");XCTFail("Signed-out read")} catch {}
        XCTAssertNil(memory.readout)
    }
}
