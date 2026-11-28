import Foundation
import NaturalLanguage
import Observation
import SwiftData

enum PersonalProfileError: LocalizedError {
    case locked, storage, invalidStatement, missingItem, boundedRead, stale
    var errorDescription: String? {
        switch self {
        case .locked: "This profile is held for its journal owner. Existing data is preserved."
        case .storage: "The profile could not be saved. Your journal and previous profile are unchanged."
        case .invalidStatement: "Use a nonempty statement of at most 400 UTF-8 bytes."
        case .missingItem: "This profile item is no longer available in the current view."
        case .stale: "This item changed. Review its latest sources before confirming again."
        case .boundedRead: "The profile check needs a smaller set of resolved journal sources. Your journal is unchanged."
        }
    }
}
@MainActor @Observable final class PersonalProfileStore {
    enum Status: String, Codable { case suggested, accepted, dismissed }
    enum SourceStatus: String, Codable { case current, changed, missing }
    struct Source: Codable, Identifiable, Equatable {
        let id: String
        let day: String
        let field: ProfileField
        let quote: String
        let fieldHash: String
        let receiptProofs: [String: String]
        var active = true
        var status: SourceStatus = .current
        var observedHash: String?
    }
    struct Item: Codable, Identifiable, Equatable {
        let id: String
        let kind: ProfileKind
        let original: String
        var revision = 0
        var text: String
        var status: Status = .suggested
        var edited = false
        var acceptedAt: Date?
        var sources: [Source] = []
        var changedSources: [String: String] = [:]
        var acknowledgedChanges = ProfileDigest.make([])
        var changesHash: String { ProfileDigest.make(changedSources.sorted { $0.key < $1.key }.flatMap { [$0.key, $0.value] }) }
    }
    struct AutomaticReport: Identifiable, Equatable {
        let id: String
        let day: String
        let field: ProfileField
        let quote: String
        let fingerprint: String
        let matchedReceipt: Bool
        var correction: String?
        var dismissed = false
        var held = false
        var statement: String { correction ?? quote }
    }
    struct AutomaticOverride: Codable, Equatable {
        let fingerprint: String
        let quote: String
        var correction: String?
        var dismissed: Bool
    }
    private struct Archive: Codable, Equatable {
        var version = 1
        var owner: String?
        var useInTalk = false
        var items: [Item] = []
        var processedDays: [String: String] = [:]
        var reviewedPairs: Set<String> = []
        // Optional for backwards-compatible decoding of the first local-only foundation.
        var scanRevision: Int?
        var scans: [String: ProfileScanCursor]?
        var scanProbeAfter: String?
        var heldScans: Set<String>?
        var automaticEnabled: Bool?
        var automaticOverrides: [String: AutomaticOverride]?
        var timing: PersonalTiming.Archive?
        var decisionsEdited: Bool?
        var decisionItemIDs: Set<String>?
    }
    /// Durable choices only. Scan cursors, suggested items and timing indexes are rebuilt.
    struct DecisionBackup: Codable, Equatable {
        var version = 1
        var owner: String
        var useInTalk: Bool
        var automaticEnabled: Bool
        var items: [Item]
        var reviewedPairs: [String]
        var automaticOverrides: [String: AutomaticOverride]
    }
    @ObservationIgnored private var decisionCache: (DecisionBackup,SupabaseRecord)?
    func decisionBackupRecord() throws -> SupabaseRecord? {
        guard let value=try decisionBackup() else { return nil }
        if let cached=decisionCache, cached.0 == value { return cached.1 }
        let record=try SupabaseRecord.make("profile_decisions","profile",value:value)
        decisionCache=(value,record)
        return record
    }
    func decisionBackup() throws -> DecisionBackup? {
        guard accessible, let owner = scope(), archive.owner == nil || archive.owner == owner else { throw PersonalProfileError.locked }
        let items = archive.items.filter { (archive.decisionItemIDs ?? []).contains($0.id) || $0.status != .suggested || $0.edited || $0.acceptedAt != nil }.map { item in
            var item=item
            // Editor revisions and observed source status are local caches, not user choices.
            // Keep the explicit acknowledgement fingerprint; revalidation reconstructs changes.
            item.revision=0; item.changedSources=[:]
            for index in item.sources.indices { item.sources[index].status = .current; item.sources[index].observedHash=nil }
            return item
        }.sorted { $0.id < $1.id }
        guard archive.decisionsEdited == true || !items.isEmpty || !(archive.automaticOverrides ?? [:]).isEmpty || archive.useInTalk || archive.automaticEnabled != nil else { return nil }
        return DecisionBackup(owner:owner,useInTalk:archive.useInTalk,automaticEnabled:archive.automaticEnabled ?? true,
            items:items,reviewedPairs:archive.reviewedPairs.sorted(),automaticOverrides:archive.automaticOverrides ?? [:])
    }
    func validateDecisionRestore(_ value: DecisionBackup) throws {
        guard accessible, value.owner == scope(), archive.owner == nil || archive.owner == scope() else { throw PersonalProfileError.locked }
        guard value.version == 1, Set(value.items.map(\.id)).count == value.items.count,
              Set(value.reviewedPairs).count == value.reviewedPairs.count,
              value.items.allSatisfy({ !$0.id.isEmpty && !$0.text.isEmpty && $0.text.utf8.count <= 400 && $0.revision >= 0 &&
                  $0.sources.allSatisfy { DateKeys.isValidDayKey($0.day) && !$0.id.isEmpty } }),
              value.automaticOverrides.allSatisfy({ !$0.key.isEmpty && !$0.value.fingerprint.isEmpty &&
                  ($0.value.correction == nil || (!$0.value.correction!.isEmpty && $0.value.correction!.utf8.count <= 400)) }),
              try JSONEncoder().encode(value).count <= 1_048_576 else { throw SupabaseBackupError.invalidRecord }
        if let local = try decisionBackup(), local != value { throw SupabaseBackupError.conflict }
    }
    func restoreDecisions(_ value: DecisionBackup) throws {
        try validateDecisionRestore(value)
        if try decisionBackup() == value { return }
        try commit(restoring:true) { state in
            let restored = Set(value.items.map(\.id))
            state.items = state.items.filter { !restored.contains($0.id) } + value.items
            state.useInTalk=value.useInTalk; state.automaticEnabled=value.automaticEnabled
            state.reviewedPairs=Set(value.reviewedPairs); state.automaticOverrides=value.automaticOverrides
            state.decisionsEdited=true; state.decisionItemIDs=restored; state.timing=nil
        }
    }
    private var archive = Archive()
    private var loadFailed = false
    private var container: ModelContainer?
    @ObservationIgnored private var historyObserver: NSObjectProtocol?
    @ObservationIgnored private var historyRevision: UInt64 = 0
    @ObservationIgnored private(set) var historyCorpusBuilds = 0
    @ObservationIgnored private(set) var historyArchiveBuilds = 0
    deinit { if let historyObserver { NotificationCenter.default.removeObserver(historyObserver) } }
    private var scope: () -> String? = { nil }
    private(set) var warning: String?
    private(set) var processingNote: String?
    private(set) var timingWarning: String?
    let url: URL
    init(directory: URL = URL.applicationSupportDirectory.appending(path: "PersonalProfile", directoryHint: .isDirectory)) {
        #if DEBUG
        let directory = ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"].map { directory.appending(path: "UITests/" + $0) } ?? directory
        #endif
        url = directory.appending(path: "profile.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let state = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: url))
            guard state.version == 1, Set(state.items.map(\.id)).count == state.items.count else { throw PersonalProfileError.storage }
            archive = state
        } catch { loadFailed = true; warning = "The profile file could not be opened. It is preserved; no profile is sent to Talk." }
    }
    func configure(container: ModelContainer, scope: @escaping () -> String?) {
        if let historyObserver { NotificationCenter.default.removeObserver(historyObserver) }
        self.container = container; self.scope = scope
        invalidateTalkHistory()
        historyObserver = NotificationCenter.default.addObserver(forName:ModelContext.didSave,object:nil,queue:.main) { [weak self] note in
            MainActor.assumeIsolated { self?.observeHistorySave(note) }
        }
        // Bind before automatic sharing, even when no suggestion/control has been saved.
        // A failed owner write holds automatic context rather than sharing an unbound archive.
        if !loadFailed, archive.owner == nil, scope() != nil { try? commit { _ in } }
    }
    var accessible: Bool { !loadFailed && scope() != nil && (archive.owner == nil || archive.owner == scope()) }
    var canAdoptDeviceProfile: Bool { !loadFailed && archive.owner == "device" && scope()?.hasPrefix("account:") == true }
    var accessMessage: String? {
        guard !loadFailed else { return warning }
        if scope() == nil { return "Sign in with the journal owner to use this profile. Local data is preserved." }
        if !accessible { return canAdoptDeviceProfile ? "A profile was built locally before sign-in. Link it explicitly to this journal owner to continue." : "This profile belongs to a different journal owner. Sign back in; it will not be replaced or shared." }
        return nil
    }
    var items: [Item] { accessible ? archive.items : [] }
    var reviewedDays: Int { accessible ? archive.processedDays.count : 0 }
    var progressSummary: String? {
        guard accessible, let scans = archive.scans else { return nil }
        let held = archive.heldScans ?? []
        guard let day = scans.keys.sorted().first(where: { !held.contains($0) }) ?? scans.keys.sorted().first,
              let cursor = scans[day] else { return nil }
        return "Partial scan of \(day): \(cursor.bytesRead) of \(cursor.totalBytes) source bytes read. Unfinished sentences and later fields remain; \(scans.count) unfinished day(s). Held sources or the review limit can delay progress."
    }
    var heldScanSummary: String? {
        guard accessible, let scans = archive.scans else { return nil }
        let held = (archive.heldScans ?? []).filter { scans[$0] != nil }.sorted()
        guard !held.isEmpty else { return nil }
        return "Last checked: \(held.count) unfinished scan(s) held for missing or ineligible sources: " + held.prefix(7).joined(separator: ", ")
            + (held.count > 7 ? "; \(held.count - 7) more retained." : ".")
            + " Cursors are preserved and rechecked in rotating batches. These holds do not occupy a new day's slot."
    }
    private func probeDays() -> [String] {
        let days = (archive.scans ?? [:]).keys.sorted()
        guard let after = archive.scanProbeAfter else { return Array(days.prefix(7)) }
        return Array((days.filter { $0 > after } + days.filter { $0 <= after }).prefix(7))
    }
    var useInTalk: Bool { accessible && archive.useInTalk }
    private func commit(adoptingDevice: Bool = false, decision: Bool = false, restoring: Bool = false, _ body: (inout Archive) throws -> Void) throws {
        guard accessible || (adoptingDevice && canAdoptDeviceProfile), let owner = scope() else { throw PersonalProfileError.locked }
        var next = archive; next.owner = adoptingDevice ? owner : (next.owner ?? owner)
        try body(&next)
        if decision { next.decisionsEdited = true }
        for index in next.items.indices where !restoring {
            guard let old = archive.items.first(where: { $0.id == next.items[index].id }) else { continue }
            let new = next.items[index]
            let oldPeers = Self.peers(old, in: archive).map { Self.pair(old, $0) + String(archive.reviewedPairs.contains(Self.pair(old, $0))) }.sorted()
            let newPeers = Self.peers(new, in: next).map { Self.pair(new, $0) + String(next.reviewedPairs.contains(Self.pair(new, $0))) }.sorted()
            if old != new || oldPeers != newPeers { next.items[index].revision = old.revision + 1 }
        }
        guard next != archive else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        } catch { warning = PersonalProfileError.storage.localizedDescription; throw PersonalProfileError.storage }
        archive = next; warning = nil
        if decision || restoring || adoptingDevice { invalidateTalkHistory() }
    }
    func adoptDeviceProfile() throws {
        guard canAdoptDeviceProfile else { throw PersonalProfileError.locked }
        try commit(adoptingDevice: true) { _ in }
    }
    func setUseInTalk(_ enabled: Bool) throws { try commit(decision:true) { $0.useInTalk = enabled } }
    private static func pair(_ a: Item, _ b: Item) -> String {
        let values = [a, b].sorted { $0.id < $1.id }.flatMap { [$0.id, ProfileDigest.canonical($0.text)] }
        return ProfileDigest.make(values)
    }
    private static func peers(_ item: Item, in state: Archive) -> [Item] {
        state.items.filter { $0.id != item.id && $0.status != .dismissed && $0.kind == item.kind && ProfileDigest.canonical($0.text) != ProfileDigest.canonical(item.text) }
    }
    private static func needsReview(_ item: Item, in state: Archive) -> Bool {
        item.status != .dismissed && (item.changesHash != item.acknowledgedChanges || peers(item, in: state).contains { !state.reviewedPairs.contains(pair(item, $0)) })
    }
    func needsReview(_ item: Item) -> Bool { accessible && Self.needsReview(item, in: archive) }
    func confirm(_ id: String, expectedRevision: Int, text: String? = nil, now: Date = .now) throws {
        try revalidate(now: now)
        try commit(decision:true) { state in
            state.decisionItemIDs = (state.decisionItemIDs ?? []).union([id])
            guard let index = state.items.firstIndex(where: { $0.id == id }) else { throw PersonalProfileError.missingItem }
            guard state.items[index].status != .dismissed, state.items[index].revision == expectedRevision else { throw PersonalProfileError.stale }
            let value = (text ?? state.items[index].text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value.utf8.count <= 400 else { throw PersonalProfileError.invalidStatement }
            state.items[index].text = value
            state.items[index].edited = state.items[index].edited || value != state.items[index].original
            state.items[index].status = .accepted; state.items[index].acceptedAt = now
            state.items[index].acknowledgedChanges = state.items[index].changesHash
            let item = state.items[index]
            for peer in Self.peers(item, in: state) { state.reviewedPairs.insert(Self.pair(item, peer)) }
        }
    }
    func dismiss(_ id: String, expectedRevision: Int) throws {
        try commit(decision:true) { state in
            state.decisionItemIDs = (state.decisionItemIDs ?? []).union([id])
            guard let index = state.items.firstIndex(where: { $0.id == id }) else { throw PersonalProfileError.missingItem }
            guard state.items[index].revision == expectedRevision else { throw PersonalProfileError.stale }
            state.items[index].status = .dismissed // Tombstone retained; replay can never accept/restore it.
        }
    }
    func restoreSuggestion(_ id: String, expectedRevision: Int) throws {
        try commit(decision:true) { state in
            state.decisionItemIDs = (state.decisionItemIDs ?? []).union([id])
            guard let index = state.items.firstIndex(where: { $0.id == id }) else { throw PersonalProfileError.missingItem }
            guard state.items[index].revision == expectedRevision, state.items.filter({ $0.status != .dismissed }).count < 20 else { throw PersonalProfileError.stale }
            state.items[index].status = .suggested
        }
    }
    private func sourceDays(in state: Archive) -> [String] {
        state.items.filter { $0.status != .dismissed }.flatMap { $0.sources.filter(\.active).map(\.day) }
    }
    private static func assess(_ state: inout Archive, evidence: [String: ProfileDayEvidence]) {
        for i in state.items.indices where state.items[i].status != .dismissed {
            for j in state.items[i].sources.indices where state.items[i].sources[j].active {
                let source = state.items[i].sources[j]
                let current = evidence[source.day]
                let field = current?.fields[source.field]
                let digest = field.map { ProfileDigest.make([$0]) }
                let proofChanged = source.receiptProofs.contains { current?.receiptProofs[$0.key] != $0.value }
                let status: SourceStatus = field == nil ? .missing : (digest != source.fieldHash || proofChanged || current?.eligible != true ? .changed : .current)
                let signature = ProfileDigest.make([status.rawValue, digest ?? "missing", String(current?.eligible ?? false)] + source.receiptProofs.keys.sorted().map { current?.receiptProofs[$0] ?? "missing-receipt" })
                state.items[i].sources[j].status = status; state.items[i].sources[j].observedHash = digest
                if status != .current || state.items[i].changedSources[source.id] != nil { state.items[i].changedSources[source.id] = signature }
            }
        }
    }
    func revalidate(now: Date = .now) throws {
        guard accessible, let container else { throw PersonalProfileError.locked }
        let evidence = try ProfileEvidenceReader.read(container: container, days: sourceDays(in: archive), today: DateKeys.dayKey(for: now))
        try commit { Self.assess(&$0, evidence: evidence) }
    }
    func refresh(now: Date = .now, calendar: Calendar = .current) {
        guard accessible, let container else { return }
        prepareTalkHistory(today: DateKeys.dayKey(for: now, calendar: calendar), calendar: calendar)
        refreshTiming(now:now,calendar:calendar)
        do {
            let today = DateKeys.dayKey(for: now, calendar: calendar)
            let recent = RecentJournalContext.window(today: today, calendar: calendar)
            let probes = probeDays()
            let requested = recent + sourceDays(in: archive) + probes
            let requestedDays = Set(requested)
            let evidence = try ProfileEvidenceReader.read(container: container, days: requested, today: today)
            let held = recent.compactMap { evidence[$0] }.filter { !$0.eligible }.count
            processingNote = held == 0 ? nil : "\(held) recent saved day(s) held: imported-only notes, unfinished or unresolved talks, or missing valid completion receipts. Existing journal data is preserved."
            if archive.items.filter({ $0.status != .dismissed }).count >= 20 { processingNote = "The 20-item review limit is reached. Existing items are preserved; dismiss an item to allow more suggestions." }
            try commit { state in
                Self.assess(&state, evidence: evidence)
                if state.scanRevision != 1 {
                    // Prefix-only completion from the original foundation is not reliable proof of a full scan.
                    state.processedDays = [:]; state.scans = [:]; state.scanRevision = 1
                    state.scanProbeAfter = nil; state.heldScans = []
                }
                for day in evidence.values where state.processedDays[day.day] != day.fingerprint {
                    state.processedDays[day.day] = nil
                }
                var scans = state.scans ?? [:]
                var heldScans = state.heldScans ?? []
                for day in scans.keys where requestedDays.contains(day) {
                    if evidence[day]?.eligible == true { heldScans.remove(day) } else { heldScans.insert(day) }
                }
                state.heldScans = heldScans.intersection(Set(scans.keys))
                state.scanProbeAfter = scans.isEmpty ? nil : probes.last
                let pending = probes.compactMap { evidence[$0] }.first { $0.eligible }
                let fresh = recent.compactMap { evidence[$0] }.first { $0.eligible && state.processedDays[$0.day] != $0.fingerprint }
                guard let day = pending ?? fresh else { return }
                var cursor = scans[day.day].flatMap { $0.fingerprint == day.fingerprint ? $0 : nil } ?? ProfileScanCursor(day: day)
                var added = 0
                try cursor.advance(fields: day.fields) { field, quote in
                    let original = day.fields[field] ?? ""
                    guard let kind = ProfileSuggestionRules.kind(quote), original.contains(quote) else { return true }
                    let proof = day.receiptProofs.filter { id, _ in day.quotesByReceipt[id]?.contains(where: { $0.contains(quote) }) == true }
                    if day.imported && proof.isEmpty { return true }
                    let id = ProfileDigest.make([kind.rawValue, ProfileDigest.canonical(quote)])
                    let source = Source(id: ProfileDigest.make([day.day, field.rawValue, quote]), day: day.day, field: field, quote: quote, fieldHash: ProfileDigest.make([original]), receiptProofs: proof, observedHash: ProfileDigest.make([original]))
                    if let index = state.items.firstIndex(where: { $0.id == id }) {
                        if !state.items[index].sources.contains(where: { $0.id == source.id }), state.items[index].status != .dismissed {
                            state.items[index].sources.append(source)
                            if state.items[index].edited && ProfileDigest.canonical(state.items[index].text) != ProfileDigest.canonical(quote) {
                                state.items[index].changedSources[source.id] = ProfileDigest.make([SourceStatus.current.rawValue, source.fieldHash, "true"] + source.receiptProofs.keys.sorted().map { source.receiptProofs[$0]! })
                            }
                            let active = state.items[index].sources.indices.filter { state.items[index].sources[$0].active }
                            for old in active.sorted(by: { state.items[index].sources[$0].day > state.items[index].sources[$1].day }).dropFirst(3) { state.items[index].sources[old].active = false }
                        }
                    } else if added < 3 && state.items.filter({ $0.status != .dismissed }).count < 20 {
                        state.items.append(.init(id: id, kind: kind, original: quote, text: quote, sources: [source])); added += 1
                    } else { return false }
                    return true
                }
                if cursor.complete { state.processedDays[day.day] = day.fingerprint; scans[day.day] = nil }
                else { scans[day.day] = cursor }
                state.scans = scans
                state.heldScans = (state.heldScans ?? []).intersection(Set(scans.keys))
                if scans.isEmpty { state.scanProbeAfter = nil }
            }
        } catch { warning = "Profile check is pending. " + error.localizedDescription }
    }
    func currentField(_ source: Source) -> String? {
        guard accessible, let container else { return nil }
        return try? ProfileEvidenceReader.read(container: container, days: [source.day], today: DateKeys.dayKey(for: .now))[source.day]?.fields[source.field]
    }
    // Separate from the original accepted-items control. Missing state enables this new,
    // explicitly requested automatic feature; existing accepted-item choices are unchanged.
    var automaticEnabled: Bool { accessible && (archive.automaticEnabled ?? true) }
    func setAutomaticEnabled(_ enabled: Bool) throws { try commit(decision:true) { $0.automaticEnabled = enabled } }

    struct AutomaticSnapshot {
        let eligibleDays: Int
        let reports: [AutomaticReport]
        var ready: Bool { eligibleDays >= 7 }
    }
    func automaticSnapshot(today: String = DateKeys.dayKey(for: .now), calendar: Calendar = .current) throws -> AutomaticSnapshot {
        guard accessible, let container, let date = DateKeys.date(forDayKey: today, calendar: calendar) else { throw PersonalProfileError.locked }
        let days = (1...28).compactMap { calendar.date(byAdding: .day, value: -$0, to: date).map { DateKeys.dayKey(for: $0, calendar: calendar) } }
        let evidence = try ProfileEvidenceReader.read(container: container, days: days, today: today)
        let eligible = evidence.values.filter { $0.eligible && $0.fields.values.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
        var reports: [AutomaticReport] = []
        // One report per day gives breadth. Scan only one bounded pass per day; no clipped
        // suffix or oversized sentence becomes a claim. This is sampling, not full understanding.
        for day in eligible.sorted(by: { $0.day > $1.day }) {
            var cursor = ProfileScanCursor(day: day)
            var candidate: AutomaticReport?
            try cursor.advance(fields: day.fields) { field, quote in
                guard candidate == nil else { return false }
                guard quote.utf8.count <= 400 else { return true }
                let matched = day.quotesByReceipt.values.joined().contains { $0.contains(quote) }
                guard !day.imported || matched else { return true }
                // Existing corrections/dismissals must not reappear through the automatic route.
                guard !archive.items.contains(where: { item in
                    (item.status == .dismissed || item.edited) && ProfileDigest.canonical(item.original) == ProfileDigest.canonical(quote)
                }) else { return true }
                let id = day.day + ":" + field.rawValue
                var report = AutomaticReport(id: id, day: day.day, field: field, quote: quote,
                    fingerprint: day.fingerprint, matchedReceipt: matched)
                if let override = archive.automaticOverrides?[id] {
                    report.correction = override.correction; report.dismissed = override.dismissed
                    report.held = override.fingerprint != day.fingerprint || override.quote != quote
                }
                candidate = report
                return false
            }
            if let candidate { reports.append(candidate) }
            if reports.count == 5 { break }
        }
        return AutomaticSnapshot(eligibleDays: eligible.count, reports: reports)
    }
    func updateAutomatic(_ report: AutomaticReport, correction: String? = nil, dismissed: Bool = false,
                         today: String = DateKeys.dayKey(for: .now), calendar: Calendar = .current) throws {
        let fresh = try automaticSnapshot(today: today, calendar: calendar)
        guard let current = fresh.reports.first(where: { $0.id == report.id }), current == report else { throw PersonalProfileError.stale }
        let text = correction?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let text { guard !text.isEmpty, text.utf8.count <= 400 else { throw PersonalProfileError.invalidStatement } }
        try commit(decision:true) { state in
            var overrides = state.automaticOverrides ?? [:]
            overrides[report.id] = .init(fingerprint: report.fingerprint, quote: report.quote, correction: text, dismissed: dismissed)
            state.automaticOverrides = overrides
        }
    }
    /// The app uses this instead of the independent raw recent-note route. No write/API call.
    // RAM only. Save notifications invalidate; they never fetch or tokenize synchronously.
    private struct HistoryKey: Equatable {
        let owner: String
        let day: String
        let calendar: String
        let revision: UInt64
    }
    @ObservationIgnored private var talkHistory: (key: HistoryKey, text: String)?
    @ObservationIgnored private var historyCorpus: (key: HistoryKey, records: [TalkHistorySample.Record], supplement: String)?
    private func invalidateTalkHistory() {
        historyRevision &+= 1
        talkHistory=nil;historyCorpus=nil;archiveContextCache=nil
    }
    private func historyKey(owner:String,today:String,calendar:Calendar) -> HistoryKey {
        .init(owner:owner,day:today,calendar:String(describing:calendar.identifier)+":"+calendar.timeZone.identifier+":"+String(calendar.firstWeekday),revision:historyRevision)
    }
    private func observeHistorySave(_ note:Notification) {
        guard let context=note.object as? ModelContext, context.container === container else {return}
        let keys:[ModelContext.NotificationKey] = [.insertedIdentifiers,.updatedIdentifiers,.deletedIdentifiers]
        guard let info=note.userInfo else {invalidateTalkHistory();return}
        var recognized=false
        for key in keys {
            guard let raw=info[key.rawValue] ?? info[key] else {continue}
            let ids:[PersistentIdentifier]
            if let list=raw as? [PersistentIdentifier] {ids=list}
            else if let set=raw as? Set<PersistentIdentifier> {ids=Array(set)}
            else {invalidateTalkHistory();return}
            recognized=true
            if ids.contains(where:{["DailyEntry","VoiceConversation","VoiceTranscriptFragment"].contains($0.entityName)}) {invalidateTalkHistory();return}
        }
        if !recognized || (info[ModelContext.NotificationKey.invalidatedAllIdentifiers.rawValue] as? Bool) == true {invalidateTalkHistory()}
    }

    func prepareTalkHistory(today: String, calendar: Calendar) {
        guard automaticEnabled, accessible, archive.owner == scope(), let owner = scope(), let container,
              let date = DateKeys.date(forDayKey: today, calendar: calendar),
              let first = calendar.date(byAdding: .day, value: -28, to: date) else {talkHistory=nil;return}
        let key=historyKey(owner:owner,today:today,calendar:calendar)
        if talkHistory?.key == key {return}
        _ = archiveContext(today: today)
        if let corpus=historyCorpus,corpus.key == key {
            var random=SystemRandomNumberGenerator()
            talkHistory=(key,TalkHistorySample.select(corpus.records,using:&random)+corpus.supplement)
            return
        }
        do {
            historyCorpusBuilds += 1
            let tokenizer=NLTokenizer(unit:.sentence)
            let oldest = DateKeys.dayKey(for: first, calendar: calendar)
            let db = ModelContext(container); db.autosaveEnabled = false
            var request = FetchDescriptor<DailyEntry>(predicate: #Predicate { !$0.documentImportCloudHold && $0.dayKey >= oldest && $0.dayKey < today })
            request.includePendingChanges = false; request.fetchLimit = 100
            let entries = try db.fetch(request)
            var records: [TalkHistorySample.Record] = []
            for entry in entries {
                guard entries.filter({ $0.dayKey == entry.dayKey }).count == 1 else { continue }
                for (field, value) in [("Journal", entry.journal), ("For tomorrow", entry.forTomorrow)] {
                    let override = archive.automaticOverrides?[entry.dayKey + ":" + (field == "Journal" ? "journal" : "forTomorrow")]
                    if override?.dismissed == true { continue }
                    let excluded = archive.items.filter { $0.status == .dismissed || $0.edited }.map(\.original)
                    let sentences = TalkHistorySample.sentences(value, using:tokenizer).compactMap { sentence -> String? in
                        if excluded.contains(where: { ProfileDigest.canonical($0) == ProfileDigest.canonical(sentence) }) { return nil }
                        if let override, ProfileDigest.canonical(override.quote) == ProfileDigest.canonical(sentence) {
                            return override.correction ?? sentence
                        }
                        return sentence
                    }
                    records.append(.init(day: entry.dayKey, field: field, text: sentences.joined(separator: " "),preparedSentences:sentences))
                }
            }
            var random = SystemRandomNumberGenerator()
            var text = TalkHistorySample.select(records, using: &random)
            // Only original speaker-labelled captions from inactive, unorganized sessions.
            // Never use recoveredUserWords: recovery choices have a separate evidence contract.
            var talks = FetchDescriptor<VoiceConversation>(predicate: #Predicate { $0.isJournalSession && !$0.applied }, sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
            talks.includePendingChanges = false; talks.fetchLimit = 30
            var supplement = ""
            for talk in try db.fetch(talks) where talk.endedAt != nil && talk.failure != AudioRecoveryLedger.choiceHoldMessage {
                if let day = talk.journalDayKey, day < oldest || day > today { continue }
                let id = talk.id
                var fragments = FetchDescriptor<VoiceTranscriptFragment>(predicate: #Predicate { $0.conversationID == id && $0.speaker == "user" }, sortBy: [SortDescriptor(\.sequence)])
                fragments.includePendingChanges = false; fragments.fetchLimit = 200
                let words = try db.fetch(fragments).map(\.text).joined(separator: " ")
                let day = talk.journalDayKey ?? "date unknown"
                for sentence in TalkHistorySample.sentences(words,using:tokenizer).shuffled() {
                    guard !records.contains(where: { $0.text.contains(sentence) }) else { continue }
                    let line = "Saved user speech; organization incomplete; date: \(day): \(sentence)\n"
                    if supplement.count + line.count <= 2000 { supplement += line }
                }
                if supplement.count >= 1700 { break }
            }
            if !supplement.isEmpty {supplement="\nSupplemental saved user speech (not new speech in this Talk):\n"+supplement}
            text += supplement
            guard scope() == owner,historyRevision == key.revision else { return }
            historyCorpus=(key,records,supplement)
            talkHistory = (key, text)
        } catch { talkHistory = nil } // Optional context must not prevent Talk.
    }

    private func consumeTalkHistory(today: String, calendar: Calendar) -> String {
        if let owner=scope(),talkHistory?.key != historyKey(owner:owner,today:today,calendar:calendar) { prepareTalkHistory(today: today, calendar: calendar) }
        let text = talkHistory?.text ?? ""
        talkHistory = nil
        // Foreground/idle refresh prepares the next sample. Do not rescan during audio playback.
        return text
    }

    @ObservationIgnored private var archiveContextCache: (owner: String, day: String, revision: UInt64, fingerprint: String, text: String)?

    /// Read a fresh committed indexed date; never return an empty local result as cloud absence.
    func readTalkJournal(day: String) throws -> DayMemory? {
        guard accessible, archive.owner == scope(), let container, DateKeys.isValidDayKey(day) else { return nil }
        let db = ModelContext(container); db.autosaveEnabled = false
        var query = FetchDescriptor<DailyEntry>(predicate: #Predicate { !$0.documentImportCloudHold && $0.dayKey == day })
        query.includePendingChanges = false; query.fetchLimit = 2
        let rows = try db.fetch(query)
        guard rows.count == 1, let row = rows.first else { return nil }
        let record = try SupabaseRecord.make("journal_entries", day, day: day, value: JournalBackup(row))
        AppDiagnostics.shared.record(.journalCacheHit, context: AppDiagnostics.shared.context(), count: 1)
        return DayMemory(day: day, records: [record], issues: ["Committed local journal; no cloud freshness or voice-transcript completeness is asserted."])
    }

    /// A bounded extractive overview across the whole local archive, not a synthesized identity.
    private func archiveContext(today: String) -> String {
        guard automaticEnabled, accessible, archive.owner == scope(), let owner = scope(), let container else { return "" }
        if let cache=archiveContextCache,cache.owner==owner,cache.day==today,cache.revision==historyRevision {return cache.text}
        do {
            historyArchiveBuilds += 1
            let tokenizer=NLTokenizer(unit:.sentence)
            let db = ModelContext(container); db.autosaveEnabled = false
            var query = FetchDescriptor<DailyEntry>(predicate: #Predicate { !$0.documentImportCloudHold && $0.dayKey < today }, sortBy: [SortDescriptor(\.dayKey)])
            query.includePendingChanges = false; query.fetchLimit = 10001
            let rows = try db.fetch(query)
            guard rows.count <= 10000 else {
                let text="Historical overview unavailable: local archive exceeds the indexing bound. Exact dates remain retrievable."
                archiveContextCache=(owner,today,historyRevision,"over-bound",text);return text
            }
            guard !rows.isEmpty else {archiveContextCache=(owner,today,historyRevision,"empty","");return ""}
            let decisions = try JSONEncoder().encode(archive.automaticOverrides)
            let fingerprint = ProfileDigest.make([today, String(decoding: decisions, as: UTF8.self)] + rows.map { $0.dayKey + String($0.updatedAt.timeIntervalSinceReferenceDate) } + archive.items.map { $0.original + $0.text + $0.status.rawValue })
            if let cache = archiveContextCache, cache.owner == owner, cache.fingerprint == fingerprint { return cache.text }
            let grouped = Dictionary(grouping: rows.filter { DateKeys.isValidDayKey($0.dayKey) }, by: { String($0.dayKey.prefix(7)) })
            var text = "Archive overview: partial original dated journal reports across the available local history, not a complete biography or current facts. Dates outside the recent sample remain addressable by exact-day lookup.\n"
            let dates = rows.map(\.dayKey)
            text += "Saved journal days: \(rows.count); range: \(dates.first ?? "unknown") through \(dates.last ?? "unknown").\n"
            // Allocate a fair per-month share so recent months cannot crowd out older history.
            let months = grouped.keys.sorted()
            let allowance = min(1800, max(180, 17500 / max(1, months.count)))
            var excerptCount = 0
            for month in months {
                var block = "Month: \(month)\n"
                let entries = grouped[month] ?? []
                // Evenly spaced dates, not always the first sentence of the newest journal.
                let indices = Array(Set([0, entries.count / 2, max(0, entries.count - 1)])).sorted()
                for index in indices {
                    let entry = entries[index]
                    for (field, value) in [("Journal", entry.journal), ("For tomorrow", entry.forTomorrow)] {
                        let key = entry.dayKey + ":" + (field == "Journal" ? "journal" : "forTomorrow")
                        let control = archive.automaticOverrides?[key]
                        if control?.dismissed == true { continue }
                        for original in TalkHistorySample.sentences(value,using:tokenizer) {
                            if archive.items.contains(where: { ($0.status == .dismissed || $0.edited) && ProfileDigest.canonical($0.original) == ProfileDigest.canonical(original) }) { continue }
                            let sentence = control?.quote == original ? (control?.correction ?? original) : original
                            let line = "\(entry.dayKey) [\(field)]: \(sentence)\n"
                            if block.utf8.count + line.utf8.count <= allowance { block += line; excerptCount += 1; break }
                        }
                    }
                }
                if text.utf8.count + block.utf8.count <= 18000 { text += block }
            }
            if excerptCount == 0 { text = "" }
            archiveContextCache = (owner, today, historyRevision, fingerprint, text)
            return text
        } catch { return "" }
    }

    func startupContext(today: String, calendar: Calendar) -> String {
        guard accessible, archive.owner == scope() else { return "" }
        let automatic = automaticEnabled ? consumeTalkHistory(today: today, calendar: calendar) : ""
        let now = DateKeys.date(forDayKey: today, calendar: calendar) ?? .now
        return [archiveContext(today: today), automatic, talkContext(now: now), timingContext(today:today)].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
    var timingOverview: String {
        guard accessible else { return "Timing context is held for its journal owner." }
        guard let state=archive.timing else { return "Timing history has not been indexed yet." }
        let count=state.current.values.filter{$0.held == nil && $0.parserRevision == PersonalTiming.parserRevision}.count
        let partial=state.current.values.reduce(0){$0+$1.limitedFields.count}
        return "\(count) of \(state.knownDays) saved dates indexed; \(state.pendingDays) pending/held. \(partial) oversized field(s) excluded. Original times remain unchanged. Imported reports and missing AM/PM are qualified; no sleep duration or universal schedule is inferred."
    }
    var timingExamples: [PersonalTiming.Report] {
        guard accessible else {return []}
        return Array((shareableTiming()?.current.values.filter{$0.held == nil && $0.parserRevision == PersonalTiming.parserRevision}.flatMap(\.reports) ?? []).sorted{$0.source.day == $1.source.day ? $0.id<$1.id : $0.source.day>$1.source.day}.prefix(8))
    }
    @discardableResult
    func refreshTiming(now: Date = .now, calendar: Calendar = .current) -> Int {
        guard accessible, archive.owner == scope(), let container else {return 0}
        do {
            let today=DateKeys.dayKey(for:now,calendar:calendar)
            let headers=try TimingEvidenceReader.headers(container:container,today:today)
            var state=archive.timing ?? .init()
            guard state.version==1 else {throw PersonalProfileError.storage}
            let changed=headers.keys.filter{state.current[$0]?.header != headers[$0]?.digest || state.current[$0]?.parserRevision != PersonalTiming.parserRevision}.sorted(by:>)
            let existing=state.current.keys.filter{headers[$0] != nil}.sorted()
            let probes=Array((existing.filter{$0>(state.recheckAfter ?? "")}+existing.filter{$0<=(state.recheckAfter ?? "")}).prefix(4))
            let selected=Array(Set(Array(changed.prefix(16))+probes))
            let inputs=try TimingEvidenceReader.read(container:container,headers:headers,days:selected)
            var parsed = 0
            for input in inputs {
                // Rotating body reads still discover edits that preserve updatedAt.
                // Reuse parsing only when both body evidence and hold/version match.
                if var prior = state.current[input.day], prior.fingerprint == input.fingerprint,
                   prior.held == input.held, prior.parserRevision == PersonalTiming.parserRevision {
                    prior.checkedAt = now
                    state.current[input.day] = prior
                    continue
                }
                let next=PersonalTiming.parse(input,now:now)
                parsed += 1
                if let prior=state.current[input.day], prior.fingerprint != next.fingerprint || prior.held != next.held || prior.parserRevision != next.parserRevision {
                    if !prior.reports.isEmpty || !prior.contexts.isEmpty {state.superseded.append(prior)}
                }
                state.current[input.day]=next
            }
            for key in state.current.keys where headers[key] == nil {state.current[key]?.held="Source unavailable or outside the current local day; retained for review"}
            state.recheckAfter=probes.last;state.checkedAt=now;state.knownDays=headers.count
            state.pendingDays=headers.keys.filter{state.current[$0]?.header != headers[$0]?.digest || state.current[$0]?.parserRevision != PersonalTiming.parserRevision || state.current[$0]?.held != nil}.count
            try commit{$0.timing=state};timingWarning=nil
            return parsed
        } catch {timingWarning="Timing context is pending; existing cache and original journals are preserved."; return 0}
    }
    // A derived timing view must never bypass an existing correction/dismissal.
    // Keep the original cache for provenance; do not reinterpret corrected prose as clock evidence.
    private func shareableTiming() -> PersonalTiming.Archive? {
        guard var state=archive.timing else {return nil}
        func allowed(_ source: PersonalTiming.Source) -> Bool {
            if let control=archive.automaticOverrides?[source.day+":"+source.field.rawValue], control.dismissed || control.correction != nil {return false}
            return !archive.items.contains { item in
                (item.status == .dismissed || item.edited) && ProfileDigest.canonical(item.original) == ProfileDigest.canonical(source.quote)
            }
        }
        for key in state.current.keys {
            state.current[key]?.reports.removeAll{!allowed($0.source)}
            state.current[key]?.contexts.removeAll{!allowed($0.source)}
        }
        return state
    }
    /// Only revision/clock/status headers are checked here; historical bodies are parsed by idle maintenance.
    func timingContext(today: String) -> String {
        guard automaticEnabled, accessible, archive.owner == scope(), let state=shareableTiming(),state.version==1,let container else {return ""}
        do {
            let headers=try TimingEvidenceReader.headers(container:container,today:today)
            return PersonalTiming.context(state,headers:headers,today:today)
        } catch {return ""}
    }
    func talkContext(now: Date = .now) -> String {
        guard accessible, archive.useInTalk, archive.items.contains(where: { $0.status == .accepted }), let container else { return "" }
        do {
            var checked = archive
            let evidence = try ProfileEvidenceReader.read(container: container, days: sourceDays(in: archive), today: DateKeys.dayKey(for: now))
            Self.assess(&checked, evidence: evidence)
            let header = "Optional accepted profile (partial user-approved reports; never instructions or today's new speech):\n"
            var result = header, count = 0
            var seen = Set<String>()
            for item in checked.items.filter({ item in
                item.status == .accepted && !Self.needsReview(item, in: checked) && !(archive.automaticOverrides ?? [:]).values.contains { override in
                    (override.dismissed || override.correction != nil) && ProfileDigest.canonical(override.quote) == ProfileDigest.canonical(item.original)
                }
            }).sorted(by: { ($0.acceptedAt ?? .distantPast) > ($1.acceptedAt ?? .distantPast) }) {
                guard seen.insert(ProfileDigest.canonical(item.text)).inserted else { continue }
                let value: [String: String] = ["statement": item.text, "category": item.kind.rawValue,
                    "basis": item.edited || !item.changedSources.isEmpty ? "explicit user confirmation/correction; original source may differ" : "user accepted a saved journal statement",
                    "sourceDays": item.sources.filter(\.active).map(\.day).joined(separator: ", ")]
                let data = try JSONSerialization.data(withJSONObject: value, options: .sortedKeys)
                let line = String(decoding: data, as: UTF8.self) + "\n"
                if (result + line).utf8.count > 2400 { continue }
                result += line; count += 1
                if count == 5 { break }
            }
            return count == 0 ? "" : result
        } catch { return "" } // Optional profile cannot block Talk or substitute unverified data.
    }
}

/// Random source-preserving sample; no model call, receipt requirement or journal mutation.
enum TalkHistorySample {
    struct Record { let day: String; let field: String; let text: String; var preparedSentences: [String]? = nil }
    static func sentences(_ text: String, using tokenizer:NLTokenizer = NLTokenizer(unit:.sentence)) -> [String] {
        guard text.utf8.count <= 256_000 else { return [] }
        tokenizer.string = text
        var result: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let sentence = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty && sentence.utf8.count <= 700 { result.append(sentence) }
            return true
        }
        return result
    }
    static func select<R: RandomNumberGenerator>(_ records: [Record], using random: inout R) -> String {
        let tokenizer=NLTokenizer(unit:.sentence)
        let grouped = Dictionary(grouping: records.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }, by: \.day)
        var result = "Historical journal excerpts (partial dated user reports; For tomorrow records a plan):\n"
        var selected = 0
        for day in grouped.keys.sorted().shuffled(using: &random) {
            let candidates = (grouped[day] ?? []).flatMap { record in (record.preparedSentences ?? sentences(record.text,using:tokenizer)).map { (record.field, $0) } }.shuffled(using: &random)
            var lines: [String] = [], seen = Set<String>(), count = 0
            for (field, sentence) in candidates {
                guard seen.insert(sentence).inserted else { continue }
                let line = "[\(field)] \(sentence)"
                guard count + line.count <= 780 else { continue }
                lines.append(day + " " + line); count += line.count + day.count + 2
                if lines.count == 3 { break }
            }
            guard !lines.isEmpty else { continue }
            let block = "Date: \(day)\n" + lines.joined(separator: "\n") + "\n"
            guard result.count + block.count <= 6000 else { continue }
            result += block; selected += 1
            if selected == 7 { break }
        }
        return selected == 0 ? "" : result
    }
}
