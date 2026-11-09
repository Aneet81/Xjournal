import Foundation

struct VoiceLookupReply {
    var text: String
    var exactReading = false
}

@MainActor struct VoiceLookupRequest {
    let id: UUID
    let isCurrent: @MainActor () -> Bool
    func callAsFunction() -> Bool { isCurrent() }
}

/// A deadline releases conversational steering without awaiting a cancellation-insensitive loader.
@MainActor final class VoiceLookupDelivery {
    enum Stage { case failed(AppDiagnostics.Failure), timedOut }
    var onStage: ((Stage) -> Void)?
    private var token = UUID()
    var requestIdentity: UUID { token }
    private var work: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private(set) var isLoading = false
    private(set) var outcome = "idle"
    static let timeoutMessage = "Historical lookup timed out; no verified answer is available. Do not claim no records or invent facts. If still relevant, briefly offer to retry; otherwise follow the person and remain quiet if they asked to wait or finish."

    func cancel() {
        token = UUID(); work?.cancel(); deadline?.cancel()
        work = nil; deadline = nil; isLoading = false; outcome = "cancelled"
    }
    func begin(timeout: Duration = .seconds(15), scope: @escaping () -> String?,
               isActive: @escaping () -> Bool,
               load: @escaping (VoiceLookupRequest) async throws -> VoiceLookupReply,
               send: @escaping (VoiceLookupReply, VoiceLookupRequest) async throws -> Void) {
        cancel()
        let request = token, owner = scope()
        isLoading = true; outcome = "loading"
        @MainActor func valid() -> Bool { self.token == request && scope() == owner && isActive() && !Task.isCancelled }
        let origin = VoiceLookupRequest(id: request, isCurrent: valid)
        work = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.token == request {
                    self.isLoading = false; self.work = nil; self.deadline?.cancel(); self.deadline = nil
                }
            }
            do {
                let reply: VoiceLookupReply
                do {
                    guard origin() else { throw CancellationError() }
                    reply = try await load(origin)
                }
                catch is CancellationError {
                    if self.token == request { self.isLoading = false; self.outcome = "cancelled"; self.deadline?.cancel() }
                    return
                }
                catch { if origin() { self.onStage?(.failed(.category(error))) }; reply = .init(text: "Historical lookup failed. No verified answer is available; failure does not mean no records. Offer a retry only if still relevant; do not interrupt a new topic or goodbye.") }
                guard valid() else { return }
                try await send(reply, origin)
                guard valid() else { return }
                self.outcome = "delivered"
            } catch {
                guard valid() else { return }
                self.outcome = "unavailable"; self.onStage?(.failed(.category(error)))
            }
        }
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard let self, self.token == request, self.isLoading else { return }
            guard valid() else { self.cancel(); return }
            self.work?.cancel(); self.work = nil; self.isLoading = false; self.outcome = "timedOut"; self.onStage?(.timedOut)
            // Retire this request before sending the failure, so a late success cannot escape.
            self.token = UUID()
            let expired = self.token
            @MainActor func current() -> Bool { self.token == expired && scope() == owner && isActive() && !Task.isCancelled }
            let timeoutOrigin = VoiceLookupRequest(id: expired, isCurrent: current)
            do { if current() { try await send(.init(text: Self.timeoutMessage), timeoutOrigin) } } catch { }
        }
    }
}
