import XCTest
import CryptoKit
import SwiftData
@testable import MirrorJournal

@MainActor final class PersonalTimingTests: XCTestCase {
    var folders:[URL]=[]
    var calendar: Calendar {var c=Calendar(identifier:.gregorian);c.timeZone=TimeZone(identifier:"America/New_York")!;return c}
    var now: Date {DateKeys.date(forDayKey:"2026-11-06",calendar:calendar)!.addingTimeInterval(12*3600)}
    override func tearDown() {for p in folders {try? FileManager.default.removeItem(at:p)};super.tearDown()}
    func directory() throws -> URL {let p=FileManager.default.temporaryDirectory.appending(path:"timing-"+UUID().uuidString);folders.append(p);try FileManager.default.createDirectory(at:p,withIntermediateDirectories:true);return p}
    func database() throws -> ModelContainer {try ModelContainer(for:VoiceDatabase.schema,configurations:ModelConfiguration(isStoredInMemoryOnly:true))}
    func entry(_ db: ModelContainer, day: String, wake: String = "", bed: String = "", journal: String = "", imported: Bool = false) throws -> DailyEntry {
        let e=DailyEntry(date:try XCTUnwrap(DateKeys.date(forDayKey:day,calendar:calendar)),calendar:calendar)
        e.wakeUp=wake;e.bedtime=bed;e.journal=journal;e.archiveImportVersion=imported ? 2:0;db.mainContext.insert(e);try db.mainContext.save();return e
    }
    func input(_ day: String = "2026-11-01", wake: String = "", bed: String = "", journal: String = "", imported: Bool = false) -> PersonalTiming.Input {
        .init(day:day,updatedAt:now,imported:imported,fields:[.wakeUp:wake,.bedtime:bed,.journal:journal],held:nil)
    }
    func testProfileDigestKeepsPersistedBytesIncludingUnicodeAndSeparators() throws {
        for values in [[], [""], ["abc", "def"], ["静かな朝 🙂", "a\nb", "a|b"], [String(repeating: "original words ", count: 1000)]] {
            let expected = SHA256.hash(data: try JSONEncoder().encode(values)).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(ProfileDigest.make(values), expected)
        }
    }
    func testGroupedTimingHeadersPreserveLegacyDigestsAndUnknownSourceHolds() throws {
        let db = try database()
        for (day, imported) in [("2026-11-01", false), ("2026-11-02", true), ("2026-11-03", true)] {
            _ = try entry(db, day: day, wake: "7 AM", imported: imported)
        }
        for (day, applied, state, failure) in [("2026-11-01", true, "saved", ""), ("2026-11-01", false, "pending", ""), ("2026-11-02", true, "saved", AudioRecoveryLedger.choiceHoldMessage), ("", false, "interrupted", "")] {
            let talk = VoiceConversation(date: now)
            talk.isJournalSession = true; talk.journalDayKey = day.isEmpty ? nil : day
            talk.applied = applied; talk.state = state; talk.failure = failure
            db.mainContext.insert(talk)
        }
        try db.mainContext.save()
        let headers = try TimingEvidenceReader.headers(container: db, today: "2026-11-06")
        let c = ModelContext(db)
        let rows = try c.fetch(FetchDescriptor<DailyEntry>())
        let voices = try c.fetch(FetchDescriptor<VoiceConversation>()).filter { $0.isJournalSession }
        let unknown = voices.contains { $0.journalDayKey == nil && !$0.applied && $0.state != "empty" }
        for e in rows {
            let relevant = voices.filter { $0.journalDayKey == e.dayKey }
            let held = (unknown && (e.archiveImportVersion == 0 || !relevant.isEmpty)) || relevant.contains { (!$0.applied && $0.state != "empty") || $0.failure == AudioRecoveryLedger.choiceHoldMessage }
            let status = relevant.sorted { $0.id.uuidString < $1.id.uuidString }.flatMap { [$0.id.uuidString, $0.state, String($0.applied), String($0.failure == AudioRecoveryLedger.choiceHoldMessage)] }
            let expected = ProfileDigest.make([e.dayKey, String(e.updatedAt.timeIntervalSinceReferenceDate), e.wakeUp, e.bedtime, String(e.archiveImportVersion), String(held)] + status)
            XCTAssertEqual(headers[e.dayKey]?.digest, expected)
            XCTAssertEqual(headers[e.dayKey]?.held != nil, held)
        }
        XCTAssertNil(headers["2026-11-03"]?.held, "Unknown unimported speech must not hold unrelated imported-only history")
    }
    func testSyntheticTimingHeaderArchiveBenchmarkKeepsExactDigestContract() throws {
        let db = try database()
        for offset in 0..<400 {
            let date = calendar.date(byAdding: .day, value: -offset, to: now)!
            let e = DailyEntry(date: date, calendar: calendar); e.wakeUp = "7 AM"
            e.archiveImportVersion = 2; db.mainContext.insert(e)
            if offset < 200 {
                let talk = VoiceConversation(date: date); talk.isJournalSession = true
                talk.journalDayKey = e.dayKey; talk.applied = true; talk.state = "saved"
                db.mainContext.insert(talk)
            }
        }
        try db.mainContext.save()
        let today = DateKeys.dayKey(for: now, calendar: calendar)
        let begin = ProcessInfo.processInfo.systemUptime
        let actual = try TimingEvidenceReader.headers(container: db, today: today)
        let elapsed = ProcessInfo.processInfo.systemUptime - begin
        XCTAssertEqual(actual.count, 400)
        let c = ModelContext(db)
        let rows = try c.fetch(FetchDescriptor<DailyEntry>())
        let voices = try c.fetch(FetchDescriptor<VoiceConversation>())
        let oldStart = ProcessInfo.processInfo.systemUptime
        for e in rows {
            let relevant = voices.filter { $0.journalDayKey == e.dayKey }
            let status = relevant.sorted { $0.id.uuidString < $1.id.uuidString }.flatMap { [$0.id.uuidString, $0.state, String($0.applied), "false"] }
            let values = [e.dayKey, String(e.updatedAt.timeIntervalSinceReferenceDate), e.wakeUp, e.bedtime, String(e.archiveImportVersion), "false"] + status
            let oldDigest = SHA256.hash(data: try JSONEncoder().encode(values)).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(actual[e.dayKey]?.digest, oldDigest)
        }
        print("Synthetic timing headers: indexed fetch+assembly seconds=\(elapsed), previous per-day scan+format seconds=\(ProcessInfo.processInfo.systemUptime - oldStart); 400 days / 200 voices, single warm local observation")
    }
    func testTimingRechecksReadChangedBodiesButDoNotReparseIdenticalEvidence() throws {
        let db = try database(), folder = try directory()
        let e = try entry(db, day: "2026-11-05", journal: "I woke at 7 AM.")
        let profile = PersonalProfileStore(directory: folder); profile.configure(container: db, scope: { "owner" })
        XCTAssertEqual(profile.refreshTiming(now: now, calendar: calendar), 1)
        XCTAssertEqual(profile.refreshTiming(now: now.addingTimeInterval(30), calendar: calendar), 0)
        XCTAssertEqual(profile.timingExamples.first?.clock.minutes, 420)
        let originalTimestamp = e.updatedAt
        e.journal = "I woke at 8 AM."; e.updatedAt = originalTimestamp
        try db.mainContext.save()
        XCTAssertEqual(profile.refreshTiming(now: now.addingTimeInterval(60), calendar: calendar), 1)
        XCTAssertEqual(profile.timingExamples.first?.clock.minutes, 480)
        XCTAssertEqual(profile.refreshTiming(now: now.addingTimeInterval(90), calendar: calendar), 0)
        XCTAssertEqual(e.journal, "I woke at 8 AM.")
    }
    func testStrictClocksPreserveMissingAMPMAndNeverDefaultInvalidTimes() {
        for (raw,value) in [("2 PM",840),("12 a.m.",0),("midnight",0),("noon",720),("23:50",1430),("00:10",10),("14",840)] {
            let c=PersonalTiming.clock(raw);XCTAssertEqual(c.status,.explicit,raw);XCTAssertEqual(c.minutes,value,raw);XCTAssertEqual(c.raw,raw)
        }
        for raw in ["2","7:30","12","07:00"] {let c=PersonalTiming.clock(raw);XCTAssertEqual(c.status,.ambiguous);XCTAssertNil(c.minutes);XCTAssertEqual(c.candidates.count,2)}
        for raw in ["25:00","24:00","13 PM","7:90","0","woke","2 PM UTC+25","2 PM UTC+14:30"] {XCTAssertEqual(PersonalTiming.clock(raw).status,.invalid,raw);XCTAssertNil(PersonalTiming.clock(raw).minutes)}
        XCTAssertEqual(PersonalTiming.clock("around 2 PM").status,.approximate)
        XCTAssertEqual(PersonalTiming.clock("7-8 AM").status,.range)
        XCTAssertEqual(PersonalTiming.clock("2 PM UTC+3").zone,"UTC+3")
    }
    func testJournalStatementsRetainSourceAndSeparateBedtimeSleepOnsetNapsAndAssistantAdvice() {
        let text="Assistant: I woke up at 6 AM.\nUser: I went to bed at 11 PM and woke up at 7 AM. I fell asleep at midnight. I napped at 3 PM. I should sleep at 10 PM. Did I wake at 8 AM?"
        let parsed=PersonalTiming.parse(input(journal:text),now:now)
        XCTAssertEqual(parsed.reports.filter{$0.kind == .bedtime}.count,1)
        XCTAssertEqual(parsed.reports.filter{$0.kind == .sleepOnset}.count,1)
        XCTAssertEqual(parsed.reports.filter{$0.kind == .nap}.count,1)
        XCTAssertEqual(parsed.reports.filter{$0.kind == .wake}.map{$0.clock.minutes},[420])
        for report in parsed.reports {XCTAssertTrue(text.contains(report.source.quote));XCTAssertEqual(report.source.day,"2026-11-01");XCTAssertEqual(report.source.id.count,64)}
    }
    func testMultipleEpisodesAndContradictoryReportsDoNotProduceOneAssumedWakeTime() {
        let multi=PersonalTiming.parse(input(wake:"8 AM and 2 PM",journal:"I had two sleeps."),now:now)
        let m=PersonalTiming.distribution([multi],kind:.wake);XCTAssertEqual(m.multipleDays,1);XCTAssertEqual(m.days,0)
        let conflict=PersonalTiming.parse(input(wake:"8 AM",journal:"I woke up at 2 PM."),now:now)
        let c=PersonalTiming.distribution([conflict],kind:.wake);XCTAssertEqual(c.conflictingDays,1);XCTAssertNil(c.median)
        let duplicate=PersonalTiming.parse(input(wake:"8 AM",journal:"I woke up at 8 AM."),now:now)
        XCTAssertEqual(PersonalTiming.distribution([duplicate],kind:.wake).days,1)
    }
    func testCircularMidnightRangeIsNotNoonAndNoUnverifiedDurationIsComputed() {
        let times=["11:50 PM","12:10 AM","11:55 PM","12:05 AM","midnight"]
        let days=times.enumerated().map{PersonalTiming.parse(input("2026-10-0\($0.offset+1)",bed:$0.element),now:now)}
        let d=PersonalTiming.distribution(days,kind:.bedtime)
        XCTAssertEqual(d.median,0);XCTAssertEqual(d.start,1430);XCTAssertEqual(d.end,10);XCTAssertEqual(d.span,20)
        XCTAssertEqual(d.days,5)
    }
    func testMixedExplicitZonesCannotBecomeOneAbsoluteRoutine() {
        let days=(1...6).map{PersonalTiming.parse(input("2026-10-0\($0)",wake:$0.isMultiple(of:2) ? "7 AM UTC":"7 AM UTC+3"),now:now)}
        let d=PersonalTiming.distribution(days,kind:.wake);XCTAssertTrue(d.mixedZones);XCTAssertNil(d.median)
    }
    func testImportedHistoryAndSparseRecentBedtimeStaySeparate() throws {
        let db=try database(),folder=try directory();let s=PersonalProfileStore(directory:folder);s.configure(container:db,scope:{"owner"})
        for i in 1...8 {_ = try entry(db,day:"2025-09-0\(i)",wake:"2 PM",bed:"3 AM",journal:"I work night shifts.",imported:true)}
        _ = try entry(db,day:"2026-11-05",wake:"2",bed:"")
        s.refreshTiming(now:now,calendar:calendar)
        let context=s.timingContext(today:"2026-11-06")
        XCTAssertTrue(context.contains("historical"));XCTAssertTrue(context.contains("recent"));XCTAssertTrue(context.contains("insufficient"))
        XCTAssertTrue(context.contains("night shifts"));XCTAssertFalse(context.contains("healthy"))
        XCTAssertTrue(s.timingExamples.contains{$0.source.imported});XCTAssertLessThanOrEqual(context.utf8.count,3000)
        let lines=context.split(separator:"\n").compactMap{try? JSONSerialization.jsonObject(with:Data($0.utf8)) as? [String:Any]}
        XCTAssertTrue(lines.contains{$0["kind"] as? String == "bedtime" && $0["period"] as? String == "recent" && $0["explicitDates"] as? Int == 0})
    }
    func testWorkdayOffAndNightShiftAreOnlyDatedStatedContext() throws {
        let off=PersonalTiming.parse(input(journal:"On my day off I woke up at 2 PM."),now:now)
        XCTAssertTrue(try XCTUnwrap(off.reports.first).context.contains(.dayOff))
        let night=PersonalTiming.parse(input(journal:"I worked the night shift and woke at 2 PM."),now:now)
        XCTAssertTrue(try XCTUnwrap(night.reports.first).context.contains(.nightShiftWorked))
        let unmarked=PersonalTiming.parse(input(journal:"I woke up at 2 PM."),now:now)
        XCTAssertTrue(try XCTUnwrap(unmarked.reports.first).context.isEmpty)
        XCTAssertTrue(PersonalTiming.labels("Tomorrow is my day off.").isEmpty)
        XCTAssertFalse(PersonalTiming.labels("I work night shifts.").contains(.nightShiftWorked))
    }
    func testCorrectionInvalidatesTalkCacheBeforeMaintenanceAndRetainsOriginalSourceRevision() throws {
        let db=try database(),s=PersonalProfileStore(directory:try directory());s.configure(container:db,scope:{"owner"})
        let e=try entry(db,day:"2026-11-01",wake:"2 PM",journal:"I work night shifts.")
        s.refreshTiming(now:now,calendar:calendar);let id=try XCTUnwrap(s.timingExamples.first).source.id
        e.wakeUp="8 AM";e.journal="I no longer work night shifts.";e.updatedAt=now.addingTimeInterval(1);try db.mainContext.save()
        XCTAssertFalse(s.timingContext(today:"2026-11-06").contains("2 PM"))
        s.refreshTiming(now:now.addingTimeInterval(2),calendar:calendar)
        XCTAssertNotEqual(s.timingExamples.first?.source.id,id);XCTAssertTrue(s.timingExamples.contains{$0.clock.minutes==480})
        let json=try JSONSerialization.jsonObject(with:Data(contentsOf:s.url)) as! [String:Any]
        XCTAssertEqual(((json["timing"] as? [String:Any])?["superseded"] as? [Any])?.count,1)
        XCTAssertEqual(e.wakeUp,"8 AM")
    }
    func testTimestampPreservingJournalCorrectionIsRecheckedWithoutTalkBodyScan() throws {
        let db=try database(),s=PersonalProfileStore(directory:try directory());s.configure(container:db,scope:{"owner"})
        let e=try entry(db,day:"2026-11-01",journal:"I woke at 2 PM.");s.refreshTiming(now:now,calendar:calendar)
        e.journal="I woke at 8 AM.";try db.mainContext.save()
        XCTAssertTrue(s.timingContext(today:"2026-11-06").contains("2 PM")) // Only cheap headers are read in Talk.
        s.refreshTiming(now:now.addingTimeInterval(30),calendar:calendar)
        XCTAssertTrue(s.timingExamples.contains{$0.clock.minutes==480});XCTAssertFalse(s.timingExamples.contains{$0.clock.minutes==840})
    }
    func testBoundedBackfillReopenAccountSwitchAndDisablePreserveData() throws {
        let db=try database(),folder=try directory();var owner:String?="A"
        let s=PersonalProfileStore(directory:folder);s.configure(container:db,scope:{owner})
        for i in 0..<41 {_ = try entry(db,day:try XCTUnwrap(PersonalTiming.shift("2026-11-05",by:-i)),wake:"2 PM")}
        s.refreshTiming(now:now,calendar:calendar);XCTAssertTrue(s.timingOverview.contains("16 of 41"))
        let reopened=PersonalProfileStore(directory:folder);reopened.configure(container:db,scope:{owner})
        for i in 1...4 {reopened.refreshTiming(now:now.addingTimeInterval(Double(i*30)),calendar:calendar)}
        XCTAssertTrue(reopened.timingOverview.contains("41 of 41"));let data=try Data(contentsOf:reopened.url)
        owner="B";XCTAssertTrue(reopened.timingContext(today:"2026-11-06").isEmpty);XCTAssertTrue(reopened.timingExamples.isEmpty)
        reopened.refreshTiming(now:now,calendar:calendar);XCTAssertEqual(try Data(contentsOf:reopened.url),data)
        owner="A";try reopened.setAutomaticEnabled(false);XCTAssertTrue(reopened.timingContext(today:"2026-11-06").isEmpty)
        XCTAssertEqual(try db.mainContext.fetchCount(FetchDescriptor<DailyEntry>()),41)
    }
    func testPendingVoiceAndUnconfirmedRecoveryHoldTimingButNotUnrelatedImportedHistory() throws {
        let db=try database(),s=PersonalProfileStore(directory:try directory());s.configure(container:db,scope:{"owner"})
        _ = try entry(db,day:"2026-11-05",wake:"2 PM")
        _ = try entry(db,day:"2025-01-01",wake:"7 AM",imported:true)
        let talk=VoiceConversation(date:now);talk.isJournalSession=true;talk.state="capturing";talk.journalDayKey="2026-11-05";db.mainContext.insert(talk);try db.mainContext.save()
        s.refreshTiming(now:now,calendar:calendar)
        XCTAssertFalse(s.timingExamples.contains{$0.source.day=="2026-11-05"});XCTAssertTrue(s.timingExamples.contains{$0.source.day=="2025-01-01"})
        talk.state="saved";talk.applied=true;talk.failure=AudioRecoveryLedger.choiceHoldMessage;try db.mainContext.save()
        s.refreshTiming(now:now,calendar:calendar);XCTAssertFalse(s.timingExamples.contains{$0.source.day=="2026-11-05"})
    }
    func testCivilDatesAndYesterdayRemainStableAcrossReceivingZones() throws {
        let parsed=PersonalTiming.parse(input("2026-11-02",journal:"Yesterday I went to bed at 11 PM."),now:now)
        XCTAssertEqual(parsed.reports.first?.eventDay,"2026-11-01");XCTAssertEqual(parsed.reports.first?.source.day,"2026-11-02")
        var la=calendar;la.timeZone=TimeZone(identifier:"America/Los_Angeles")!
        XCTAssertEqual(PersonalTiming.shift("2026-03-08",by:1),"2026-03-09")
        let db=try database(),s=PersonalProfileStore(directory:try directory());s.configure(container:db,scope:{"owner"})
        let e=try entry(db,day:"2026-11-02",wake:"2 PM");s.refreshTiming(now:now,calendar:la)
        XCTAssertEqual(s.timingExamples.first?.source.day,e.dayKey);XCTAssertEqual(e.dayKey,"2026-11-02")
    }
    func testLargeSourceIsExplicitlyPartialAndCannotStarveHealthyDays() throws {
        let db=try database(),s=PersonalProfileStore(directory:try directory());s.configure(container:db,scope:{"owner"})
        _ = try entry(db,day:"2026-11-05",wake:"2 PM",journal:String(repeating:"x",count:256001))
        _ = try entry(db,day:"2026-11-04",wake:"8 AM")
        s.refreshTiming(now:now,calendar:calendar);XCTAssertTrue(s.timingOverview.contains("1 oversized"));XCTAssertEqual(s.timingExamples.count,2)
    }
    func testRetrospectiveAndHabitualStatementsDoNotInventRecentObservedRoutine() {
        let day=PersonalTiming.parse(input(journal:"When I worked nights, I woke up at 2 PM. I usually wake up at 7 AM. I used to sleep at 4 AM."),now:now)
        XCTAssertEqual(day.reports.count,3)
        XCTAssertEqual(PersonalTiming.distribution([day],kind:.wake).days,0)
        XCTAssertEqual(PersonalTiming.distribution([day],kind:.sleepOnset).days,0)
        XCTAssertEqual(day.reports.filter{$0.temporal == .historicalUnplaced}.count,2)
        XCTAssertFalse(day.contexts.isEmpty)
        let dated=PersonalTiming.parse(input(journal:"On 2025-01-02 I woke at 2 PM."),now:now)
        XCTAssertEqual(dated.reports.first?.eventDay,"2025-01-02")
        XCTAssertEqual(dated.reports.first?.source.day,"2026-11-01")
    }
    func testAssistantBlocksAndInvalidClockPrefixesCannotBecomeUserTimeReports() {
        let day=PersonalTiming.parse(input(journal:"Assistant:\nI work night shifts. I woke at 6 AM.\nUser: I woke at 2 PM. I woke at 2000."),now:now)
        XCTAssertEqual(day.reports.count,2);XCTAssertEqual(day.reports.first?.clock.minutes,840)
        XCTAssertEqual(day.reports.last?.clock.status,.invalid)
        XCTAssertFalse(day.contexts.contains{$0.source.quote.contains("night shifts")})
    }

    func testDurationsAndUnsupportedDecimalClocksAreNotConvertedToBedtimes() {
        let duration=PersonalTiming.parse(input(journal:"I slept 14 hours. I slept for 8 hours. I woke up 2 times."),now:now)
        XCTAssertTrue(duration.reports.isEmpty)
        let decimal=PersonalTiming.parse(input(journal:"I woke up at 14.30."),now:now)
        XCTAssertEqual(decimal.reports.first?.clock.status,.invalid);XCTAssertNil(decimal.reports.first?.clock.minutes)
    }

    func testIndirectAssistantStatementsAndUncertainRecollectionAreNotExplicitFacts() {
        let day=PersonalTiming.parse(input(journal:"GPT asked if I woke at 7 AM. The assistant said I work night shifts. Maybe I woke at 2 PM. I think I went to bed at 11 PM."),now:now)
        XCTAssertEqual(day.reports.count,2)
        XCTAssertTrue(day.reports.allSatisfy{$0.clock.status == .approximate})
        XCTAssertTrue(day.contexts.isEmpty)
        XCTAssertEqual(PersonalTiming.distribution([day],kind:.wake).days,0)
    }
    func testTimingCannotBypassAutomaticCorrectionOrDismissalAcrossReopen() throws {
        let db=try database(),folder=try directory()
        // Use a shared archive for reopen and seven eligible prior days for existing controls.
        let store=PersonalProfileStore(directory:folder);store.configure(container:db,scope:{"owner"})
        for i in 0..<7 {_ = try entry(db,day:try XCTUnwrap(PersonalTiming.shift("2026-11-05",by:-i)),journal:"I woke at 2 PM.")}
        store.refreshTiming(now:now,calendar:calendar)
        let sample=try XCTUnwrap(store.automaticSnapshot(today:"2026-11-06",calendar:calendar).reports.first)
        XCTAssertTrue(store.timingExamples.contains{$0.source.day==sample.day})
        try store.updateAutomatic(sample,correction:"That was a mistaken report.",today:"2026-11-06",calendar:calendar)
        XCTAssertFalse(store.timingExamples.contains{$0.source.day==sample.day})
        let reopened=PersonalProfileStore(directory:folder);reopened.configure(container:db,scope:{"owner"})
        XCTAssertFalse(reopened.timingExamples.contains{$0.source.day==sample.day})
        let fresh=try XCTUnwrap(reopened.automaticSnapshot(today:"2026-11-06",calendar:calendar).reports.first)
        try reopened.updateAutomatic(fresh,dismissed:true,today:"2026-11-06",calendar:calendar)
        XCTAssertFalse(reopened.timingExamples.contains{$0.source.day==fresh.day})
        let startup=reopened.startupContext(today:"2026-11-06",calendar:calendar)
        XCTAssertTrue(startup.contains("Personal timing"));XCTAssertFalse(startup.contains("That was a mistaken report"))
    }

    func testRangesAndUnpairedDatesCannotSilentlyBecomeOneObservedPoint() {
        let range=PersonalTiming.parse(input(journal:"I woke at 14-15."),now:now)
        XCTAssertEqual(range.reports.first?.clock.status,.range)
        let episodes=PersonalTiming.parse(input(journal:"I woke at 2 AM and at 2 PM."),now:now)
        XCTAssertTrue(episodes.reports.first?.multipleHint == true)
        XCTAssertEqual(PersonalTiming.distribution([episodes],kind:.wake).days,0)
        let dates=PersonalTiming.parse(input(journal:"On 2025-01-01 or 2025-01-02 I woke at 2 PM."),now:now)
        XCTAssertEqual(dates.reports.first?.temporal,.unresolvedDate)
        XCTAssertEqual(PersonalTiming.distribution([dates],kind:.wake).days,0)
    }
    func testFullTimingSummaryBudgetRetainsRecentAndHistoricalCoreEvidence() {
        var archive=PersonalTiming.Archive(),headers:[String:TimingEvidenceReader.Header]=[:]
        for base in ["2025-01-01","2026-11-01"] {
            for i in 0..<5 {
                let day=PersonalTiming.shift(base,by:i)!,value=PersonalTiming.parse(input(day,wake:"2 PM",bed:"3 AM",journal:"I fell asleep at 3 AM. I work night shifts."),now:now)
                archive.current[day]=value
                headers[day] = .init(day:day,digest:value.header,updatedAt:now,imported:false,held:nil)
            }
        }
        let context=PersonalTiming.context(archive,headers:headers,today:"2026-11-06")
        XCTAssertLessThanOrEqual(context.utf8.count,3000)
        let rows=context.split(separator:"\n").compactMap{try? JSONSerialization.jsonObject(with:Data($0.utf8)) as? [String:Any]}
        for period in ["recent","historical"] {
            for kind in ["wake","bedtime","sleepOnset"] {
                XCTAssertTrue(rows.contains{$0["period"] as? String == period && $0["kind"] as? String == kind},period+kind)
            }
        }
    }

    func testOtherSubjectsCannotBecomeUserReportsThroughAndOrThen() {
        for text in ["My brother went to bed and woke at 7 AM.", "My brother went to bed then woke at 7 AM.", "I went to bed at 11 PM but my brother went out and woke at 7 AM."] {
            let day=PersonalTiming.parse(input(journal:text),now:now)
            XCTAssertFalse(day.reports.contains{$0.kind == .wake},text)
        }
        let own=PersonalTiming.parse(input(journal:"I went to bed at 11 PM and woke at 7 AM."),now:now)
        XCTAssertEqual(own.reports.filter{$0.kind == .wake}.map{$0.clock.minutes},[420])
        let explicit=PersonalTiming.parse(input(journal:"My brother slept, and I woke at 7 AM."),now:now)
        XCTAssertEqual(explicit.reports.filter{$0.kind == .wake}.map{$0.clock.minutes},[420])
    }
    func testAlternativeClocksStayUncertainInProseAndScalarFields() {
        for text in ["I woke at 7 AM or 8 AM.", "I woke at 14:00 or maybe 15:00.", "I woke at 7 AM or was it 8 AM."] {
            let day=PersonalTiming.parse(input(journal:text),now:now)
            XCTAssertEqual(day.reports.count,1,text)
            XCTAssertNotEqual(day.reports.first?.clock.status,.explicit,text)
            XCTAssertEqual(PersonalTiming.distribution([day],kind:.wake).days,0,text)
            XCTAssertEqual(day.reports.first?.source.quote,text)
        }
        XCTAssertNil(PersonalTiming.clock("7 AM or 8 AM").minutes)
    }
    func testDifferentDateAnchorsDoNotBindBothActionsToYesterday() {
        for text in ["Yesterday I went to bed at 11 PM and today I woke at 7 AM.", "On 2025-01-01 I went to bed at 11 PM and today I woke at 7 AM.", "Yesterday I went to bed at 11 PM and on 2026-11-01 I woke at 7 AM."] {
            let day=PersonalTiming.parse(input(journal:text),now:now)
            XCTAssertEqual(day.reports.count,2,text)
            XCTAssertTrue(day.reports.allSatisfy{$0.eventDay == nil},text)
            XCTAssertEqual(PersonalTiming.distribution([day],kind:.wake).days,0,text)
            XCTAssertEqual(PersonalTiming.distribution([day],kind:.bedtime).days,0,text)
        }
    }

    func testDateScopeAndSubjectChangesAreConservativeAcrossMidnightAndClauses() {
        for text in ["Yesterday my brother slept and I woke at 7 AM.", "On 2026-02-30 I woke at 7 AM.", "I woke at 7 AM yesterday.", "Last night I went to bed at 11 PM.", "On Monday I woke at 7 AM.", "On November 5 I woke at 7 AM."] {
            let day=PersonalTiming.parse(input("2026-03-01",journal:text),now:now)
            XCTAssertEqual(day.reports.first?.temporal,.unresolvedDate,text)
            XCTAssertNil(day.reports.first?.eventDay,text)
            XCTAssertEqual(PersonalTiming.distribution([day],kind:.wake).days,0,text)
        }
        let yesterday=PersonalTiming.parse(input("2026-03-01",journal:"Yesterday I woke at 7 AM."),now:now)
        XCTAssertEqual(yesterday.reports.first?.eventDay,"2026-02-28")
        let own=PersonalTiming.parse(input(journal:"I went to bed at 11 PM and then woke at 7 AM then napped at 3 PM."),now:now)
        XCTAssertEqual(own.reports.count,3)
        let switched=PersonalTiming.parse(input(journal:"I woke at 6 AM but she went to bed and then woke at 7 AM."),now:now)
        XCTAssertEqual(switched.reports.map{$0.clock.minutes},[360])
    }
    func testPreviousParserCacheIsHeldAndReparsedWithoutSourceEditAcrossReopen() throws {
        let db=try database(),folder=try directory()
        let e=try entry(db,day:"2026-11-05",journal:"My brother went to bed and woke at 7 AM.")
        let old=PersonalProfileStore(directory:folder);old.configure(container:db,scope:{"owner"});old.refreshTiming(now:now,calendar:calendar)
        var json=try JSONSerialization.jsonObject(with:Data(contentsOf:old.url)) as! [String:Any]
        var cache=json["timing"] as! [String:Any],current=cache["current"] as! [String:[String:Any]]
        var day=current[e.dayKey]!
        day.removeValue(forKey:"parserRevision")
        let unsafe=PersonalTiming.parse(input("2026-11-05",wake:"7 AM"),now:now).reports.first!
        day["reports"] = [try JSONSerialization.jsonObject(with:JSONEncoder().encode(unsafe))]
        current[e.dayKey]=day;cache["current"]=current;json["timing"]=cache
        try JSONSerialization.data(withJSONObject:json).write(to:old.url,options:.atomic)
        let reopened=PersonalProfileStore(directory:folder);reopened.configure(container:db,scope:{"owner"})
        XCTAssertTrue(reopened.timingExamples.isEmpty)
        XCTAssertTrue(reopened.timingContext(today:"2026-11-06").isEmpty)
        reopened.refreshTiming(now:now,calendar:calendar)
        XCTAssertTrue(reopened.timingExamples.isEmpty)
        let updated=try JSONSerialization.jsonObject(with:Data(contentsOf:reopened.url)) as! [String:Any]
        let timing=updated["timing"] as! [String:Any]
        XCTAssertEqual((timing["superseded"] as? [Any])?.count,1)
        XCTAssertEqual(((timing["current"] as? [String:[String:Any]])?[e.dayKey])?["parserRevision"] as? Int,PersonalTiming.parserRevision)
        XCTAssertEqual(e.journal,"My brother went to bed and woke at 7 AM.")
    }

    func testAlternativesAcrossExplicitUserActionsCannotLeaveOneCertainWinner() {
        for text in ["I woke at 7 AM or I woke at 8 AM.", "Either I woke at 7 AM or I got up at 8 AM."] {
            let day=PersonalTiming.parse(input(journal:text),now:now)
            XCTAssertEqual(day.reports.count,2,text)
            XCTAssertTrue(day.reports.allSatisfy{$0.clock.status == .ambiguous && $0.clock.minutes == nil},text)
            XCTAssertEqual(PersonalTiming.distribution([day],kind:.wake).days,0,text)
        }
    }

}
