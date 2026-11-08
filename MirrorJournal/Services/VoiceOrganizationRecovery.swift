import Foundation
import SwiftData
import CryptoKit

struct VoiceOrganizationOperation: Codable, Equatable {
    var id: String
    var chunk: Int
    var section: String
    var item: JournalOrganization.Item
    var sourceSentenceIDs: [Int]? = nil
    var sections: VoiceJournalSections {
        var result = VoiceJournalSections(organization: .empty)
        result.set(item, for: section)
        return result
    }
}

struct OrganizationIssue: Codable, Equatable {
    enum Rule: String, Codable {
        case emptyValue, missingQuote, quoteNotInSource, quoteFromAnotherChunk, invalidRating, malformedItem, requestFailed, invalidSentenceSelection
    }
    var section: String
    var rule: Rule
    var chunk: Int
    var sourceHash: String
    var quoteHash: String?
    var valueHash: String?
    var quoteCharacters: Int
    // Safe summaries contain section/rule only, never a quote, proposal value or provider body.
    var summary: String {
        let reason: String
        switch rule {
        case .emptyValue: reason = "section value missing"
        case .missingQuote: reason = "supporting quote missing"
        case .quoteNotInSource: reason = "AI quote did not match the transcript"
        case .quoteFromAnotherChunk: reason = "quote belongs to another transcript part"
        case .invalidRating: reason = "rating must be 1–5"
        case .malformedItem: reason = "unreadable section result"
        case .requestFailed: reason = "request failed"
        case .invalidSentenceSelection: reason = "unreadable sentence placement"
        }
        return "\(VoiceOrganizationRecovery.label(section)): \(reason)"
    }
}

struct OrganizationChunkReport {
    var accepted: [String: JournalOrganization.Item] = [:]
    var settled: Set<String> = []
    var issues: [OrganizationIssue] = []
    var privateProposal: Data?
    var sentenceIDsBySection: [String: [Int]] = [:]

    static func inspect(_ data: Data, source: String, fullSource: String, chunk: Int, requested: Set<String>) throws -> Self {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw JournalRecordingError.message("Organization returned an unreadable object. Your conversation is kept.")
        }
        var result = Self(privateProposal: data)
        for name in requested.sorted() {
            if object[name] is NSNull { result.settled.insert(name); continue }
            let proposal = object[name] as? [String: Any]
            let value = proposal?["value"] as? String, quote = proposal?["evidence"] as? String
            let rule: OrganizationIssue.Rule?
            if proposal == nil { rule = .malformedItem }
            else if value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false { rule = .emptyValue }
            else if quote?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false { rule = .missingQuote }
            else if !source.contains(quote!) { rule = fullSource.contains(quote!) ? .quoteFromAnotherChunk : .quoteNotInSource }
            else if name == "rating", Int(value!).map({ (1...5).contains($0) }) != true { rule = .invalidRating }
            else { rule = nil }
            if let rule {
                result.issues.append(.init(section: name, rule: rule, chunk: chunk, sourceHash: VoiceOrganizationRecovery.hash(source),
                    quoteHash: quote.map(VoiceOrganizationRecovery.hash), valueHash: value.map(VoiceOrganizationRecovery.hash), quoteCharacters: quote?.count ?? 0))
            } else {
                result.accepted[name] = .init(value: value!, evidence: quote!)
                result.settled.insert(name)
            }
        }
        return result
    }
}

struct VoiceOrganizationProgress: Codable {
    struct Attempt: Codable {
        var id: UUID
        var date: Date
        var issues: [OrganizationIssue]
        // Stored only in the protected local database, not logs or Supabase failure strings.
        var privateProposal: Data?
    }
    struct Chunk: Codable {
        var settled: Set<String> = []
        var operations: [VoiceOrganizationOperation] = []
        var issues: [OrganizationIssue] = []
        var attempts: [Attempt] = []
    }
    var kind = "voice-organization-v1"
    var sessionID: UUID
    var sourceHash: String
    var chunks: [Chunk]
    var projection: DailyJournalProjection?
    var projectionDate: Date?
    var operations: [VoiceOrganizationOperation] { chunks.flatMap(\.operations) }
    var issues: [OrganizationIssue] { chunks.flatMap(\.issues) }
    var complete: Bool { chunks.allSatisfy { $0.settled == VoiceOrganizationRecovery.names } }
}

@MainActor enum VoiceOrganizationRecovery {
    nonisolated static let restoredHoldState = "restoredNeedsReview"
    nonisolated static let restoredHoldMessage = "This restored session has no confirmed organization receipt. Some words may already be in the journal. Both sources are kept; review or restore the original completion evidence before retrying organization."
    static func requireKnownOrganization(_ talk: VoiceConversation) throws {
        guard talk.state != restoredHoldState else { throw JournalRecordingError.message(restoredHoldMessage) }
    }
    nonisolated static let names: Set<String> = ["wakeUp", "studyHours", "workHours", "didRight", "learned", "forTomorrow", "journal", "didWrong", "bedtime", "rating"]
    nonisolated static func hash(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
    nonisolated static func label(_ name: String) -> String {
        ["wakeUp":"Wake-up time", "studyHours":"Study hours", "workHours":"Work hours", "didRight":"Things I did right", "learned":"Learned", "forTomorrow":"For tomorrow", "journal":"Journal", "didWrong":"Things I did wrong", "bedtime":"Bedtime", "rating":"Rating", "request":"Organization request"][name] ?? name
    }
    struct Outcome { var entry: DailyEntry?; var complete: Bool; var message: String? }
    typealias Request = (_ source: String, _ chunk: Int, _ requested: Set<String>) async throws -> OrganizationChunkReport

    static func progress(for talk: VoiceConversation, context: ModelContext) throws -> VoiceOrganizationProgress? {
        let id = talk.id
        guard let draft = try context.fetch(FetchDescriptor<JournalRecordingDraft>(predicate: #Predicate { $0.id == id })).first else { return nil }
        guard let data = draft.proposal else { throw JournalRecordingError.message("Organization checkpoint is missing. Your journal is unchanged.") }
        let result = try JSONDecoder().decode(VoiceOrganizationProgress.self, from: data)
        guard result.kind == "voice-organization-v1", result.sessionID == id else { throw JournalRecordingError.message("Organization checkpoint needs review. Your journal is unchanged.") }
        return result
    }

    static func pendingMessage(context: ModelContext, now: Date = .now) throws -> String? {
        let talks = try context.fetch(FetchDescriptor<VoiceConversation>(
            predicate: #Predicate { !$0.applied && $0.isJournalSession && $0.state != "readOnly" }, sortBy: [SortDescriptor(\.startedAt)]))
        for talk in talks {
            if talk.state == restoredHoldState { return restoredHoldMessage }
            do {
                let key = try VoiceConversationStore.resolveDayKey(for: talk, context: context)
                guard DateEditPolicy.isEditable(dayKey: key, now: now) else { continue }
                if let state = try progress(for: talk, context: context), !state.issues.isEmpty {
                    return summary(state, id: talk.id)
                }
            } catch { return "An organization checkpoint needs review. Your conversation and existing journal are kept." }
            if talk.state == "partiallySaved" { return talk.failure ?? "A partially saved conversation needs review." }
        }
        return nil
    }

    static func resume(_ talk: VoiceConversation, context: ModelContext, now: Date? = nil, request: Request) async throws -> Outcome {
        try requireKnownOrganization(talk)
        let key = try VoiceConversationStore.resolveDayKey(for: talk, context: context)
        func entry() throws -> DailyEntry? { try context.fetch(FetchDescriptor<DailyEntry>(predicate: #Predicate { $0.dayKey == key })).first }
        if talk.applied { return .init(entry: try entry(), complete: true, message: nil) }
        guard DateEditPolicy.isEditable(dayKey: key, now: now ?? .now), talk.endedAt != nil else {
            throw JournalRecordingError.message("This conversation is kept, but its journal date is read-only or it has not ended.")
        }
        let words = try VoiceConversationStore.userWords(for: talk, context: context)
        guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw JournalRecordingError.message("No spoken words were received. Your conversation is kept.") }
        let sources = VoiceJournalExtractor.chunks(words)
        let prior = try progress(for: talk, context: context)
        // A restored partial journal without its local ledger must never be blindly appended again.
        guard prior != nil || talk.state != "partiallySaved" else {
            throw JournalRecordingError.message("This partially saved conversation needs its original organization checkpoint. Existing journal text is kept; review is required.")
        }
        var state = prior ?? VoiceOrganizationProgress(sessionID: talk.id, sourceHash: hash(words), chunks: sources.map { _ in .init() })
        guard state.sourceHash == hash(words), state.chunks.count == sources.count else {
            throw JournalRecordingError.message("The source transcript changed. Your previous journal and organization checkpoint are kept; review is required.")
        }
        for index in sources.indices {
            let requested = names.subtracting(state.chunks[index].settled)
            guard !requested.isEmpty else { continue }
            try Task.checkCancellation()
            let report: OrganizationChunkReport
            do { report = try await request(sources[index], index, requested) }
            catch is CancellationError { throw CancellationError() }
            catch {
                report = .init(issues: [.init(section: "request", rule: .requestFailed, chunk: index,
                    sourceHash: hash(sources[index]), quoteHash: nil, valueHash: nil, quoteCharacters: 0)])
            }
            // Recheck returned items in this exact chunk; injected/provider results cannot bypass validation.
            var verified = report
            for (name,item) in report.accepted where requested.contains(name) {
                let data = try JSONSerialization.data(withJSONObject: [name:["value":item.value,"evidence":item.evidence]])
                let check = try OrganizationChunkReport.inspect(data, source: sources[index], fullSource: words, chunk: index, requested: [name])
                if !check.issues.isEmpty { verified.accepted.removeValue(forKey:name); verified.settled.remove(name); verified.issues += check.issues }
            }
            verified.settled.subtract(Set(verified.issues.map(\.section)))
            let additions = verified.accepted.filter { requested.contains($0.key) }.sorted { $0.key < $1.key }.map { name,item in
                VoiceOrganizationOperation(id: talk.id.uuidString + ":" + String(format:"%08d",index) + ":" + name, chunk:index, section:name, item:item, sourceSentenceIDs:verified.sentenceIDsBySection[name])
            }
            state.chunks[index].operations += additions
            state.chunks[index].settled.formUnion(verified.settled.intersection(requested))
            state.chunks[index].issues = verified.issues
            state.chunks[index].attempts.append(.init(id:UUID(),date:now ?? .now,issues:verified.issues,privateProposal:verified.privateProposal))
            do { try commit(state: &state, additions: additions, talk: talk, context: context, now: now ?? .now) }
            catch { context.rollback(); throw error }
        }
        return .init(entry: try entry(), complete: state.complete, message: state.complete ? nil : summary(state, id:talk.id))
    }

    static func applyFull(_ fields: FullJournalFields, package: SessionTranscript, talk: VoiceConversation,
                          context: ModelContext, now: Date = .now) throws -> Outcome {
        try package.validate()
        let key = try VoiceConversationStore.resolveDayKey(for: talk, context: context)
        guard UUID(uuidString: package.conversationID) == talk.id, package.dayKey == key,
              package.state != "capturing", talk.endedAt != nil else { throw SupabaseBackupError.invalidRecord }
        let id = talk.id
        let receiptCount = try context.fetchCount(FetchDescriptor<VoiceJournalContribution>(predicate: #Predicate { $0.conversationID == id }))
        if talk.applied || receiptCount > 0 {
            let entry = try context.fetch(FetchDescriptor<DailyEntry>(predicate: #Predicate { $0.dayKey == key })).first
            return .init(entry: entry, complete: true, message: nil)
        }
        try requireKnownOrganization(talk)
        let previous = try progress(for: talk, context: context)
        guard previous != nil || talk.state != "partiallySaved" else {
            throw JournalRecordingError.message("This older partially saved session needs its original progress record before replacing its partial result. The full proposed result and existing journal are kept.")
        }
        let additions = fields.sections.items.sorted { $0.key < $1.key }.map { name, item in
            VoiceOrganizationOperation(id: id.uuidString + ":full:" + name, chunk: 0, section: name, item: item)
        }
        var state = VoiceOrganizationProgress(sessionID: id, sourceHash: hash(package.transcript),
            chunks: [.init(settled: names, operations: additions)])
        do { try commit(state: &state, additions: additions, talk: talk, context: context, now: now, fullSourceRevision: package.revision) }
        catch { context.rollback(); throw error }
        let entry = try context.fetch(FetchDescriptor<DailyEntry>(predicate: #Predicate { $0.dayKey == key })).first
        return .init(entry: entry, complete: true, message: nil)
    }

    private static func commit(state: inout VoiceOrganizationProgress, additions: [VoiceOrganizationOperation], talk: VoiceConversation, context: ModelContext, now: Date, fullSourceRevision: Int? = nil) throws {
        // Check again after a request that could span midnight or a day-lock change.
        let key = try VoiceConversationStore.resolveDayKey(for: talk, context: context), id = talk.id
        guard DateEditPolicy.isEditable(dayKey: key, now: now) else { throw JournalRecordingError.message("The journal date is now read-only. Conversation kept.") }
        let existing = try context.fetch(FetchDescriptor<DailyEntry>(predicate:#Predicate { $0.dayKey == key })).first
        let drafts = try context.fetch(FetchDescriptor<JournalRecordingDraft>())
        let receipts = try context.fetch(FetchDescriptor<VoiceJournalContribution>(predicate:#Predicate { $0.dayKey == key }))
        guard !receipts.contains(where:{$0.conversationID == id}) else { throw JournalRecordingError.message("This conversation already has a final receipt. Nothing was appended again.") }
        let sessions = try context.fetch(FetchDescriptor<VoiceConversation>())
        let starts = Dictionary(uniqueKeysWithValues:sessions.map { ($0.id,$0.startedAt) })
        var parts: [DailyJournalProjection.Part] = []
        var checkpoints: [(Date,DailyJournalProjection)] = []
        func include(_ ops:[VoiceOrganizationOperation], _ sid:UUID) {
            for op in ops { parts.append(.init(id:op.id,startedAt:starts[sid] ?? .distantPast,sections:op.sections)) }
        }
        for receipt in receipts.sorted(by:{$0.createdAt < $1.createdAt}) {
            let sections = try JSONDecoder().decode(VoiceJournalSections.self,from:receipt.sections)
            if let ops = sections.organizationOperations { include(ops,receipt.conversationID) }
            else { parts.append(.init(id:receipt.conversationID.uuidString,startedAt:starts[receipt.conversationID] ?? receipt.createdAt,sections:sections)) }
            if let projection=sections.dailyProjection { checkpoints.append((receipt.createdAt,projection)) }
        }
        let finishedIDs = Set(receipts.map(\.conversationID))
        for draft in drafts {
            guard !finishedIDs.contains(draft.id), let data=draft.proposal,
                  let p=try? JSONDecoder().decode(VoiceOrganizationProgress.self,from:data),
                  p.kind=="voice-organization-v1", starts[p.sessionID] != nil,
                  sessions.first(where:{$0.id==p.sessionID}).flatMap({try? VoiceConversationStore.resolveDayKey(for:$0,context:context)}) == key else { continue }
            include(p.operations,p.sessionID)
            if let projection=p.projection,let date=p.projectionDate { checkpoints.append((date,projection)) }
        }
        let entry = existing ?? DailyEntry(date:DateKeys.date(forDayKey:key) ?? talk.date)
        if fullSourceRevision != nil, let projection = checkpoints.max(by: { $0.0 < $1.0 })?.1 {
            let replacingFields = Set(parts.filter { $0.id == id.uuidString || $0.id.hasPrefix(id.uuidString + ":") }.flatMap { $0.sections.items.keys })
            for (name, path) in DailyJournalProjection.paths where replacingFields.contains(name) {
                guard entry[keyPath: path] == (projection.rendered[name] ?? "") else {
                    throw JournalRecordingError.message("An older partial journal was edited manually. The complete proposed result is saved separately; review is needed before replacing those edited sections.")
                }
            }
        }
        if !additions.isEmpty || state.complete {
            let projection = DailyJournalProjection.make(current:entry,previous:parts,
                additions:additions.map { .init(id:$0.id,startedAt:talk.startedAt,sections:$0.sections) },
                checkpoint:checkpoints.max(by:{$0.0 < $1.0})?.1,
                replacing: fullSourceRevision == nil ? [] : Set(parts.filter { $0.id == id.uuidString || $0.id.hasPrefix(id.uuidString + ":") }.map(\.id)))
            if existing == nil { context.insert(entry) }
            for (name,path) in DailyJournalProjection.paths { entry[keyPath:path] = projection.rendered[name] ?? "" }
            let numericRating = projection.rendered["rating"].flatMap(Double.init)
            entry.rating = projection.rendered["rating"].flatMap(Int.init).flatMap { (0...5).contains($0) ? $0 : nil }
            entry.ratingNumber = fullSourceRevision != nil || entry.rating == nil ? numericRating : nil
            if !additions.isEmpty || existing == nil { entry.updatedAt=now; entry.needsCloudSync=true }
            state.projection=projection; state.projectionDate=now
        }
        let draft: JournalRecordingDraft
        if let old=drafts.first(where:{$0.id==id}) { draft=old }
        else { draft=JournalRecordingDraft(entry:entry);draft.id=id;context.insert(draft) }
        draft.proposal=try JSONEncoder().encode(state)
        draft.applied=state.complete
        talk.applied=state.complete
        talk.state=state.complete ? "saved" : state.operations.isEmpty ? "pending" : "partiallySaved"
        talk.failure=state.complete ? nil : summary(state,id:id)
        if state.complete {
            var combined = VoiceJournalSections(organization:.empty)
            let words = try fullSourceRevision == nil ? VoiceConversationStore.userWords(for:talk,context:context) : ""
            let chunks = fullSourceRevision == nil ? VoiceJournalExtractor.chunks(words) : []
            for op in state.operations {
                var sections = op.sections
                if let ids = op.sourceSentenceIDs {
                    let originals = JournalSentencePlacement.sentences(chunks[op.chunk])
                    sections.evidenceBySection = [op.section: ids.map { originals[$0] }]
                }
                combined = VoiceJournalExtractor.merge(combined,sections)
            }
            if let revision = fullSourceRevision { combined.sourceKind = "fullTranscript"; combined.organizationSourceRevision = revision }
            combined = try VoiceConversationStore.withSources(combined,conversation:talk,context:context)
            combined.dailyProjection=state.projection
            combined.organizationOperations=state.operations
            try combined.validate(userWords:words)
            context.insert(VoiceJournalContribution(conversation:talk,sections:try JSONEncoder().encode(combined),userWords:fullSourceRevision == nil ? words : "",dayKey:key))
        }
        do { try context.save() } catch { context.rollback(); throw error }
    }

    private static func summary(_ progress:VoiceOrganizationProgress,id:UUID) -> String {
        let issues=Array(Set(progress.issues.map(\.summary))).sorted().joined(separator:"; ")
        return "Organization \(id.uuidString.prefix(8)): \(issues.isEmpty ? "some sections remain pending" : issues). \(progress.operations.count) supported section parts saved. Retry remaining sections."
    }
}
