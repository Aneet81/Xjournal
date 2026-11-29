import Foundation
import CryptoKit

/// Versioned source links, never a replacement for the original speaker-labelled dialogue.
enum HWMT {
    enum Pillar: String, Codable, CaseIterable { case health, wealth, mood, time, connection }
    struct Source: Codable, Equatable {
        var sessionID: String; var revision: Int; var turnID: String; var speaker: String
        var startUTF8: Int; var endUTF8: Int; var sha256: String; var isNew: Bool
        var advances = false
        var origin = "gpt_live_caption"
        var id: String { "\(sessionID)/\(turnID)/\(startUTF8)-\(endUTF8)/\(sha256)" }
        var slot: String { sessionID + "/" + turnID }
    }
    struct Excerpt: Codable, Equatable { var source: Source; var text: String; var uncertainty: String }
    struct Evidence: Codable, Equatable { var sourceID: String; var quote: String }
    struct Claim: Codable, Equatable, Identifiable {
        var id: String; var pillar: Pillar; var text: String; var evidence: [Evidence]; var replaces: [String]
    }
    struct Answer: Codable, Equatable {
        struct Item: Codable, Equatable { var pillar: Pillar; var text: String; var evidence: [Evidence]; var replaces: [String] }
        var findings: [Item]
    }
    struct Job: Codable, Equatable {
        var id: String; var day: String; var owner: String; var epoch: Int
        var createdAt: Date; var reason: String; var userWords: Int
        var excerpts: [Excerpt]; var prior: [Claim]
        var chainID: String? = nil; var previousBatchIDs: [String] = []; var contextComplete = true
        var goal: [Source] = []; var continues = false
        var attempts = 0; var retryAt: Date?; var failed = false
    }
    struct Batch: Codable, Equatable {
        var id: String; var day: String; var owner: String; var epoch: Int; var createdAt: Date
        var sourceRanges: [Source]; var userWords: Int; var findings: [Claim]; var model: String
        var chainID: String? = nil; var previousBatchIDs: [String] = []; var contextComplete = true
    }
    struct State: Codable, Equatable {
        var version = 1; var owner: String; var epoch = 0; var displayEpoch = 0
        var enrolledSessions: [String] = []
        var legacy: FindingPayload; var batches: [Batch] = []; var pending: Job?
        var continuationTarget: [Source]?
        var heldJobs: [Job] = []; var reviewRequired = false; var replacementTarget: [Source]?
        var warning: String?
        var claims: [Claim] {
            let values = batches.filter { $0.epoch == displayEpoch }.flatMap(\.findings)
            let replaced = Set(values.flatMap(\.replaces))
            return values.filter { !replaced.contains($0.id) }
        }
        var payload: FindingPayload {
            func value(_ p: Pillar, _ old: String) -> String {
                ([old] + claims.filter { $0.pillar == p }.map(\.text)).filter { !$0.isEmpty }.joined(separator: "\n\n")
            }
            return .init(health: value(.health, legacy.health), wealth: value(.wealth, legacy.wealth),
                         mood: value(.mood, legacy.mood), time: value(.time, legacy.time),
                         connection: claims.last(where: { $0.pillar == .connection })?.text ?? legacy.connection)
        }
    }
    enum Failure: LocalizedError {
        case sourceChanged, invalidAnswer, owner, held
        var errorDescription: String? {
            switch self {
            case .sourceChanged: "Conversation evidence changed. Earlier findings and both sources are kept; review before reanalysis."
            case .invalidAnswer: "HWMT response did not have valid new user evidence. Saved text and the batch are kept for retry."
            case .owner: "HWMT is held because the account or source owner changed."
            case .held: "HWMT is waiting for saved captions or confirmed recovery."
            }
        }
    }
    static let empty = FindingPayload(health: "", wealth: "", mood: "", time: "")
    static func hash(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
    static func words(_ text: String) -> Int {
        var count = 0
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { _, _, _, _ in count += 1 }
        return count
    }
    static func slice(_ text: String, _ start: Int, _ end: Int) -> String? {
        let data = Data(text.utf8)
        guard start >= 0, end >= start, end <= data.count else { return nil }
        return String(data: data.subdata(in: start..<end), encoding: .utf8)
    }
    static func bounded(_ text: String, bytes: Int) -> String {
        var result = "", n = 0
        for c in text { let size = String(c).utf8.count; if n + size > bytes { break }; result.append(c); n += size }
        return result
    }
    static func origin(_ turn: CapturedTurn) -> String {
        turn.boundary == "hwmt_confirmed_recovery" ? "confirmed_recovered_audio" : turn.boundary == "hwmt_alternative_caption_context" ? "alternative_live_caption" : "gpt_live_caption"
    }
    static func userEvidence(_ turn: CapturedTurn) -> Bool { turn.speaker == "user" && origin(turn) != "alternative_live_caption" }
    static func source(_ session: TurnSession, _ turn: CapturedTurn, start: Int, text: String, isNew: Bool, advances: Bool? = nil) -> Source {
        .init(sessionID: session.conversationID, revision: session.revision, turnID: turn.id, speaker: turn.speaker,
              startUTF8: start, endUTF8: start + text.utf8.count, sha256: hash(text), isNew: isNew, advances: advances ?? isNew, origin:origin(turn))
    }
    static func valid(_ links: [Source], sessions: [TurnSession]) -> Bool {
        links.allSatisfy { ref in
            guard let s = sessions.first(where: { $0.conversationID == ref.sessionID }), s.revision >= ref.revision,
                  let t = s.turns.first(where: { $0.id == ref.turnID }), t.speaker == ref.speaker, origin(t) == ref.origin,
                  let text = slice(t.text, ref.startUTF8, ref.endUTF8) else { return false }
            return hash(text) == ref.sha256
        }
    }
    static func overdue(_ session: TurnSession, now: Date) -> Bool {
        guard let zone = TimeZone(identifier: session.timeZone) else { return false }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        return session.dayKey < DateKeys.dayKey(for: now, calendar: cal)
    }
    static func target(sessions: [TurnSession]) -> [Source] {
        sessions.flatMap { s in s.turns.filter { !$0.text.isEmpty }.map { source(s, $0, start: 0, text: $0.text, isNew: userEvidence($0), advances:true) } }
    }
    static func coverage(_ state: State) throws -> [String: Int] {
        var result: [String: Int] = [:]
        for batch in state.batches where batch.epoch == state.epoch {
            for ref in batch.sourceRanges where ref.advances {
                guard result[ref.slot, default: 0] == ref.startUTF8 else { throw Failure.sourceChanged }
                result[ref.slot] = ref.endUTF8
            }
        }
        return result
    }
    static func replacementFinished(_ state: State) throws -> Bool {
        guard let target = state.replacementTarget else { return false }
        let cursor = try coverage(state)
        return target.allSatisfy { cursor[$0.slot, default: 0] >= $0.endUTF8 }
    }
    static let contextWindow = 400_000 // Retained budgeting baseline; not a verified Luna capacity claim.
    static let outputTokens = 3_000
    static let maxRequestBytes = 380_000 // UTF-8/escaped-JSON byte bound, plus 17k protocol margin and 3k output reserve.
    static let dialogueBudget = 350_000

    static func wireCost(_ e: Excerpt) -> Int {
        // JSON escaping is counted, not a guessed words-to-tokens conversion.
        ((try? JSONSerialization.data(withJSONObject: [e.text]))?.count ?? Int.max/4) + 900
    }
    /// Complete ended stories are one request when they fit; only model-capacity pressure creates linked continuations.
    static func next(sessions: [TurnSession], state: State, threshold: Int, now: Date, inputBudget: Int = dialogueBudget) throws -> Job? {
        guard !state.reviewRequired, !sessions.contains(where: { $0.state == "capturing" }) else { return nil }
        let ordered=sessions.sorted { $0.startedAt == $1.startedAt ? $0.conversationID < $1.conversationID : $0.startedAt < $1.startedAt }
        guard Set(ordered.map(\.dayKey)).count == 1, let day=ordered.first?.dayKey else { return nil }
        let cursor=try coverage(state)
        let pendingWords=ordered.reduce(0) { n,s in n + s.turns.filter { userEvidence($0) }.reduce(0) { total,t in
            total + words(slice(t.text,cursor[s.conversationID+"/"+t.id,default:0],t.text.utf8.count) ?? "")
        } }
        let dayEnded=ordered.last.map { overdue($0,now:now) } ?? false
        let continuing=state.continuationTarget != nil
        guard (pendingWords >= max(1,threshold) || dayEnded || continuing || state.replacementTarget != nil),
              pendingWords > 0 || continuing else { return nil }
        let selected=ordered.filter { session in
            if let goal=state.continuationTarget { return goal.contains { $0.sessionID == session.conversationID } }
            return session.turns.contains { userEvidence($0) && words(slice($0.text,cursor[session.conversationID+"/"+$0.id,default:0],$0.text.utf8.count) ?? "") > 0 }
        }
        let goal=state.continuationTarget ?? target(sessions:selected)
        var main:[Excerpt]=[], previous:[Excerpt]=[]
        for session in selected {
            for turn in session.turns {
                guard let wanted=goal.first(where:{$0.sessionID == session.conversationID && $0.turnID == turn.id}) else { continue }
                let begin=cursor[wanted.slot,default:0], end=wanted.endUTF8
                let uncertainty=session.state == "interrupted" ? "Genuinely ended interrupted capture: incomplete story; saved confirmed captions only. Recovered candidate text is never silently merged." : "Ended captioned conversation; transcription is not guaranteed acoustic verbatim truth."
                if begin > 0, let text=slice(turn.text,0,min(begin,end)),!text.isEmpty {
                    previous.append(.init(source:source(session,turn,start:0,text:text,isNew:false,advances:false),text:text,uncertainty:"Earlier linked-batch dialogue; context only. "+uncertainty))
                }
                if begin < end, let text=slice(turn.text,begin,end),!text.isEmpty {
                    main.append(.init(source:source(session,turn,start:begin,text:text,isNew:userEvidence(turn),advances:true),text:text,uncertainty:uncertainty))
                }
            }
        }
        guard !main.isEmpty else { return nil }
        var excerpts:[Excerpt]=[], used=0, split=false
        // For an ordinary story nothing has been consumed: include every speaker turn, without a 1,200-word cut.
        // A capacity-limited continuation carries bounded earlier dialogue and explicit prior finding links.
        if !previous.isEmpty {
            for old in previous.reversed() where used < min(12_000,inputBudget/4) {
                var carry=old
                let maxBytes=max(0,min(12_000,inputBudget/4)-used-1000)
                guard maxBytes>0 else { break }
                let text=String(bounded(String(old.text.reversed()),bytes:maxBytes/2).reversed())
                guard !text.isEmpty else { continue }
                carry.source.startUTF8=old.source.endUTF8-text.utf8.count;carry.source.sha256=hash(text);carry.text=text
                excerpts.insert(carry,at:0);used += wireCost(carry)
            }
        }
        for original in main {
            let cost=wireCost(original)
            if used+cost <= inputBudget { excerpts.append(original);used += cost;continue }
            var part=original
            var text=bounded(original.text,bytes:max(0,inputBudget-used-1200))
            for _ in 0..<8 {
                part.text=text;part.source.endUTF8=part.source.startUTF8+text.utf8.count;part.source.sha256=hash(text)
                let n=wireCost(part)
                if !text.isEmpty && used+n <= inputBudget { break }
                text=bounded(text,bytes:max(0,text.utf8.count*max(0,inputBudget-used-1000)/max(1,n)-100))
            }
            if !text.isEmpty && used+wireCost(part)<=inputBudget {
                // Prefer a sentence/word boundary, retaining every omitted byte for the next linked request.
                let tail=String(text.suffix(1000))
                if let last=tail.lastIndex(where:{".!?。！？".contains($0)}) {
                    text=String(text.dropLast(tail.distance(from:tail.index(after:last),to:tail.endIndex)))
                } else if let last=text.lastIndex(where:{$0.isWhitespace}) { text=String(text[..<last]) }
                if !text.isEmpty {
                    part.text=text;part.source.endUTF8=part.source.startUTF8+text.utf8.count;part.source.sha256=hash(text)
                    part.uncertainty += " Model-capacity continuation; this is not the complete story in one request."
                    excerpts.append(part)
                }
            }
            split=true;break
        }
        let advancing=excerpts.filter { $0.source.advances }
        guard !advancing.isEmpty else { throw Failure.held }
        let count=advancing.filter { $0.source.isNew && $0.source.speaker == "user" }.reduce(0){$0+words($1.text)}
        let current=state.batches.filter{$0.epoch == state.epoch}.flatMap(\.findings)
        let replaced=Set(current.flatMap(\.replaces));let prior=current.filter{!replaced.contains($0.id)}.suffix(12)
        let chainID=hash("hwmt-story-v2|"+state.owner+"|"+day+"|"+String(state.epoch)+"|"+goal.map(\.id).joined(separator:"|"))
        let id=hash(chainID+"|"+advancing.map{$0.source.id}.joined(separator:"|"))
        let predecessors=state.batches.filter{$0.chainID == chainID}.suffix(2).map(\.id)
        return .init(id:id,day:day,owner:state.owner,epoch:state.epoch,createdAt:now,
            reason:state.replacementTarget != nil ? "reviewed_source_replacement" : continuing ? "linked_capacity_continuation" : dayEnded ? "local_day_remainder" : "ended_story_threshold",
            userWords:count,excerpts:excerpts,prior:prior.map{.init(id:$0.id,pillar:$0.pillar,text:bounded($0.text,bytes:400),evidence:[],replaces:[])},
            chainID:chainID,previousBatchIDs:predecessors,contextComplete:!split && previous.isEmpty,goal:goal,continues:split)
    }
    /// Cloud snapshots deliberately omit private pending/held prompt copies. Keep them locally on refresh.
    static func retainingLocalRecovery(_ incoming: State, local: State?, day: String) throws -> State {
        guard let local else { return incoming }
        guard local.owner.lowercased() == incoming.owner.lowercased() else { throw Failure.owner }
        var result = incoming
        var identities = Set(result.heldJobs.map { "\($0.epoch):\($0.id)" })
        for job in local.heldJobs + (local.pending.map { [$0] } ?? []) {
            guard job.owner.lowercased() == incoming.owner.lowercased(), job.day == day else { throw Failure.owner }
            if identities.insert("\(job.epoch):\(job.id)").inserted { result.heldJobs.append(job) }
        }
        return result
    }

    static func validateBackup(_ state: State, day: String, payload: FindingPayload) throws {
        guard state.version == 1, !state.owner.isEmpty, state.epoch >= state.displayEpoch, state.displayEpoch >= 0,
              state.pending == nil, state.heldJobs.isEmpty, state.payload == payload,
              Set(state.batches.map(\.id)).count == state.batches.count,
              state.enrolledSessions.allSatisfy({ UUID(uuidString: $0) != nil }) else { throw Failure.invalidAnswer }
        var known: [String: Pillar] = [:]
        for batch in state.batches {
            guard batch.day == day, batch.owner == state.owner, batch.epoch >= 0, batch.epoch <= state.epoch,
                  batch.id.count == 64, batch.userWords >= 0, batch.findings.count <= 16,
                  Set(batch.sourceRanges.map(\.id)).count == batch.sourceRanges.count else { throw Failure.invalidAnswer }
            for ref in batch.sourceRanges {
                guard UUID(uuidString: ref.sessionID) != nil, ref.revision > 0, !ref.turnID.isEmpty,
                      ["user", "assistant"].contains(ref.speaker), ["gpt_live_caption","alternative_live_caption","confirmed_recovered_audio","typed_journal"].contains(ref.origin), ref.startUTF8 >= 0, ref.endUTF8 > ref.startUTF8,
                      ref.sha256.count == 64 else { throw Failure.invalidAnswer }
            }
            for claim in batch.findings {
                guard claim.id.hasPrefix(batch.id + ":"), known[claim.id] == nil, !claim.text.isEmpty,
                      !claim.evidence.isEmpty, claim.replaces.allSatisfy({ known[$0] == claim.pillar }) else { throw Failure.invalidAnswer }
                for e in claim.evidence {
                    guard !e.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          batch.sourceRanges.contains(where: { $0.id == e.sourceID && $0.speaker == "user" }) else { throw Failure.invalidAnswer }
                }
                guard claim.evidence.contains(where: { e in batch.sourceRanges.contains { $0.id == e.sourceID && $0.isNew && $0.speaker == "user" } }) else { throw Failure.invalidAnswer }
                known[claim.id] = claim.pillar
            }
        }
    }

    static func commit(_ answer: Answer, job: Job, now: Date) throws -> Batch {
        guard answer.findings.count <= 16 else { throw Failure.invalidAnswer }
        var claims: [Claim] = []
        for (index, item) in answer.findings.enumerated() {
            guard !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, item.text.utf8.count <= 2_000,
                  !item.evidence.isEmpty, item.evidence.count <= 8 else { throw Failure.invalidAnswer }
            for evidence in item.evidence {
                guard !evidence.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let ref = job.excerpts.first(where: { $0.source.id == evidence.sourceID }),
                      ref.source.speaker == "user", ref.source.origin != "alternative_live_caption", ref.text.contains(evidence.quote) else { throw Failure.invalidAnswer }
            }
            guard item.evidence.contains(where: { evidence in job.excerpts.contains { $0.source.id == evidence.sourceID && $0.source.isNew } }),
                  Set(item.replaces).count == item.replaces.count,
                  item.replaces.allSatisfy({ id in job.prior.contains { $0.id == id && $0.pillar == item.pillar } }) else { throw Failure.invalidAnswer }
            claims.append(.init(id: job.id + ":" + String(index), pillar: item.pillar, text: item.text, evidence: item.evidence, replaces: item.replaces))
        }
        return .init(id: job.id, day: job.day, owner: job.owner, epoch: job.epoch, createdAt: now,
                     sourceRanges: job.excerpts.map(\.source), userWords: job.userWords, findings: claims, model: HWMTRequest.model.rawValue,
                     chainID:job.chainID,previousBatchIDs:job.previousBatchIDs,contextComplete:job.contextComplete)
    }
}
