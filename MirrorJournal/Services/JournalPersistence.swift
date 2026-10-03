import Observation
import SwiftData

@MainActor
@Observable
final class JournalPersistence {
    private(set) var errorMessage: String?

    @discardableResult
    func save(_ context: ModelContext) -> Bool {
        save { try context.save() }
    }

    @discardableResult
    func save(operation: () throws -> Void) -> Bool {
        do {
            try operation()
            errorMessage = nil
            return true
        } catch {
            errorMessage = "Your latest changes have not been saved. Keep the app open and retry. \(error.localizedDescription)"
            return false
        }
    }
}
