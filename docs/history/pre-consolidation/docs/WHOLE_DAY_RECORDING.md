**Document purpose:** Historical reference: preserves pre-consolidation the earlier on-device whole-day recording workflow. The original body below is retained as evidence, not current instructions; begin new work with the repository-root AGENTS.md.

# Whole-day recording: implementation and acceptance

## October 7, 2026

Journal → the bold **Talk about my day** button starts listening in the same Journal screen, without a sheet, navigation push, or second Record tap. It loads a date-pinned, persistent recording draft and auto-starts once per opening. Returning from another tab does not automatically restart the microphone. The old cards are removed while this inline recorder is active so two microphone services cannot run concurrently; calendar navigation and cloud settings are temporarily disabled. The existing card-level OpenAI recorder is retained unchanged.

Native iOS 26 SpeechTranscriber streams English into this draft. Silence does not stop the engine. Explicit Pause/Resume keeps the analyzer session; Stop ends the input stream and waits for final words, with a 20-second finalization deadline. Raw CAF audio is written before audio is delivered to the analyzer. Transcription overflow/failure is visible, never treated as a successful complete recording. App backgrounding ends capture; captured text/audio stay local. Startup cancellation prevents a delayed model download from starting the microphone after dismissal.

Stop requests `gpt-4o-mini` Structured Outputs once. Only the current transcript is sent, with fixed synthetic placement examples matching the existing section meanings. No archive or history is uploaded for categorization. Exact evidence quotations are validated before proposals appear. Refusals, incomplete output and HTTP failures keep the draft available. Retry is manual. `store: false` is set; this is not a guarantee of zero provider-side retention under all API policies.

Review can change or empty each proposal. Blank proposals preserve existing sections. Times/hours replace only through this explicit review; reflective fields append. The **complete original transcript** appends to Journal. Done saves the entry and draft's applied receipt in one SwiftData transaction, then drains the existing full-snapshot Sheets queue. Repeated Done or crash/relaunch cannot apply the same draft twice. A newer entry revision requires the owner to re-review it; midnight never changes the draft date. Today/yesterday remain editable, older days remain locked. Rating is not inferred.

## Verification performed

- Device: iPhone 13 Pro Max, iOS 26.6.2. Runtime SpeechTranscriber available, `en_US` supported, speech assets successfully installed.
- Signed device build successful; installed and launched without removing the existing app.
- 49 isolated unit tests passed on the phone, including legacy on-disk migration, draft disk reopening, apply-once, absent-field preservation, rating preservation, date pinning, stale review, transcript revisions, Structured Outputs request configuration, refusal/incomplete/401 and invalid evidence.
- All 14 Apps Script tests passed; no server or cloud configuration changes made.
- Real API check used only: “I woke up at 8 AM. I studied two hours. Tomorrow I will call customers.” All three intended fields present; other tested fields empty. Existing Keychain key reused. This check incurred a small API charge; no private journal content sent by the check.
- Post-install health: 138 entries including 128 historical 2025 entries, zero pending syncs, no local-save error. Counts may include an empty current-day record automatically created by the existing Journal screen.
- Simulator app/unit/UI targets compile. Simulator UI tests were **not run** because no simulator was booted; an unlock request enabled physical unit tests instead.
- Device data backup before upgrade: ignored `work/device-backups/2026-10-07-before-native-probe/`.

## Remaining acceptance / limitations

- Owner must test actual microphone audio: Record → sentence → silence 3–5 seconds → sentence → Pause/Resume → sentence → Stop. Check all words remain; review then Done. Open the day again and cross-reference the matching Sheets row. Automated tests and a runtime support flag cannot prove real microphone accuracy.
- Audio can be exported or retranscribed from the draft's Local audio backup section. Recovery processes all saved files in order, with bounded buffer backpressure and cancellation/deadline handling. It stages recovered words for review; explicit Replace draft changes words, invalidates old categorization, and still requires Done to update the saved day. Failure or cancellation preserves the original draft. Audio backups remain local; no automatic retention cleanup yet.
- English only in this first version. Native recording needs iOS 26 and supported hardware. Older devices retain their existing cards; no automatic paid fallback.
- Categorization uses a bounded 30,000-character transcript; longer drafts remain locally saved but must be shortened before organizing. Save words without categorizing is always an alternative after capture finishes.
- A scalar extraction with ambiguous AM/PM remains dependent on owner review; the model is instructed never to guess. Source-quote validation prevents unsupported quotations, not every possible semantic misclassification.
- New native capture is not a replacement for the original working recorder until the owner confirms physical acceptance.

## Reading and recovery follow-up

- Whole-day popup now works for today/yesterday as well as historical dates. Rate day is offered only for editable dates; older records remain read-only. Read whole day is a separate explicit action, and the Today shortcut still opens rating directly.
- October 7 follow-up: signed build and 51 unit tests passed on the physical phone. Simulator UI targets compiled; no simulator was booted, so the expanded reader UI test was not executed. Update installed and launched successfully.
- New recovery tests verify safe source names, complete-source requirement, resampling through EOF and byte-for-byte source preservation. Actual speech recovery and visual reader acceptance require the owner's test on a real recording.
