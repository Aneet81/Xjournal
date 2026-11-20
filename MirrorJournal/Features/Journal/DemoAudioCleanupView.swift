#if DEBUG
import SwiftUI

struct DemoAudioCleanupView: View {
    let voice: VoiceJournalCoordinator
    @State private var selection: [AudioRecoveryLedger.RecordingInventory] = []
    @State private var message = ""
    @State private var validSelection = false
    private func delete(_ items: [AudioRecoveryLedger.RecordingInventory]) {
        guard validSelection, !voice.isActive, !voice.isProcessing else { return }
        do {
            try voice.audioRecovery.deleteReviewedAudio(items, directory: VoiceJournalCoordinator.audioDirectory)
            let removed = Set(items.map(\.id))
            selection.removeAll { removed.contains($0.id) }
            voice.refreshDemoAudioStatus()
            message = "Deleted \(items.count) recording(s). Saved journals kept."
        } catch { message = "Deletion stopped. Remaining recordings are kept." }
    }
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
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("Delete", role: .destructive) { delete([item]) }
                            .disabled(!validSelection || voice.isActive || voice.isProcessing)
                    }
                }
                if !message.isEmpty { Text(message) }
                Button("Delete remaining demo recordings", role: .destructive) { delete(selection) }
                    .disabled(!validSelection || selection.isEmpty || voice.isActive || voice.isProcessing)
            }.navigationTitle("Demo audio cleanup")
            .task {
                do {
                    selection = try voice.audioRecovery.recordingInventory().filter {
                        $0.stoppedAt.map { ("2026-11-07"..<"2026-11-14").contains(DateKeys.dayKey(for: $0)) } == true
                    }
                    validSelection = !selection.isEmpty && selection.count <= 9
                    if !validSelection { message = "No matching demo recordings available for deletion." }
                } catch { message = "Recording metadata unavailable; deletion is disabled." }
            }
        }
    }
}
#endif
