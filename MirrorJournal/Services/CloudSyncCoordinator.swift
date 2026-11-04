import Foundation
import Observation
import SwiftData

/// One queue for foreground and background requests. Each receipt acknowledges
/// an immutable snapshot, never changes made while that snapshot was in flight.
@MainActor
@Observable
final class CloudSyncCoordinator {
    private(set) var isSyncing = false
    private(set) var status = "Checking cloud backup…"
    private(set) var canRetry = false
    private var rerunRequested = false
    private let send: (JournalSyncPayload, CloudSyncConfiguration) async throws -> CloudSyncReceipt
    private let configuration: () throws -> CloudSyncConfiguration?
    private let isPaused: () -> Bool

    init(configuration: @escaping () throws -> CloudSyncConfiguration? = KeychainStore.readCloudSync,
         isPaused: @escaping () -> Bool = { SheetsSyncPolicy.isPaused },
         send: @escaping (JournalSyncPayload, CloudSyncConfiguration) async throws -> CloudSyncReceipt = {
             try await CloudSyncService.sync($0, configuration: $1)
         }) {
        self.configuration = configuration
        self.isPaused = isPaused
        self.send = send
    }

    func refresh(_ context: ModelContext) {
        guard !isSyncing else { return }
        guard !showPaused() else { return }
        do {
            guard try configuration() != nil else {
                status = "Cloud backup is not configured"
                canRetry = false
                return
            }
            let entries = try context.fetch(FetchDescriptor<DailyEntry>())
            let count = entries.filter(\.needsCloudSync).count
            canRetry = count > 0
            if count > 0 {
                status = "\(count) date(s) waiting to sync"
            } else if let last = entries.compactMap(\.lastCloudSyncAt).max() {
                status = "Last synced \(last.formatted(date: .abbreviated, time: .shortened))"
            } else {
                status = "Cloud configured · no entries synced yet"
            }
        } catch {
            status = "Cloud status unavailable: \(error.localizedDescription)"
            canRetry = true
        }
    }

    @discardableResult
    func syncPending(in container: ModelContainer, persistence: JournalPersistence) async -> Bool {
        await syncPending(container.mainContext, persistence: persistence)
    }

    @discardableResult
    func syncPending(_ context: ModelContext, persistence: JournalPersistence) async -> Bool {
        guard !showPaused() else { return false }
        guard !isSyncing else {
            rerunRequested = true
            return false
        }
        isSyncing = true
        defer { isSyncing = false }
        do {
            guard let configuration = try configuration() else {
                status = "Cloud backup is not configured"
                canRetry = false
                return false
            }
            repeat {
                rerunRequested = false
                // Do not report cloud success for edits that failed to save locally.
                guard persistence.save(context) else {
                    status = "Local save failed · cloud sync paused"
                    canRetry = true
                    return false
                }
                let pending = try context.fetch(FetchDescriptor<DailyEntry>()).filter(\.needsCloudSync)
                for entry in pending {
                    guard !showPaused() else { return false }
                    try Task.checkCancellation()
                    status = "Syncing to Google Sheet…"
                    let payload = JournalSyncPayload(entry: entry, token: configuration.token)
                    let receipt = try await send(payload, configuration)
                    guard receipt.date == payload.date else { throw CloudSyncError.invalidReceipt }
                    entry.lastCloudSyncAt = .now
                    entry.needsCloudSync = JournalSyncPayload(entry: entry, token: configuration.token) != payload
                    guard persistence.save(context) else {
                        entry.needsCloudSync = true
                        status = "Cloud received entry · local confirmation could not be saved"
                        canRetry = true
                        return false
                    }
                }
            } while rerunRequested && !Task.isCancelled
            isSyncing = false
            refresh(context)
            return !canRetry
        } catch {
            if showPaused() { return false }
            status = "Sync failed: \(error.localizedDescription)"
            canRetry = true
            return false
        }
    }
    private func showPaused() -> Bool {
        guard isPaused() else { return false }
        status = "Google Sheets sync paused"
        canRetry = false
        return true
    }

}
