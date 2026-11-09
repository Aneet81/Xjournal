#if DEBUG
import Foundation
import CryptoKit
import SwiftData

/// Operator-only correction of a proven old first-fill bug; never guesses from current text.
@MainActor enum ManualTimeEditRepair {
    struct Item: Codable {
        var owner: UUID
        var dayKey: String
        var wake: Bool
        var expectedUsedAt: Date
        var expectedValueSHA256: String
    }
    static func hash(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    @discardableResult static func apply(_ item: Item, owner: UUID?, context: ModelContext, now: Date = .now) throws -> Bool {
        guard owner == item.owner, DateEditPolicy.isEditable(dayKey: item.dayKey, now: now) else { throw SupabaseBackupError.invalidRecord }
        let key = item.dayKey
        guard let entry = try context.fetch(FetchDescriptor<DailyEntry>(predicate: #Predicate { $0.dayKey == key })).first else { throw SupabaseBackupError.invalidRecord }
        let stamp = item.wake ? entry.wakeEditedAt : entry.sleepEditedAt
        guard stamp != nil else { return false } // Idempotent replay does not unlock a later correction.
        guard stamp == item.expectedUsedAt, hash(item.wake ? entry.wakeUp : entry.bedtime) == item.expectedValueSHA256 else { throw SupabaseBackupError.conflict }
        let updated = entry.updatedAt, pending = entry.needsCloudSync
        if item.wake { entry.wakeEditedAt = nil } else { entry.sleepEditedAt = nil }
        entry.updatedAt = now; entry.needsCloudSync = true
        do { try context.save(); return true }
        catch {
            if item.wake { entry.wakeEditedAt = stamp } else { entry.sleepEditedAt = stamp }
            entry.updatedAt = updated; entry.needsCloudSync = pending; throw error
        }
    }
    static func importIfPresent(ownerScope: String?, context: ModelContext) throws -> Bool {
        let path = URL.cachesDirectory.appending(path: "ManualTimeEditRepair.json")
        guard FileManager.default.fileExists(atPath: path.path) else { return false }
        guard let scope = ownerScope, scope.hasPrefix("account:"), let owner = UUID(uuidString: String(scope.dropFirst(8))) else { throw SupabaseBackupError.differentOwner }
        let item = try JSONDecoder().decode(Item.self, from: Data(contentsOf: path))
        let changed = try apply(item, owner: owner, context: context)
        let archived = path.deletingLastPathComponent().appending(path: "ManualTimeEditRepair-" + UUID().uuidString + ".applied.json")
        try FileManager.default.moveItem(at: path, to: archived)
        return changed
    }
}
#endif
