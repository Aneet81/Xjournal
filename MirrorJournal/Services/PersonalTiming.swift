import Foundation

/// Civil clock reports, never inferred sleep instants or paired sleep durations.
enum PersonalTiming {
    static let parserRevision = 2
    enum Kind: String, Codable, CaseIterable { case wake, bedtime, sleepOnset, nap }
    enum Field: String, Codable, CaseIterable { case wakeUp, bedtime, journal, didRight, learned, didWrong }
    enum Status: String, Codable { case explicit, ambiguous, invalid, range, approximate }
    enum Temporal: String, Codable { case structuredRecord, dayReport, explicitlyDated, routineReport, historicalUnplaced, unresolvedDate }
    enum Context: String, Codable { case dayOff, worked, nightShiftWorked, scheduleReport, multipleEpisodes }
    struct Clock: Codable, Equatable {
        var raw: String; var status: Status; var minutes: Int?; var candidates: [Int] = []; var zone: String?
    }
    struct Source: Codable, Equatable, Identifiable {
        var id: String; var day: String; var field: Field; var quote: String; var fieldHash: String; var startUTF8: Int; var imported: Bool
    }
    struct Report: Codable, Equatable, Identifiable {
        var id: String; var kind: Kind; var clock: Clock; var source: Source
        var eventDay: String?; var multipleHint: Bool; var context: [Context]
        var temporal: Temporal = .dayReport
    }
    struct ContextReport: Codable, Equatable { var source: Source; var labels: [Context] }
    struct Day: Codable, Equatable {
        var day: String; var header: String; var fingerprint: String; var checkedAt: Date
        var reports: [Report]; var contexts: [ContextReport]; var held: String?
        var limitedFields: [Field] = []
        var parserRevision: Int?
    }
    struct Archive: Codable, Equatable {
        var version = 1; var current: [String: Day] = [:]; var superseded: [Day] = []
        var recheckAfter: String?; var checkedAt: Date?; var knownDays = 0; var pendingDays = 0
    }
    struct Input {
        var day: String; var updatedAt: Date; var imported: Bool; var fields: [Field: String]; var held: String?
        var externalHeader: String? = nil
        var header: String { externalHeader ?? ProfileDigest.make([day,String(updatedAt.timeIntervalSinceReferenceDate),String(imported),fields[.wakeUp] ?? "",fields[.bedtime] ?? "",held ?? ""]) }
        var fingerprint: String { ProfileDigest.make([header]+Field.allCases.map{fields[$0] ?? ""}) }
    }
    static func matches(_ pattern: String, in text: String) -> [NSTextCheckingResult] {
        guard let r=try? NSRegularExpression(pattern:pattern,options:[.caseInsensitive]) else { return [] }
        return r.matches(in:text,range:NSRange(text.startIndex..<text.endIndex,in:text))
    }
    static func has(_ pattern: String, _ text: String) -> Bool { !matches(pattern,in:text).isEmpty }
    static func clock(_ original: String) -> Clock {
        var value=original.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        let raw=value
        guard !value.isEmpty else { return .init(raw:original,status:.invalid) }
        if has(#"\b(?:or|either)\b|/"#,value) {return .init(raw:original,status:.ambiguous)}
        let approximate=has(#"\b(about|around|roughly|maybe|approximately)\b|[?~]"#,value)
        value=value.replacingOccurrences(of:#"\b(about|around|roughly|maybe|approximately)\b|[?~]"#,with:"",options:.regularExpression).trimmingCharacters(in:.whitespaces)
        if has(#"^\d{1,2}(?::\d{1,2})?\s*(?:a\.?m\.?|p\.?m\.?)?\s*(?:-|–|to)\s*\d"#,value) { return .init(raw:original,status:.range) }
        if value=="noon" { return .init(raw:original,status:approximate ? .approximate : .explicit,minutes:720) }
        if value=="midnight" { return .init(raw:original,status:approximate ? .approximate : .explicit,minutes:0) }
        value=value.replacingOccurrences(of:"a.m.",with:"am").replacingOccurrences(of:"p.m.",with:"pm")
        value=value.replacingOccurrences(of:#"(am|pm)\.$"#,with:"$1",options:.regularExpression)
        value=value.replacingOccurrences(of:"in the morning",with:"am").replacingOccurrences(of:"in the afternoon",with:"pm").replacingOccurrences(of:"in the evening",with:"pm")
        let pattern=#"^(\d{1,2})(?::(\d{1,2}))?\s*(am|pm)?\s*((?:utc|gmt)(?:[+-]\d{1,2}(?::\d{2})?)?|z)?$"#
        guard let m=matches(pattern,in:value).first else {
            return .init(raw:original,status:has(#"\bnight\b"#,raw) ? .ambiguous : .invalid)
        }
        let ns=value as NSString
        guard let hour=Int(ns.substring(with:m.range(at:1))) else { return .init(raw:original,status:.invalid) }
        let minute=m.range(at:2).location == NSNotFound ? 0 : Int(ns.substring(with:m.range(at:2))) ?? -1
        let suffix=m.range(at:3).location == NSNotFound ? nil : ns.substring(with:m.range(at:3))
        let zone=m.range(at:4).location == NSNotFound ? nil : ns.substring(with:m.range(at:4)).uppercased()
        guard minute>=0,minute<60,hour<=23, suffix == nil || (1...12).contains(hour) else { return .init(raw:original,status:.invalid) }
        if let zone, let offset=matches(#"[+-](\d{1,2})(?::(\d{2}))?$"#,in:zone).first {
            let z=zone as NSString;let h=Int(z.substring(with:offset.range(at:1))) ?? 99
            let min=offset.range(at:2).location == NSNotFound ? 0 : Int(z.substring(with:offset.range(at:2))) ?? 99
            guard h<=14,min<60,(h<14 || min==0) else { return .init(raw:original,status:.invalid) }
        }
        if let suffix { return .init(raw:original,status:approximate ? .approximate : .explicit,minutes:(hour%12+(suffix=="pm" ? 12:0))*60+minute,zone:zone) }
        if hour>12 || (hour==0 && m.range(at:2).location != NSNotFound) {
            return .init(raw:original,status:approximate ? .approximate : .explicit,minutes:hour*60+minute,zone:zone)
        }
        guard hour>0 else { return .init(raw:original,status:.invalid) }
        return .init(raw:original,status:.ambiguous,candidates:[hour%12*60+minute,(hour%12+12)*60+minute],zone:zone)
    }
    static func shift(_ day: String, by amount: Int) -> String? {
        var cal=Calendar(identifier:.gregorian);cal.timeZone=TimeZone(secondsFromGMT:0)!
        guard let date=DateKeys.date(forDayKey:day,calendar:cal),let shifted=cal.date(byAdding:.day,value:amount,to:date) else { return nil }
        return DateKeys.dayKey(for:shifted,calendar:cal)
    }
    static func source(_ input: Input, field: Field, quote: String, offset: Int) -> Source {
        let hash=ProfileDigest.make([input.fields[field] ?? ""])
        return .init(id:ProfileDigest.make([input.day,field.rawValue,hash,String(offset),quote]),day:input.day,field:field,quote:quote,fieldHash:hash,startUTF8:offset,imported:input.imported)
    }
    static func labels(_ text: String) -> [Context] {
        guard !has(#"\b(tomorrow|will|should|would|plan|wish)\b|[?\"“”]"#,text) else { return [] }
        var result:[Context]=[]
        if has(#"\b(?:(?:today (?:was|is)|it was) my day off|on my day off|I (?:had|have) (?:today|the day) off)\b"#,text) { result.append(.dayOff) }
        if has(#"\bI (?:worked|was working)(?: (?:the|a))? night shift\b"#,text) { result.append(.nightShiftWorked) }
        else if has(#"\bI (?:worked|was working)\b|\btoday was a workday\b"#,text) { result.append(.worked) }
        if has(#"\bI (?:work|usually work) night shifts?\b|\bI am a night.shift worker\b"#,text) { result.append(.scheduleReport) }
        if has(#"\b(nap|napped|again|second sleep|split sleep|two sleeps)\b"#,text) { result.append(.multipleEpisodes) }
        return result
    }
    static func parse(_ input: Input, now: Date) -> Day {
        var reports:[Report]=[],contexts:[ContextReport]=[],limited:[Field]=[]
        func append(kind: Kind, raw: String, field: Field, quote: String, offset: Int, multiple: Bool = false, temporal: Temporal = .dayReport, unresolvedDate: Bool = false, alternative: Bool = false) {
            let ref=source(input,field:field,quote:quote,offset:offset)
            var parsed=clock(raw)
            if parsed.status == .explicit && has(#"\b(maybe|perhaps|I think|not sure|do not remember|don.t remember)\b"#,quote) {parsed.status = .approximate}
            if alternative && parsed.status != .invalid {parsed.status = .ambiguous;parsed.minutes=nil;parsed.candidates=[]}
            let dates=matches(#"\b\d{4}-\d{2}-\d{2}\b"#,in:quote).map{(quote as NSString).substring(with:$0.range)}.filter(DateKeys.isValidDayKey)
            let eventDay=unresolvedDate ? nil : dates.count==1 ? dates[0] : (has(#"\byesterday\b"#,quote) && !has(#"\bnot yesterday\b"#,quote)) ? shift(input.day,by:-1) : nil
            reports.append(.init(id:ProfileDigest.make([ref.id,kind.rawValue,raw,String(reports.count)]),kind:kind,clock:parsed,source:ref,eventDay:eventDay,
                                 multipleHint:multiple || labels(quote).contains(.multipleEpisodes),context:labels(quote),temporal:unresolvedDate || dates.count>1 ? .unresolvedDate : temporal == .dayReport && eventDay != nil ? .explicitlyDated:temporal))
        }
        for (field,kind) in [(Field.wakeUp,Kind.wake),(.bedtime,.bedtime)] {
            let raw=input.fields[field] ?? "",trim=raw.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !trim.isEmpty,!["-","n/a","na"].contains(trim.lowercased()) else { continue }
            if raw.utf8.count>8_000 { limited.append(field);continue }
            let pieces=trim.components(separatedBy:try! NSRegularExpression(pattern:#"\s+(?:and|then)\s+|[;,]"#,options:.caseInsensitive))
            for piece in pieces { append(kind:kind,raw:piece,field:field,quote:raw,offset:0,multiple:pieces.count>1,temporal:.structuredRecord) }
        }
        let clockToken=#"(?:noon|midnight|\d{1,2}(?::\d{1,2})?\s*(?:a\.?m\.?|p\.?m\.?)?(?:\s*(?:UTC|GMT)(?:[+-]\d{1,2}(?::\d{2})?)?)?)(?![\p{L}\p{N}:]|\.\d)"#
        let action=#"(?:\bI\s+(?:(?:usually|normally|often|used to)\s+)?|^|\band\s+|\bthen\s+)(woke(?:\s+up)?(?:\s+again)?|got\s+up|went\s+to\s+bed|fell\s+asleep|went\s+to\s+sleep|slept|napped|wake(?:\s+up)?|get\s+up|go\s+to\s+bed|fall\s+asleep|sleep|nap)\s+(?:at\s+|from\s+)?"#
        for field in Field.allCases where field != .wakeUp && field != .bedtime {
            let body=input.fields[field] ?? ""
            // A huge source stays explicitly unprocessed rather than pretending its first slice is complete.
            if body.utf8.count>256_000 { limited.append(field);continue }
            var lineOffset=0
            var assistantBlock=false
            for line in body.components(separatedBy:"\n") {
                defer { lineOffset += line.utf8.count+1 }
                if has(#"^\s*(?:assistant|agent|gpt|elo)\s*:"#,line) { assistantBlock=true;continue }
                if has(#"^\s*(?:user|me)\s*:"#,line) { assistantBlock=false }
                if assistantBlock {continue}
                line.enumerateSubstrings(in:line.startIndex..<line.endIndex,options:.bySentences) { sentence,range,_,_ in
                    guard let sentence,!self.has(#"[?\"“”]|\b(should|would|could|wish|plan|tomorrow|suggest|recommend)\b|\b(?:assistant|agent|GPT|Elo)\s+(?:said|asked|suggested|recommended|told)\b|\b(?:if|whether) I\b"#,sentence) else { return }
                    let offset=lineOffset+line[..<range.lowerBound].utf8.count
                    let ls=sentence.utf8.count<=2000 ? labels(sentence) : []
                    if !ls.isEmpty { contexts.append(.init(source:source(input,field:field,quote:sentence,offset:offset),labels:ls)) }
                    let actions=matches(action,in:sentence),ns=sentence as NSString
                    let dateMarkers=matches(#"\b(?:\d{4}-\d{2}-\d{2}|yesterday|today|last night|this morning|tonight|Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday|(?:January|February|March|April|May|June|July|August|September|October|November|December)\s+\d{1,2})\b"#,in:sentence)
                    // Only a single date prefix immediately governing one explicit user action
                    // is resolved. Multi-action/mixed-date prose stays unpaired, not guessed.
                    let datePrefix=has(#"^\s*(?:(?:User|Me):\s*)?(?:(?:On\s+)?\d{4}-\d{2}-\d{2}|Yesterday|Today)\s+I\s+"#,sentence)
                    let validISO=matches(#"\b\d{4}-\d{2}-\d{2}\b"#,in:sentence).allSatisfy{DateKeys.isValidDayKey(ns.substring(with:$0.range))}
                    let unresolvedDate = !dateMarkers.isEmpty && (dateMarkers.count != 1 || actions.count != 1 || !datePrefix || !validISO)
                    var previousAccepted: Int?
                    for (i,a) in actions.enumerated() {
                        let end=i+1<actions.count ? actions[i+1].range.location : ns.length
                        let start=a.range.location+a.range.length
                        let matchedAction=ns.substring(with:a.range)
                        if has(#"^\s*(?:and|then)\s+"#,matchedAction) {
                            if i>0,previousAccepted==i-1 {
                                let previous=actions[i-1].range,from=previous.location+previous.length
                                let bridge=ns.substring(with:NSRange(location:from,length:a.range.location-from))
                                guard has("^"+clockToken+#"\s*,?\s*(?:and\s*)?$"#,bridge) else {continue}
                            } else {
                                // A narrow explicit work clause can also retain the same subject.
                                let prefix=ns.substring(to:a.range.location)
                                guard i==0,has(#"^\s*I (?:worked|was working) (?:(?:the|a) )?night shift\s*(?:and\s*)?$"#,prefix) else {continue}
                            }
                        }
                        guard end>start else { continue }
                        let tail=ns.substring(with:NSRange(location:start,length:end-start))
                        if has(#"^\d+(?:\.\d+)?\s*(?:hours?|hrs?|minutes?|mins?|times|days|weeks|nights)\b"#,tail) {continue}
                        guard let t=matches("^"+clockToken,in:tail).first ?? matches(#"^[-+]?\d[^\s?!]*"#,in:tail).first else { continue }
                        let text=(tail as NSString).substring(with:t.range).trimmingCharacters(in:.whitespaces)
                        let verb=ns.substring(with:a.range(at:1)).lowercased()
                        let kind:Kind=verb.hasPrefix("woke") || verb.hasPrefix("got") || verb.hasPrefix("wake") || verb.hasPrefix("get") ? .wake : verb.contains("bed") ? .bedtime : (verb=="napped" || verb=="nap") ? .nap : .sleepOnset
                        var raw=text
                        let remainder=String(tail.dropFirst(text.count))
                        if has(#"\bor\b|^\s*/"#,remainder) {raw=tail.trimmingCharacters(in:.whitespacesAndNewlines)}
                        if has(#"^\s*(?:to\s+|[-–]\s*)\d"#,remainder) { raw=tail.trimmingCharacters(in:.whitespacesAndNewlines) }
                        let joinedEpisodes=has(#"^\s*(?:and|then)\s+(?:again\s+)?(?:at\s+)?"#+clockToken,remainder)
                        let quoteRange=NSRange(location:a.range.location,length:min(ns.length-a.range.location,a.range.length+t.range.length))
                        let quote=sentence.utf8.count<=2000 ? sentence : ns.substring(with:quoteRange)
                        let quoteOffset=sentence.utf8.count<=2000 ? offset : offset+ns.substring(to:a.range.location).utf8.count
                        let historical=has(#"\b(used to|back then|when I was|when I worked|last year|years? ago|in 20\d\d)\b"#,sentence)
                        let routine=has(#"\b(usually|normally|often|every day|on workdays|on days off)\b"#,sentence) || ["wake","wake up","get up","go to bed","fall asleep","sleep","nap"].contains(verb)
                        let temporal:Temporal=historical ? .historicalUnplaced:routine ? .routineReport:.dayReport
                        if temporal != .dayReport && sentence.utf8.count<=2000 {
                            contexts.append(.init(source:source(input,field:field,quote:sentence,offset:offset),labels:[.scheduleReport]))
                        }
                        append(kind:kind,raw:raw,field:field,quote:quote,offset:quoteOffset,multiple:joinedEpisodes || ls.contains(.multipleEpisodes),temporal:temporal,unresolvedDate:unresolvedDate,alternative:has(#"\b(?:or|either)\b"#,sentence))
                        previousAccepted=i
                    }
                }
            }
        }
        return .init(day:input.day,header:input.header,fingerprint:input.fingerprint,checkedAt:now,reports:reports,contexts:contexts,held:input.held,limitedFields:limited,parserRevision:parserRevision)
    }
    struct Distribution: Equatable {
        var days: Int; var median: Int?; var start: Int?; var end: Int?; var span: Int?; var mixedZones: Bool
        var ambiguous: Int; var invalid: Int; var undatedStatements: Int; var multipleDays: Int; var conflictingDays: Int; var sources: [Source]
    }
    static func distribution(_ data: [Day], kind: Kind) -> Distribution {
        let reports=data.flatMap(\.reports).filter{$0.kind==kind}
        let dated=reports.filter{![Temporal.routineReport,.historicalUnplaced,.unresolvedDate].contains($0.temporal)}
        let groups=Dictionary(grouping:dated,by:{$0.eventDay ?? $0.source.day})
        var values:[Int]=[],sources:[Source]=[],zones=Set<String>(),multi=0,conflicts=0
        for group in groups.values {
            let explicit=group.filter{$0.clock.status == .explicit}
            let clocks=Set(explicit.compactMap{$0.clock.minutes})
            if group.contains(where:{$0.multipleHint}) { multi += 1;continue }
            if clocks.count>1 { conflicts += 1;continue }
            guard let point=explicit.first,let minute=point.clock.minutes else { continue }
            values.append(minute);sources.append(point.source);zones.formUnion(explicit.map{$0.clock.zone ?? "unrecorded"})
        }
        let mixed=zones.count>1
        var median:Int?,start:Int?,end:Int?,span:Int?
        if values.count>=5 && !mixed {
            let sorted=values.sorted();var gap = -1,index=0
            for i in sorted.indices { let n=(i+1)%sorted.count,d=(sorted[n]+(n==0 ? 1440:0))-sorted[i];if d>gap {gap=d;index=n} }
            let low=sorted[index];let unwrapped=sorted.map{$0<low ? $0+1440:$0}.sorted()
            start=low;end=unwrapped.last.map{$0%1440};span=unwrapped.last.map{$0-low};median=unwrapped[unwrapped.count/2]%1440
        }
        return .init(days:values.count,median:median,start:start,end:end,span:span,mixedZones:mixed,
            ambiguous:reports.filter{[.ambiguous,.range,.approximate].contains($0.clock.status)}.count,
            invalid:reports.filter{$0.clock.status == .invalid}.count,undatedStatements:reports.count-dated.count,multipleDays:multi,conflictingDays:conflicts,
            sources:sources.sorted{$0.day>$1.day})
    }
    static func format(_ minute: Int) -> String { String(format:"%02d:%02d",minute/60,minute%60) }
}

private extension String {
    func components(separatedBy regex: NSRegularExpression) -> [String] {
        let text=self as NSString;var start=0,result:[String]=[]
        for match in regex.matches(in:self,range:NSRange(location:0,length:text.length)) {result.append(text.substring(with:NSRange(location:start,length:match.range.location-start)));start=match.range.location+match.range.length}
        result.append(text.substring(from:start));return result
    }
}
