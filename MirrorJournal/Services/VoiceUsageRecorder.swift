import Foundation

/// Optional telemetry must not hold the socket receive loop behind disk I/O.
/// One worker and one coalesced observation per session; terminal accounting follows all accepted usage.
@MainActor final class VoiceUsageRecorder {
    private struct Observation { let seconds: Double; let elapsed: Double; let final: Bool; let at: Date }
    private struct Ending { let outcome: AIUsageLedger.Outcome; let elapsed: Double; let at: Date }
    let id: UUID
    private let ledger: AIUsageLedger
    private var pending: Observation?
    private var ending: Ending?
    private var worker: Task<Void, Never>?
    private var latest: Observation?
    private var closed = false
    var pendingObservationCount: Int { pending == nil ? 0 : 1 }
    var hasPendingFinish: Bool { ending != nil }

    init(ledger: AIUsageLedger, id: UUID) { self.ledger = ledger; self.id = id }
    func observe(seconds: Double?, elapsed: Double, final: Bool = false, at: Date = .now) {
        guard !closed, let seconds, seconds.isFinite, seconds >= 0, seconds <= 1_000_000_000_000,
              seconds >= (latest?.seconds ?? -1),
              seconds > (latest?.seconds ?? -1) || (final && latest?.final != true) else { return }
        let duration = elapsed.isFinite ? max(latest?.elapsed ?? 0, max(0, elapsed)) : (latest?.elapsed ?? 0)
        let observation = Observation(seconds: seconds, elapsed: duration, final: final, at: at)
        latest = observation; pending = observation
        schedule()
    }
    func finish(outcome: AIUsageLedger.Outcome, elapsed: Double, at: Date = .now) {
        guard !closed, outcome != .inFlight else { return }
        closed = true; ending = Ending(outcome: outcome, elapsed: elapsed, at: at)
        schedule()
    }
    private func schedule() {
        guard worker == nil else { return }
        worker = Task { [self] in
            while true {
                if let observation = pending {
                    pending = nil
                    await ledger.observeVoice(id, seconds: observation.seconds, elapsed: observation.elapsed,
                                              final: observation.final, at: observation.at)
                } else if let ending {
                    self.ending = nil
                    await ledger.finish(id, outcome: ending.outcome, elapsed: ending.elapsed, at: ending.at)
                    break
                } else { break }
            }
            worker = nil
        }
    }
    /// Explicit synchronization for tests/diagnostics; never awaited by audio/event handling.
    func flush() async { while let worker { await worker.value } }
}
