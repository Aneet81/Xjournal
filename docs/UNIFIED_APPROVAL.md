# Unified journal approval

**Document purpose:** Records the approved unified setup outcome and its observable completion checks.

Owner-approved outcome for this task: one account-bound, remembered approval covers OpenAI live voice, organization/recall/reflections, scheduled HWMT and Supabase journal/conversation saving. Show both providers, sensitive text/audio flows, paid processing, phone-closed scheduling, the selected clock/time zone and existing-record preview together. Existing separate approvals do not silently become this broader approval.

Finish checks

The owner selected 23:59 as the default in the user’s current time zone when no explicit time is set.

- One approval enables all three existing paths and survives relaunch for the same account. Another account receives no inherited approval.
- Partial network/storage failures remain visible and retryable without duplicate uploads or false completion. Turning AI off stops phone requests immediately and reports server withdrawal pending until acknowledged. Cloud-saving pause remains separate from deleting data.
- Changing a schedule after unified approval requires Save only. Microphone authorization remains iOS-owned.
- Verify 1,199/1,200 new user-word thresholds, no analysis during active speech, and shorter ended dialogue at the selected local clock. Typed journal text is not counted by the existing conversation threshold.
- Confirm schedule/consent acknowledgment and a real closed-phone timed result. This requires the owner-selected time and phone availability; synthetic tests do not establish it.
- Preserve source dialogue, journals, existing receipts, account isolation, all other active task checks and current GPT voice. No backend migration or destructive operation is part of this implementation.

Task linkage: continues the consent portion of invited-beta-privacy-recovery. The separate reinstall recovery and relay-failure acceptance tasks remain open.

Combined-consent correction

- No cloud-only approval option or fallback. Legacy backup flags and narrow AI choices cannot authorize new uploads or AI processing.
- Account-bound combined consent gates journal/profile/checkpoint/layout uploads at dispatch, including foreground/background/retry paths. Read access and existing local/cloud records remain intact.
- Withdrawal immediately denies phone AI and new uploads; remote HWMT withdrawal stays pending until the server acknowledges it. Already-dispatched requests cannot be recalled.
- Operational cloud pause may resume only while the combined consent is still valid. Pending text, recordings, receipts and cloud records are preserved.
- Tests must cover legacy flags without combined consent, combined approval/reopen, withdrawal during upload, retries and account changes. The closed-phone timed HWMT test remains open.

## Consent before account creation

Owner outcome: exactly two choices. Accept the combined AI/cloud disclosure before any new email sign-in/account-creation request; declining stays local. No cloud-only enrollment. This continues the consent scope above, not a new offline implementation.

Implementation brief and finish checks:

- Gate OTP sending, code verification and email-link acceptance in the existing account service, not only the view. Store a protected, versioned pre-account approval scoped to the entered email. It permits authentication only, never device AI or uploads.
- After verified, admitted matching-email sign-in, bind the accepted disclosure to that account, retain first-upload preview checks and finish the existing schedule/AI/cloud setup without asking for the same consent twice. Failed setup stays denied/retryable.
- Declining cancels pending registration authority. Reopening, email changes, stale callbacks, account changes and withdrawal cannot reuse a cancelled approval. Keep existing journals, transcripts and cloud data unchanged.
- Verify synthetic authentication interception, no authentication dispatch without approval, remembered email scope, withdrawal and setup/owner regressions. Real email delivery, current hosted registration policy, closed-phone scheduling and physical acceptance are separate open gates. No server settings, migration, deployment or installation in this follow-up.

Local-only inventory: `LiveVoiceView.usesLocalMicrophone` selects local capture when AI sharing is denied; `OfflineRecordingQueue` retains audio on the phone and deferred transcription requires AI permission. Manual journal saving requires no AI consent. Automatic on-device transcription/section organization and complete anonymous/local-only onboarding acceptance are not established. The owner deferred that offline work; this task must not claim it is complete. Separate account-entry work must preserve this consent-first ordering when integrated.

Review repair finish checks: a successful signed-in setup retry consumes the matching pending registration before cloud sync yields. A later saved schedule pause/time must survive reopening without another enable request. Withdrawal while initial setup waits for authentication must prevent setup from regranting services and finish the pending server stop.
