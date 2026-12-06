# Private technical diagnostics

**Document purpose:** Defines the private technical-log contract, retention, controls, and procedure for a requested log inspection. These metadata logs are separate from journal, transcript, audio, and recovery evidence.

The new `AppDiagnostics` trail is app-only, local and offline. It does not observe other iPhone apps, screen contents, general taps, browsing, OS activity or arbitrary network traffic. It is not remote monitoring. Installation/physical proof is recorded in [Status](STATUS.md); a prepared build is not an active phone logger.

## Collected metadata

Fixed event/state/failure enums, wall timestamps, random event/launch/attempt/session UUIDs, bounded numeric counters, revisions, confirmed-close flag and capped monotonic elapsed milliseconds. No API accepts transcript text, audio, journal/profile excerpts, arbitrary provider event IDs, URLs, tokens, email, account UUIDs, error descriptions or NSError userInfo. Owner partitions use a SHA-256 hash of the canonical bound owner. IDs/timestamps remain private metadata and can reveal usage timing. These are app-generated observations, not an independent audit or proof of acoustic accuracy, receipt completeness or model behavior.

Coverage: start/tap/blocked/failure; committed local session creation; Live state changes; successful caption projections (first and every 25 observations, not every word); caption/outbox save failure; requested End, observed close and saved close; organization start/saved/partial/failure; HWMT dispatch/result save/failure linked to contributing sessions; compact-session RPC dispatch/server acknowledgement; separate durable phone receipt success/failure; journal backup attempt/completion/failure and direct contribution acknowledgement; app foreground/background. Natural repetitions and source events remain governed by existing capture code. This logger never replaces capture, recovery, usage or upload ledgers. Missing events cannot establish successful or failed work.

The serial utility writer never runs disk I/O on the Live callback. Producers take a short lock and enqueue at most 128 entries; overload is counted and a later successful write can record a gap. A crash, suspension, write/protection failure or account change can lose buffered events. A failed writer shows a fixed warning; after it recovers, unconfirmed writes are counted conservatively (a write may have reached disk before a later protection/rotation check failed). Loss across a process crash cannot always be counted. Event enqueue order and wall-clock dates are observations, not guaranteed physical speech order. Durations clamp at 24 hours; caption counters clamp at one million.

## Storage, privacy and controls

`Library/Application Support/Diagnostics/scope-<owner hash>.json` uses atomic writes and iOS complete-until-first-user-authentication protection, permitting logging after first unlock while the phone is locked. This is not end-to-end encryption or protection against an authorized device/container administrator. Files are excluded from automatic backup; explicit trusted Mac copies and app-container backups can include them. No new file is uploaded to Supabase, Sheets, OpenAI or another service. Existing legacy debug/recovery exports are separate and are not pulled by the technical-log reader.

Retention is enforced on the next write/inspection: seven days, at most 2,000 events/1 MiB per partition and four recognized owner partitions (at most about 4 MiB of log JSON). Rotation may remove events sooner; no background timer guarantees deletion at the seventh day while iOS is not executing. Only this store's fixed-format log files are rotated. A corrupt current log is held rather than replaced with an apparently complete log; recognized partitions can still expire or rotate after an owner change. Unknown filenames are untouched. Original journal, audio, outbox, settings and source records are never rotated by diagnostics.

Collection defaults on for this requested feature. Settings → Technical logs can disable future collection, refresh, share an explicit current-owner export or clear that owner's technical log. Disabling does not erase retained history or cancel an atomic write already executing. Clear is scoped to the current owner. Controls are disabled during Talk/processing. An unlinked device has its own partition. An existing bound journal can keep logging offline to its bound account; UI retrieval/export is held until the matching account is authenticated. Account changes never retag late work into the new owner; prior files stay separately bounded. A connected trusted Mac with app-container access can inspect all copied partitions, so keep copied files private.

## When the user says “check my logs”

Read this document and Status. First establish what build is actually installed; older builds cannot produce this trail retroactively. Do not open recordings, journal stores or content-bearing recovery ledgers just to read technical logs. If the paired phone is available/unlocked, copy **only** `Library/Application Support/Diagnostics` into a timestamped private destination outside tracked source:

```sh
xcrun devicectl device copy from --device <paired-device-id> \
  --domain-type appDataContainer --domain-identifier com.aneet.mirrorjournal \
  --source 'Library/Application Support/Diagnostics' \
  --destination <private-timestamped-directory> --timeout 30
python3 scripts/read_app_diagnostics.py <copied-scope-file.json> --limit 100
python3 scripts/read_app_diagnostics.py <copied-scope-file.json> --session <session-uuid>
```

The reader validates the complete fixed schema before printing anything; unknown fields/labels/identifiers fail closed. It shows UTC dates and linked IDs, not private journal contents. Correlate attempt → session → stage; server acknowledgement and persisted receipt are separate events. Use the latest launch ID, dropped/unconfirmed-event counters and warnings to qualify conclusions. For a live investigation on a connected phone, explicitly refresh/copy again; there is no automatic watcher, remote agent wakeup or continuous cloud stream. An in-progress atomic file copy is not a full consistent journal backup. Installation follows the [device-update policy](DEVICE_UPDATE_POLICY.md): idle/settled phone, prior notice and explicit cloud-coverage gaps; no app-data/log export is required merely to install. A separately requested diagnostic log inspection is not a container backup.

## Remote inspection assessment

The existing authenticated owner and private Supabase project can support remote inspection without a new service credential, but **there is no diagnostic table, uploader, consent or remote inspection route in this stage**. Journal backup approval is not reused as diagnostic-upload consent. The precise proposed later change is one append-only `app_diagnostic_events` table keyed by owner/event UUID, fixed-schema metadata/timestamps, owner-only SELECT/INSERT RLS using `auth.uid()` plus the existing owner allowlist helper, no anon/public/update access, and idempotent event retries. It also needs a separate opt-in Settings switch and bounded offline upload queue, owner-generation checks, a reviewed server retention/cap mechanism and authenticated owner readback. Retention jobs and any cost need checking/approval before enabling; do not silently add cron, a paid branch, service-role credential or broad operator access. Authorized Codex/dot could then query the existing private project on request. Until that exact production/storage/transfer change is approved and verified, remote/live online visibility is unavailable.

## Voice-memory observability
Fixed events now include startupContextPrepared/Sent/Accepted/Failed; lookupStarted/ReadCompleted/ReadFailed/Loaded/Delivered/AppendAccepted/Failed/TimedOut; contextAppendRejected; journalCacheHit; playbackQueueEmpty/Started. Only existing numeric counts, elapsed times, fixed failure categories and scoped IDs are recorded. Startup Accepted means the provider started a session containing initial input, not proof it used every fact. Delivered means transport sends completed; AppendAccepted means acknowledged context injection, not completed speech. QueueEmpty occurs at ordinary utterance boundaries too; it does not establish a scratch sound or underrun. At most 20 queue-empty observations are recorded per audio instance. The Mac reader recognizes the added fixed labels and still rejects arbitrary fields/content.

## Audio route recovery metadata
Fixed events audioRouteObserved/Changed/Recovered/Failed/Channels expose numeric iOS reason, recovery boundary, restored input sample rate, fixed audio failure and channel count. No hardware identifiers, names, transcript or recording content are collected. These events support correlation, not acoustic proof. Existing playback interrupted observations mark pre-switch scheduled audio uncertain; stale completion callbacks cannot report it heard.


Conversational output cancellation adds the fixed `playbackInterrupted` event with only the number of discarded PCM frames. It identifies a local flush, not speech detection accuracy or provider cancellation. Captions, audio and user wording are never added to this event. The strict reader accepts this fixed label and continues to reject unknown fields/labels.

## Unexpected Live termination origins

Fixed events `voiceSendFailed`, `voiceReceiveFailed`, `voiceCommandRejected` and `voiceRemoteClosed` distinguish runtime paths. Send/receive failures use existing fixed failure categories; receive also records the numeric WebSocket close code in the bounded count field. Receive includes parsing/playback processing and is not proof of a transport-only fault. Fatal command rejection classifies only fixed authentication/request categories, never arbitrary codes or provider messages. Remote-close `confirmed` means the app was already closing; it is not proof of heard audio or transcript completeness. No error reason, transcript, token or URL is added. The strict reader recognizes only these explicit labels.

## Lock Screen wake-up diagnostics

Wake-up troubleshooting uses the iOS unified log under subsystem `com.aneet.mirrorjournal` and category `WakeUpControl`. Fixed messages distinguish intent entry, missing storage binding, save failure or success, and confirmation status. They carry no journal contents, wake times, credentials, or raw errors. The app’s Technical logs toggle controls its own log store only. Confirmation submission records acceptance by the notification API. Lock Screen presentation, including Sleep Focus behavior, needs observation on the phone.


## Optional synthetic voice retest evidence

The [focused stage-four retest](RESPONSES_VOICE_RETEST.md) proposes operator-only tool/Responses verification under the existing isolated primary pilot. It emits case aliases, match booleans and existing correlation IDs, never raw dates, journal text, hashes or credentials. Expectations never enter model context. The separate bounded Mac audio helper writes private local evidence outside Git, not AppDiagnostics or recovery files. The owner verified both voices in a saved acoustic microphone recording on December4; the separate digital output remains silent. See the retest plan for this evidence limit. No new production logging or paid test is approved by this document. [Delivery](STATUS.md#responses-voice-pilot-preparation).

## Prepared stage-four lifecycle evidence

The [completion test candidate](STAGE_FOUR_COMPLETION_TEST.md) adds passive metadata only to the isolated Responses pilot: `call_control` with fixed `close_started`/`close_write_accepted`/`terminal_received`, fixed trigger`deadline`/`control`/`sideband`, epoch milliseconds and existing Talk/provider IDs. No journal/audio/transcript, model arguments, credentials or raw errors are emitted. It records timer origin and local write acceptance separately from provider-terminal proof. Ordinary sessions have no observer; callback failure cannot alter closure. Observer delivery and further approval boundaries are recorded in [Status](STATUS.md#responses-voice-pilot-preparation). Operator fault-helper receipts remain private process metadata, outside app diagnostics and Git artifacts.

## Responses-only server trace candidate

The [normal voice candidate](RESPONSES_ONLY_DELIVERY.md) wires the existing bounded sideband observation records to a stable `component:responses_voice` filter. Tool stages/status and lifecycle events retain that component even when the lifecycle `event` is close_started or terminal_received. Only existing random correlation IDs, fixed stage/event/status and server timing are logged. No authenticated owner UUID, journal/date/tool arguments/results, captions, credentials or recordings are included. This is server metadata under existing Railway logging, not a new phone export, database/table or monitoring service. Startup/capability success does not prove real retrieval or heard speech. Deployment is owned by [Status](STATUS.md#stage-five-acceptance-preparation).

The normal boundary revision retains fixed backend_limit_reached stages and response_limit/output_limit/response_incomplete reasons under the same component filter. The fixed call-start date is model context, never technical-log content. Earlier date_context_updated/date_context_unavailable stages belong to the superseded clock-refresh runtime; the fixed-date candidate emits neither. A bounded fixed commentary control ID lets the phone show only a reviewed limit warning; it is not raw provider error text, journal content or proof speech finished. The warning remains visible through saving. [Call-start date and limit evidence](RESPONSES_ONLY_DELIVERY.md).
