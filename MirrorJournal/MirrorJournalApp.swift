import SwiftData
import SwiftUI

@main
struct MirrorJournalApp: App {
    var body: some Scene {
        WindowGroup {
            AppRootView()
        }
        .modelContainer(for: [DailyEntry.self, AIFinding.self])
    }
}

