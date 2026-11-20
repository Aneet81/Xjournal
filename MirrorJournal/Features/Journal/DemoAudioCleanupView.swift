#if DEBUG
import SwiftUI

struct DemoAudioCleanupView: View {
    let voice: VoiceJournalCoordinator
    @State private var selection: [AudioRecoveryLedger.RecordingInventory] = []
    @State private var message = ""
    @State private var finished = false
    var body: some View {
        NavigationStack {
            List {
                Text("Only the recordings listed below will be deleted. Saved journals and conversations stay.")
                ForEach(selection, id: \.id) { item in
                    VStack(alignment: .leading) {
                        Text(item.stoppedAt ?? .distantPast, style: .date)
                        Text(item.id.uuidString).font(.caption.monospaced())
                        Text(item.audioName).font(.caption)
                    }
                }
                if !message.isEmpty { Text(message) }
                Button("Delete these demo recordings", role: .destructive) {
                    do {
                        guard !voice.isActive, !voice.isProcessing else { return }
                        try voice.audioRecovery.deleteReviewedAudio(selection, directory: VoiceJournalCoordinator.audioDirectory)
                        voice.refreshDemoAudioStatus()
                        finished = true; message = "Deleted \(selection.count) demo recordings. Saved journals kept."
                    } catch { message = "Deletion stopped. Remaining recordings are kept." }
                }.disabled(selection.count != 9 || finished || voice.isActive || voice.isProcessing)
            }.navigationTitle("Demo audio cleanup")
            .task {
                do {
                    selection = try voice.audioRecovery.recordingInventory().filter {
                        $0.stoppedAt.map { ("2026-11-07"..<"2026-11-14").contains(DateKeys.dayKey(for: $0)) } == true
                    }
                    if selection.count != 9 { message = "Expected nine old demo recordings; deletion is disabled." }
                } catch { message = "Recording metadata unavailable; deletion is disabled." }
            }
        }
    }
}
#endif
