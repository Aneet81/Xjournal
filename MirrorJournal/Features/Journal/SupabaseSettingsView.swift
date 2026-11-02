import SwiftUI

struct SupabaseSettingsView: View {
    @Environment(SupabaseBackup.self) private var backup
    @State private var email=""
    @State private var code=""
    var body: some View {
        Form {
            Section { Text(backup.status).textSelection(.enabled) }
            if backup.signedIn {
                Section {
                    Text(backup.email ?? "Owner")
                    if backup.enabled {
                        Button("Sync now") { Task { await backup.sync() } }
                        Button("Pause Supabase backup") { backup.pause() }
                    } else {
                        Button("Review records to back up") { backup.preparePreview() }
                    }
                    Button("Review cloud restore") { Task { await backup.prepareRestore() } }
                    Button("Sign out") { Task { await backup.signOut() } }
                }
                if !backup.preview.isEmpty {
                    Section("Upload preview") {
                        preview(backup.preview)
                        Text("Journals, four AI findings and both speakers’ transcripts. Audio stays on this phone. Existing matching IDs are reused; conflicting cloud records stop the upload.").font(.caption)
                        Button("Approve upload and enable backup") { Task { await backup.approveAndUpload() } }
                    }
                }
                if !backup.restorePreview.isEmpty {
                    Section("Restore preview") {
                        preview(backup.restorePreview)
                        Text("Adds missing records only. Any conflicting local copy stops restoration; nothing is overwritten.").font(.caption)
                        Button("Restore missing records") { Task { await backup.restore() } }
                    }
                }
            } else {
                Section("Owner sign-in") {
                    TextField("Email",text:$email).textInputAutocapitalization(.never).keyboardType(.emailAddress).autocorrectionDisabled()
                    Button("Send sign-in email") { Task { await backup.sendCode(email) } }.disabled(!backup.configured || !email.contains("@"))
                    TextField("Email code (if provided)",text:$code).keyboardType(.numberPad).textContentType(.oneTimeCode)
                    Button("Verify code") { Task { await backup.verifyCode(code,email:email) } }.disabled(code.isEmpty)
                }
            }
        }
        .disabled(backup.isBusy)
        .navigationTitle("Supabase").navigationBarTitleDisplayMode(.inline)
    }
    @ViewBuilder private func preview(_ records:[SupabaseRecord]) -> some View {
        ForEach(SupabaseRecord.tables,id:\.self) { table in
            let count=records.filter {$0.table==table}.count
            if count>0 { LabeledContent(table.replacingOccurrences(of:"_",with:" "),value:String(count)) }
        }
        ForEach(Array(records.filter {$0.table=="journal_entries"}.prefix(3)),id:\.identity) { r in
            if let d=try? r.decode(JournalBackup.self) {
                VStack(alignment:.leading,spacing:5) {
                    Text(d.dayKey).font(.headline)
                    Text(d.journal).lineLimit(4)
                    Text("Things I did right: \(d.didRight)").lineLimit(2)
                    Text("Things I did wrong: \(d.didWrong)").lineLimit(2)
                    Text("Rating: \(d.rating.map(String.init) ?? "—")").font(.caption)
                }
            }
        }
    }
}
