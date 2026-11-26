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

Legacy backup compatibility follow-up

- Preserve a legacy active backup approval when pausing, including across relaunch. Resume cloud saving without granting phone AI or scheduled HWMT.
- An already-paused legacy installation with no surviving historical-approval marker can review and enable cloud saving alone. A restored account binding is not itself permission to upload.
- Keep these checks in the existing PR; the closed-phone HWMT test remains open.
