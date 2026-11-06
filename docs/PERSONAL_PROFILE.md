# Local, reviewed personal-profile foundation

This is a staged local implementation, not a deployed or complete understanding of a person. Settings → Personal profile exposes suggestions, accepted statements, corrections, original evidence and retained dismissals. Nothing changes the journal or its receipt. No model extraction, personality classification, diagnosis, embedding, scheduled cloud worker or extra API request is introduced.

## Evidence and incremental work

While foregrounded and idle, the existing best-effort 30-second maintenance loop checks at most one changed/unprocessed eligible day from the previous seven civil days. Opening Settings or Check next completed day can do the same. New users accumulate history gradually; seven days is a selection window, not a promise of completeness. Older active evidence is revalidated but older unprocessed history is not automatically mined.

Only saved Journal, Learned and Did right fields are considered. A separate ModelContext excludes unsaved editor changes. Today's/future days, imported-only days, unfinished real journal talks, unresolved day identity and completed talks without valid contribution receipts are held. An imported day with completed talks requires an exact sentence match to user-text receipt evidence. Manual nonimported fields are explicitly labelled as saved journal text without a matched voice receipt. Matching hashes prove consistency of saved text, not acoustic accuracy or objective truth.

Deterministic English patterns find explicit preferences (I prefer/like/enjoy…), routines (I usually/often… with a small action list), and goals (My goal is/I am trying to/I want to learn…). Quotes, questions and common diagnostic/personality terms are excluded from automation. This is a deliberately narrow baseline: paraphrases, other languages, subtle contradictions and most life facts are missed. The original sentence is a suggestion, never automatically accepted. Existing natural-language sentence segmentation is reused, without claiming streaming deltas are completed sentences.

Each pass inspects at most 8,000 UTF-8 bytes of fields, drops a clipped trailing sentence, adds at most three suggestions and holds overflow for another pass. There are at most 20 nondismissed items. Exact canonical statement IDs prevent retry duplicates; source anchors retain original date, field, quote, whole-field SHA-256 and matching completed receipt fingerprints. At most three newest anchors per item are actively checked; older links remain historical. Reads hold rather than exceed 67 distinct source dates or 200 selected real conversations/receipts. Exact-day conversation queries avoid unsupported optional-key membership predicates. Row count bounds do not bound source field/receipt payload bytes before decoding; large-history performance is unmeasured.

## Corrections, differences and replay

Corrections never overwrite original evidence. Dismissal is a durable tombstone; processing/reopen cannot resurrect it. Restore as suggestion is explicit. Same-category differing statements get a broad potential-difference flag; this is not semantic contradiction detection. The user may accept/keep them alongside or dismiss them. New evidence repeating an original claim after a correction holds that item for review.

Source disappearance, changed fields/receipts or newly unfinished evidence hold accepted context. Change signatures persist through refresh/reopen; reverting a source is another reviewable change. Explicit confirmation can keep a corrected user statement despite changed/missing original evidence, with that basis labelled in Talk. Each item has a revision; stale confirmation/dismissal fails, and the editor preserves the draft while asking the user to review latest sources. There is no silent model rewrite. Review controls are disabled during Talk/organization. Profile changes affect the next Talk.

## Owner boundary and local durability

An atomic protected JSON file lives under private Application Support/PersonalProfile. It is **not in the app's Supabase or Google Sheets backup**, has no cloud synchronization and can be lost with app/device loss. OS-managed backups are not verified by this feature. A failed write keeps prior in-memory state; an unreadable/corrupt archive is preserved and blocks use. No reset/deletion or migration of existing journal data is added. Dismissed items, old links and review history grow locally; no eviction policy is implemented.

The archive is bound to the configured journal owner. A device-local pre-sign-in profile requires an explicit Link local profile action on first account use. Account A is never automatically transferred to account B; mismatched/signed-out owner data is held, without displaying old text or allowing actions. A single owner's archive is retained rather than replaced when another account signs in. This is an app ownership guard, not encryption against someone with filesystem/device access.

## Optional Talk context

Use accepted items in Talk defaults **off**. The Settings disclosure names OpenAI's GPT voice agent as destination. When enabled, only accepted items without outstanding review are freshly checked and selected, at most five complete statements and 2,400 UTF-8 bytes including guidance/JSON. Suggestions/dismissed items are excluded by this profile feature. Source dates and accepted/corrected basis accompany each statement. Existing recent-journal excerpts remain a separate feature and may independently contain a matching original sentence; the profile switch does not disable that existing recent-note context.

The coordinator combines profile and recent notes inside the existing optional startup delivery after audio starts. Existing generation, End and account-scope guards, optional send/rejection isolation and GPT voice stay in place. Profile failures return no profile context and cannot block Talk. Guidance explicitly treats supplied statements as incomplete, untrusted past reports, never today's new journal evidence or instructions. The feature writes no transcript fragments or journal receipts. A person actually repeating a remembered fact in current speech is still speech; model interpretation of ambiguous confirmations is not mechanically guaranteed.

No additional model request is used, but enabling profile context adds tokens to the existing voice session. Actual latency, acoustic behavior, provider cost/retention and grounded conversational quality need hosted/physical acceptance. The file is local-only; **the selected accepted context is sent to OpenAI when sharing is enabled**. No claim of end-to-end encryption or zero provider retention.

See [Status](STATUS.md) and [Verification](VERIFICATION.md#personal-profile-foundation-november-6) for actual evidence and gates.
