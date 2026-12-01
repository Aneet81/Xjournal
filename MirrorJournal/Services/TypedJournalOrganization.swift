import Foundation
import CryptoKit
import Observation
import SwiftData

/// Embedded children of one local journal day. No fake voice session or cloud receipt rows.
@MainActor @Observable final class TypedJournalOrganization {
    private let persist:(ModelContext) throws -> Void
    init(persist:@escaping (ModelContext) throws -> Void = {try $0.save()}) {self.persist=persist}
    struct Job: Codable, Identifiable {
        let id: UUID
        let owner: String
        let section: String
        let text: String
        let createdAt: Date
        let prefixBytes: Int
        let prefixHash: String
        let editVersions:[String:Int]
        var held = false
        var attempts = 0
        var nextAttemptAt: Date = .distantPast
        var result: FullJournalFields?
        var journalSnapshot: Bool?
    }
    struct State: Codable { var jobs: [Job] = []; var existingEnrollment: String?; var savedJournalVersions: Set<String>? }
    enum Failure: Error { case unavailable, invalidState, changedSource }
    private(set) var running = false
    private(set) var failed = false

    private static func digest(_ data:Data) -> String {SHA256.hash(data:data).map {String(format:"%02x",$0)}.joined()}
    static func state(_ entry: DailyEntry) throws -> State {
        let state=try entry.typedOrganizationData.map { try JSONDecoder().decode(State.self, from: $0) } ?? State()
        guard Set(state.jobs.map(\.id)).count==state.jobs.count,
              state.jobs.allSatisfy({ !$0.owner.isEmpty && !$0.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && ManualJournalEdit.Section(rawValue:$0.section) != nil && (0...3).contains($0.attempts) && $0.prefixBytes>0 && $0.prefixHash.count==64 && $0.createdAt.timeIntervalSince1970.isFinite && $0.nextAttemptAt.timeIntervalSince1970.isFinite }) else {throw Failure.invalidState}
        return state
    }
    static func store(_ state: State, in entry: DailyEntry) throws {
        if state.jobs.isEmpty && state.existingEnrollment == nil && state.savedJournalVersions == nil {entry.typedOrganizationData=nil}
        else {entry.typedOrganizationData=try JSONEncoder().encode(state)}
    }
    static func save(_ text: String, section: ManualJournalEdit.Section, entry: DailyEntry,
                     owner: String, trackJournalVersion: Bool = false, persist: () -> Bool) -> Bool {
        if section != .journal {
            return saveAddition(text, section: section, entry: entry, owner: owner, trackJournalVersion: trackJournalVersion, persist: persist)
        }
        let previous = entry.originalTypedSourcesData
        do {
            var sources = try TypedJournalSource.load(previous)
            sources.append(.init(id: UUID(), text: text, createdAt: .now))
            let encoded = try JSONEncoder().encode(sources)
            return saveAddition(text, section: section, entry: entry, owner: owner,
                                trackJournalVersion: trackJournalVersion, persist: {
                entry.originalTypedSourcesData = encoded
                guard persist() else { entry.originalTypedSourcesData = previous; return false }
                return true
            })
        } catch { return false }
    }
    private static func saveAddition(_ text: String, section: ManualJournalEdit.Section, entry: DailyEntry,
                     owner: String, trackJournalVersion: Bool = false, persist: () -> Bool) -> Bool {
        if section != .journal {
            let versions = entry.manualEditVersionsData
            guard let field = ManualJournalEdit.fieldPaths.first(where: { $0.value == section.path })?.key,
                  ManualJournalEdit.recordEdit(field, entry: entry) else { return false }
            if ManualJournalEdit.append(text, to: section, entry: entry, save: persist) { return true }
            entry.manualEditVersionsData = versions
            return false
        }
        if trackJournalVersion && isYesterday(entry.dayKey) {
            return ManualJournalEdit.append(text, to: section, entry: entry) {
                do {
                    if try enrollJournalSnapshot(entry: entry, owner: owner, now: .now, persist: persist) { return true }
                    return persist()
                } catch { return false }
            }
        }
        let old = entry.typedOrganizationData
        do {
            var state = try state(entry)
            let current=entry[keyPath:section.path]
            let source=current.isEmpty ? text : current+"\n"+text
            let hash = digest(Data(source.utf8))
            if trackJournalVersion && current.isEmpty {
                // Record the exact version without making this append job require whole-journal equality.
                state.savedJournalVersions = (state.savedJournalVersions ?? []).union([owner + ":" + hash])
            }
            state.jobs.append(Job(id:UUID(),owner:owner,section:section.rawValue,text:text,createdAt:.now,prefixBytes:source.utf8.count,prefixHash:hash,editVersions:try ManualJournalEdit.editVersions(entry)))
            try store(state,in:entry)
            guard ManualJournalEdit.append(text,to:section,entry:entry,save:persist) else {
                entry.typedOrganizationData=old; return false
            }
            return true
        } catch { entry.typedOrganizationData=old; return false }
    }
    static func isYesterday(_ day: String, now: Date = .now, calendar: Calendar = .current) -> Bool {
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: now) else { return false }
        return day == DateKeys.dayKey(for: yesterday, calendar: calendar)
    }

    /// An explicit Save enrolls the exact persisted text and retains the version receipt after application.
    @discardableResult static func saveYesterdayJournal(entry: DailyEntry, owner: String, now: Date = .now,
                                                        persist: () -> Bool) throws -> Bool {
        guard isYesterday(entry.dayKey, now: now) else { throw Failure.invalidState }
        let previous = entry.originalTypedSourcesData
        var sources = try TypedJournalSource.load(previous)
        sources.append(.init(id: UUID(), text: entry.journal, createdAt: now))
        let encoded = try JSONEncoder().encode(sources)
        return try enrollJournalSnapshot(entry: entry, owner: owner, now: now, persist: {
            entry.originalTypedSourcesData = encoded
            guard persist() else { entry.originalTypedSourcesData = previous; return false }
            return true
        })
    }

    private static func enrollJournalSnapshot(entry: DailyEntry, owner: String, now: Date,
                                              persist: () -> Bool) throws -> Bool {
        guard !owner.isEmpty else { throw Failure.invalidState }
        let text = entry.journal
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let hash = digest(Data(text.utf8))
        let receipt = owner + ":" + hash
        let previous = entry.typedOrganizationData
        var state = try state(entry)
        guard !(state.savedJournalVersions ?? []).contains(receipt) else { return false }
        state.savedJournalVersions = (state.savedJournalVersions ?? []).union([receipt])
        // An earlier Add to Journal may already have queued these exact words.
        if !state.jobs.contains(where: { $0.owner == owner && $0.section == ManualJournalEdit.Section.journal.rawValue && $0.text == text && $0.prefixHash == hash }) {
            state.jobs.append(Job(id: UUID(), owner: owner, section: ManualJournalEdit.Section.journal.rawValue,
                text: text, createdAt: now, prefixBytes: text.utf8.count, prefixHash: hash,
                editVersions: try ManualJournalEdit.editVersions(entry), journalSnapshot: true))
        }
        try store(state, in: entry)
        guard persist() else { entry.typedOrganizationData = previous; throw Failure.unavailable }
        return true
    }

    /// Explicit operator enrollment only; never scans or infers earlier typed history.
    /// The marker and queued source commit together and survive successful application.
    #if DEBUG
    @discardableResult static func enqueueExistingJournal(entry:DailyEntry,expectedOwner:String,owner:String?,context:ModelContext) throws -> Bool {
        guard owner==expectedOwner,!expectedOwner.isEmpty else {throw Failure.invalidState}
        var state=try state(entry)
        if state.existingEnrollment == expectedOwner {return false}
        guard state.existingEnrollment == nil,state.jobs.isEmpty,
              DateKeys.isValidDayKey(entry.dayKey),
              !entry.journal.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {throw Failure.invalidState}
        let old=entry.typedOrganizationData
        state.existingEnrollment=expectedOwner
        state.jobs.append(Job(id:UUID(),owner:expectedOwner,section:ManualJournalEdit.Section.journal.rawValue,text:entry.journal,createdAt:.now,prefixBytes:entry.journal.utf8.count,prefixHash:digest(Data(entry.journal.utf8)),editVersions:try ManualJournalEdit.editVersions(entry)))
        try store(state,in:entry)
        do {try context.save();return true} catch {entry.typedOrganizationData=old;throw error}
    }
    static func enrollRequestedExistingJournal(environment:[String:String],owner:String?,context:ModelContext) throws {
        guard let day=environment["JOURNAL_ORGANIZE_EXISTING_DAY"],let expectedOwner=environment["JOURNAL_ORGANIZE_EXISTING_OWNER"] else {return}
        guard expectedOwner.hasPrefix("account:"),owner==expectedOwner,
              let entry=try context.fetch(FetchDescriptor<DailyEntry>(predicate:#Predicate {$0.dayKey == day})).first else {throw Failure.invalidState}
        try enqueueExistingJournal(entry:entry,expectedOwner:expectedOwner,owner:owner,context:context)
    }
    #endif
    static func showsYesterdayRating(day: String, hasRating: Bool, now: Date = .now, calendar: Calendar = .current) -> Bool {
        guard let yesterday=calendar.date(byAdding:.day,value:-1,to:now) else {return false}
        return !hasRating && day == DateKeys.dayKey(for:yesterday,calendar:calendar)
    }
    static func retry(entry:DailyEntry,owner:String,context:ModelContext) throws {
        let old=entry.typedOrganizationData
        var state=try state(entry)
        for i in state.jobs.indices where state.jobs[i].owner==owner {
            state.jobs[i].attempts=0;state.jobs[i].nextAttemptAt = .distantPast
        }
        try store(state,in:entry)
        do {try context.save()} catch {entry.typedOrganizationData=old;throw error}
    }
    /// The input append and the queue are saved together. Durable results precede application.
    /// Removing a job and applying fields share a single SQLite transaction, preventing replay.
    func pump(context: ModelContext, sharingAllowed: () -> Bool, scope: () -> String?, stamp: () -> String?, idle: () -> Bool,
              now: Date = .now, organize: (String) async throws -> FullJournalFields,
              backup: () async -> Void) async {
        guard !running, idle(), let owner=scope(), let lease=stamp() else {return}
        running=true;failed=false; defer {running=false}
        do {
            let entries=try context.fetch(FetchDescriptor<DailyEntry>(predicate:#Predicate {$0.typedOrganizationData != nil},sortBy:[SortDescriptor(\.dayKey)]))
            for entry in entries {
                do {
                while idle(), scope()==owner, stamp()==lease {
                    var state=try Self.state(entry)
                    guard let index=state.jobs.firstIndex(where:{$0.owner==owner && !$0.held && ($0.result != nil || ($0.attempts<3 && $0.nextAttemptAt<=now))}) else {break}
                    let id=state.jobs[index].id
                    if state.jobs[index].journalSnapshot == true, state.jobs[index].text != entry.journal {
                        let previous = entry.typedOrganizationData
                        state.jobs[index].held = true
                        try Self.store(state, in: entry)
                        do { try persist(context) } catch { entry.typedOrganizationData = previous; throw error }
                        failed = true
                        continue
                    }
                    if state.jobs[index].result == nil {
                        guard sharingAllowed() else { return }
                        state.jobs[index].attempts += 1
                        state.jobs[index].nextAttemptAt=now.addingTimeInterval(Double(state.jobs[index].attempts)*60)
                        let before=entry.typedOrganizationData
                        try Self.store(state,in:entry)
                        do {try persist(context)} catch {entry.typedOrganizationData=before;throw error}
                        let result:FullJournalFields
                        do {result=try await AIUsageContext.$requestID.withValue(state.jobs[index].id.uuidString) { try await organize("User: " + state.jobs[index].text) }}
                        catch {failed=true; break}
                        guard scope()==owner,stamp()==lease else {return}
                        // New additions made during the request remain in this current queue.
                        state=try Self.state(entry)
                        guard let current=state.jobs.firstIndex(where:{$0.id==id && $0.owner==owner}) else {throw Failure.invalidState}
                        state.jobs[current].result=result
                        let prior=entry.typedOrganizationData
                        try Self.store(state,in:entry)
                        do {try persist(context)} catch {entry.typedOrganizationData=prior;throw error}
                    }
                    guard idle(),scope()==owner,stamp()==lease else {return}
                    do {try apply(id:id,entry:entry,context:context,now:now)}
                    catch Failure.changedSource {
                        var heldState=try Self.state(entry)
                        if let index=heldState.jobs.firstIndex(where:{$0.id==id}) {heldState.jobs[index].held=true}
                        try Self.store(heldState,in:entry);try persist(context)
                        failed=true;continue
                    }
                    await backup()
                }
                } catch {failed=true;continue}
            }
        } catch {failed=true}
    }
    private func apply(id:UUID,entry:DailyEntry,context:ModelContext,now:Date) throws {
        var state=try Self.state(entry)
        guard let i=state.jobs.firstIndex(where:{$0.id==id}),let result=state.jobs[i].result,
              let section=ManualJournalEdit.Section(rawValue:state.jobs[i].section) else {throw Failure.invalidState}
        let job=state.jobs[i],bytes=Data(entry[keyPath:section.path].utf8)
        guard (job.journalSnapshot != true || bytes == Data(job.text.utf8)), bytes.count>=job.prefixBytes,Self.digest(Data(bytes.prefix(job.prefixBytes)))==job.prefixHash else {throw Failure.changedSource}
        let oldQueue=entry.typedOrganizationData,oldUpdate=entry.updatedAt,oldPending=entry.needsCloudSync
        let paths=ManualJournalEdit.fieldPaths
        let versions=try ManualJournalEdit.editVersions(entry)
        let prior=paths.mapValues {entry[keyPath:$0]}
        let oldRating=entry.rating,oldNumber=entry.ratingNumber
        let values=["journal":result.journal,"learned":result.learned,"forTomorrow":result.forTomorrow,"didRight":result.didRight,"didWrong":result.didWrong,"wakeUp":result.wakeUp,"bedtime":result.bedtime,"studyHours":result.studyHours,"workHours":result.workHours]
        for name in FullJournalFields.textNames {
            guard name != "journal", let path=paths[name],path != section.path,
                  (versions[name] ?? 0)==(job.editVersions[name] ?? 0) else {continue}
            let text=values[name] ?? ""
            guard !text.isEmpty else {continue}
            if ["wakeUp","bedtime","studyHours","workHours"].contains(name) {
                guard entry[keyPath:path].isEmpty,
                      name != "wakeUp" || entry.wakeEditedAt == nil,
                      name != "bedtime" || entry.sleepEditedAt == nil else {continue}
                entry[keyPath:path]=text
            } else if !(("\n" + entry[keyPath:path] + "\n").contains("\n" + text + "\n")) {
                entry[keyPath:path]=entry[keyPath:path].isEmpty ? text : entry[keyPath:path]+"\n"+text
            }
        }
        if !entry.hasRating,(versions["rating"] ?? 0)==(job.editVersions["rating"] ?? 0),let rating=result.rating,rating>=0,rating<=5 {entry.ratingNumber=rating;entry.rating=nil}
        state.jobs.remove(at:i);try Self.store(state,in:entry)
        entry.updatedAt=max(entry.updatedAt,Date.now).addingTimeInterval(0.001);entry.needsCloudSync=true
        do {try persist(context)} catch {
            for (name,path) in paths {entry[keyPath:path]=prior[name] ?? ""}
            entry.rating=oldRating;entry.ratingNumber=oldNumber
            entry.typedOrganizationData=oldQueue;entry.updatedAt=oldUpdate;entry.needsCloudSync=oldPending
            throw error
        }
    }
}
