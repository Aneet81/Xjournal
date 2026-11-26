import Foundation
import Observation
import Supabase

enum MicAccent: String, Codable, CaseIterable {
    case original, green, blue, purple
}

struct PersonalLayout: Codable, Equatable {
    private var fields: [String: AnyJSON] = [:]
    init() {}
    init(from decoder: Decoder) throws { fields = try [String: AnyJSON](from: decoder) }
    func encode(to encoder: Encoder) throws { try fields.encode(to: encoder) }
    var micAccent: MicAccent {
        get { fields["micAccent"]?.stringValue.flatMap(MicAccent.init) ?? .original }
        set { fields["micAccent"] = .string(newValue.rawValue) }
    }
    var glow: Bool? {
        get { fields["glow"]?.boolValue }
        set { fields["glow"] = newValue.map(AnyJSON.bool) }
    }
    var settings: [String: String]? {
        get { fields["settings"]?.objectValue?.compactMapValues(\.stringValue) }
        set {
            var options = fields["settings"]?.objectValue ?? [:]
            for (key, value) in newValue ?? [:] { options[key] = .string(value) }
            fields["settings"] = .object(options)
        }
    }
}

@MainActor @Observable
final class PersonalLayoutStore {
    private struct Record: Codable {
        var applied: PersonalLayout
        var previous: PersonalLayout?
        var pending = false
        var bases: [UUID] = []
        var revision: UUID
    }

    private let directory: URL
    private var bindingID = UUID()
    private var owner: UUID?
    private var record = Record(applied: .init(), revision: UUID())
    private(set) var restoredRevision: UUID?
    private(set) var hasCachedLayout = false
    var request = ""
    private(set) var draft: PersonalLayout?
    private(set) var error: String?
    var revision: UUID { record.revision }
    var hasPendingWrite: Bool { record.pending }
    var displayed: PersonalLayout { draft ?? record.applied }
    var canUndo: Bool { record.previous != nil }
    var available: Bool { owner != nil }

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "PersonalLayout")) {
        self.directory = directory
    }

    private func file(_ owner: UUID) -> URL { directory.appending(path: owner.uuidString + ".json") }

    func bind(_ id: UUID?) {
        guard id != owner else { return }
        request = ""
        restoredRevision = nil
        hasCachedLayout = false
        bindingID = UUID()
        owner = id
        draft = nil
        error = nil
        record = Record(applied: .init(), revision: UUID())
        guard let id else { return }
        do {
            record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: file(id)))
            hasCachedLayout = true
        }
        catch let failure as CocoaError where failure.code == .fileReadNoSuchFile { }
        catch {
            owner = nil
            self.error = "Your saved layout could not be opened."
        }
    }

    func preview(_ accent: MicAccent) {
        guard available else { return }
        var proposal = record.applied
        proposal.micAccent = accent
        draft = proposal
    }

    func preview(_ layout: PersonalLayout) {
        guard available else { return }
        draft = layout
    }

    var previewTab: LayoutTab? {
        guard let draft else { return nil }
        let changed = Set((draft.settings ?? [:]).keys).filter { draft.option($0) != record.applied.option($0) }
        if changed.contains("opening") { return draft.opening }
        for (id, original): (String, LayoutTab) in [("mic", .voice), ("calendar", .journal), ("rating", .voice)] + PersonalLayout.defaultCards.map({ ($0, LayoutTab.journal) }) {
            if changed.contains(where: { $0.hasPrefix(id + ".") }) || (id == "mic" && draft.micAccent != record.applied.micAccent) {
                let tab = draft.option(id + ".tab").flatMap(LayoutTab.init) ?? original
                return draft.tabs.contains(tab) ? tab : draft.opening
            }
        }
        let journalSections = ["learned", "tomorrow", "right", "wrong", "journal", "cards"]
        if draft.tabs.contains(.journal), changed.contains(where: { key in journalSections.contains { key.hasPrefix($0 + ".") } }) {
            return .journal
        }
        return draft.opening
    }

    func cancel() { draft = nil }
    func apply() {
        guard let draft else { return }
        save(draft, previous: record.applied)
    }
    func undo() {
        guard let previous = record.previous else { return }
        save(previous, previous: nil)
    }

    private func save(_ layout: PersonalLayout, previous: PersonalLayout?) {
        guard let owner else { return }
        var bases = record.bases
        bases.append(record.revision)
        let next = Record(applied: layout, previous: previous, pending: true, bases: bases, revision: UUID())
        do {
            try persist(next, owner: owner)
            draft = nil
            request = ""
            error = nil
        } catch { self.error = "Your layout could not be saved. Try again." }
    }

    private func persist(_ next: Record, owner: UUID) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: file(owner), options: .atomic)
        record = next
        hasCachedLayout = true
    }

    func synchronize(using exchange: (UUID, LayoutCloudRow?, [UUID]) async throws -> LayoutCloudRow?) async throws {
        guard let owner, draft == nil else { return }
        let binding = bindingID
        let snapshot = record
        let upload = snapshot.pending ? LayoutCloudRow(user_id: owner, revision: snapshot.revision,
                                                      version: 1, layout: snapshot.applied) : nil
        guard let row = try await exchange(owner, upload, snapshot.bases),
              !Task.isCancelled, bindingID == binding, self.owner == owner, record.revision == snapshot.revision,
              draft == nil, row.user_id == owner, row.version > 0 else { return }
        if row.revision == snapshot.revision {
            guard snapshot.pending, row.layout == snapshot.applied else { return }
            var acknowledged = snapshot
            acknowledged.pending = false
            acknowledged.bases = []
            try persist(acknowledged, owner: owner)
        } else {
            // A newer cloud edit wins. Undo can recover this phone's displaced edit.
            try persist(Record(applied: row.layout, previous: snapshot.pending ? snapshot.applied : nil, revision: row.revision), owner: owner)
            restoredRevision = row.revision
        }
    }
}

enum LayoutTab: String, CaseIterable, Identifiable {
    case voice, journal
    var id: Self { self }
    var title: String { self == .voice ? "Let’s Talk" : "Today’s Journal" }
    var icon: String { self == .voice ? "waveform" : "calendar" }
}

extension PersonalLayout {
    func option(_ key: String) -> String? { settings?[key] }
    mutating func set(_ key: String, _ value: String) {
        settings = (settings ?? [:]).merging([key: value]) { _, new in new }
    }
    static let reflectionTitles = ["learned": "Learned", "tomorrow": "Tomorrow", "right": "Things I did right", "wrong": "Things I did wrong"]
    static let defaultCards = ["learned", "tomorrow", "right", "wrong"]
    var cards: [String] {
        let proposed = option("cards.order")?.split(separator: ",").map(String.init) ?? []
        var order: [String] = []
        for id in proposed + Self.defaultCards where Self.defaultCards.contains(id) && !order.contains(id) {
            order.append(id)
        }
        return order
    }
    func cardTitle(_ id: String, original: String) -> String {
        guard let label = option(id + ".title"), !label.isEmpty, label.count <= 40,
              !label.contains(where: { $0.isNewline || $0.asciiValue == 0 }) else { return original }
        return label
    }
    var tabs: [LayoutTab] {
        let ordered: [LayoutTab] = option("first") == "journal" ? [.journal, .voice] : [.voice, .journal]
        return ordered.filter { option($0.rawValue) != "hidden" }
    }
    var opening: LayoutTab {
        let preferred = LayoutTab(rawValue: option("opening") ?? "") ?? .voice
        return tabs.contains(preferred) ? preferred : tabs.first ?? .voice
    }
    func shows(_ id: String, in tab: LayoutTab, original: LayoutTab) -> Bool {
        option(id + ".visible") != "hidden" && (option(id + ".tab").flatMap(LayoutTab.init) ?? original) == tab
    }
}
