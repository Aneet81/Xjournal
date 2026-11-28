import Foundation
import CryptoKit

struct JournalImportDraft: Codable {
    enum Phase: String, Codable { case empty, reading, paused, review, saving, complete }
    enum FileState: String, Codable { case waiting, reading, ready, failed }
    struct File: Codable, Identifiable {
        var id = UUID()
        var name: String
        var ext: String
        var fingerprint: String
        var state: FileState = .waiting
        var completedPages = 0
        var totalPages = 0
        var problem: String?
        var diskName: String { id.uuidString + "." + ext }
    }
    struct Entry: Codable, Identifiable {
        var id = UUID()
        var fileID: UUID
        var sourceName: String
        var page: Int
        var sourceID: String
        var date: String
        var text: String
        var included = true
        var existing = false
        var expected: HistoricalJournalBatch.Snapshot?
    }
    var id = UUID()
    var owner: String
    var updatedAt = Date.now
    var phase: Phase = .empty
    var files: [File] = []
    var entries: [Entry] = []
    var savedCount = 0
    var notifyWhenReady = false
    static func fingerprint(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

/// Conservative date boundaries. Ambiguous numeric headings produce a review item, never a guessed day.
enum JournalImportDates {
    static func valid(_ day: String, now: Date = .now) -> Bool {
        guard day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
              let date = DateKeys.date(forDayKey: day), DateKeys.dayKey(for: date) == day else { return false }
        return date <= Calendar.current.startOfDay(for: now)
    }
    static func heading(_ line: String) -> (matched: Bool, day: String?) {
        let value = String(line.split(separator: "\t", omittingEmptySubsequences: false).first ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "#:"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count <= 64 else { return (false, nil) }
        if value.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil { return (true, value) }
        if value.range(of: #"^\d{1,2}[/.-]\d{1,2}[/.-]\d{4}$"#, options: .regularExpression) != nil {
            let parts = value.split(whereSeparator: { "/.-".contains($0) }).compactMap { Int($0) }
            guard parts.count == 3 else { return (true, nil) }
            if parts[0] > 12 { return (true, String(format: "%04d-%02d-%02d", parts[2], parts[1], parts[0])) }
            if parts[1] > 12 { return (true, String(format: "%04d-%02d-%02d", parts[2], parts[0], parts[1])) }
            if parts[0] == parts[1] { return (true, String(format: "%04d-%02d-%02d", parts[2], parts[0], parts[1])) }
            return (true, nil)
        }
        // Only date-shaped whole headings, not a date mentioned inside a journal sentence.
        guard value.range(of: #"^(?:(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun)[a-z]*,?\s+)?(?:[A-Za-z]+\s+\d{1,2},?\s+\d{4}|\d{1,2}\s+[A-Za-z]+\s+\d{4})$"#, options: .regularExpression) != nil else { return (false, nil) }
        for format in ["MMMM d, yyyy", "MMM d, yyyy", "MMMM d yyyy", "MMM d yyyy", "d MMMM yyyy", "d MMM yyyy", "EEEE, MMMM d, yyyy", "EEEE MMMM d yyyy"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = .current
            formatter.dateFormat = format
            formatter.isLenient = false
            if let date = formatter.date(from: value) { return (true, DateKeys.dayKey(for: date)) }
        }
        return (true, nil)
    }
    static func extract(_ pages: [JournalDocumentPage], file: JournalImportDraft.File) -> [JournalImportDraft.Entry] {
        var entries: [JournalImportDraft.Entry] = []
        var day = "", text = "", startPage = 1
        func flush() {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { text = ""; return }
            let source = file.fingerprint + ":" + String(entries.count) + ":" + text
            entries.append(.init(fileID: file.id, sourceName: file.name, page: startPage,
                                 sourceID: JournalImportDraft.fingerprint(Data(source.utf8)), date: day, text: text))
            text = ""
        }
        for page in pages {
            for line in page.text.components(separatedBy: "\n") {
                let match = heading(line)
                if match.matched {
                    flush(); day = match.day ?? ""; startPage = page.number
                } else if text.isEmpty { startPage = page.number }
                text += (text.isEmpty ? "" : "\n") + line
            }
        }
        flush()
        return entries
    }
}

/// Account-bound protected recovery, separate from cloud snapshots and ordinary journal text.
struct JournalImportDisk {
    let directory: URL
    init(root: URL = URL.applicationSupportDirectory.appending(path: "JournalImports"), owner: String) {
        directory = root.appending(path: JournalImportDraft.fingerprint(Data(owner.utf8)))
    }
    func prepare() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700, .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var url = directory
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
    func save(_ draft: JournalImportDraft) throws {
        try prepare()
        let url = directory.appending(path: "draft.json")
        try JSONEncoder().encode(draft).write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    func load(owner: String, now: Date = .now) throws -> JournalImportDraft? {
        let url = directory.appending(path: "draft.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let draft = try JSONDecoder().decode(JournalImportDraft.self, from: Data(contentsOf: url))
        guard draft.files.count <= 10, draft.entries.count <= 2500,
              draft.files.allSatisfy({ JournalDocumentReader.supportedExtensions.contains($0.ext) || $0.state == .failed && !$0.ext.contains("/") }) else {
            throw JournalDocumentError.message("The saved import is invalid.")
        }
        guard draft.owner == owner else { throw JournalDocumentError.message("This import belongs to another account.") }
        return draft
    }
    func file(_ item: JournalImportDraft.File) -> URL { directory.appending(path: item.diskName) }
    func discardTemporaryImport() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }
    func removeCopies(_ files: [JournalImportDraft.File]) throws {
        for item in files {
            let url = file(item)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
    }
}
