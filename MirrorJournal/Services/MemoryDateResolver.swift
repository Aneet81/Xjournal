import Foundation

/// Resolve explicit calendar references, not inferred dates from journal content.
struct MemoryDateResolver {
    struct Pending: Equatable { let month: Int; let day: Int }
    enum Resolution: Equatable {
        case day(String)
        case clarify(String, Pending?)
        case noDate
    }
    static let months = ["january","february","march","april","may","june","july","august","september","october","november","december"]
    static func isDateOnly(_ text: String) -> Bool {
        let names = months.flatMap { [$0, String($0.prefix(3))] }.joined(separator: "|")
        let value = normalized(text).replacingOccurrences(
            of: #"^\s*(?:(?:no|actually|sorry|i meant|i said|in the year|the year|in)\b[\s,.!:]*)*"#,
            with: "", options: .regularExpression)
        let date = "(?:19\\d{2}|20\\d{2}|21\\d{2}|\\d{4}-\\d{2}-\\d{2}|(?:" + names + ")\\.?\\s+(?:the )?\\d{1,2}(?:\\s*,?\\s*\\d{4})?|today|yesterday|day before yesterday|last (?:monday|tuesday|wednesday|thursday|friday|saturday|sunday))"
        return value.range(of: "^\\s*" + date + "[.!?]*\\s*$", options: .regularExpression) != nil
    }
    static func resolve(_ text: String, now: Date, timeZone: TimeZone, pending: Pending? = nil, selected: String? = nil) -> Resolution {
        var cal=Calendar(identifier:.gregorian); cal.timeZone=timeZone
        let lower = normalized(text)
        func matches(_ pattern:String) -> [[String]] {
            guard let regex=try? NSRegularExpression(pattern:pattern) else { return [] }
            let ns=lower as NSString
            return regex.matches(in:lower,range:NSRange(location:0,length:ns.length)).map { m in
                (0..<m.numberOfRanges).map { m.range(at:$0).location == NSNotFound ? "" : ns.substring(with:m.range(at:$0)) }
            }
        }
        func absolute(_ year:Int,_ month:Int,_ day:Int) -> Resolution {
            guard (1900...2199).contains(year), (1...12).contains(month), (1...31).contains(day),
                  let date=cal.date(from:DateComponents(year:year,month:month,day:day)),
                  cal.component(.year,from:date)==year,cal.component(.month,from:date)==month,cal.component(.day,from:date)==day else {
                return .clarify("That date isn't valid. Which exact date do you mean?",Pending(month:month,day:day))
            }
            return .day(String(format:"%04d-%02d-%02d",year,month,day))
        }
        if !matches(#"\b(compare|comparison|versus|trends?|vs)\b"#).isEmpty { return .clarify("I can recall one day at a time. Which exact date should we discuss?",nil) }
        func unique(_ values:[[String]],key:([String])->String)->[[String]] {
            var seen=Set<String>();return values.filter{seen.insert(key($0)).inserted}
        }
        let relativeReferences=unique(matches(#"\b(day before yesterday|yesterday|today|tomorrow)\b"#),key:{$0[1]})
        let weekdayReferences=unique(matches(#"\b(sunday|monday|tuesday|wednesday|thursday|friday|saturday)\b"#),key:{$0[1]})
        let iso=unique(matches(#"\b(\d{4})-(\d{2})-(\d{2})\b"#),key:{$0[0]})
        if iso.count+relativeReferences.count+weekdayReferences.count>1 { return .clarify("Which single date should I look up?",nil) }
        // Numeric slash dates have locale-dependent month/day order. Never silently assume US notation.
        if !matches(#"\b\d{1,2}[/.]\d{1,2}(?:[/.]\d{2,4})?\b"#).isEmpty { return .clarify("Could you say the month, day and year?",nil) }
        let names=months.enumerated().map { "(?:"+$0.element+"|"+String($0.element.prefix(3))+")" }.joined(separator:"|")
        let dated=unique(matches("\\b("+names+")\\.?\\s+(?:the\\s+)?(\\d{1,2})(?:st|nd|rd|th)?\\b")
            + matches("\\b(\\d{1,2})(?:st|nd|rd|th)?\\s+(?:of\\s+)?("+names+")\\b").map { [$0[0],$0[2],$0[1]] },key:{String($0[1].prefix(3))+":"+String(Int($0[2]) ?? 0)})
        if dated.count+relativeReferences.count+weekdayReferences.count>1 { return .clarify("Which single date should I look up?",nil) }
        if !matches("\\b("+names+")\\s+\\d{1,2}(?:st|nd|rd|th)?\\s+(?:and|to|through|-)\\s+\\d{1,2}(?:st|nd|rd|th)?\\b").isEmpty { return .clarify("Which single date should I look up?",nil) }
        let years=matches(#"\b(19\d{2}|20\d{2}|21\d{2})\b"#).compactMap { Int($0[1]) }
        if Set(years).count>1 { return .clarify("Which year do you mean?",nil) }
        if let m=iso.first {
            let sameNamedDate = dated.allSatisfy { value in
                months.firstIndex(where: { $0 == value[1] || String($0.prefix(3)) == value[1] }).map { $0 + 1 } == Int(m[2])
                    && Int(value[2]) == Int(m[3])
            }
            guard sameNamedDate else { return .clarify("Which single date should I look up?",nil) }
            return absolute(Int(m[1])!,Int(m[2])!,Int(m[3])!)
        }
        var year=years.first
        if lower.contains("last year") { year=cal.component(.year,from:now)-1 }
        if lower.contains("this year") { year=cal.component(.year,from:now) }
        if lower.contains("same year"), let selected { year=Int(selected.prefix(4)) }
        if let m=dated.first, let index=months.firstIndex(where:{$0==m[1] || String($0.prefix(3))==m[1]}), let day=Int(m[2]) {
            if let year { return absolute(year,index+1,day) }
            // Named month/day follows the conversation's year, otherwise the local current year.
            // The spoken result always names the resolved date so it can be corrected.
            return absolute(selected.flatMap {Int($0.prefix(4))} ?? cal.component(.year,from:now),index+1,day)
        }
        if let pending, let year { return absolute(year,pending.month,pending.day) }
        let relative:[(String,Int)]=[("day before yesterday",-2),("yesterday",-1),("today",0),("tomorrow",1)]
        if let ref=relative.first(where:{lower.range(of:"\\b"+$0.0+"\\b",options:.regularExpression) != nil}), let day=cal.date(byAdding:.day,value:ref.1,to:cal.startOfDay(for:now)) {
            return absolute(cal.component(.year,from:day),cal.component(.month,from:day),cal.component(.day,from:day))
        }
        let weekdays=["sunday","monday","tuesday","wednesday","thursday","friday","saturday"]
        let mentioned=weekdays.enumerated().filter { lower.range(of:"\\b"+$0.element+"\\b",options:.regularExpression) != nil }
        if mentioned.count>1 { return .clarify("Which single day do you mean?",nil) }
        if let weekday=mentioned.first {
            guard lower.contains("last "+weekday.element) || lower.contains("past "+weekday.element) else { return .clarify("Which \(weekday.element.capitalized) do you mean? Please include a date or say last \(weekday.element.capitalized).",nil) }
            let distance=(cal.component(.weekday,from:now)-1-weekday.offset+7)%7
            let d=cal.date(byAdding:.day,value:-(distance == 0 ? 7 : distance),to:now)!
            return absolute(cal.component(.year,from:d),cal.component(.month,from:d),cal.component(.day,from:d))
        }
        if pending != nil { return .clarify("Which year was that?",pending) }
        return .noDate
    }
    static func normalized(_ text: String) -> String {
        var lower=text.lowercased().replacingOccurrences(of:"’",with:"'")
        lower=lower.replacingOccurrences(of:#"(?<=[a-z])-(?=[a-z])"#,with:" ",options:.regularExpression)
        // Captions sometimes spell dates aloud instead of using digits.
        let small=["zero","one","two","three","four","five","six","seven","eight","nine","ten","eleven","twelve","thirteen","fourteen","fifteen","sixteen","seventeen","eighteen","nineteen"]
        let tens=["","","twenty","thirty","forty","fifty","sixty","seventy","eighty","ninety"]
        func words(_ n:Int)->String { n<20 ? small[n] : tens[n/10]+(n%10==0 ? "" : " "+small[n%10]) }
        var phrases:[(String,String)]=[]
        for n in 0..<100 {
            let value=String(2000+n)
            phrases.append(("two thousand"+(n==0 ? "" : " "+words(n)),value))
            if n>0 { phrases.append(("two thousand and "+words(n),value)) }
            if n>=10 { phrases.append(("twenty "+words(n),value)) }
        }
        let ordinals=["first","second","third","fourth","fifth","sixth","seventh","eighth","ninth","tenth","eleventh","twelfth","thirteenth","fourteenth","fifteenth","sixteenth","seventeenth","eighteenth","nineteenth","twentieth"]
        for (i,name) in ordinals.enumerated() { phrases.append((name,String(i+1))) }
        for n in 21...29 { phrases.append(("twenty "+ordinals[n-21],String(n))) }
        phrases += [("thirtieth","30"),("thirty first","31")]
        for (phrase,value) in phrases.sorted(by:{$0.0.count>$1.0.count}) {
            lower=lower.replacingOccurrences(of:"\\b"+phrase+"\\b",with:value,options:.regularExpression)
        }
        // A spoken cardinal day ("June fifteen") is still a date, not a month query.
        let dayWords = Dictionary(uniqueKeysWithValues: (1...31).map { (words($0), String($0)) })
        let monthNames = months.flatMap { [$0, String($0.prefix(3))] }.joined(separator: "|")
        let spoken = try! NSRegularExpression(pattern: "\\b(?:" + monthNames + ")\\s+(?:the\\s+)?(" + dayWords.keys.sorted { $0.count > $1.count }.joined(separator: "|") + ")\\b")
        let ns = lower as NSString
        for match in spoken.matches(in: lower, range: NSRange(location: 0, length: ns.length)).reversed() {
            if let replacement = dayWords[ns.substring(with: match.range(at: 1))], let range = Range(match.range(at: 1), in: lower) { lower.replaceSubrange(range, with: replacement) }
        }
        return lower
    }

}
