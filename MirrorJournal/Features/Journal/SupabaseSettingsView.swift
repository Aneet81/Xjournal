import SwiftUI

struct SupabaseSettingsView: View {
    @Environment(SupabaseBackup.self) private var backup
    @Environment(VoiceJournalCoordinator.self) private var voice
    @State private var email=""
    @State private var code=""
    @State private var controlError: String?
    var body: some View {
        Form {
            Section {
                Text(backup.status).textSelection(.enabled)
                if let warning = backup.dayIdentityWarning { Text(warning).foregroundStyle(.orange) }
            }
            Group {
            if backup.signedIn {
                Section {
                    Text(backup.email ?? "Owner")
                    if backup.enabled {
                        Button("Sync now") { Task { await backup.sync() } }
                        Button("Pause Supabase backup") { backup.pause() }
                    } else if backup.hasCloudBackupApproval {
                        Button("Resume cloud saving") { Task { await backup.resumeJournalBackup() } }
                    } else {
                        Button("Review cloud saving only") { backup.preparePreview() }
                        NavigationLink("Finish journal setup") { AISharingConsentView() }
                    }
                    Button("Review cloud restore") { Task { await backup.prepareRestore() } }
                    if backup.dayIdentityWarning != nil {
                        Button("Review original conversation dates") { Task { await backup.prepareDayReview() } }
                    }
                    Button("Sign out") { Task { await backup.signOut() } }
                }
                if let review = backup.dayReview {
                    Section("Original conversation dates") {
                        Text("Assigns the reviewed original dates to matching conversations. Journal text, transcripts and saved timestamps stay unchanged.").font(.caption)
                        let days = Dictionary(grouping: review.candidates, by: \.dayKey)
                        ForEach(days.keys.sorted(), id: \.self) { day in
                            LabeledContent(day, value: "\(days[day]?.count ?? 0) conversation(s)")
                        }
                        if !review.unresolvedConversationIDs.isEmpty {
                            Text("\(review.unresolvedConversationIDs.count) conversation(s) still need matching date evidence and will remain on this phone for review.").font(.caption)
                        }
                        if review.candidates.isEmpty { Text("No matching dates are ready to apply.").font(.caption) }
                        Button("Apply reviewed conversation dates") { Task { await backup.applyDayReview() } }
                            .disabled(review.candidates.isEmpty)
                        Button("Cancel date review") { backup.cancelDayReview() }
                    }
                }
                if backup.journalPreviewReady && !backup.hasCloudBackupApproval {
                    Section("Cloud saving preview") {
                        preview(backup.preview)
                        Text("Journals, four AI findings and both speakers’ transcripts. Audio stays on this phone. Existing matching IDs are reused; conflicting cloud records stop the upload.").font(.caption)
                        Text("Cloud saving alone does not enable OpenAI or scheduled analysis.").font(.caption)
                        Button("Enable cloud saving only") { Task { await backup.approveAndUpload() } }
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
            }.disabled(backup.isBusy)
            Section("Conversation saving") {
                Text("Every new Talk saves a complete session transcript on this phone.").font(.caption).accessibilityIdentifier("session-capture-description")
                Toggle("Pause session checkpoint uploads", isOn: Binding(get: { voice.turnCapture.uploadsPaused }, set: { value in
                    do {
                        try voice.turnCapture.setUploadsPaused(value); controlError = nil
                        if !value { Task { await backup.syncTurnCheckpoints() } }
                    } catch { controlError = "The upload setting could not be saved. The previous setting remains active." }
                })).accessibilityIdentifier("turn-uploads-paused")
                Text("One Talk → End saves both speakers’ ordered text in one cloud session row. Further talks on the same day have their own session rows; the organized daily journal is separate. Caption recovery IDs stay on this phone. Captions save on this phone first; uploads run on speaker changes, about every 30 seconds and at End. Session capture stays on. An existing upload pause is preserved; resume uploads explicitly. The same final text goes to the journal organizer after Supabase confirms the session.").font(.caption)
                Text("Pausing stops new checkpoint requests; an already sent request may finish and save its receipt. Organized journal and contribution backups continue under the separate Supabase backup control. Caption fragments are not uploaded as separate rows. Initial owner backup approval is still required.").font(.caption)
                if backup.deferredReceiptCount > 0 { Text("Organization receipts stay on this phone until their closed conversation is backed up.").font(.caption) }
                if backup.legacyReceiptHoldCount > 0 { Text("Older unverified conversation receipts stay on this phone for review.").font(.caption) }
                if let controlError { Text(controlError).foregroundStyle(.red) }
            }
            Group {
            if voice.turnCapture.enabled || voice.turnCapture.hasRetainedData {
                Section("Session checkpoints") {
                    Text("\(voice.turnCapture.pendingCheckpointCount) session checkpoint(s) waiting · \(voice.turnCapture.pendingSourceEventCount) local recovery caption(s), not cloud rows")
                        .accessibilityIdentifier("turn-pending-summary")
                    if let error = voice.turnCapture.localError {
                        Text(error).foregroundStyle(.red)
                        if voice.turnCapture.canRetryLocalSave {
                            Button("Retry saving on phone") { voice.turnCapture.retryLocalSave() }
                        } else { Text("Checkpoint needs review.") }
                    }
                    if let error = voice.turnCapture.syncError { Text(error).foregroundStyle(.red) }
                    if !backup.enabled { Text("Sign in and enable Supabase backup to sync.") }
                    Button("Check cloud conversation copies") {
                        Task { await backup.syncTurnCheckpoints(inspectOnly: true) }
                    }.disabled(!backup.signedIn || voice.turnCapture.syncing)
                    ForEach(voice.turnCapture.recoveryRows, id: \.id) { recovery in
                        VStack(alignment: .leading, spacing: 6) {
                            if let source = voice.turnCapture.snapshots.first(where: { $0.conversationID == recovery.sessionID }) {
                                Text("Talk started \(source.startedAt.formatted(date: .abbreviated, time: .shortened))").font(.caption)
                            }
                            Text("\(recovery.dayKey) · phone r\(recovery.localRevision) · cloud \(recovery.remoteRevision.map { "r\($0)" } ?? "unavailable")")
                                .font(.caption)
                            Text(recovery.status).foregroundStyle(.orange)
                            let added = voice.turnCapture.recoveryPreviewPieces(id: recovery.id)
                            if !added.isEmpty {
                                DisclosureGroup("Cloud captions added to the original phone version") {
                                    ForEach(Array(added.enumerated()), id: \.offset) { _, piece in
                                        VStack(alignment: .leading) {
                                            Text(piece.speaker == "assistant" ? "GPT · audio heard is unverified" : "You").font(.caption)
                                            Text(piece.text).textSelection(.enabled)
                                        }
                                    }
                                }
                            }
                            if recovery.canAccept {
                                Text("\(recovery.newCaptionCount) additional caption(s) compared with the original phone version. Both versions stay on this phone; existing journal entries will not be rewritten.").font(.caption)
                                Button("Keep reviewed cloud recovery copy") {
                                    Task {
                                        if let id = await backup.acceptCloudConversationRecovery(recovery.id) {
                                            voice.saveAcceptedCloudRecovery(sessionID: id)
                                        }
                                    }
                                }.disabled(voice.isActive || voice.isProcessing || voice.turnCapture.syncing)
                            }
                            if recovery.accepted && recovery.needsProjection {
                                Button("Retry saving recovered captions on phone") {
                                    if let id = UUID(uuidString: recovery.sessionID) { voice.saveAcceptedCloudRecovery(sessionID: id) }
                                }.disabled(voice.isActive || voice.isProcessing || voice.turnCapture.syncing)
                            }
                        }
                    }
                    ForEach(voice.turnCapture.rows) { row in
                        LabeledContent("\(row.speaker) · \(row.date.formatted(date: .abbreviated, time: .standard))", value: row.status)
                    }
                    Button("Retry conversation backup") { Task { await backup.syncTurnCheckpoints() } }
                        .disabled(!backup.enabled || voice.turnCapture.syncing || voice.turnCapture.uploadsPaused)
                }
            }
            }.disabled(backup.isBusy)
            Section("Backup coverage and retention") {
                Text("Approved Supabase backup includes dated journals, four AI findings, real conversations, both speakers' text and saved journal contribution records. Audio stays on this phone.")
                Text("Accepted profile statements, corrections and sharing choices use the approved profile backup. Automatic profile caches, audio-recovery attempts, pending caption retry storage, unfinished organization checkpoints and usage history remain local.").font(.caption)
                Text("Audio cleanup is checked every two days when the app can run. Eligible audio requires a confirmed journal backup, or a failed transcription followed by two failed retries. Legacy recordings outside this workflow are held. Transcripts stay on this phone; 30-day cleanup is not active.").font(.caption)
                Text("Signing out stops cloud access; it does not hide or erase this phone's journal. A cloud text acknowledgement does not prove audio recovery is complete.").font(.caption)
            }
        }
        .navigationTitle("Supabase").navigationBarTitleDisplayMode(.inline)
    }
    @ViewBuilder private func preview(_ records:[SupabaseRecord]) -> some View {
        ForEach(SupabaseRecord.tables + ["session_conversations", "session_contributions"],id:\.self) { table in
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
                    Text("Rating: \(d.ratingNumber.map { String($0) } ?? d.rating.map { String($0) } ?? "—")").font(.caption)
                }
            }
        }
    }
}
