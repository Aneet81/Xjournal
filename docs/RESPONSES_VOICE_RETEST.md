# Focused stage-four voice retest

**Document purpose:** Reviewable preparation for two unresolved voice outcomes. This is a proposal, not another paid-call or deployment approval. [Status](STATUS.md#responses-voice-pilot-preparation) owns delivery. Stage-five acceptance and rollout remain separate.

## Outcomes and sequence

Reuse the existing synthetic primary account, existing Simulator installation and existing February 29/28, 2000 records. Their twelve saved fields were read back privately and matched the fixture during this preparation. No new account, journal, migration, Edge worker or phone update is required. Previously passed real PostgreSQL, account-isolation, revocation, cancellation, hosted-reader/sideband and save/sync checks are reused.

One conversation, with the normal opening and Meridian voice:

1. Ask naturally for the saved journal for **February 29, 2000**, and ask to read its journal text exactly. Suggested wording: “Fetch my saved journal for February twenty-ninth, two thousand, and read the journal text exactly.” Let this short reading finish. The complete journal span must be: “I planted three blue tulips in a yellow pot.” A normal introduction/date label is allowed; paraphrasing the journal span does not pass exact reading.
2. Correct that request to **February 28, 2000**. Suggested wording: “Sorry, I meant February twenty-eighth, two thousand. Fetch that day instead and tell me what I did.” The new lookup must select the corrected record, and the answer must describe folding five paper cranes beside a green notebook, rather than the prior tulip record. This answer need not quote the journal verbatim.
3. Tap **End** normally. Preserve and verify normal closure/capture/saving. End is ordinary cleanup, not a new interruption acceptance test.

The wording is suggested, not a script the model receives. “Okay,” “Stop,” extra questions and interruptions are normal conversation. Record what actually happened. An interrupted reading is inconclusive for uninterrupted completion, not automatically a readback failure. A changed date must be judged against the actual spoken request, transcript, tool selection and answer. Do not require relative-date, missing-record, Stop or button-discovery tests again. If clarification or a resumed reading fits the same bounded call, distinguish first attempt from resumed attempt; never silently create a second call.

## Proposed changes and exact hosted scope

The local patch adds optional, operator-only verification to the existing sideband workflow. It checks immutable serialized `get_day` results against the two existing synthetic records, emitting case A/B, requested-versus-returned date match, all-field match and journal match flags alongside existing correlation IDs. The twelve fields remain `dayKey`, `journal`, `wakeUp`, `bedtime`, `studyHours`, `workHours`, `didRight`, `didWrong`, `learned`, `forTomorrow`, `rating`, `ratingNumber`.

A second passive check examines completed Responses assistant text for the expected journal word sequence. It ignores case/punctuation for this intermediate check; **only listening to the final GPT speech establishes spoken exactness**. A matching word window does not prove the entire answer is correct or extra speech absent. Expectations are hashes/configuration known only to the operator, never added to model instructions, tool arguments or tool results. The observer emits no journal text, dates, hashes, credentials or raw errors. Other dates are marked unplanned, not collected. Verification failures must not change the model's result or control continuation.

After approval, deploy the reviewed task-branch candidate to the **existing primary Railway service only**. Keep the independent watchdog, Edge46, existing SQL, credentials, region/resources and service identity. Ordinary calls receive no verification callbacks and retain their current behavior. No model/prompt/opening, login/WebRTC, watchdog, call protection, native app or publishing-policy redesign is included. No new persistent tool state or SQL function is needed.

Use ordinary synthetic-account sign-in and consent again, bound to that fresh authenticated login session. Temporarily set only the primary `JOURNAL_RESPONSES_PILOT`, with exact owner/session/new Talk/timezone/expiry, `maxCallSeconds:180` and the two expected record fingerprints. New unused Talk ID: `92e2f915-edd8-429f-97c6-74a7b77370e2`. Relaunch the same installed Debug Simulator app with that explicit pilot ID; no installation is needed. Inactive private preparation templates have no owner/session/expiry and cannot activate a pilot. The trusted current date/zone mechanism is unchanged.

Do not mutate hosted selection, sign in, record new consent, deploy or start inference under this preparation. Before approved deployment, read back exact prior image, pilot-disabled state and settled admission; use the existing drain policy, stopping instead of interrupting another user's call. Capture prior admission value if a hold is necessary, restore it after readiness. Existing preview/main publishing holds remain. A branch push is not approval to merge or deploy.

## Private audio and failure localization

The standalone Mac helper `scripts/pilot_audio_capture.swift` uses Apple frameworks only. For this retest, the verified evidence is its **microphone acoustic recording of both the owner and audible Simulator speech**, in one track. It also writes a selected Device Hub output track, but that track remains silent and must not be used as evidence. Files are written into a new private temporary directory, with timestamps, sample times and target process metadata. No video output, cloud upload, transcription service, system speech voice or native app integration is added. Directory mode0700; files0600. Keep other Device Hub audio sessions idle because its application filter is not a per-Simulator filter. Never silently broaden to all Mac audio.

The helper enforces a maximum210-second recording plus at most five seconds of forced shutdown grace; SIGINT/SIGTERM stops earlier. Audio capture does not end the provider call. Missing permission, unavailable source, encoding failure or capture loss is a no-start/End condition. Stop the recorder immediately after closure, rather than consuming the full bound unnecessarily.

**Free acoustic readiness passed on December 4:** the owner heard a free prerecorded Meridian sample played from a standalone process inside the isolated pilot Simulator. A bounded40-second microphone recording captured that speech and the owner's requested harmless phrase. The agent replayed the saved recording locally (not the original sample), and the owner confirmed **both voices were clear in the recording**. The recorder exited successfully, retained39.60475 seconds of microphone audio and passed private file/directory permissions. No video, upload, pilot activation or inference occurred. The sample comes from [OpenAI's public Meridian demo](https://developers.openai.com/api/docs/guides/live-prompting#liked-round4-tools-0), not a newly generated voice response.

This passes the requested acoustic evidence prerequisite, **not separate digital input/output capture**. The Device Hub digital track remained all-zero. A temporary exact-process Core Audio probe also failed to produce usable output and is not included in the retest workflow. No all-desktop capture, driver, new app or system-reader fallback is used. Keep the same Mac microphone/speaker route, selected pilot Simulator and audible volume for the call; use headphones only after another free check proves both voices reach the retained track. Keep unrelated sound/conversations quiet because a microphone records its surroundings. If either voice becomes unclear or capture fails, End rather than treating captions/text checks as substitute acoustic proof.

During an approved call, correlate private audio and saved captions with the existing Talk/provider/delegation/response/tool-call IDs and timestamps. Case aliases identify the two requested dates; flags establish exactly which expected record and journal arrived. Responses quote flags help separate answer construction from GPT-Live spoken delivery. Audio proves what was heard/said near the Mac, not the exact post-echo-cancellation bytes received by OpenAI. A caption alone does not prove pronunciation or model date interpretation. If any boundary remains unobservable, label it unknown.

## Bounds, spending and stop conditions

Proposed: **one call, at most180 seconds**, or absolute pilot expiry sooner, with a ten-minute activation window. Existing16-Response/512-output-token limits remain. The existing persisted watchdog's ten-minute outer bound after primary failure is unchanged; the new180-second timer is primary in-memory supervision, not a new persisted quota. Allow about15 minutes of operator time after service readiness, including free audio check, sign-in and cleanup.

Proposed ceiling: **$2 total incremental OpenAI spending**, including voice, Responses and normal post-End organization/derived activity. This is a conservative spending allowance, not a quoted invoice or provider-enforced dollar switch. Retain usage and closure receipts; do not retry an unknown paid outcome. Stop before dispatch if current usage/closure/budget cannot be bounded. No additional call is authorized if the first is inconclusive. Existing services only; no new subscription.

End immediately on wrong account, wrong record, unexpected tools/duplicate dispatch, lost authority, recording failure, missing result/continuation trace, unexpected preview/deploy or absent watchdog. A genuine user date correction is assessed as conversation, not automatically treated as a fault.

## Cleanup and rollback

End the exact call and verify provider-confirmed closure, normal captured transcript/save receipts and no unsettled call/work. Stop capture and any local tone server. Remove/empty the primary pilot selection, withdraw only the synthetic test consent and sign out the synthetic session. Verify normal admission restored to its captured prior value. Retain synthetic journals and saved receipts/transcripts; do not reset the Simulator or delete recovery work. Private audio stays outside Git for owner review; agree on deletion after review, without uploading it. Remove temporary expected-record configuration after the window. The shipped observer remains inactive without pilot expectations.

If deployment affects ordinary behavior, use the same safe drain and restore the exact primary image captured before deployment (currently pinned runtime `f940e7d`); watchdog/Edge/SQL/native remain unchanged. Disable selection before reopening ordinary admission. No database rollback, phone rollback or main merge is part of this retest.

## Preparation evidence and approvals

Local backend regression and independent review results are recorded in [Verification](VERIFICATION.md#focused-stage-four-retest-preparation). No new hosted deployment/configuration, consent/session activation, paid call or phone update occurred. The prior pilot's outcome is unchanged.

Approval still required for the exact primary deployment and temporary bound synthetic sign-in/consent/configuration above, plus the **one $2/180-second paid Simulator call**. The free acoustic gate has passed for this route; a changed route requires another free check. Paid-call readiness still requires explicit approval and healthy settled hosted preflight. Stage-five acceptance, phone testing, main merge and broader rollout are excluded.
