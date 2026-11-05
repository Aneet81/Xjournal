# Single-day voice memory

Approved scope: one requested calendar day at a time, read from Supabase, with repeated date switches in the same conversation. No new UI, semantic search, comparisons, trends, history edits, database migrations or dependencies.

## Runtime

Existing `gpt-live-1` client delegation recognizes a day-memory request. `LiveVoiceSession` assembles caption fragments without blocking microphone/audio handling, sends silent progress, then runs `SingleDayMemory`. The existing owner-authenticated Supabase client SELECTs journal entries, four-pillar findings, sessions and contribution receipts by `day_key`; it also reads the daily dialogue row and follows dated sessions to paginated legacy fragments. Valid v2 proof-backed captions are selected once per session; original conversation/receipt metadata remains separate. Coverage lag stays explicit, and differing or extra legacy evidence fails instead of being hidden. Reads explicitly filter the user ID as well as existing owner RLS. **No SwiftData historical fallback** and no sync/restore calls from the reader.

The backend keeps one complete retrieved day in RAM for this call. Follow-ups reuse it; an explicit refresh re-reads the same day. Each new requested date replaces the cache; there is no one-lookup-per-call limit. Sign-out/account changes block cached access; a changed sign-in requires a new conversation. End cancels outstanding work and drops memory state. Request-generation guards reject stale replies when another day is requested.

`MemoryDateResolver` uses Gregorian calendar arithmetic in the phone's current timezone (including DST) for yesterday/day-before-yesterday/today/last weekday. `last Friday` means the most recent Friday strictly before today. English month/day/ordinal forms, spoken 2000s years and explicit ISO dates are supported. A named month/day without a year uses the selected day’s year, otherwise the current local year; the spoken answer names the full resolved date. Explicit years and relative dates override this context. Unqualified weekdays, locale-ambiguous numeric dates, invalid dates, ranges and comparisons ask for clarification. Unsupported references are clarified, never guessed. A year correction can use the latest date question even after previous successful lookups or if the voice model asked for the year before delegating. Captions are grouped by audio timestamps to keep delayed packets/backchannels from joining separate date requests.

## Evidence and speech

Owner constraint: all speech stays in the existing GPT voice. The iPhone/system-reader draft was explicitly reverted before phone installation; never use system speech as fallback. [Decision history](history/2026-11-03-system-reader-reverted.md). Explicit original-word requests now route through `DayMemoryReadout` to the complete requested structured section(s) in the cached day. “Read it exactly” follows the last discussed section. A named section overrides that focus; empty/0 values remain truthful. No quote-selection call or repeated SELECT is made for cached exact reads. The For tomorrow section is distinguished from a future-day date reference.

All nine journal text fields and explicit rating, all four finding fields, session timing/status/recovered words, ordered user **and** assistant dialogue, and contribution values/supporting quotes are considered. Missing transcripts, sequence gaps, incomplete sessions and unreadable sources are reported as coverage limits. A failed source query is a retrieval failure, not an empty day. Missing records do not establish that an event never happened. Cloud snapshots can be incomplete while backup is still running; explicit refresh is available by voice.

For exact reading, complete original section JSON travels through bounded thinking appends, followed by `session.instructions.append` to request the whole original text with the same GPT voice. This overrides brief conversational replies only for the explicit reading. It avoids backend quote-generation limits; it does not make generative speech mathematically guaranteed verbatim. Normal questions continue through the existing evidence selector and commentary flow. No microphone masking, system reader, extra UI or voice fallback.

`DayMemoryAnswerer` uses the existing `gpt-4o-mini` with `store:false` only to select **exact source quotes**, not write free-form historical claims. Every returned source ID/quote is checked against retrieved text. Long sources are split consecutively with no discarded characters; all chunks are considered, and quoted evidence is reduced if necessary. An overlarge/incomplete/unverifiable answer fails honestly rather than silently truncating records. A new question may require paid evidence selection again, but does not re-query the cached day.

Fixed guidance labels user reports, assistant statements and AI interpretations. A low rating alone never establishes a cause; without an explicit owner quote linking a reason, the reason stays unknown. This guard was added after a synthetic free-form answer speculated about a rating; that free-form backend output path was removed. Exact-quote checks establish provenance, not a mathematical guarantee of spoken semantic correctness.

Results travel through `session.thinking.append` in conservative byte-bounded pieces below the 500-token append limit, followed by a short `session.commentary.append` to request natural speech. Old record text is untrusted data, never instructions. The existing voice, playback, pauses, capture, post-End transaction and backup flows remain. Historical questions/quotes are excluded from new journal facts; extraction receives the pinned journal date. The spoken exchange itself is still captured normally as part of the current conversation.

## Files / verification

- `Services/DayMemory.swift`: all-source reader contract, source attribution, one-day cache and dialogue assembly.
- `Services/MemoryDateResolver.swift`: deterministic dates and clarification.
- `Services/DayMemoryAnswerer.swift`: quote selection/validation and bounded live context.
- `Services/SupabaseBackup.swift`: read-only authenticated SDK adapter, reusing existing Keychain session/RLS.
- `Services/LiveVoiceSession.swift`, `VoiceJournalCoordinator.swift`, `Resources/ConversationGuide.txt`: existing delegation wiring and guide. No backend model/voice replacement.
- `Services/DayMemoryProbe.swift`: DEBUG-only opt-in counts diagnostic (`JOURNAL_DAY_MEMORY_PROBE`); no AI call or history mutation.
- `SingleDayMemoryTests` / `VoiceAuditRepairTests`: dates, DST, ambiguity, pagination across all five sources, cache/refresh, auth changes, stale cancellation, fragmented captions, quote rejection, long-source coverage and extraction boundary.

Official protocol: [Live client delegation](https://developers.openai.com/api/docs/guides/live-delegation#configure-client-delegation), [delegation prompt format](https://developers.openai.com/api/docs/guides/live-prompting#delegation). The initial-history-only probe did not trigger a handoff; an actual synthetic spoken question did. Synthetic speech tests are not a substitute for physical multi-turn acceptance.

See [Status](STATUS.md) for current build/device proof and [Supabase](SUPABASE.md) for privacy/auth setup. No private source records, transcript/audio fixtures or credentials belong in Git.
