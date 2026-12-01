import Foundation
import Observation
import SwiftData

@MainActor @Observable final class HWMTAnalysis {
    static let thresholdKey = "hwmt-user-word-threshold"
    static let enabledKey = "hwmt-analysis-enabled"
    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    private(set) var status = "Waiting for new conversation evidence"
    private(set) var isRunning = false
    private(set) var isTransferring = false
    private var container: ModelContainer?
    private var scope: () -> String? = { nil }
    private var permit: () -> String? = { nil }
    private var activity: () -> Bool = { false }
    private var sources: () throws -> [TurnSession] = { [] }
    private let diagnostics: AppDiagnostics
    private let defaults: UserDefaults
    private let analyze: (HWMT.Job) async throws -> HWMT.Answer
    private let save: (ModelContext) throws -> Void
    private var rerunRequested = false
    private var requestedAt: Date?
    private var configuration = UUID()
    init(defaults: UserDefaults = .standard, analyze: ((HWMT.Job) async throws -> HWMT.Answer)? = nil,
         save: @escaping (ModelContext) throws -> Void = { try $0.save() }, diagnostics:AppDiagnostics = .shared) {
        self.diagnostics=diagnostics
        self.defaults = defaults; self.save = save
        if let old=defaults.object(forKey:Self.thresholdKey) as? Int, old<1200 { defaults.set(1200,forKey:Self.thresholdKey) }
        self.analyze = analyze ?? { job in
            guard let key = try AIRequestGateway.credential(), !key.isEmpty else { throw JournalRecordingError.message("The signed-in AI service is unavailable. Saved work is kept.") }
            return try await HWMTRequest.analyze(job, apiKey: key)
        }
    }
    func configure(container: ModelContainer, scope: @escaping () -> String?, permit: @escaping () -> String?, sources: @escaping () throws -> [TurnSession], activity: @escaping () -> Bool = { false }) {
        self.container = container; self.scope = scope; self.permit = permit; self.sources = sources; self.activity=activity; configuration = UUID()
    }
    private func state(_ finding: AIFinding, owner: String) throws -> HWMT.State {
        if let data = finding.hwmtState {
            let value = try JSONDecoder().decode(HWMT.State.self, from: data)
            guard value.version == 1, value.owner == owner else { throw HWMT.Failure.owner }
            return value
        }
        return .init(owner: owner, legacy: .init(health: finding.health, wealth: finding.wealth, mood: finding.mood, time: finding.time, connection: finding.connection))
    }
    private func persist(_ value: HWMT.State, finding: AIFinding, context: ModelContext, at: Date) throws {
        let result = value.payload
        let previous = try finding.hwmtState.map { try JSONDecoder().decode(HWMT.State.self,from:$0) }
        if previous == value, finding.health == result.health, finding.wealth == result.wealth,
           finding.mood == result.mood, finding.time == result.time, finding.connection == result.connection {
            if context.hasChanges { do { try save(context) } catch { context.rollback(); throw error } }
            return
        }
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        finding.hwmtState = try encoder.encode(value)
        finding.health = result.health; finding.wealth = result.wealth; finding.mood = result.mood; finding.time = result.time; finding.connection = result.connection
        finding.createdAt = at
        do { try save(context) } catch { context.rollback(); throw error }
    }
    /// One bounded paid job per pump. Retries reuse its persisted identity; inference billing is not exactly-once.
    func pump(now: Date = .now, explicitRetry: Bool = false) async {
        guard !isTransferring else { return }
        if isRunning { rerunRequested=true; requestedAt=now; return }
        guard defaults.object(forKey: Self.enabledKey) as? Bool ?? true,
              let container, let owner = scope(), let authorization = permit() else { return }
        guard owner.hasPrefix("account:"), UUID(uuidString:String(owner.dropFirst(8))) != nil else {
            status="HWMT waits for a verified journal account · conversations stay saved locally";return
        }
        do {
            guard defaults.bool(forKey: "hwmt.backendKnown." + owner) else {
                status = "Checking server analysis ownership · saved conversations kept"; return
            }
            if defaults.bool(forKey: "hwmt.backendManaged." + owner) {
                status = "HWMT runs on the server at your selected time or word threshold"; return
            }
        }
        isRunning = true
        defer {
            isRunning=false
            if rerunRequested {
                let next=requestedAt ?? now;rerunRequested=false;requestedAt=nil
                if !Task.isCancelled { Task { [weak self] in await self?.pump(now:next) } }
            }
        }
        let generation = configuration
        do {
            let raw = try sources()
            let waitsForEnd=activity() || raw.contains { $0.state == "capturing" }
            let c = ModelContext(container); c.autosaveEnabled = false
            let all = try c.fetch(FetchDescriptor<AIFinding>())
            let snapshots = raw
            // New analysis is server-owned. Only retained local jobs/replacements may drain here.
            let days = Set(all.filter { $0.hwmtState != nil }.map(\.dayKey)).sorted()
            var waitingReview = false
            for day in days {
                guard DateKeys.isValidDayKey(day), scope() == owner, permit() == authorization else { throw HWMT.Failure.owner }
                guard let finding = all.first(where: { $0.dayKey == day }) else { continue }
                let existing: AIFinding? = finding
                var value = try state(finding, owner: owner)
                let retainedIDs = Set(value.enrolledSessions).union(value.batches.flatMap(\.sourceRanges).map(\.sessionID))
                    .union(value.pending?.excerpts.map { $0.source.sessionID } ?? [])
                    .union(value.replacementTarget?.map(\.sessionID) ?? [])
                    .union(value.continuationTarget?.map(\.sessionID) ?? [])
                let daySources = snapshots.filter { $0.dayKey == day && retainedIDs.contains($0.conversationID) }
                guard daySources.contains(where: { $0.turns.contains { $0.speaker == "user" && HWMT.words($0.text)>0 } }) else { continue }
                if daySources.contains(where: { $0.integrityWarning != nil }) { waitingReview = true; continue }
                let active = value.batches.filter { $0.epoch == value.epoch }.flatMap(\.sourceRanges)
                if !HWMT.valid(active + (value.pending?.excerpts.map(\.source) ?? []) + (value.replacementTarget ?? []) + (value.continuationTarget ?? []), sessions: daySources) {
                    value.reviewRequired = true; value.warning = HWMT.Failure.sourceChanged.localizedDescription
                    if existing == nil { c.insert(finding) }
                    try persist(value, finding: finding, context: c, at: now)
                }
                if value.reviewRequired { waitingReview = true; continue }
                if waitsForEnd {
                    // Persist enrolment only. No paid job, threshold dispatch or source consumption while Talk is active.
                    if existing == nil { c.insert(finding) }
                    try persist(value,finding:finding,context:c,at:now)
                    continue
                }
                let threshold = max(1200, min(20000, defaults.object(forKey: Self.thresholdKey) as? Int ?? 1200))
                if value.pending == nil {
                    value.pending = try HWMT.next(sessions: daySources, state: value, threshold: threshold, now: now)
                    if value.pending?.continues == true { value.continuationTarget=value.pending?.goal }
                }
                guard var job = value.pending else {
                    // Enrol even a short session so restore can discover its unpaid day-end remainder.
                    if existing == nil { c.insert(finding) }
                    try persist(value, finding: finding, context: c, at: now)
                    continue
                }
                if let retry = job.retryAt, retry > now, !explicitRetry || !job.failed { continue }
                guard job.owner == owner, job.day == day, job.epoch == value.epoch else { throw HWMT.Failure.owner }
                job.attempts += 1; job.failed = false; job.retryAt = now.addingTimeInterval(max(90, min(1800, 30 * pow(2, Double(min(job.attempts-1, 6))))))
                value.pending = job; value.warning = nil
                if existing == nil { c.insert(finding) }
                try persist(value, finding: finding, context: c, at: now) // Must precede network dispatch.
                guard !activity(), scope() == owner, permit() == authorization, generation == configuration,
                      defaults.object(forKey: Self.enabledKey) as? Bool ?? true else { throw HWMT.Failure.owner }
                status = "Analyzing \(job.userWords) new user words for \(day)…"
                let trace=diagnostics.context(),began=ProcessInfo.processInfo.systemUptime
                let sessions=Set(job.excerpts.compactMap{UUID(uuidString:$0.source.sessionID)})
                for id in sessions {diagnostics.record(.hwmtStarted,context:trace?.linked(to:id),count:job.attempts)}
                do {
                    let answer = try await analyze(job)
                    try Task.checkCancellation()
                    guard scope() == owner, permit() == authorization, generation == configuration,
                          defaults.object(forKey: Self.enabledKey) as? Bool ?? true else { throw HWMT.Failure.owner }
                    let fresh = try sources().filter { $0.dayKey == day }
                    guard HWMT.valid(job.excerpts.map(\.source), sessions: fresh) else { throw HWMT.Failure.sourceChanged }
                    // Reload after await; do not overwrite another local writer's reviewed source/receipt.
                    let commitContext = ModelContext(container); commitContext.autosaveEnabled = false
                    guard let stored = try commitContext.fetch(FetchDescriptor<AIFinding>()).first(where: { $0.dayKey == day }) else { throw HWMT.Failure.held }
                    var committed = try state(stored, owner: owner)
                    guard committed.pending?.id == job.id, committed.pending?.attempts == job.attempts, committed.epoch == job.epoch, !committed.reviewRequired else { throw HWMT.Failure.sourceChanged }
                    let batch = try HWMT.commit(answer, job: job, now: now)
                    if !committed.batches.contains(where: { $0.id == batch.id }) { committed.batches.append(batch) }
                    committed.pending = nil; committed.warning = nil
                    if let goal=committed.continuationTarget {
                        let done=try HWMT.coverage(committed)
                        if goal.allSatisfy({done[$0.slot,default:0] >= $0.endUTF8}) { committed.continuationTarget=nil }
                    }
                    if try HWMT.replacementFinished(committed) { committed.displayEpoch = committed.epoch; committed.replacementTarget = nil }
                    try persist(committed, finding: stored, context: commitContext, at: now)
                    if committed.continuationTarget != nil { rerunRequested=true;requestedAt=now }
                    for id in sessions {diagnostics.record(.hwmtSaved,context:trace?.linked(to:id),elapsed:ProcessInfo.processInfo.systemUptime-began)}
                    status = "HWMT checkpoint saved · \(job.userWords) user words"
                    return
                } catch {
                    for id in sessions {diagnostics.record(.hwmtFailed,context:trace?.linked(to:id),failure:.category(error),elapsed:ProcessInfo.processInfo.systemUptime-began)}
                    if scope() == owner, permit() == authorization, generation == configuration {
                        let failedContext = ModelContext(container); failedContext.autosaveEnabled = false
                        if let f = try failedContext.fetch(FetchDescriptor<AIFinding>()).first(where: { $0.dayKey == day }) {
                            var retained = try state(f, owner: owner)
                            if retained.pending?.id == job.id {
                                retained.pending?.failed = true
                                retained.warning = "HWMT pending; saved conversations and earlier findings are kept. Retry is available in AI usage."
                                if case HWMT.Failure.sourceChanged = error { retained.reviewRequired = true; retained.warning = HWMT.Failure.sourceChanged.localizedDescription }
                                try persist(retained, finding: f, context: failedContext, at: now)
                            }
                        }
                    }
                    throw error
                }
            }
            status = waitsForEnd ? "HWMT waits until the conversation actually ends" : waitingReview ? "HWMT source review needed · earlier findings kept" : "Waiting for new user words or local day-end"
        } catch { status = "HWMT pending · \(error.localizedDescription)" }
    }
    func handoverSources() throws -> [CloudRecordContracts.AnalysisHandoverSource] {
        guard let container, let owner = scope() else { throw HWMT.Failure.held }
        guard try !hasRetainedWork() else { throw HWMT.Failure.held }
        let context = ModelContext(container), snapshots = try sources()
        var ids = Set<String>()
        for finding in try context.fetch(FetchDescriptor<AIFinding>()) where finding.hwmtState != nil {
            let value = try state(finding, owner: owner)
            if !value.batches.isEmpty { ids.formUnion(value.enrolledSessions); ids.formUnion(value.batches.flatMap(\.sourceRanges).map(\.sessionID)) }
        }
        return try ids.sorted().map { id in
            guard let source = snapshots.first(where: { $0.conversationID == id }), source.state != "capturing" else { throw HWMT.Failure.held }
            return .init(session_id: id.lowercased(), source_revision: source.revision, day_key: source.dayKey)
        }
    }

    func beginHandover() throws {
        guard !isRunning, !isTransferring, try !hasRetainedWork() else { throw HWMT.Failure.held }
        isTransferring = true; configuration = UUID()
    }
    func endHandover() { isTransferring = false; configuration = UUID() }

    /// A server handover must account for retained jobs and short, enrolled cohorts on every date.
    func hasRetainedWork(now: Date = .now) throws -> Bool {
        guard let container, let owner = scope() else { return false }
        let context = ModelContext(container)
        let snapshots = try sources()
        for finding in try context.fetch(FetchDescriptor<AIFinding>()) where finding.hwmtState != nil {
            let value = try state(finding, owner: owner)
            if value.pending != nil || value.continuationTarget != nil || value.replacementTarget != nil || value.reviewRequired || value.heldJobs.contains(where: { $0.epoch >= value.displayEpoch }) { return true }
            let ids = Set(value.enrolledSessions).union(value.batches.flatMap(\.sourceRanges).map(\.sessionID))
            guard !ids.isEmpty else { continue }
            let retained = snapshots.filter { $0.dayKey == finding.dayKey && ids.contains($0.conversationID) }
            if Set(retained.map(\.conversationID)) != ids || retained.contains(where: { $0.state == "capturing" }) { return true }
            let active = value.batches.filter { $0.epoch == value.displayEpoch }.flatMap(\.sourceRanges)
            if !HWMT.valid(active, sessions: retained) { return true }
            // Day-end eligibility detects short remainders without issuing or persisting a request.
            if try HWMT.next(sessions: retained, state: value, threshold: 1200, now: now.addingTimeInterval(3 * 86400)) != nil { return true }
        }
        return false
    }

    /// Explicit paid source replacement keeps the old displayed generation until all reviewed source ranges finish.
    func reviewChangedSource(day: String, now: Date = .now) throws {
        guard !isRunning, !isTransferring, let container, let owner = scope(), permit() != nil,
              defaults.bool(forKey: "hwmt.backendKnown." + owner), !defaults.bool(forKey: "hwmt.backendManaged." + owner) else { throw HWMT.Failure.held }
        let daySources = try sources().filter { $0.dayKey == day }
        guard !daySources.isEmpty, daySources.allSatisfy({ $0.state != "capturing" }) else { throw HWMT.Failure.held }
        let c = ModelContext(container); c.autosaveEnabled = false
        guard let finding = try c.fetch(FetchDescriptor<AIFinding>()).first(where: { $0.dayKey == day }) else { throw HWMT.Failure.held }
        var value = try state(finding, owner: owner)
        guard value.reviewRequired else { throw HWMT.Failure.held }
        if let job = value.pending { value.heldJobs.append(job) }
        value.pending = nil; value.continuationTarget=nil; value.epoch += 1; value.reviewRequired = false
        value.replacementTarget = HWMT.target(sessions: daySources)
        value.warning = "Reviewed replacement queued; previous findings stay visible until the replacement finishes."
        try persist(value, finding: finding, context: c, at: now)
    }
}
