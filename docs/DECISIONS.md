# Decisions and owner constraints

This ledger explains intent; [Requirements](../REQUIREMENTS.md) owns active behavior, [Status](STATUS.md) tracks delivery. [Preserved originals](history/README.md) retain every earlier requirement, non-goal, brief and acceptance record; superseded does not mean deleted.

## Active

| Decision | Reason / boundary |
| --- | --- |
| Personal native app named Journal Voice; small implementation, one agent, targeted fixes, no unnecessary dependencies | Reliability and low friction before extra features. GitHub Xjournal receives each completed verified change. |
| Live conversation is the main screen; journal tab contains calendar → organized day/reflection → past-entry table | Owner wants one round action and to read the whole day inline. No routine popups, extra tabs, tutorial copy or exposed transcripts. Manual controls hidden until requested. |
| Optional ten sections, own 1–5 rating, compact scalar rows and large journal | Preserve owner's established journal structure. Numeric/time input for scalars; legacy text survives until edited. Calendar colors communicate rating, not AI scoring. |
| Today/yesterday manually editable, older dates read-only, future disabled | Historical integrity. Conversation date pinned across midnight; expired pending talks now remain held locally without editing locked dates. |
| Append every new session and intentional repeat; deduplicate jobs/events only | Repeated stories can carry information. Latest clear explicit scalar wins; never infer values or convert assistant suggestions into facts. |
| Save received raw conversation locally, extract after every End, reflect once per completed day | Protect words without charging for repeated whole-day rewrites. Raw capture, extraction and reflection are separate jobs. |
| Real journal capture restored October 28; old development talks excluded | Dashboard postponed; new real talks marked explicitly. Preserve old records without processing unmarked tests. Explicit preview instances may still opt out. |
| Friendlike masculine voice, brief reactions, natural pauses, limited follow-ups and return to day | Owner rejected doctor-like questioning and topic loops. Generic reusable guide now; personalized interaction script later. |
| Locked-phone conversation plus native timer/status/End panel | Active background audio is not itself a visible Lock Screen interface. Public metadata only. |
| Notifications off (October 17 request) | Clear existing reminders; background sync/Live Activity are separate mechanisms. |
| Local-first SwiftData + approved journal-only Sheets mirror | Offline persistence and readable backup. One date row/full snapshot; receipt required. Exact background timing not promised. |
| Private archive is bundled locally, never in Git | Idempotent migration/import, preserve all 128 dates, manual changes, intentional clears and corrected hyperlink text. Prior Sheet upload approval persists for that destination only. |
| Existing Keychain key reused; direct OpenAI personal-client access accepted | No bundled secrets or automatic provider/key changes. `store:false` is not zero retention. API usage is paid; local-only journaling survives missing keys. |
| In-place upgrades, private backup before schema changes, no resets/uninstall | Build success cannot prove data migration, sound quality or actual cloud delivery. |

## Superseded choices (preserved, not active)

| Earlier choice | Replacement |
| --- | --- |
| Per-field voice cards, Next/Skip → swipe carousel → alarm-like stacked scrolling | Inline compact fields with Manual toggle, then live voice as a separate main tab. No carousel now. |
| Popup date reader / Today opens rating | Inline date selection; Today selects today's journal. |
| Journal + AI Findings tabs, manual Analyze today once/day | Let’s Talk + Today’s Journal; eligible completed-day automatic reflection. Legacy AI view retained internally. |
| Apple per-card speech → OpenAI card transcription → iOS 26 whole-day SpeechAnalyzer record/review/Done | GPT live conversation/automatic post-End extraction. Native transcription remains an interrupted-audio recovery helper. Legacy 300-point transcript editor, review controls, 30,000-character cap and English-first capture belong to that old path. |
| Record inside calendar, calendar hidden during recording → calendar retained during inline recording | Live voice now owns its own tab. Journal calendar remains in journal tab. |
| Production VoiceProcessingIO / echo cancellation | Standard capture after physical probe: processed zero frames, standard 148,800 in three seconds. Playback cushion retained; route/echo quality still requires checks. |
| October 27 development default: never save talks | October 28 explicit real-journal activation. Old no-save brief is historical, not a runtime instruction. |
| No automatic/background AI or historical analysis at all | Completed-day foreground reflection now implemented. No weekly scheduler or imported-history bulk analysis. |
| No account system/new backend | Owner now requests Supabase; architecture/privacy discussed, implementation not authorized by MCP registration alone. Multi-user product expansion still out of scope. |
| Original journal transcript appended wholesale | Live extractor produces user-only diary retaining reports/repetitions, omitting greetings/assistant text; raw both-speaker fragments stored separately. |

## Requested / deferred / proposed

- Memory: owner wants all past journals available when relevant. Earlier examples demonstrate writing/placement, never establish today's facts. Retrieval by context/people/date was discussed; no retrieval or full-history upload implemented.
- Agent feedback: owner wants comments, ratings and preferred replies; sample Elo dashboard is a reference. Proposed separate test conversations, per-reply corrections, use-when examples, assembled guide, versions/drafts/activation/retest/rollback. Not automatic model training; no dashboard yet. Owner explicitly paused it for real journaling.
- Spoken close must invoke an actual app action, not just a goodbye. Custom “Hey Journal” launch requested; Siri/Vocal Shortcuts discussed, not an always-listening app implementation.
- Supabase: keep local saves; cloud database and possible future dashboard discussed. Auth/RLS, secrets server-side, retention, transcript destination and encryption choices need implementation decisions. Local-only transcripts/no cloud audio was a recommendation, not confirmed end-to-end encryption or a shipped migration.
- Original broad ambition included voice-led pattern tracking, yesterday/week/fortnight/month comparisons and weekly summaries. These are preserved future direction, not a shipped weekly scheduler or goal-planning system. Current reflection is evidence-bound Health/Wealth/Mood/Time and one practical next action, no pillar scores/diagnosis.
- “Finish day” and private conversation backup remain design options. Explicit stale-reflection refresh is now implemented only inside the existing disclosure, with a paid-service label; it does not add a required journaling step. App Store release, general accounts/productivity platform and automatic retention cleanup are outside current delivered scope.
