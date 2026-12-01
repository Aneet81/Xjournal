import Foundation

/// Independent of the media receive loop; a failed control lease interrupts, never recreates, Talk.
@MainActor final class LiveCallLease {
    private let pulse: (Bool) async throws -> Bool
    private let validate: () throws -> Void
    private let pause: () async throws -> Void
    private let retryPause: () async throws -> Void
    private let failed: () -> Void
    private var stopped = false
    private var task: Task<Void, Never>?
    init(pulse: @escaping (Bool) async throws -> Bool, validate: @escaping () throws -> Void,
         pause: @escaping () async throws -> Void = { try await Task.sleep(for: .seconds(15)) },
         retryPause: @escaping () async throws -> Void = { try await Task.sleep(for: .seconds(5)) },
         failed: @escaping () -> Void) {
        self.pulse = pulse; self.validate = validate; self.pause = pause; self.retryPause = retryPause; self.failed = failed
    }
    func start() {
        guard !stopped, task == nil else { return }
        task = Task { [weak self] in
            guard let self else { return }
            var failures = 0
            while !Task.isCancelled {
                do { try validate() } catch { if !Task.isCancelled { failed() }; return }
                do {
                    guard try await pulse(false) else { if !Task.isCancelled { failed() }; return }
                    failures = 0
                    try validate(); try await pause()
                } catch {
                    if Task.isCancelled { return }
                    failures += 1
                    if failures >= 3 { failed(); return }
                    do { try await retryPause() } catch { return }
                }
            }
        }
    }
    func stop() {
        guard !stopped else { return }; stopped = true
        task?.cancel(); task = nil
        guard (try? validate()) != nil else { return }
        let pulse = pulse
        Task { do { _ = try await pulse(true) } catch { /* Server authority/lease still fences closure. */ } }
    }
}
