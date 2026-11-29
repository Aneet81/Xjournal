#if DEBUG && targetEnvironment(simulator)
import Foundation
import SwiftData

extension JournalAppRuntime {
    func prepareMicFailureFixture(context: ModelContext) async throws {
        let env = ProcessInfo.processInfo.environment
        guard let id = env["JOURNAL_UI_TEST_ID"], UUID(uuidString: id) != nil,
              let fixture = env["JOURNAL_MIC_FAILURE_FIXTURE"] else { return }
        voice.offline.useConnectedFixture()
        switch fixture {
        case "start":
            voice.webRTCSetup = nil
            voice.startCredential = { nil }
            consent.bind(supabase.aiSharingScope)
            try consent.choose(true, journalServices: true)
        case "transcription":
            guard let scope = supabase.offlineRecordingScope else { return }
            let job = OfflineRecording(owner: scope)
            job.failures = 2
            context.insert(job)
            try context.save()
            offlineTranscribe = { _ in throw URLError(.cannotDecodeContentData) }
            await processOfflineRecordings()
            offlineTranscribe = { _ in "Synthetic microphone retry succeeded." }
        default: break
        }
    }
}
#endif
