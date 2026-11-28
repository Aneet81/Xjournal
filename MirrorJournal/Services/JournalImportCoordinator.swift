import Foundation
import Observation
import SwiftData
import UserNotifications

/// Platform delivery is injectable so delayed permission/delivery can be checked without system prompts.
@MainActor
struct JournalImportNotifications {
    var request: () async throws -> Bool
    var add: (UNNotificationRequest) async throws -> Void
    var remove: ([String]) -> Void
    static var live: Self {
        .init(request: { try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) },
              add: { try await UNUserNotificationCenter.current().add($0) },
              remove: {
                  UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: $0)
                  UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: $0)
              })
    }
}

@MainActor @Observable
final class JournalImportCoordinator {
    private(set) var draft: JournalImportDraft?
    private(set) var problem: String?
    private(set) var notificationStatus: String?
    private(set) var isBusy = false
    private var container: ModelContainer?
    private var owner: () -> String? = { nil }
    private var disk: JournalImportDisk?
    private var task: Task<Void, Never>?
    private let reader = JournalDocumentReader()
    private var loadFailed = false
    private var operationID: UUID?
    private var bindingID = UUID()
    private let notifications: JournalImportNotifications
    init(notifications: JournalImportNotifications? = nil) { self.notifications = notifications ?? .live }
    var currentOwner: String? { owner() }
    var visible: Bool { draft?.owner == owner() && owner() != nil }
    var phase: JournalImportDraft.Phase { visible ? draft?.phase ?? .empty : .empty }
    var entries: [JournalImportDraft.Entry] { visible ? draft?.entries ?? [] : [] }
    var files: [JournalImportDraft.File] { visible ? draft?.files ?? [] : [] }
    var readyCount: Int { entries.filter { $0.included && JournalImportDates.valid($0.date) && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count }
    var canSave: Bool { visible && !isBusy && phase == .review && readyCount > 0 && !entries.contains { $0.included && (!JournalImportDates.valid($0.date) || $0.text.count > 50_000 || $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) } }
    var canChoose: Bool { owner() != nil && !isBusy && !loadFailed && phase != .complete }

    func configure(container: ModelContainer, owner: @escaping () -> String?) {
        self.container = container; self.owner = owner
    }
    func bind(root: URL? = nil, force: Bool = false) {
        guard force || draft?.owner != owner() || disk == nil else { return }
        bindingID = UUID()
        task?.cancel(); task = nil; operationID = nil; isBusy = false
        if let id = notificationID { notifications.remove([id]) }
        draft = nil; disk = nil; problem = nil; loadFailed = false; notificationStatus = nil
        guard let scope = owner() else { return }
        let store = root.map { JournalImportDisk(root: $0, owner: scope) } ?? JournalImportDisk(owner: scope)
        disk = store
        do {
            if var saved = try store.load(owner: scope) {
                // A stopped process cannot promise to continue reading while the app is closed.
                if saved.phase == .reading || saved.phase == .saving { saved.phase = .paused }
                for index in saved.files.indices where saved.files[index].state == .reading { saved.files[index].state = .waiting }
                if saved.phase != .complete && Date.now.timeIntervalSince(saved.updatedAt) > 7 * 86400 {
                    try store.discardTemporaryImport(); saved = JournalImportDraft(owner: scope)
                    problem = "An unfinished import expired after 7 days. Choose your original files again."
                }
                draft = saved
                if saved.phase == .complete { try store.removeCopies(saved.files) }
            } else {
                // A stopped copy may exist without its first durable draft. It has no recovery owner report.
                try store.discardTemporaryImport()
                draft = JournalImportDraft(owner: scope)
            }
        } catch { loadFailed = true; problem = "Your saved import could not be opened. Your journal is unchanged. Discard this import to start again." }
    }
    private func persist() throws {
        guard var value = draft, value.owner == owner(), let disk else { throw JournalDocumentError.message("Sign in to the account that started this import.") }
        value.updatedAt = .now
        try disk.save(value)
        draft = value
    }
    func choose(_ urls: [URL]) {
        guard canChoose, !urls.isEmpty, let disk, let scope = owner() else { return }
        guard files.count + urls.count <= 10 else { problem = "Choose up to 10 files per import."; return }
        problem = nil; isBusy = true
        let operation = UUID(); operationID = operation
        task = Task { [weak self] in
            guard let self else { return }
            defer { if self.operationID == operation { self.isBusy = false; self.task = nil; self.operationID = nil } }
            do {
                try disk.prepare()
                for url in urls {
                    try Task.checkCancellation()
                    guard self.owner() == scope else { throw CancellationError() }
                    let ext = url.pathExtension.lowercased()
                    var item = JournalImportDraft.File(name: url.lastPathComponent, ext: ext, fingerprint: "")
                    do {
                        guard JournalDocumentReader.supportedExtensions.contains(ext) else { throw JournalDocumentError.message("Unsupported format. Choose PDF, .docx, text or RTF.") }
                        item.fingerprint = try await self.reader.stage(url, to: disk.file(item))
                        guard self.owner() == scope, self.operationID == operation, !Task.isCancelled else { try? disk.removeCopies([item]); throw CancellationError() }
                        if self.files.contains(where: { $0.fingerprint == item.fingerprint }) {
                            try disk.removeCopies([item]); self.problem = "A repeated file was skipped."; continue
                        }
                    } catch is CancellationError { throw CancellationError() }
                    catch { item.state = .failed; item.problem = (error as? JournalDocumentError)?.errorDescription ?? "This file could not be copied. Download it to Files and try again." }
                    self.draft?.files.append(item)
                    try self.persist()
                }
                await self.readWaiting(scope: scope, operation: operation)
            } catch is CancellationError { if self.operationID == operation { self.markPaused(scope: scope) } }
            catch { if self.operationID == operation { self.problem = "Import progress could not be saved. Your journals are unchanged."; self.markPaused(scope: scope) } }
        }
    }
    func resume() {
        guard !isBusy, visible, let scope = owner(), phase != .complete else { return }
        problem = nil; isBusy = true
        let operation = UUID(); operationID = operation
        task = Task { [weak self] in
            guard let self else { return }
            defer { if self.operationID == operation { self.isBusy = false; self.task = nil; self.operationID = nil } }
            await self.readWaiting(scope: scope, operation: operation)
        }
    }
    private func readWaiting(scope: String, operation: UUID) async {
        guard let disk else { return }
        do {
            draft?.phase = .reading; try persist()
            for index in files.indices where files[index].state == .waiting || files[index].state == .reading {
                try Task.checkCancellation()
                guard owner() == scope else { throw CancellationError() }
                let item = files[index]
                draft?.files[index].state = .reading; try persist()
                do {
                    let pages = try await reader.read(disk.file(item)) { [weak self] done, total in
                        await self?.progress(fileID: item.id, done: done, total: total, scope: scope, operation: operation)
                    }
                    try Task.checkCancellation()
                    guard owner() == scope else { throw CancellationError() }
                    let extracted = JournalImportDates.extract(pages, file: item)
                    guard entries.count + extracted.count <= 2500 else { throw JournalDocumentError.message("This import has more than 2,500 entries. Choose fewer files.") }
                    draft?.entries.removeAll { $0.fileID == item.id }
                    draft?.entries.append(contentsOf: extracted.map { baseline($0) })
                    draft?.files[index].state = .ready
                    try persist()
                } catch is CancellationError { throw CancellationError() }
                catch {
                    draft?.files[index].state = .failed
                    draft?.files[index].problem = (error as? JournalDocumentError)?.errorDescription ?? "This file could not be read. Try another copy."
                    try persist()
                }
            }
            guard owner() == scope else { throw CancellationError() }
            draft?.phase = .review; try persist()
            await notifyReady(scope: scope)
        } catch is CancellationError { if operationID == operation { markPaused(scope: scope) } }
        catch { if operationID == operation { problem = "Progress could not be saved. Keep your original files and retry."; markPaused(scope: scope) } }
    }
    private func progress(fileID: UUID, done: Int, total: Int, scope: String, operation: UUID) {
        guard operationID == operation, owner() == scope, let index = draft?.files.firstIndex(where: { $0.id == fileID }) else { return }
        draft?.files[index].completedPages = done; draft?.files[index].totalPages = total
        do { try persist() } catch { problem = "Progress could not be saved. Keep the app open and retry."; task?.cancel() }
    }
    func pause() { guard isBusy else { return }; task?.cancel(); if let scope = owner() { markPaused(scope: scope) } }
    private func markPaused(scope: String) {
        guard draft?.owner == scope, owner() == scope, draft?.phase != .complete else { return }
        draft?.phase = .paused
        for index in draft?.files.indices ?? 0..<0 where draft?.files[index].state == .reading { draft?.files[index].state = .waiting }
        try? persist()
    }
    func retryFile(_ id: UUID) {
        guard !isBusy, let index = draft?.files.firstIndex(where: { $0.id == id }), let disk else { return }
        guard FileManager.default.fileExists(atPath: disk.file(files[index]).path) else { problem = "Choose this file again from Files."; return }
        draft?.files[index].state = .waiting; draft?.files[index].problem = nil
        do { try persist(); resume() } catch { problem = "The retry could not be saved." }
    }
    private func baseline(_ entry: JournalImportDraft.Entry) -> JournalImportDraft.Entry {
        var entry = entry
        guard let container else { return entry }
        do {
            let context = ModelContext(container)
            let day = entry.date
            var query = FetchDescriptor<DailyEntry>(predicate: #Predicate { $0.dayKey == day })
            query.fetchLimit = 2
            let existing = try context.fetch(query).first
            entry.existing = existing != nil
            entry.expected = existing.map { HistoricalJournalBatch.Snapshot($0) }
            if let existing {
                let ids = try existing.documentImportSourceIDsData.map { try JSONDecoder().decode([String].self, from: $0) } ?? []
                entry.included = false
                if ids.contains(entry.sourceID) { return entry }
            }
        } catch { entry.included = false; problem = "Existing journal entries could not be checked. Retry before saving." }
        return entry
    }
    func update(_ value: JournalImportDraft.Entry) {
        guard visible, !isBusy, phase == .review, let index = draft?.entries.firstIndex(where: { $0.id == value.id }) else { return }
        let old = draft!.entries[index]
        draft?.entries[index] = old.date == value.date ? value : baseline(value)
        do { try persist() } catch { problem = "Your review change could not be saved." }
    }
    func saveEntries() {
        guard canSave, let container, let scope = owner() else { return }
        do {
            draft?.phase = .saving; try persist()
            let selected = entries.filter(\.included)
            let groups = Dictionary(grouping: selected, by: \.date)
            let context = ModelContext(container)
            let current = try context.fetch(FetchDescriptor<DailyEntry>())
            var rows: [HistoricalJournalBatch.Row] = [], ids: [String: [String]] = [:]
            for day in groups.keys.sorted() {
                let values = groups[day]!
                let actual = current.first { $0.dayKey == day }
                let receipt = try actual?.documentImportSourceIDsData.map { try JSONDecoder().decode([String].self, from: $0) } ?? []
                let fresh = values.filter { !receipt.contains($0.sourceID) }
                if fresh.isEmpty { continue }
                let expected = fresh[0].expected
                guard fresh.allSatisfy({ $0.expected == expected }) else { throw JournalDocumentError.message("An entry changed while you reviewed it. Review that date again.") }
                var desired = expected ?? HistoricalJournalBatch.Snapshot(fields: HistoricalJournalImporter.paths.mapValues { _ in "" })
                let addition = fresh.map(\.text).joined(separator: "\n\n")
                let original = desired.fields["journal"] ?? ""
                desired.fields["journal"] = original.isEmpty ? addition : original + "\n\n" + addition
                rows.append(.init(date: day, expected: expected, desired: desired))
                ids[day] = fresh.map(\.sourceID)
            }
            guard owner() == scope else { throw JournalDocumentError.message("Sign in to the account that reviewed this import.") }
            let report = try HistoricalJournalImporter.applyReviewed(rows, batchID: draft!.id.uuidString,
                container: container, sourceIDs: ids, holdCloud: true)
            _ = report
            // The journal/source IDs commit first. Store only a minimal completed report, not another text archive.
            var completed = draft!
            completed.savedCount = groups.count
            completed.phase = .complete
            completed.updatedAt = .now
            completed.entries = selected.map { entry in
                var copy = entry; copy.text = ""; copy.expected = nil; return copy
            }
            try disk?.save(completed)
            draft = completed
            do { try disk?.removeCopies(files); problem = nil }
            catch { problem = "Journal entries are saved. Temporary file cleanup needs another attempt; reopen this screen to retry." }
        } catch {
            draft?.phase = .review
            problem = (error as? JournalDocumentError)?.errorDescription ?? "The import could not finish. Existing changes were protected. Review and retry; saved entries will not duplicate."
            try? persist()
        }
    }
    func discard() {
        guard !isBusy, let disk else { return }
        do {
            try disk.discardTemporaryImport()
            if let id = notificationID { notifications.remove([id]) }
            guard let scope = owner() else { return }
            draft = JournalImportDraft(owner: scope); loadFailed = false; problem = nil; notificationStatus = nil
            try persist()
        } catch { problem = "Temporary files could not be removed. Retry before starting another import." }
    }
    func clearProblem() { problem = nil }
    func selectionFailed() { problem = "Files could not be selected. Try choosing them again." }
    private var notificationID: String? { draft.map { "journal-import-" + JournalImportDraft.fingerprint(Data($0.owner.utf8)) + "-" + $0.id.uuidString } }
    private func notificationIsCurrent(scope: String, draftID: UUID, binding: UUID) -> Bool {
        owner() == scope && draft?.owner == scope && draft?.id == draftID && bindingID == binding
    }
    func requestNotification() async {
        guard visible, let scope = owner(), let draftID = draft?.id else { return }
        let binding = bindingID
        do {
            let allowed = try await notifications.request()
            guard notificationIsCurrent(scope: scope, draftID: draftID, binding: binding) else { return }
            draft?.notifyWhenReady = allowed
            notificationStatus = allowed ? "We’ll notify you when this import is ready to review. Reading pauses if iOS suspends the app." : "Notifications are off. You can still check progress here."
            try persist()
            if allowed && phase == .review { await notifyReady(scope: scope) }
        } catch {
            guard notificationIsCurrent(scope: scope, draftID: draftID, binding: binding) else { return }
            notificationStatus = "Notifications could not be enabled. Progress remains available here."
        }
    }
    private func notifyReady(scope: String) async {
        guard owner() == scope, draft?.notifyWhenReady == true, !entries.isEmpty, let id = notificationID, let draftID = draft?.id else { return }
        let binding = bindingID
        let content = UNMutableNotificationContent()
        content.title = "Journal import ready"
        content.body = "Open Xjournal to review your import."
        do { try await notifications.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) }
        catch {
            guard notificationIsCurrent(scope: scope, draftID: draftID, binding: binding) else { return }
            notificationStatus = "The notification could not be delivered. Your import is ready to review here."
        }
        if !notificationIsCurrent(scope: scope, draftID: draftID, binding: binding) {
            notifications.remove([id])
        }
    }
}

extension JournalDocumentReader {
    func stage(_ source: URL, to target: URL) throws -> String {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let values = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= Self.maximumBytes else {
            throw JournalDocumentError.message("Choose a regular file no larger than 25 MB.")
        }
        let data = try Data(contentsOf: source, options: .mappedIfSafe)
        guard data.count <= Self.maximumBytes else { throw JournalDocumentError.message("This file is larger than 25 MB.") }
        try data.write(to: target, options: [.atomic, .completeFileProtectionUnlessOpen])
        return JournalImportDraft.fingerprint(data)
    }
}
