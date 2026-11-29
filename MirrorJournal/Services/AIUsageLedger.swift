import Foundation
import CoreFoundation
import CryptoKit

/// Fixed labels and numeric fields only. Never serialize a provider body, error message or prompt.
actor AIUsageLedger {
    enum Operation: String, Codable, CaseIterable { case voice, organization, reflection, dayMemoryEvidence, legacyOrganization }
    enum Model: String, Codable, Hashable { case live = "gpt-live-1", mini = "gpt-4o-mini", reflection = "gpt-5-mini", luna = "gpt-6-luna" }
    enum Outcome: String, Codable { case inFlight, completed, incomplete, refused, failed, httpError, transportError, invalidResponse, cancelled, interrupted }
    struct Tokens: Codable, Equatable, Hashable {
        var input: Int?, output: Int?, total: Int?, cachedInput: Int?, reasoningOutput: Int?
        /// Nil means unreported. Union compatible fields; never add duplicate response counters.
        static func merge(_ reports: [Self]) -> (tokens: Self?, conflict: Bool) {
            var result = Self(input: nil, output: nil, total: nil, cachedInput: nil, reasoningOutput: nil)
            let fields: [WritableKeyPath<Self, Int?>] = [\.input, \.output, \.total, \.cachedInput, \.reasoningOutput]
            for field in fields {
                let known = Set(reports.compactMap { $0[keyPath: field] })
                guard known.count <= 1 else { return (nil, true) }
                result[keyPath: field] = known.first
            }
            // Complementary reports can contradict each other across fields too.
            if let input = result.input, let cached = result.cachedInput, cached > input { return (nil, true) }
            if let output = result.output, let reasoning = result.reasoningOutput, reasoning > output { return (nil, true) }
            if let input = result.input, let output = result.output, let total = result.total, total != input + output { return (nil, true) }
            return (reports.isEmpty ? nil : result, false)
        }
        static func read(_ object: [String: Any]?) -> Self? {
            guard let object else { return nil }
            func count(_ value: Any?) -> Int? {
                guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
                let n = number.doubleValue
                guard n.isFinite, n >= 0, n <= 1_000_000_000_000, n.rounded() == n else { return nil }
                return Int(n)
            }
            var result = Self(input: count(object["input_tokens"]), output: count(object["output_tokens"]), total: count(object["total_tokens"]),
                cachedInput: count((object["input_tokens_details"] as? [String: Any])?["cached_tokens"]),
                reasoningOutput: count((object["output_tokens_details"] as? [String: Any])?["reasoning_tokens"]))
            if let input = result.input, let cached = result.cachedInput, cached > input { result.cachedInput = nil }
            if let output = result.output, let reasoning = result.reasoningOutput, reasoning > output { result.reasoningOutput = nil }
            if let input = result.input, let output = result.output, let total = result.total, total != input + output { result.total = nil }
            return [result.input, result.output, result.total, result.cachedInput, result.reasoningOutput].allSatisfy { $0 == nil } ? nil : result
        }
    }
    struct Record: Codable, Identifiable, Equatable {
        let id: UUID
        let operation: Operation
        let model: Model
        let startedAt: Date
        var lastObservedAt: Date
        var endedAt: Date?
        var outcome: Outcome = .inFlight
        var observedDuration: Double = 0
        var durationIsFinal = false
        var reportedVoiceSeconds: Double?
        var voiceUsageIsFinal = false
        var tokens: Tokens?
        var httpStatus: Int?
        var receiptHash: String?
        var usageIncomplete: Bool {
            operation == .voice ? (reportedVoiceSeconds == nil || !voiceUsageIsFinal) : tokens?.input == nil || tokens?.output == nil
        }
    }
    struct Snapshot {
        let records: [Record]
        let warning: String?
        var reportedVoiceSeconds: Double { records.compactMap(\.reportedVoiceSeconds).reduce(0, +) }
        private var tokenGroups: [[Record]] {
            Array(Dictionary(grouping: records.filter { $0.operation != .voice }, by: { $0.receiptHash.map { "receipt:" + $0 } ?? "attempt:" + $0.id.uuidString }).values)
        }
        private var mergedGroups: [(tokens: Tokens?, conflict: Bool)] {
            tokenGroups.map { group in
                guard Set(group.map(\.model)).count == 1 else { return (nil, true) }
                return Tokens.merge(group.compactMap(\.tokens))
            }
        }
        var conflictingReceipts: Int { mergedGroups.filter(\.conflict).count }
        private var accounted: [Tokens] { mergedGroups.filter { !$0.conflict }.compactMap(\.tokens) }
        var inputTokens: Int { accounted.compactMap(\.input).reduce(0, +) }
        var outputTokens: Int { accounted.compactMap(\.output).reduce(0, +) }
        var cachedInputTokens: Int { accounted.compactMap(\.cachedInput).reduce(0, +) }
        var reasoningOutputTokens: Int { accounted.compactMap(\.reasoningOutput).reduce(0, +) }
        var incompleteCount: Int { records.filter(\.usageIncomplete).count }
    }
    private struct Archive: Codable { let version: Int; let records: [Record] }
    static let shared = AIUsageLedger()
    let url: URL
    private var records: [Record] = []
    private var warning: String?
    private var loadFailed = false
    private let beforeWrite: (@Sendable () -> Void)?
    private var lastVoiceCheckpoint: [UUID: Double] = [:]

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "AIUsage", directoryHint: .isDirectory),
         testID: String? = ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"],
         beforeWrite: (@Sendable () -> Void)? = nil) {
        self.beforeWrite = beforeWrite
        #if DEBUG
        // Match the synthetic app-host namespace; never mix mocked attempts with normal usage.
        // Explicit fixture directories remain exactly as supplied.
        let standard = URL.applicationSupportDirectory.appending(path: "AIUsage", directoryHint: .isDirectory)
        let directory = directory == standard ? (testID.map { directory.appending(path: "UITests/" + $0) } ?? directory) : directory
        #endif
        url = directory.appending(path: "usage.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let archive = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: url))
            guard archive.version == 1, Set(archive.records.map(\.id)).count == archive.records.count else { throw CocoaError(.fileReadCorruptFile) }
            records = archive.records
        } catch {
            loadFailed = true; warning = "Usage history could not be opened. Existing file is preserved; totals are incomplete."
            return
        }
        var recovered = false
        for i in records.indices where records[i].outcome == .inFlight {
            records[i].outcome = .interrupted // End time and final usage are unknown; do not count app-off time.
            records[i].durationIsFinal = false; recovered = true
        }
        if recovered {
            do { try Self.write(records, to: url) }
            catch { warning = "Interrupted usage could not be checkpointed. Totals may be incomplete." }
        }
    }
    private static func write(_ records: [Record], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(Archive(version: 1, records: records)).write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }
    private func save() {
        guard !loadFailed else { return }
        beforeWrite?() // Optional deterministic slow-storage test seam; nil in production.
        do { try Self.write(records, to: url); warning = nil }
        catch { warning = "Usage history could not be saved. Totals may be incomplete; AI and journal saving continue independently." }
    }
    func snapshot() -> Snapshot { .init(records: records, warning: warning) }
    @discardableResult func begin(_ operation: Operation, model: Model, at: Date = .now) -> UUID {
        let id = UUID()
        records.append(.init(id: id, operation: operation, model: model, startedAt: at, lastObservedAt: at))
        save(); return id
    }
    func observeVoice(_ id: UUID, seconds: Double?, elapsed: Double, final: Bool = false, at: Date = .now) {
        guard let i = records.firstIndex(where: { $0.id == id }), records[i].operation == .voice, records[i].outcome == .inFlight else { return }
        guard let seconds, seconds.isFinite, seconds >= 0, seconds <= 1_000_000_000_000,
              seconds >= (records[i].reportedVoiceSeconds ?? -1),
              seconds > (records[i].reportedVoiceSeconds ?? -1) || (final && !records[i].voiceUsageIsFinal) else { return }
        records[i].reportedVoiceSeconds = seconds
        records[i].voiceUsageIsFinal = final
        if elapsed.isFinite { records[i].observedDuration = max(records[i].observedDuration, max(0, elapsed)) }
        records[i].lastObservedAt = at
        // Keep counters in memory immediately; checkpoint at most every five observed seconds.
        if final || lastVoiceCheckpoint[id] == nil || records[i].observedDuration - (lastVoiceCheckpoint[id] ?? 0) >= 5 {
            lastVoiceCheckpoint[id] = records[i].observedDuration; save()
        }
    }
    func finish(_ id: UUID, outcome: Outcome, elapsed: Double, tokens: Tokens? = nil, httpStatus: Int? = nil, receiptHash: String? = nil, at: Date = .now) {
        guard outcome != .inFlight, let i = records.firstIndex(where: { $0.id == id }), records[i].outcome == .inFlight else { return }
        lastVoiceCheckpoint.removeValue(forKey: id)
        records[i].outcome = outcome; records[i].endedAt = at; records[i].lastObservedAt = at
        if elapsed.isFinite { records[i].observedDuration = max(records[i].observedDuration, max(0, elapsed)) }
        records[i].durationIsFinal = true; records[i].tokens = tokens
        records[i].receiptHash = receiptHash.flatMap { hash in hash.count == 64 && hash.allSatisfy { "0123456789abcdef".contains($0) } ? hash : nil }
        records[i].httpStatus = httpStatus.flatMap { (100...599).contains($0) ? $0 : nil }
        save()
    }
}

/// Test-scoped injection preserves the existing request APIs and the normal shared on-phone ledger.
enum AIUsageContext {
    @TaskLocal static var ledger: AIUsageLedger = .shared
    typealias Route = @MainActor @Sendable (URLRequest, String) async throws -> (URLRequest, AIRequestGateway?, AIRequestGateway.Lease?)
    @TaskLocal static var route: Route?
    @TaskLocal static var requestID: String?
}

/// Accounts for one explicit URLSession request; never retries or changes its request/response.
enum AIUsageTransport {
    static func data(for request: URLRequest, operation: AIUsageLedger.Operation, model: AIUsageLedger.Model,
                     session: URLSession = .shared, ledger: AIUsageLedger = AIUsageContext.ledger,
                     talkGateway: AIRequestGateway? = nil) async throws -> (Data, URLResponse) {
        let consent = await AISharingConsent.current()
        let permission = try await consent.requirePermission()
        let start = ProcessInfo.processInfo.systemUptime
        let id = await ledger.begin(operation, model: model)
        var finalized = false
        do {
            try Task.checkCancellation()
            let (routed, gateway, lease): (URLRequest, AIRequestGateway?, AIRequestGateway.Lease?)
            if let talkGateway {
                let prepared = try await talkGateway.prepareTalkOrganization(request)
                (routed, gateway, lease) = (prepared.request, talkGateway, prepared)
            } else if let route = AIUsageContext.route {
                (routed, gateway, lease) = try await route(request, operation.rawValue)
            } else {
                (routed, gateway, lease) = try await AIRequestGateway.prepare(request, operation: operation.rawValue)
            }
            try await consent.validate(permission)
            let data: Data, response: URLResponse
            if let gateway, let lease { (data, response) = try await gateway.data(for: lease, session: session, permission: { try consent.validate(permission) }) }
            else { (data, response) = try await consent.data(for: routed, permission: permission, session: session) }
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let tokens = AIUsageLedger.Tokens.read(object?["usage"] as? [String: Any])
            let status = (response as? HTTPURLResponse)?.statusCode
            let outcome: AIUsageLedger.Outcome
            if let status, !(200..<300).contains(status) { outcome = .httpError }
            else if status == nil || object == nil { outcome = .invalidResponse }
            else if ["incomplete", "queued", "in_progress"].contains(object?["status"] as? String ?? "") { outcome = .incomplete }
            else if object?["status"] as? String == "cancelled" { outcome = .cancelled }
            else if object?["status"] as? String == "failed" { outcome = .failed }
            else if ((object?["output"] as? [[String: Any]]) ?? []).flatMap({ $0["content"] as? [[String: Any]] ?? [] }).contains(where: { $0["type"] as? String == "refusal" }) { outcome = .refused }
            else if object?["status"] as? String == "completed" { outcome = .completed }
            else { outcome = .invalidResponse }
            let receiptHash = (object?["id"] as? String).flatMap { value in
                value.isEmpty || value.utf8.count > 256 ? nil : SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
            }
            if let gateway, let lease {
                do { try await gateway.validate(lease) }
                catch {
                    await ledger.finish(id, outcome: .cancelled, elapsed: ProcessInfo.processInfo.systemUptime - start, tokens: tokens, httpStatus: status, receiptHash: receiptHash)
                    finalized = true
                    throw error
                }
            }
            await ledger.finish(id, outcome: outcome, elapsed: ProcessInfo.processInfo.systemUptime - start, tokens: tokens, httpStatus: status, receiptHash: receiptHash)
            finalized = true
            // The ledger records the provider outcome; consumer delivery still requires the current scope.
            if let gateway, let lease { try await gateway.validate(lease) }
            try await consent.validate(permission)
            return (data, response)
        } catch {
            let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
            if !finalized { await ledger.finish(id, outcome: cancelled ? .cancelled : .transportError, elapsed: ProcessInfo.processInfo.systemUptime - start) }
            throw error
        }
    }
}
