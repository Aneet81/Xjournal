import SwiftUI

struct AppDiagnosticsSettingsView: View {
    @Environment(SupabaseBackup.self) private var backup
    @Environment(VoiceJournalCoordinator.self) private var voice
    @State private var snapshot:AppDiagnostics.Snapshot?
    @State private var collecting=AppDiagnostics.shared.enabled
    private var busy:Bool {voice.isActive || voice.isProcessing || voice.isFinalizing}
    var body: some View {
        Form {
            Section {
                Toggle("Keep private technical logs",isOn:$collecting).onChange(of:collecting) {_,value in AppDiagnostics.shared.setEnabled(value)}
                Text("Journal Voice activity only: timestamps, random session/attempt IDs, states, durations, numeric counters and fixed failure categories. No transcripts, journal text, audio, keys, email addresses or raw error messages.").font(.caption)
                Text("Stored offline on this phone, up to 7 days, 2,000 events or 1 MB per owner; at most four owner partitions. Expiry runs when the app next writes or inspects logs. Rotation may remove older events sooner. Nothing is uploaded remotely. iOS suspension or a crash can leave gaps.").font(.caption)
            }.disabled(busy)
            Section("Current journal owner") {
                if let snapshot {
                    Text("\(snapshot.records.count) retained events · \(snapshot.dropped) events dropped or not confirmed written").font(.caption)
                    if let warning=snapshot.warning {Text(warning).foregroundStyle(.orange)}
                    if let file=snapshot.file {ShareLink("Share technical log",item:file).disabled(busy)}
                    Button("Clear this owner's technical log",role:.destructive) {
                        Task {await AppDiagnostics.shared.clear(owner:backup.profileScope);await refresh()}
                    }.disabled(busy)
                    ForEach(Array(snapshot.records.suffix(20).reversed())) {event in
                        VStack(alignment:.leading) {
                            Text(event.event.rawValue).font(.caption)
                            Text(event.at,format:.dateTime.month().day().hour().minute().second()).font(.caption2)
                            if let failure=event.failure {Text(failure.rawValue).font(.caption2).foregroundStyle(.orange)}
                        }
                    }
                } else {ProgressView()}
                Button("Refresh technical logs") {Task {await refresh()}}.disabled(busy)
                Text("Sharing creates an explicit export. A trusted connected Mac can also copy the private Diagnostics directory. Existing health and AI usage screens are separate. Collection can be disabled without changing journal capture or backup.").font(.caption)
            }
        }
        .navigationTitle("Technical logs").navigationBarTitleDisplayMode(.inline)
        .task(id:backup.profileScope) {snapshot=nil;await refresh()}
    }
    private func refresh() async {
        let scope=backup.profileScope
        let value=await AppDiagnostics.shared.snapshot(owner:scope)
        guard scope==backup.profileScope else{return}
        snapshot=value;collecting=AppDiagnostics.shared.enabled
    }
}
