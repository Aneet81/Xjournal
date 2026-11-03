#if DEBUG
import Foundation

/// Opt-in, content-free physical-device read proof. No AI call or data mutation.
@MainActor enum DayMemoryProbe {
    static func run(day:String,backup:SupabaseBackup) async {
        let report:[String:Any]
        do {
            let memory=try await backup.readDayMemory(day)
            let (sources,issues)=memory.sources()
            report=["day":day,"source":"Supabase authenticated SELECT","counts":Dictionary(grouping:memory.records,by:\.table).mapValues(\.count),
                    "sourcePieces":sources.count,"coverageIssues":issues.count,"generatedAt":ISO8601DateFormatter().string(from:.now),"ok":true]
        } catch {
            report=["day":day,"ok":false,"errorType":String(describing:type(of:error)),"generatedAt":ISO8601DateFormatter().string(from:.now)]
        }
        if let data=try? JSONSerialization.data(withJSONObject:report,options:.sortedKeys) {
            try? data.write(to:URL.cachesDirectory.appending(path:"JournalDayMemoryProbe.json"),options:.atomic)
        }
    }
}
#endif
