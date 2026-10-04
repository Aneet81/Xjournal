# Journal Voice iOS MVP

## Goal

Build a small personal iOS journal that makes lived-day patterns visible without becoming a general productivity tracker.

## Current state

- Native app is built, signed, and installed on the personal iPhone.
- Xcode 27 and Swift 6.4 are installed.
- A 30-day OpenAI project key named `journal voice` is stored in the iPhone Keychain and local `.env.local`; it must never be committed or bundled.

## User-visible outcome

- Exactly two tabs: **Journal** and **AI Findings**.
- Journal tab shows a monthly calendar. A day's single 1-5 rating colors that date: red, orange, yellow, light green, or green. Unrated dates remain neutral.
- Dates with saved text but no rating show a small neutral dot. Tapping any older dotted or colored date opens a read-only sheet with every saved section for that day.
- Today and yesterday are editable. Older entries remain visible but locked, and future dates cannot be selected.
- Daily entry appears one card at a time. All fields are optional: wake-up time, study hours, work hours, things done right, what was learned, tomorrow's plan, journal, things done wrong, bedtime, and one overall rating.
- All ten complete cards share one compact, fixed, clipped carousel window, like the Alarm wheel. Scrolling replaces the card in that same center position; only faded portions of neighboring cards appear above and below. Changes persist locally as they are entered.
- **Done** can be tapped repeatedly throughout the day. Each tap saves the full current entry, dismisses the keyboard, collapses the deck, and upserts the matching date row in the private Google Sheet without creating duplicate date rows.
- Tapping today's calendar date opens the overall rating card first.
- Cloud backup uses a private native Google Sheet with one row per date. The app must distinguish not configured, syncing, synced, pending, and rejected states instead of claiming readiness without a successful server receipt. Sync timestamps and the sync log remain hidden in the spreadsheet.
- Wake-up time and bedtime use compact native clock wheels. Study and work hours use compact numeric wheels from 0–24 hours in half-hour steps. These four factual cards do not show voice input.
- Card height follows the content: time/number/rating cards are compact, reflective cards are medium, and Journal has the largest writing area.
- **Record** is available on the reflective text cards and uses OpenAI voice with the existing owner-approved key. Captured text remains across pauses and stop/start sessions; manual editing can remove it. Stop/Done drains audio and waits for final words. Audio leaves the device only during recording; API charges apply.
- AI Findings has one **Analyze today** action, a note that analysis is available once per day, and saved local findings.
- If today's combined entry has fewer than 50 words, analysis says the data is not ready and does not consume the daily allowance.
- Analysis extracts evidence-based Health, Wealth, Mood, and Time snippets plus a pattern and one practical next action. It does not assign separate pillar scores.
- Local reminders are scheduled daily at 12:00 PM and 10:30 PM after notification permission is granted. They never trigger analysis.

## Technical approach

- Native SwiftUI, SwiftData, Speech, AVFoundation, UserNotifications, Security/Keychain, and URLSession only.
- iOS 17 minimum; no third-party packages.
- One `DailyEntry` per normalized local calendar day and locally stored `AIFinding` records.
- OpenAI Responses API for analysis; OpenAI Realtime transcription for voice. No additional dependency or bundled key.
- The API key is entered once in-app and stored in Keychain. `.env.local` is only for local developer verification.
- Direct mobile API access is accepted as a personal-use tradeoff; no backend is added.

## Files and systems affected

- A new `MirrorJournal.xcodeproj`, app source, unit tests, and local configuration files in this workspace.
- Device microphone and speech-recognition permission, notification permission, local SwiftData database, device Keychain, and OpenAI API.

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
- Cloud setup is available in the Journal toolbar. Nightly backup is requested for 11:59 PM and runs at that time while foregrounded; background execution is scheduled by iOS and is not guaranteed at an exact minute. Pending entries also retry on app activation.
- Notification denial does not block journaling; approval schedules both reminders.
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
