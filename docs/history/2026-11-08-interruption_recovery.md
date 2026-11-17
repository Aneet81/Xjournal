**Document purpose:** Historical reference: preserves the pre-full-transcript recovery and source-choice protocol. It is not current operating guidance; follow root AGENTS.md and the current feature contracts.

Historical contract before the full-transcript replacement; not current instructions.

# Interrupted-call recovery

## Scope and reused implementation

Keep GPT-Live captions as the normal source. Reuse `SavedAudioTranscriber`, `SavedAudioReader`, microphone CAF capture and the existing organization/checkpoint flow. Add only prompt scheduling, durable recovery attempts, explicit source review/retry and scoped audio expiry. No SwiftData schema, backend, provider or voice change. Later improvements proceed at separate local review boundaries.

## Runtime contract

After capture stops on interruption, start on-device recovery with a bounded UIKit background assertion. An unsolicited server close is interrupted, rather than proof of complete capture. A queued/running attempt survives termination; queued work resumes on activation and the existing foreground maintenance loop. A suspension cancellation stays queued; recognition/unavailable-asset failures wait for explicit retry, avoiding a failure loop.

The existing recognizer reads the whole recent session recording. Neither stream supplies a reliable aligned gap boundary, so this stage does not invent a tail-only merge. Exact user-caption equality keeps the caption source. Any difference, including punctuation or repeated sentences, retains the separate microphone candidate for review. Original speaker-labelled fragments remain unchanged. Microphone audio can contain GPT speaker echo; recovery is not speaker-separated or guaranteed complete.

The Talk disclosure shows original captions, recovered microphone text and retry. Explicit source selection can use recovered text for an uncommitted journal, but cannot replace a saved or partially organized source (including a missing partial checkpoint). Reruns retain earlier candidates; committed journals are never automatically rewritten. If recognition fails (including cloud-restored sessions with no local audio), an explicit “Use saved text · missing speech may remain” action can retain existing nonempty user text. Empty sources cannot be marked resolved. This never changes close confirmation or claims missing acoustic speech was recovered. The existing today/yesterday journal edit boundary still applies; recovering older audio does not unlock that journal. The private atomic ledger is local-only under Application Support/AudioRecovery; accepted recovered text continues through the existing backup field.

## Recoverable source-choice journal

A source choice spans SwiftData and a separate JSON recovery ledger; they are **not one transaction**. The coordinator now performs these ordered writes:

1. Save an unresolved choice intent in the ledger, including the prior selected recovered value (including nil/captions), candidate, prior diagnostic and choice ID.
2. Save the projected source plus a fixed pending-choice hold in the conversation's existing failure field.
3. Save the ledger's choice-confirmed phase, retaining the unresolved intent.
4. Clear the SQL hold/restore the prior diagnostic and save.
5. Save resolved ledger state and choice history, then release organization.

Failure leaves explicit review/retry state rather than treating a projected source as confirmed. Recovery must finish the chosen source or Keep existing text explicitly; the latter restores the pre-intent source, not the failed candidate. The UI previews the actual text it will keep. Captions, speaker labels, microphone candidates and prior/abandoned choice values remain. Confirming unchanged existing text needs only a durable ledger receipt because no source projection changes.

Both organization entry points and audio maintenance check the hold/decision; closeConfirmed alone cannot bypass it. A pending choice cannot start another recognition run. Relaunch does not silently finish it. Resolved history is also checked against the selected SQL value: independently restored older SQL with newer JSON becomes reviewable pending work; unexpected third source versions are held rather than overwritten. Source-change compensation on a failed SQL save restores only the affected in-memory source/diagnostic, not an unrelated context-wide rollback. Previously applied journals and partial organization sources cannot be replaced.

Legacy or restored unapplied recovered text without a matching local choice history needs explicit review. A recognizer matching raw captions does not automatically confirm a different already-selected recovered source. The conversation hold survives the existing backup DTO round-trip; it is not a new cloud transaction or cryptographic proof.

The projected SQL candidate may exist while a choice is pending, and raw readers/backups may still serialize it. New coordinator code holds it before journal organization; the ledger/history stays local-only. A missing ledger cannot reconstruct the previous phone's choice baseline, so the retained SQL source and original captions require review rather than automatic rollback. Older app versions and external writers do not enforce this protocol; coordinated client/restore cutover remains required. Actual process kill/power loss, simultaneous external mutations, all partial-backup combinations and phone protection behavior remain unverified. Tests simulate write failures and persistent SQLite reopen, not an atomic cross-store filesystem guarantee.

## Two-day fallback and deletion boundary

Only recordings enrolled at a **new capture start** are eligible for automatic expiry. Their 48 hours start when capture is recorded as stopped. Expiry additionally requires resolved recovery and completed journaling. Pending/uncertain/failed sessions stay held, with a visible warning when overdue. Existing recordings and legacy recorder files are excluded and require exact-scope action-time deletion approval. No database rows, captions, recovered text or recovery attempts expire.

Cleanup runs during eligible foreground work, not at a guaranteed background clock time. Removing this wiring rolls back behavior without a schema migration; keep the evidence ledger. Before phone installation, take a fresh verified private backup and install in place.

## Verification and limits

See [verification results](VERIFICATION.md#interrupted-call-recovery-november-5). Tests use isolated synthetic stores, recognizers and disposable audio fixtures. Physical microphone accuracy, echo, recognition asset availability, actual suspension/termination and time-to-recovery still need phone acceptance. No paid upgrade, cloud deployment, historical rewrite, existing-recording deletion or GitHub push is included.

Apple guidance: [SpeechAnalyzer](https://developer.apple.com/documentation/speech/speechanalyzer), [bounded background execution](https://developer.apple.com/documentation/uikit/extending-your-app-s-background-execution-time). Neither API guarantees all missing acoustic speech can be reconstructed or unlimited background runtime.

Privacy follow-up: recovery ledger mutations now commit atomically before memory changes, so a failed saved choice cannot make audio expiry eligible. New audio explicitly requests a protection class and refuses occupied/symlink paths; existing files are preserved. [Retention, coverage and physical-proof limits](PRIVACY_BACKUP.md).

Historical readers do not treat the recovered projection as confirmation. See [the recovery evidence boundary](DAY_MEMORY.md#recovery-evidence-boundary): original captions remain available, validated prior contributions are retained where distinguishable, and held or unproved candidate text is omitted. The local choice ledger itself is not restored from Supabase; no local transcript fallback was added.
