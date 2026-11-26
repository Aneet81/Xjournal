import Foundation

enum LayoutRequest {
    static func parse(_ input: String, current: PersonalLayout) throws -> PersonalLayout {
        let clauses = input.components(separatedBy: try NSRegularExpression(
            pattern: #"(?i)\s*(?:[,;]\s*(?:and\s+then\s+|then\s+|and\s+)?|\band\s+then\b|\bthen\b|\band\b)\s*"#
        ))
        guard clauses.count > 1 else { return try single(input, current: current) }
        var proposal = current
        var subject: String?
        for clause in clauses {
            var command = clause.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            if let subject {
                command = command.replacingOccurrences(of: #"\bit\b"#, with: subject, options: .regularExpression)
            }
            if command == "add a subtle effect", subject == "mic" {
                proposal.glow = true
                continue
            }
            let previous = proposal
            do { proposal = try single(command, current: previous) }
            catch { throw UnclearStep(step: clause) }
            // Resolve the next reference from the action, even when it repeats an existing preference.
            let baseline = (try? single(command, current: PersonalLayout())) ?? proposal
            let keys = (proposal.settings ?? [:]).filter { previous.option($0.key) != $0.value }.map(\.key)
            let affected = keys.isEmpty ? Array((baseline.settings ?? [:]).keys) : keys
            let controls = Set(affected.compactMap { $0.split(separator: ".").first.map(String.init) })
            if controls.count == 1, let control = controls.first {
                subject = ["right": "things i did right", "wrong": "things i did wrong"][control] ?? control
            } else if command.contains("mic") || command.contains("talk button") { subject = "mic" }
            else { subject = nil }
        }
        return proposal
    }

    private struct UnclearStep: LocalizedError {
        let step: String
        var errorDescription: String? { "Could you rephrase this part: “" + step + "”? Your layout is still the same." }
    }

    private static func single(_ input: String, current: PersonalLayout) throws -> PersonalLayout {
        var words = input.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        if words.first == "please" { words.removeFirst() }
        if words.last == "please" { words.removeLast() }
        let text = words.joined(separator: " ")
        if ["reset", "reset my ui", "restore original layout"].contains(text) { return PersonalLayout() }
        let targets = ["mic", "microphone", "talk button"]
        var layout = current
        if let moved = moveComponent(words, current: current) { return moved }
        if let control = parseControl(text, current: layout) { return control }
        for target in targets {
            for accent in MicAccent.allCases {
                let color = accent.rawValue
                let commands = ["make my TARGET COLOR", "make the TARGET COLOR", "turn my TARGET COLOR",
                                "set my TARGET to COLOR", "change the TARGET to COLOR", "COLOR TARGET",
                                "make TARGET COLOR", "set the TARGET color to COLOR", "change my TARGET color to COLOR"]
                for command in commands {
                    let base = command.replacingOccurrences(of: "TARGET", with: target)
                        .replacingOccurrences(of: "COLOR", with: color)
                    if text == base || text == base + " and add a subtle effect" {
                        layout.micAccent = accent
                        if text != base { layout.glow = true }
                        return layout
                    }
                }
            }
        }
        throw Unsupported(words: Set(words))
    }

    private static func moveComponent(_ words: [String], current: PersonalLayout) -> PersonalLayout? {
        guard let verb = words.firstIndex(where: { ["move", "put", "place", "bring", "shift"].contains($0) }),
              let divider = words.indices.first(where: { $0 > verb && ["to", "in", "into", "on", "onto"].contains(words[$0]) }) else { return nil }
        let fillers = ["the", "my", "card", "section", "tab", "please"]
        func phrase(_ slice: ArraySlice<String>) -> String {
            slice.filter { !fillers.contains($0) }.joined(separator: " ")
        }
        let target = phrase(words[(verb + 1)..<divider])
        let destination = phrase(words[(divider + 1)...])
        let tab: LayoutTab?
        switch destination {
        case "first", "1st": tab = current.tabs.first
        case "second", "2nd": tab = current.tabs.dropFirst().first
        case "talk", "lets talk", "let s talk": tab = .voice
        case "journal", "today s journal", "todays journal": tab = .journal
        default: return nil
        }
        let aliases = ["tomorrow": "tomorrow", "for tomorrow": "tomorrow",
                       "learned": "learned", "what i learned today": "learned",
                       "things i did right": "right", "things i did wrong": "wrong",
                       "mic": "mic", "microphone": "mic", "talk button": "mic", "calendar": "calendar", "rating": "rating"]
        var names = aliases.map { (name: $0.key, id: $0.value) }
        for id in PersonalLayout.defaultCards {
            if let title = current.option(id + ".title") {
                names.append((title.lowercased(), id))
            }
        }
        let exact = names.filter { $0.name == target }
        let candidates = exact.isEmpty ? names.filter {
            // Allow a missing, extra or transposed letter in a longer card name.
            target.count >= 5 && $0.name.count >= 5 && target.difference(from: $0.name).count <= 2
        } : exact
        let ids = Set(candidates.map(\.id))
        guard ids.count == 1, let id = ids.first, let tab else { return nil }
        var result = current
        result.set(id + ".tab", tab.rawValue)
        return result
    }

    private static func parseControl(_ text: String, current: PersonalLayout) -> PersonalLayout? {
        var layout = current
        let tabs: [(String, LayoutTab)] = [("journal", .journal), ("today s journal", .journal),
                                          ("talk", .voice), ("let s talk", .voice), ("lets talk", .voice)]
        for (name, tab) in tabs {
            switch text {
            case "open " + name + " first", "start on " + name: layout.set("opening", tab.rawValue)
            case "put " + name + " first": layout.set("first", tab.rawValue)
            case "hide " + name: layout.set(tab.rawValue, "hidden")
            case "show " + name: layout.set(tab.rawValue, "visible")
            default:
                for (alias, id) in [("mic","mic"), ("microphone","mic"), ("calendar","calendar"), ("rating","rating")] {
                    if ["move the " + alias + " to " + name, "put the " + alias + " in " + name].contains(text) {
                        layout.set(id + ".tab", tab.rawValue)
                        return layout
                    }
                }
                continue
            }
            return layout
        }
        for (alias, id) in [("what i learned today","learned"), ("learned","learned"), ("mic","mic"),
                            ("microphone","mic"), ("calendar","calendar"), ("rating","rating")] {
            if ["hide " + alias, "hide the " + alias].contains(text) { layout.set(id + ".visible", "hidden"); return layout }
            if ["show " + alias, "add " + alias, "show the " + alias].contains(text) { layout.set(id + ".visible", "visible"); return layout }
        }
        let sections = [("learned", "learned"), ("tomorrow", "tomorrow"),
                        ("things i did right", "right"), ("things i did wrong", "wrong")]
        for (alias, id) in sections {
            for (other, otherID) in sections where otherID != id {
                for placement in ["above", "below"] where text == "move " + alias + " " + placement + " " + other {
                    var order = layout.cards.filter { $0 != id }
                    guard let index = order.firstIndex(of: otherID) else { return nil }
                    order.insert(id, at: placement == "above" ? index : index + 1)
                    layout.set("cards.order", order.joined(separator: ","))
                    return layout
                }
            }
            if text == "hide " + alias { layout.set(id + ".visible", "hidden"); return layout }
            if ["add " + alias, "show " + alias].contains(text) { layout.set(id + ".visible", "visible"); return layout }
            let prefix = "rename " + alias + " to "
            if inputLabel(text, prefix: prefix, layout: &layout, id: id) { return layout }
        }
        switch text {
        case "show only this week", "weekly calendar", "weekly view", "set the calendar to weekly view": layout.set("calendar.mode", "week")
        case "show the full month": layout.set("calendar.mode", "month")
        case "make the calendar bigger": layout.set("calendar.size", "large")
        case "show my full journal": layout.set("journal.height", "full")
        case "align the mic left", "use left alignment for the mic": layout.set("mic.alignment", "left")
        case "align the mic right", "use right alignment for the mic": layout.set("mic.alignment", "right")
        case "align the mic center": layout.set("mic.alignment", "center")
        default:
            for color in MicAccent.allCases where text == "make my tabs " + color.rawValue {
                layout.set("tab.accent", color.rawValue)
                return layout
            }
            return nil
        }
        return layout
    }

    private static func inputLabel(_ text: String, prefix: String, layout: inout PersonalLayout, id: String) -> Bool {
        guard text.hasPrefix(prefix) else { return false }
        let words = text.dropFirst(prefix.count).split(separator: " ")
        guard (1...6).contains(words.count), !words.contains("and"), words.joined(separator: " ").count <= 40 else { return false }
        layout.set(id + ".title", words.joined(separator: " ").capitalized)
        return true
    }

    struct Unsupported: LocalizedError {
        let words: Set<String>
        var errorDescription: String? {
            if !words.isDisjoint(with: ["mic", "microphone"]) {
                return "Choose original, green, blue, or purple for the Talk microphone. Try “Make my mic green” or “Move the mic to Journal.”"
            }
            if words.contains("calendar") { return "For Calendar, try “Show only this week,” “Make the calendar bigger,” or “Put the calendar in Let’s Talk.”" }
            return "Which part of the app would you like to change, and where should it go?"
        }
    }
}


private extension String {
    func components(separatedBy expression: NSRegularExpression) -> [String] {
        var start = startIndex
        var result: [String] = []
        for match in expression.matches(in: self, range: NSRange(startIndex..., in: self)) {
            guard let range = Range(match.range, in: self) else { continue }
            result.append(String(self[start..<range.lowerBound]))
            start = range.upperBound
        }
        result.append(String(self[start...]))
        return result
    }
}
