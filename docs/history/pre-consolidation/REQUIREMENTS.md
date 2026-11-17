**Document purpose:** Historical reference: preserves pre-consolidation product requirements and dated overrides. The original body below is retained as evidence, not current instructions; begin new work with the repository-root AGENTS.md.

# Journal Voice iOS MVP

## October 28 real journaling — current behavior

Owner restored real journal capture and deferred the admin/feedback dashboard. Normal voice sessions now save transcript fragments and microphone audio privately on device, then extract user-only facts after End, append once into the dated journal, and use the existing Google Sheets sync queue. New sessions are explicitly marked for journaling so older unfinished development talks are not automatically imported. Existing journal records, masculine voice, background audio and the confirmed Lock Screen panel/End action remain. This overrides the October 27 no-save setting below. No full-history memory or rating/training dashboard is implemented by this change.

## October 27 development override

During an active talk, display a native Lock Screen Live Activity: Journal Voice, public status, elapsed timer and one End button. Start/update/end it with the real session; no journal text, transcript, push backend or recurring reminders. The End intent must run in the app and target the matching conversation. This feature requires the embedded MirrorJournalLiveActivity widget extension and its own development signing profile.

An already-connected talk must continue through screen lock/background. After about five seconds without microphone activity or queued playback, offer one gentle continuation, then wait for the user rather than looping. The universal runtime script is MirrorJournal/Resources/ConversationGuide.txt: open, react, explore one relevant angle, connect tentatively, close naturally; include backchannel/interruption/wait policies. No per-user interaction profile yet. Stop and real audio interruptions end capture.

Owner confirmed GPT speaks on the phone. Current development talks must remain ephemeral: no saved conversation, transcript, audio recording, journal contribution or talk-driven Sheets update. Preserve existing journal data. Use a masculine voice and relaxed friendly turn-taking; avoid interview-style repeated questions. Add a small playback jitter cushion for cracking. See the current preview brief in docs/LIVE_VOICE_DESIGN.md. This override takes precedence over saving requirements below until the owner asks to restore saving.

## Next version: October 26 decisions

The owner confirmed a two-way GPT voice conversation as the main tab and Today's Journal as the second tab. The journal tab must show the color-coded calendar, organized journal for the selected day, then a table of past entries. Keep both speakers' original transcript fragments privately; journal facts come from the owner only. Autosave during conversation, append journal contributions after each ended session, and perform the separate deeper reflection once per completed day. Preserve intentional repetition; prevent duplicate event/job application. Show honest save/processing progress and then the resulting journal automatically. Notifications remain off.

The implemented agent instructions, data model, processing/recovery rules, verification evidence and deployment notes are in [LIVE_VOICE_DESIGN.md](docs/LIVE_VOICE_DESIGN.md). The live-voice version builds and is tested in Simulator, with real OpenAI session and extraction checks. It was installed October 27 after sign-in/profile trust. A physical microphone-flow correction is installed but awaits a successful phone conversation check. It supersedes conflicting older tab/recording requirements below.

## Goal

Build a small personal iOS journal that makes lived-day patterns visible without becoming a general productivity tracker.

## Current state

- The new live-voice version is installed on the personal iPhone. Existing data is backed up locally and preserved; audio verification is still in progress.
- Xcode 27 and Swift 6.4 are installed.
- The expired key was replaced with owner-approved `journal x`, stored in ignored owner-only `.env.local` and provisioned into the phone Keychain; never commit or bundle it.

## User-visible outcome

- Exactly two tabs: **Journal** and **AI Findings**.
- Journal tab shows a monthly calendar. A day's single 1-5 rating colors that date: red, orange, yellow, light green, or green. Unrated dates remain neutral.
- Dates with saved text but no rating show a small neutral dot. Tapping a date shows that day's exact saved sections inline below the calendar, never in a sheet.
- Today and yesterday are editable. Older entries remain visible but locked, and future dates cannot be selected.
- No carousel or separate reader: Wake / Sleep / Rating share a compact top row, Study / Work share a numeric row, Journal has the largest central area, Learned / Tomorrow share a row, and Good / Bad share the bottom row. All fields remain optional.
- Manual input is hidden on opening and on date/month changes. A small Manual button reveals the compact editable sections for today/yesterday; Hide manual collapses editing. Blank days show no input sections by default. Saved dates still show their content read-only inline.
- Direct edits on today/yesterday save locally immediately and debounce cloud sync. Recording Done still applies each draft once and upserts the same dated Sheet row; repeated recordings add to today's sections without duplicate rows.
- One icon-only circular Record button on the Journal home screen starts today's whole-day recording directly, even when reading an older date. Center the disc and its small Manual action together in the space beneath the calendar on an empty day; use a compact action area when showing saved content or manual inputs. Stop/Done and draft controls appear only inside the active recording workflow. No routine success banner, Read/Edit buttons, archive counts or setup toolbar on Journal.
- Cloud backup uses a private native Google Sheet with one row per date. The app must distinguish not configured, syncing, synced, pending, and rejected states instead of claiming readiness without a successful server receipt. Sync timestamps and the sync log remain hidden in the spreadsheet.
- Wake/sleep values expand a clock wheel inline; rating expands an inline segmented control. Hours use a decimal keyboard and accept only 0–24 numeric input. Existing imported values remain untouched until manually changed.
- Sections use 5-point inner padding and gaps. Journal grows to show all words, with a 220-point minimum. The whole-day transcript editor retains its 300-point minimum.
- Keep interface copy minimal and navigation headers compact/opaque. Calendar hides during recording to maximize transcript space. Errors, draft safeguards and paid-AI disclosure remain visible. Settings push normally from AI Findings; no app-owned sheets or alerts.
- AI Findings has one **Analyze today** action, a note that analysis is available once per day, and saved local findings.
- If today's combined entry has fewer than 50 words, analysis says the data is not ready and does not consume the daily allowance.
- Analysis extracts evidence-based Health, Wealth, Mood, and Time snippets plus a pattern and one practical next action. It does not assign separate pillar scores.
- Notifications are disabled at the user's request (October 17, 2026). Startup removes all previously scheduled and delivered app notifications. Do not request notification permission or schedule reminders.

## Technical approach

### Whole-day recording (October 7)

- A circular microphone button starts listening directly inside Journal, without opening a sheet or requiring a second tap. VoiceOver labels it Record journal. The October 8 inline daily layout replaces the old cards; returning from a different tab must not automatically restart capture.
- Physical iPhone 13 Pro Max runtime check confirmed `SpeechTranscriber.isAvailable = true`, English supported, speech assets initially not installed. Use iOS 26 SpeechAnalyzer with explicit Record/Pause/Resume/Stop, no silence timeout and no automatic paid fallback.
- Save raw audio under the private app container and transcript in a persistent local draft. Assets download on first Record; no Apple Intelligence dependency.
- Stop organizes only the current transcript using `gpt-4o-mini` Structured Outputs, `store: false`. Examples define placement, never today's facts. Validate exact source quotations; missing sections remain empty; rating is manual.
- Review editable proposals alongside original words and the existing day. Done atomically marks the draft applied and updates the pinned day once. Full original words append to Journal; selected time/hour values replace only after review; reflective fields append. Existing content is never cleared for absent fields.
- Drafts resume for today/yesterday. Stale entry revisions require renewed review; midnight never retargets a recording to a new day. Applying older drafts is blocked.
- Reuse the existing immutable full-snapshot Google Sheets sync. No new backend or dependencies.
- Acceptance: on-disk migration and draft persistence, apply-once, missing-field preservation, evidence validation, date pinning, stale review protection, HTTP/refusal failures, previous regression suite, then real-phone speech/pause/Stop test. Audio export and local retry transcription are available. Recovered words are staged for review; replacing the draft requires an explicit tap and does not update the saved day until Done. Missing/empty/corrupt audio and cancellation keep the original draft.

- Native SwiftUI, SwiftData, Speech, AVFoundation, UserNotifications, Security/Keychain, and URLSession only.
- iOS 17 minimum; no third-party packages.
- One `DailyEntry` per normalized local calendar day and locally stored `AIFinding` records.
- OpenAI Responses API for analysis; OpenAI Realtime transcription for voice. No additional dependency or bundled key.
- The API key is entered once in-app and stored in Keychain. `.env.local` is only for local developer verification.
- Direct mobile API access is accepted as a personal-use tradeoff; no backend is added.

## Files and systems affected

- A new `MirrorJournal.xcodeproj`, app source, unit tests, and local configuration files in this workspace.
- Device microphone and speech-recognition permission, local SwiftData database, device Keychain, and OpenAI API.

## Constraints and non-goals

- On first launch, import the bundled private 2025 archive into local SwiftData. Re-running the import is idempotent, fills only missing fields, and never overwrites user-edited content.
- The private source archive is bundled locally for the owner's device but ignored by Git and never pushed to GitHub. The user explicitly approved uploading it to Journal Voice Cloud Backup on September 28, 2026; all 128 dated rows were uploaded and compared field-by-field with the archive.
- No general account system, goal-planning system, automatic/background AI, weekly scheduler, extra tabs, or third-party dependencies.
- Flexible text is used for legacy-style values such as `1-2`, `10:30`, or short notes.
- Analysis applies to today; prior local days may be context. Historical analysis is deferred.

## Acceptance criteria

- Create/edit today with blank cards, relaunch, and retain values.
- Records remain isolated by date.
- The one-time historical import restores all archive dates locally, remains duplicate-free on later launches, and preserves any newer edits.
- Tapping an older entry date opens its complete saved content read-only; navigating months never leaves an invisible stale date selected.
- Setting, changing, or clearing the rating updates the calendar color correctly.
- Under 50 words blocks analysis without an API call or daily lockout.
- A successful analysis is saved; a second attempt on the same local day is blocked.
- Live voice transcription updates the selected card without replacing its earlier text; silence, recognizer segment completion, stop/start, and errors preserve existing text.
- Cloud sync reports success only after a successful response whose returned date matches the submitted entry; failures remain pending and can be retried.
- A cloud receipt acknowledges only the immutable entry snapshot sent. Edits made during upload stay pending; repeated Done requests drain through one shared queue.
- Upgrading the original pre-cloud database preserves all journal fields and ratings. Newly added mandatory model fields require schema defaults, verified by an on-disk migration test. A database-open failure shows a retryable error and never deletes the existing store.
- Failed local saves show a persistent error and Retry saving action. Done must not close the editor or begin cloud sync after a failed save.
- Recognition segments share continuous microphone capture; buffers between segments are retained, and buffer overflow is surfaced. Manual text edits stop dictation before applying the correction.
- An imported record stores its archive version. Later launches preserve intentional clearing. Version 2 restores two missing hyperlink text fragments only when the stored journal exactly matches its original import hash.
- Cloud setup is available under AI Findings → Settings → Cloud backup. Nightly backup is requested for 11:59 PM and runs at that time while foregrounded; background execution is scheduled by iOS and is not guaranteed at an exact minute. Pending entries also retry on app activation.
- Journaling requires no notification permission; reminders remain disabled.
- Missing, expired, or invalid API keys leave all local journal features usable and show an actionable error.
- The app and focused unit tests build successfully in Xcode.

## Verification

- Unit tests for word readiness, once-daily policy, date isolation helpers, and rating mapping.
- Xcode build for an iOS Simulator destination.
- Simulator smoke test when CoreSimulator is available: enter data, navigate cards/dates, rate a day, inspect calendar color, and verify AI/key error states.
- A live API smoke test may use `.env.local` without printing the secret.

## Deployment and rollback

- Local Xcode project only; no App Store deployment.
- A pre-repair copy of the physical device's app data is kept locally under the ignored `work/device-backups/` directory. Local app data can otherwise be removed by uninstalling the development app.

## Open blockers

- The migration fix was installed and launched on the phone October 3. All 128 archive dates loaded without a local-save failure. The subsequent screenshot confirmed a sync-token mismatch; the owner must privately match the phone token to the deployed Apps Script. OpenAI voice requires microphone permission, network access, and API credit; it no longer requests Apple Speech permission.
