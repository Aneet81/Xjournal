import Foundation

struct DayMemorySource: Codable, Equatable {
    let id: String
    let kind: String
    let text: String
}
struct DayMemory {
    let day: String
    let records: [SupabaseRecord]
    let issues: [String]
    var absenceNotices: [String] = []

    var confirmedEmpty: Bool {
        let knownFields = ["journal_entries": ["wakeUp","studyHours","workHours","didRight","learned","forTomorrow","journal","didWrong","bedtime","rating","ratingNumber"],
                           "daily_findings": ["health","wealth","mood","time","connection"]]
        for record in records {
            if let fields = knownFields[record.table], !fields.contains(where: { record.payload[$0] != nil }) { return false }
        }
        let (content, problems) = sources(includeAbsenceNotices: false)
        return content.isEmpty && problems.isEmpty
    }

    /// Every available field, both speakers' ordered dialogue, and receipt evidence are considered.
    func sources(includeAbsenceNotices: Bool = true) -> ([DayMemorySource],[String]) {
        var result:[DayMemorySource]=[], issues=issues + (includeAbsenceNotices ? absenceNotices : [])
        var records = self.records
        do {
            let normalized = try DailyConversationBridge.normalize(records)
            records = normalized.records; issues += normalized.issues
        } catch {
            // A corrupt/conflicting daily proof cannot become historical speech evidence.
            records.removeAll { $0.table == "session_conversations" || $0.table == "daily_conversations" || $0.table == "transcript_fragments" || $0.table == "journal_contributions" || $0.table == "session_contributions" }
            issues.append("Daily dialogue failed source validation; no unverified caption text was used")
        }
        func add(_ id:String,_ kind:String,_ text:String) {
            if !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { result.append(.init(id:id,kind:kind,text:text)) }
        }
        let paths=["wakeUp","studyHours","workHours","didRight","learned","forTomorrow","journal","didWrong","bedtime","rating"]
        for r in records where r.table == "journal_entries" || r.table == "daily_findings" {
            let fields=r.table == "daily_findings" ? ["health","wealth","mood","time","connection"] : paths
            for field in fields {
                guard let value=(field == "rating" ? r.payload["ratingNumber"].flatMap { $0.isNil ? nil : $0 } ?? r.payload[field] : r.payload[field]), !value.isNil else { continue }
                if let text=value.stringValue { add(r.identity+":"+field,r.table == "daily_findings" ? "AI interpretation" : "user journal field",text) }
                else if field == "rating", let n=value.intValue { add(r.identity+":"+field,"user explicit rating",String(n)) }
                else if field == "rating", let n=value.doubleValue, n.isFinite { add(r.identity+":"+field,"user explicit rating",String(n)) }
                else if ["wakeUp","bedtime","studyHours","workHours"].contains(field), let number = value.intValue { add(r.identity+":"+field,"user journal field",String(number)) }
                else if ["wakeUp","bedtime","studyHours","workHours"].contains(field), let number = value.doubleValue, number.isFinite { add(r.identity+":"+field,"user journal field",String(number)) }
                else { issues.append("Unreadable \(r.table).\(field)") }
            }
        }
        let sessions = records.filter { $0.table == "conversations" }.sorted {
            let a = try? $0.decode(ConversationBackup.self).startedAt
            let b = try? $1.decode(ConversationBackup.self).startedAt
            return a == b ? $0.record_key < $1.record_key : (a ?? .distantPast) < (b ?? .distantPast)
        }
        for r in sessions {
            do {
                let s=try r.decode(ConversationBackup.self)
                let formatter=ISO8601DateFormatter(); formatter.timeZone = .current
                add(r.identity+":timing","recorded session metadata","Started "+formatter.string(from:s.startedAt)+(s.endedAt.map {"; ended "+formatter.string(from:$0)} ?? "; no recorded end")+"; state "+s.state)
                if !s.closeConfirmed || !s.applied { issues.append("Session \(r.record_key) is incomplete or not yet organized") }
                // The local decision ledger is not part of a cloud snapshot. A projected
                // recovery field alone therefore cannot establish a confirmed source.
                if s.recoveredUserWords != nil {
                    issues.append("Recovery projection is not independent confirmation; only validated completed contribution evidence is available")
                }
                let rows=records.filter { $0.table == "transcript_fragments" && $0.conversation_key == r.record_key }
                var fragments:[FragmentBackup]=[]
                for row in rows {
                    do { fragments.append(try row.decode(FragmentBackup.self)) }
                    catch { issues.append("Unreadable transcript fragment: "+row.record_key) }
                }
                fragments.sort { left,right in
                    let a=left.startMS ?? Double(left.sequence), b=right.startMS ?? Double(right.sequence)
                    if a != b { return a < b }
                    if left.sequence != right.sequence { return left.sequence < right.sequence }
                    return left.id < right.id
                }
                if Set(fragments.map(\.sequence)) != Set(0..<max(0,s.nextSequence)) { issues.append("The cloud transcript has missing or unexpected fragment sequences") }
                if fragments.isEmpty { issues.append("No transcript fragments available for session \(r.record_key)") }
                var speaker="", text="", first=0
                for f in fragments {
                    if f.speaker != speaker {
                        add(r.identity+":\(first)","dialogue \(speaker)",text)
                        text=""; speaker=f.speaker; first=f.sequence
                    }
                    text += f.text
                }
                add(r.identity+":\(first)","dialogue \(speaker)",text)
            } catch { issues.append("Unreadable session or transcript: \(r.record_key)") }
        }
        for r in records where r.table == "journal_contributions" {
            do {
                let receipt=try r.decode(ContributionBackup.self)
                guard receipt.dayKey == day, r.day_key == day,
                      UUID(uuidString:r.record_key) == receipt.conversationID,
                      UUID(uuidString:r.conversation_key ?? "") == receipt.conversationID,
                      let parent=sessions.first(where:{ UUID(uuidString:$0.record_key) == receipt.conversationID }) else {
                    issues.append("Contribution has no validated session identity; evidence held")
                    continue
                }
                let session=try parent.decode(ConversationBackup.self)
                let held=session.failure == AudioRecoveryLedger.choiceHoldMessage
                guard session.applied,
                      !(held && session.recoveredUserWords == receipt.userWords) else {
                    issues.append("Recovery or incomplete contribution evidence is held pending source confirmation")
                    continue
                }
                let sections=try JSONDecoder().decode(VoiceJournalSections.self,from:receipt.sections)
                try sections.validate(userWords:receipt.userWords)
                add(r.identity+":userWords",held ? "prior saved contribution transcript; newer recovery choice held" : "user contribution transcript",receipt.userWords)
                for (field,item) in sections.items.sorted(by:{$0.key<$1.key}) {
                    add(r.identity+":"+field,"AI-extracted user contribution",item.value)
                    add(r.identity+":quote:"+field,"user supporting quote",item.evidence)
                }
                if let evidence=sections.evidenceBySection {
                    for (field,quotes) in evidence.sorted(by:{$0.key<$1.key}) { add(r.identity+":evidence:"+field,"user supporting evidence",quotes.joined(separator:"\n")) }
                }
            } catch { issues.append("Unreadable contribution evidence: \(r.record_key)") }
        }
        return (result,issues)
    }
}

/// Injected page reader permits contract tests without an admin key or a local diary fallback.
@MainActor enum DayMemoryReader {
    typealias Page = (_ table:String,_ field:String,_ value:String,_ offset:Int) async throws -> [SupabaseRecord]
    static func read(day:String,journalOnly:Bool = false,page:Page) async throws -> DayMemory {
        guard case .day(let valid)=MemoryDateResolver.resolve(day,now:.now,timeZone:.current), valid==day else { throw SupabaseBackupError.invalidRecord }
        var records:[SupabaseRecord]=[], absenceNotices:[String]=[]
        var rowCount=0, byteCount=0
        func all(_ table:String,_ field:String,_ value:String) async throws -> [SupabaseRecord] {
            var rows:[SupabaseRecord]=[],offset=0
            while true {
                try Task.checkCancellation()
                let next=try await page(table,field,value,offset)
                rowCount += next.count
                byteCount += try JSONEncoder().encode(next).count
                guard next.count <= 500, rowCount <= 20_000, byteCount <= 16 * 1_048_576 else {
                    throw JournalRecordingError.message("This day exceeds the safe reading limit. No partial result was returned; the saved sources remain intact.")
                }
                guard next.allSatisfy({$0.table==table && (field == "day_key" ? $0.day_key==value : $0.conversation_key==value)}) else { throw SupabaseBackupError.invalidRecord }
                rows += next
                if next.count < 500 { break }; offset += next.count
            }
            guard Set(rows.map(\.identity)).count==rows.count else { throw SupabaseBackupError.invalidRecord }
            return rows
        }
        // Retired cloud sources are never queried. Local compatibility normalization remains.
        for table in journalOnly ? ["journal_entries"] : SupabaseRecord.cloudReadTables {
            records += try await all(table,"day_key",day)
        }
        if !records.contains(where:{$0.table=="journal_entries"}) { absenceNotices.append("No structured journal entry is stored for this date") }
        if !journalOnly, !records.contains(where:{$0.table=="daily_findings"}) { absenceNotices.append("No AI reflection is stored for this date") }
        if !journalOnly, !records.contains(where:{$0.table=="session_conversations"}) { absenceNotices.append("No retained voice session is stored for this date; journal notes are not proof of a conversation") }
        let normalized = try DailyConversationBridge.normalize(records)
        return DayMemory(day:day,records:normalized.records,issues:normalized.issues,absenceNotices:absenceNotices)
    }
}

/// Per-call state only; no writes, persistent memory index or cross-date search.
@MainActor final class SingleDayMemory {
    typealias Answer = (String,[DayMemorySource],[String],String) async throws -> String
    private let read:(String) async throws -> DayMemory
    private let journalRead: ((String) throws -> DayMemory?)?
    private var selectedLocal = false
    private var selectedConfirmedEmpty = false
    private let monthRead: ((String) async throws -> [DayMemory])?
    private var selectedMonth: String?
    private let answer:Answer
    private var selected:DayMemory?
    private var selectedDay:String?
    private let scope:()->String?
    private var cacheScope:String?
    private var requestID=UUID()
    private var pending:MemoryDateResolver.Pending?
    private var priorAnswers=""
    private var pendingQuestion=""
    private var lastQuestion=""
    private var lastIntent=""
    private var focusedSection="journal"
    private(set) var readout:DayMemoryReadout?
    var topic: TopicMemory?
    private var topicActive = false
    init(read:@escaping (String) async throws -> DayMemory,scope:@escaping ()->String? = { "fixture" },journalRead: ((String) throws -> DayMemory?)? = nil,monthRead: ((String) async throws -> [DayMemory])? = nil,answer:@escaping Answer) { self.read=read; self.scope=scope; self.journalRead=journalRead; self.monthRead=monthRead; self.answer=answer }
    func reply(to question:String,now:Date = .now,timeZone:TimeZone = .current,priorRequests:[String] = [],
               didResolve: ((String) async throws -> Void)? = nil) async throws -> String {
        let request=UUID(); requestID=request
        topic?.cancel()
        readout=nil
        guard let identity=scope() else {
            selected=nil;selectedDay=nil;selectedMonth=nil;pending=nil;priorAnswers="";pendingQuestion="";lastQuestion="";lastIntent=""
            throw JournalRecordingError.message("Sign in to Supabase in Settings to recall a saved day.")
        }
        if let cacheScope, cacheScope != identity {
            selected=nil;selectedDay=nil;selectedMonth=nil;pending=nil;priorAnswers="";pendingQuestion="";lastQuestion="";lastIntent=""
            throw JournalRecordingError.message("Supabase sign-in changed. Restart this conversation before recalling a day.")
        }
        cacheScope=identity
        let dateQuestion = DayMemoryReadout.dateText(question)
        let plainResolution = MemoryDateResolver.resolve(dateQuestion, now: now, timeZone: timeZone)
        let monthQuestion = JournalMonthRequest.parse(question, now: now, timeZone: timeZone, selected: selectedMonth ?? selectedDay)
        if monthQuestion == nil, case .noDate = plainResolution, JournalMonthRequest.hasMonthReference(question) {
            return "Ask which single month and year to look up. This request has not established missing data; do not substitute the previously selected day."
        }
        let monthFollowup: Bool
        if case .notTopic = TopicMemoryQuery.parse(question) { monthFollowup = true } else { monthFollowup = false }
        if let month = monthQuestion ?? (plainResolution == .noDate && monthFollowup ? selectedMonth : nil) {
            guard let monthRead else { return "A month lookup is not available in this session. Ask for a specific day; this does not mean the month has no saved records." }
            let fields = DayMemoryReadout.sections(in: question)
            if fields.count == 1 { focusedSection = fields[0] }
            selectedMonth = month; selected = nil; selectedDay = nil; priorAnswers = ""; pending = nil; pendingQuestion = ""; topicActive = false
            try await didResolve?(month)
            guard requestID == request, scope() == identity else { throw CancellationError() }
            let rows = try await monthRead(month)
            try Task.checkCancellation()
            guard requestID == request, scope() == identity else { throw CancellationError() }
            return try JournalMonthRequest.context(month: month, question: question, days: rows, focus: focusedSection)
        }
        selectedMonth = nil
        if case .noDate = plainResolution {
            switch TopicMemoryQuery.parse(question) {
            case .query(let query):
                pending = nil; pendingQuestion = ""; topicActive = true
                selected = nil; selectedDay = nil; priorAnswers = ""; focusedSection = "journal"
                guard let topic else { return "Topic search is unavailable. Ask for an exact date." }
                let response = try await topic.reply(query)
                try Task.checkCancellation()
                guard requestID == request, scope() == identity else { throw CancellationError() }
                return response
            case .clarify:
                topicActive = true
                selected = nil; selectedDay = nil; pending = nil
                return "Ask for one specific topic using one to three keywords, phrased as search my journal for that topic. No topic evidence has been retrieved."
            case .notTopic:
                if topicActive { return "No single day is selected by topic search. Ask which exact date including year to explore, or request a new topic search." }
            }
        } else { topicActive = false }
        var resolution=MemoryDateResolver.resolve(dateQuestion,now:now,timeZone:timeZone,pending:pending,selected:selectedDay)
        // A live clarification can precede delegation on ANY lookup, not just the first.
        // Resolve a bare year against the latest dated request before falling back to selection.
        if case .noDate=resolution, pending==nil {
            for prior in priorRequests.reversed() {
                let previous=MemoryDateResolver.resolve(DayMemoryReadout.dateText(prior),now:now,timeZone:timeZone,selected:selectedDay)
                if case .clarify(_,let partial?)=previous {
                    resolution=MemoryDateResolver.resolve(dateQuestion,now:now,timeZone:timeZone,pending:partial)
                    pendingQuestion=prior
                    break
                }
                if case .day(let day)=previous {
                    let components=day.split(separator:"-").compactMap {Int($0)}
                    let corrected=MemoryDateResolver.resolve(dateQuestion,now:now,timeZone:timeZone,
                        pending:.init(month:components[1],day:components[2]),selected:day)
                    if case .day=corrected { resolution=corrected;pendingQuestion=prior }
                    else if selectedDay==nil { selectedDay=day;pendingQuestion=prior }
                    break
                }
            }
        }
        if case .noDate=resolution, let selectedDay {
            let components=selectedDay.split(separator:"-").compactMap {Int($0)}
            let corrected=MemoryDateResolver.resolve(dateQuestion,now:now,timeZone:timeZone,
                pending:.init(month:components[1],day:components[2]),selected:selectedDay)
            if case .day=corrected { resolution=corrected;pendingQuestion=lastQuestion }
        }
        let day:String
        switch resolution {
        case .day(let value): day=value; pending=nil
        case .clarify(let prompt,let partial):
            pending=partial; pendingQuestion=question
            return "Date clarification required. No historical facts have been retrieved for this request. Ask naturally: \(prompt)"
        case .noDate:
            guard let selectedDay else { return "Ask which exact date, including year, the person wants to recall. No day is selected." }
            day=selectedDay
        }
        let retry=question.range(of:#"^\s*(?:please )?(?:try again|retry|look again|check again)[.!?]*\s*$"#,options:[.regularExpression,.caseInsensitive]) != nil
        let previousIntent = !lastIntent.isEmpty ? lastIntent : priorRequests.last ?? ""
        let dateFollowup = MemoryDateResolver.isDateOnly(question) && !previousIntent.isEmpty
        let fullQuestion = !pendingQuestion.isEmpty ? pendingQuestion+"\nDate clarification: "+question
            : (retry && !lastQuestion.isEmpty ? lastQuestion
               : dateFollowup ? previousIntent+"\nDate correction: "+question : question)
        lastQuestion=fullQuestion
        if !dateFollowup && !retry { lastIntent = question }
        else if lastIntent.isEmpty { lastIntent = previousIntent }
        pendingQuestion=""
        try await didResolve?(day)
        guard requestID == request, scope() == identity else { throw CancellationError() }
        let refresh=question.range(of:#"\b(refresh|look again|check again|updated)\b"#,options:[.regularExpression,.caseInsensitive]) != nil
        let dialogueFollowup = fullQuestion.range(of: #"\b(conversation|dialogue|transcript|talked|spoke|you said|findings|reflection)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        // Empty results are not permanent negative cache entries: new saved text may arrive.
        if selected?.day != day || refresh || selectedConfirmedEmpty || (selectedLocal && dialogueFollowup) {
            selected=nil; selectedDay=day; priorAnswers=""; focusedSection="journal"
            let wantsDialogue = fullQuestion.range(of: #"\b(conversation|dialogue|transcript|talked|spoke|said to|you said|findings|reflection)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
            let local = (!refresh && !wantsDialogue) ? try journalRead?(day) : nil
            let loaded: DayMemory
            if let local, local.day != day { throw SupabaseBackupError.invalidRecord }
            let useLocal = local.map { !$0.confirmedEmpty } ?? false
            if let local, useLocal { loaded = local }
            else { loaded = try await read(day) }
            try Task.checkCancellation()
            guard requestID==request else { throw CancellationError() }
            guard scope()==identity else { selected=nil; throw SupabaseBackupError.differentOwner }
            guard loaded.day==day else { selected=nil; throw SupabaseBackupError.invalidRecord }
            selected=loaded
            selectedLocal = useLocal
            selectedConfirmedEmpty = useLocal ? false : loaded.confirmedEmpty
        }
        guard let selected else { throw SupabaseBackupError.invalidRecord }
        if selectedConfirmedEmpty {
            return "Completed lookup for \(day): no saved journal content or conversation was found for this exact date and year. Tell the person clearly that there is no saved entry for \(day). This is a completed empty result, not a retrieval failure. Do not keep promising another lookup or claim other dates are empty."
        }
        let (sources,issues)=selected.sources()
        if sources.isEmpty {
            return "Selected day \(day). \(selectedLocal ? "Committed local journal checked; cloud was not queried." : "Supabase was checked.") This lookup could not read or verify saved content. Offer to retry; do not claim that no entry exists. Do not invent details. \(issues.joined(separator:"; "))"
        }
        let requestMode=DayMemoryReadout.request(fullQuestion,focus:focusedSection)
        let mentioned=DayMemoryReadout.sections(in:question)
        if mentioned.count==1 {focusedSection=mentioned[0]}
        switch requestMode {
        case .clarify:
            return "Ask which saved journal section to read, or whether they want all sections. Do not substitute another section."
        case .read(let fields):
            let original=try DayMemoryReadout.make(day:day,fields:fields,records:selected.records)
            readout=original
            if fields.count==1 {focusedSection=fields[0]}
            priorAnswers=String((priorAnswers+"\nExact reading requested for: "+original.sections.map(\.title).joined(separator:", ")+". This does not establish playback completion.").suffix(4000))
            return original.context
        case .discuss:
            let fields = DayMemoryReadout.sections(in: fullQuestion)
            if !fields.isEmpty, fields.allSatisfy({ ["wakeUp", "bedtime", "studyHours", "workHours"].contains($0) }), selected.records.contains(where: { $0.table == "journal_entries" }) {
                let original = try DayMemoryReadout.make(day: day, fields: fields, records: selected.records)
                return "Selected historical day: \(day). Answer naturally from these complete labelled fields. Mixed numbers and words are valid saved text, not a failed lookup. Preserve uncertainty: never invent AM/PM or interpret an ambiguous number as a confirmed time. Do not treat a later sleep mentioned in Wake-up as a separate verified bedtime.\n" + original.naturalContext
            }
        }
        let response: String
        if selectedLocal {
            // Complete structured source data; no second model call just to select journal wording.
            let data = try JSONEncoder().encode(sources)
            guard data.count <= 48_000 else { throw JournalRecordingError.message("This saved journal is large. Ask to read a named section.") }
            response = "Selected day \(day). Committed local journal snapshot; cloud and voice dialogue were not searched. Answer only from these user reports; plans are intentions. Ask for an explicit conversation lookup if dialogue is needed. Missing details stay unknown. Source data: " + String(decoding: data, as: UTF8.self)
        } else { response = try await answer(fullQuestion,sources,issues,priorAnswers) }
        try Task.checkCancellation()
        guard requestID==request else { throw CancellationError() }
        guard scope()==identity else { self.selected=nil;throw SupabaseBackupError.differentOwner }
        priorAnswers=String((priorAnswers+"\nQ: "+fullQuestion+"\nA: "+response).suffix(4000))
        return "Selected historical day: \(day). Briefly name this full date, including year, in the spoken answer. Use ONLY this request's result; older retrieved days are not evidence for this date. These are read-only Supabase memories, not today's new journal facts.\n"+response
    }
}

/// Caption deltas are not complete utterances; assemble contiguous speakers and deduplicate transport events.
struct MemoryDialogue {
    private struct Fragment {
        let id:String; let speaker:String; let text:String; let start:Double?; let end:Double?; let arrival:Int
    }
    struct Window {
        let question:String; let prior:[String]; let firstArrival:Int
        let startMS:Double?; let endMS:Double?
    }
    private var fragments:[Fragment]=[]
    private var seen=Set<String>()
    private var arrival=0
    @discardableResult mutating func receive(_ event:LiveVoiceEvent) -> Bool {
        guard let speaker=event.speaker,let text=event.text,!text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              seen.insert(event.id).inserted else { return false }
        fragments.append(.init(id:event.id,speaker:speaker,text:text,start:event.startMS,end:event.endMS,arrival:arrival))
        arrival += 1
        // Only request context is bounded; full capture is persisted independently.
        if fragments.count>1000 {for item in fragments.prefix(fragments.count-1000) {seen.remove(item.id)};fragments.removeFirst(fragments.count-1000)}
        return true
    }
    private var ordered:[Fragment] {
        fragments.sorted { a,b in
            if let left=a.start,let right=b.start,left != right { return left<right }
            return a.arrival<b.arrival
        }
    }
    private var userTurns:[[Fragment]] {
        // Group by audio time, not packet arrival. Backchannels and late assistant captions
        // must not splice an old question onto the next date request.
        var turns:[[Fragment]]=[],lastUserEnd:Double?,assistantAfterUser=false
        for f in ordered {
            if f.speaker != "user" {
                if let end=lastUserEnd,let start=f.start { if start>=end { assistantAfterUser=true } }
                else { assistantAfterUser=true }
                continue
            }
            if turns.isEmpty || assistantAfterUser { turns.append([f]) }
            else { turns[turns.count-1].append(f) }
            lastUserEnd=f.end;assistantAfterUser=false
        }
        return Array(turns.suffix(12))
    }
    /// An active window survives backchannels/progress. A later intent supplies a new floor.
    /// Delegation time selects the originating run, never an arbitrary packet-arrival suffix.
    func window(at offsetMS:Double? = nil, startingAt floor:Int? = nil) -> Window? {
        let turns=userTurns
        let selected:[Fragment]
        if let floor {
            let start=fragments.first(where:{$0.arrival==floor})?.start
            selected=ordered.filter { $0.speaker=="user" && $0.arrival>=floor &&
                (start == nil || $0.end == nil || $0.end!>=start!) }
        } else if let offsetMS,offsetMS.isFinite {
            selected=turns.last(where:{$0.first?.start.map{$0<=offsetMS} ?? true}) ?? []
        } else { selected=turns.last ?? [] }
        guard let first=selected.first else{return nil}
        let prior=turns.filter {turn in
            guard let last=turn.last else{return false}
            if let end=last.end,let start=first.start {return end<start}
            return last.arrival<first.arrival
        }.map{$0.map(\.text).joined()}
        return Window(question:String(selected.map(\.text).joined().suffix(10000)),prior:Array(prior.suffix(12)),
                      firstArrival:selected.map(\.arrival).min() ?? first.arrival,startMS:first.start,endMS:selected.compactMap(\.end).max())
    }
    func arrival(of event:LiveVoiceEvent) -> Int? {fragments.first(where:{$0.id==event.id})?.arrival}
}
