# Current requirements

Personal app: **Journal Voice**. Make the real day legible through optional journaling and careful reflection of Health, Wealth, Mood and Time. Keep friction, words, buttons and dependencies low. This file owns current intent; [Architecture](docs/ARCHITECTURE.md) describes implementation and [Status](docs/STATUS.md) records gaps. Historical requests remain in [History](docs/history/README.md).

## Experience

- Exactly two tabs: **Let’s Talk** (default) and **Today’s Journal**. One prominent round Start/End control starts listening directly; no second recording tap, transcript screen or modal workflow.
- Friendlike back-and-forth with a masculine voice: brief reactions, occasional useful questions from different angles, room for pauses/interruption, no clinical intake, repetitive questioning, diagnosis, moralizing or unsolicited lectures. Respect skip, wait, uncertainty and subject changes.
- Explore a topic for roughly two or three useful exchanges, then widen back toward the day when appropriate; do not get stuck. This is desired behavior, not a verified topic controller.
- An already-connected conversation continues while locked. Lock Screen panel shows public status, timer and End only; no journal text. After about five quiet seconds, at most one gentle follow-up until the user speaks again. Respect requests for silence/end.
- End shows honest processing/error states, saves the organized journal and displays its date automatically. Local saved and cloud synced are different outcomes.
- Today’s Journal order: color-coded calendar → selected day's sections and available reflection → past-entry table (date, rating, short journal preview). Taps read the full day inline, not in a popup. Month changes clear stale selection; future dates are disabled.
- Rating 1–5: red, orange, yellow, light green, green. Unrated is neutral; saved unrated dates have a dot. Rated dates have no white selection border. Today shortcut selects today, not a rating popup.
- Manual inputs start hidden and reset on date/month change. Manual reveals controls only for today/yesterday; older dates are readable and locked. No routine success banners, archive counts or explanatory onboarding. Necessary errors/progress and paid-service disclosure remain accessible; settings use pushes. OS permissions and explicit system sharing can use system UI.
- Compact Wake/Sleep/Rating row, Study/Work numeric row, large Journal in the middle, Learned/Tomorrow row, Good/Bad row below. Five-point section padding/gaps, Journal minimum 220 points and full text readable. Time wheels and rating expand inline; hours accept numeric 0–24. Preserve legacy text such as `1-2` or `10:30` until explicitly edited. No voice buttons on scalar fields. No carousel in the current UI.

## Capture, extraction and reflection

- Ten optional fields: wake-up time, study hours, work hours, things done well, learned, tomorrow, journal, things done poorly, bedtime, own day rating. Blank is valid; no inferred failure, lesson or rating.
- Real journaling is enabled. Persist both speakers' received transcript fragments and microphone audio locally during capture; keep raw records hidden from normal journal/history views. Captions are model transcription, not guaranteed acoustic verbatim truth.
- Pin the local date when a conversation starts, including across midnight. Repeated sessions append to that day; preserve intentional repetition. Deduplicate transport events and re-applied jobs, not meaning. Manual editing remains today/yesterday only; delayed older recovery needs a defined policy (see Status).
- After each ended session, extract only new user-supported facts. Assistant advice/questions, placement examples and past days are never evidence of today's actions. Preserve wording/detail and repetition; optional missing fields must not clear existing content. Quote validation is required but does not prove semantic correctness.
- Reflective text appends. Scalars use the latest clear explicit value/correction without summing repeated reports; unresolved ambiguity stays unset and should be clarified. Rating can be explicitly spoken or manually entered, never inferred from mood.
- Commit journal additions and the per-session receipt atomically. Persist pending failures for retry; preserve raw words/audio and earlier entries on network, extraction, cancellation or save failures. Drain final events on End; incomplete close is not complete capture. No automatic deletion/retention cleanup without an owner decision.
- Separate extraction after every talk from deeper reflection once per completed day. Reflection uses committed notes, excludes imported-only days, waits for pending conversations, requires at least 50 words, and produces evidence-bound Health/Wealth/Mood/Time, pattern, helped/hurt and one practical next action. No pillar scores. Fewer than 50 words consumes no daily allowance. Historical analysis and an explicit refreshed reflection after late edits are deferred; source revision must remain identifiable.

## Storage, sync and safety

- Native SwiftUI/SwiftData, Apple audio/security frameworks and URLSession; iOS 17 minimum; no unnecessary packages. No Apple Intelligence requirement. Reuse the securely provisioned key; direct mobile OpenAI access is the accepted personal-use tradeoff, not a distributed-client security design.
- One local DailyEntry per normalized local date. Immediate local persistence, visible retryable save failures and no false cloud success. Upgrades preserve fields, ratings, intentional clears and old models; never reset/delete a failed store. Back up privately before schema installs; install in place, not by uninstalling.
- Current cloud destination is the existing approved Google Sheet. Send immutable full snapshots, update the existing normalized date row, create only if absent, and require matching-date acknowledgement. Edits during upload remain pending; all triggers use one queue. Raw conversations/audio are not authorized for that journal-only destination.
- Request nightly backup at 23:59; foreground timer and reopening/End/manual changes also drain pending work. iOS chooses background launch timing; never promise exact-minute delivery. Hide sync metadata/log columns in the spreadsheet; preserve useful error/retry access in settings.
- Import the private 2025 archive idempotently, fill only missing content, preserve newer edits/intentional clearing and import versions. Version 2 hyperlink repairs require the original import hash. Owner approved the existing journal Sheet upload; the archive stays ignored by Git even when bundled locally.
- Credentials in Keychain/local ignored environment only; never bundle/commit secrets or personal records. OpenAI requests use `store: false`; this is not provider-wide zero retention or end-to-end encryption. No full device-loss recovery claim for local-only conversations.
- Notifications/reminders are off: remove old pending/delivered requests, do not request permission or schedule reminders.

## Scope and non-goals

- Personal use, simple UI, one agent, targeted fixes and meaningful tests; preserve working features. No general productivity/goal-planning system, extra tabs, third-party dependency expansion or App Store deployment in current scope.
- Supabase has been requested as a future database. Sign-in, access policies, transcript backup destination and migration remain unimplemented; the earlier no-account/no-new-backend constraint is superseded only in intent by this request, not by code.
- Full-history contextual memory, per-user profile, spoken End, “Hey Journal” launch and a feedback/admin dashboard are requested/deferred. Do not claim ratings retrain model weights or that the app remembers unprovided history. Existing journals are examples of placement/style until a separate memory feature is designed.
- Dashboard work was explicitly deferred to restore real journaling. Separate test feedback from real diary facts; proposed guide versioning/retesting/rollback is not implemented. See [Decisions](docs/DECISIONS.md).
