import Foundation

/// Owns lifecycle admission. A cancelled caller releases only its wait; no waiters cancels setup.
@MainActor
final class WorkflowExecution {
    private var initialized = false
    private var initialization: Task<Void, Never>?
    private var initializationID: UUID?
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var busy = false

    func initialize(_ operation: @escaping @MainActor () async -> Bool) async {
        guard !initialized, !Task.isCancelled else { return }
        let waiter = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(); return }
                waiters[waiter] = continuation
                guard initialization == nil else { return }
                let id = UUID(); initializationID = id
                initialization = Task { @MainActor in
                    let ready = await operation()
                    guard self.initializationID == id else { return }
                    self.initialized = ready && !Task.isCancelled
                    self.initialization = nil; self.initializationID = nil
                    let waiting = self.waiters; self.waiters.removeAll()
                    waiting.values.forEach { $0.resume() }
                }
            }
        } onCancel: {
            Task { @MainActor in
                self.waiters.removeValue(forKey: waiter)?.resume()
                if self.waiters.isEmpty, self.initialization != nil {
                    self.initialization?.cancel()
                    self.initialization = nil; self.initializationID = nil
                }
            }
        }
    }

    /// Coalesce overlapping maintenance; the existing periodic pass supplies the next opportunity.
    func perform(_ operation: @MainActor () async -> Void) async {
        guard !busy, !Task.isCancelled else { return }
        busy = true
        defer { busy = false }
        await operation()
    }
}

struct JournalRuntimeMode {
    let isPreview: Bool
    let isSynthetic: Bool
    init(environment: [String: String]) {
        isPreview = environment["JOURNAL_LOCK_SCREEN_PREVIEW"] == "1"
        isSynthetic = environment["JOURNAL_UI_TEST_ID"] != nil
    }
}
