# Production OpenAI credential checkpoint

**Document purpose:** Describes current authenticated AI routing and the separate deployment/installation gates. Source and isolated tests do not prove hosted or physical acceptance.

## Status

Every build uses the signed-in account’s server credentials. The personal Debug key fallback and key-entry screen are removed; existing Keychain records are retained unused. Unconfigured AI fails closed while local journaling remains available. The unification candidate is not deployed or installed. [Current delivery](STATUS.md#codebase-unification).

## Request inventory

| Operation | Maintained path | Preserved behavior |
| --- | --- | --- |
| Live Talk | Account-authenticated setup via `gpt-live-webrtc`; existing configured full-audio Node relay retained for transport compatibility | GPT Live/Meridian, source capture, recall, account/consent fencing and close/recovery behavior. No owner/test/daily selector or hosted-test marker. |
| Spoken-session organization | `SessionCompletionWorkflow` → shared `JournalOrganizationService` → `organize-talk` | Exact acknowledged session revision, original transcript, saved provider result, once-per-session application, reusable completed server results. Definite provider rejection can retry; unknown outcomes remain held. |
| Typed organization | Shared `JournalOrganizationService` → `AIUsageTransport` → `journal-ai` | Original typed source saves first, manual-edit guards, common full-field contract and accounting. |
| Date evidence and explicit old-format reflection refresh | `AIUsageTransport` → `journal-ai` | Existing models, schemas, bounded sources and stale-result checks. |
| Retained phone analysis | `HWMTAnalysis` drains frozen previously enrolled work through `journal-ai` | No fresh phone enrollment; retained originals/results/audit survive. Paused consent-backed handover and exact source adoption precede server ownership. |
| New scheduled analysis | Existing private `hwmt-runner` | Full original-source prompt, source/grant/deletion checks and durable batch publication. |

## Shared authority and credentials

Edge services and the retained Node relay use `_shared/talk-access.mjs` to check verified membership, the exact login session/expiry and the exact account-owned combined-consent ID. Grant expiry is checked again after consent lookup. Admission and result delivery recheck identity/consent; withdrawal/regrant cannot revive the original request. Node renewal also compares consent identity. Models/voice remain fixed, requests use `store:false`, and no provider key is returned to the app.

The public Supabase project URL and publishable key configure native HTTPS requests; they are not OpenAI credentials. Current text requests submit/poll `journal-work` with the publishable key and current account JWT; installed `journal-ai`/`organize-talk` formats bridge to the same durable queue. The primary managed worker alone dispatches these provider requests. Builder key-shaped arguments are internal compatibility values replaced before dispatch. Synthetic tests inject request routing and URLProtocol responses without contacting paid services.

`XJOURNAL_TALK_OPENAI_ENABLED=1` is the common operational stop switch, not an account role, quota or alternate workflow. Old test/daily/owner environment values are no longer read. Existing setup-claim/organization tables and their RPC names remain to preserve duplicate prevention; a name containing owner means the record’s user.

## Transport preservation

The endpoint pair already packaged in an existing build selects WebRTC; its absence retains the configured full-audio WebSocket relay. This compatibility boundary preserves microphone-audio recovery. Do not force all existing users onto caption-only recovery merely to remove a transport adapter. Both enter the same account, capture/completion and organizer responsibilities. Personal provider-key transport is unavailable in both Debug and Release.

On-device saved-audio recovery uses Apple Speech, not an OpenAI audio upload or Apple spoken-voice fallback. The GPT voice constraint remains unchanged.

## Deployment and rollback gates

Before installing this source, separately approve and verify the additive recovery migration, `gpt-live-webrtc`, `organize-talk`, `journal-ai`, new `journal-work`, the managed supervisor/worker and independent watchdog, and the shared-auth Node relay where it is used. Verify the existing verified-email admission dependency rather than reapplying an already-deployed migration. Keep the current app/service unchanged until the complete candidate is ready. Real authenticated ordinary-internet calls, exact save/reopen/recovery, consent withdrawal, signed Release packaging and physical acceptance remain separate evidence.

Rollback pauses new AI/server scheduling while retaining all journals, outboxes, provider results, receipts, source-adoption markers and the additive recovery RPCs. Once a handover is pending or completed, do not drop its columns/functions or assume an older binary alone is a lossless rollback. No data deletion, hosted setting or deployment is authorized by this document. [Recovery/rollout details](CODEBASE_UNIFICATION.md).

The new [service contract](DURABLE_JOURNAL_SERVICES.md) adds capabilities preflight, service-only secrets and disabled-by-default SQL admission; production configuration and provider/device acceptance are pending.
