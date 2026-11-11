# App Store privacy audit — draft, not submitted

## Engineering brief and scope

Goal: reconcile privacy labels/manifests with observed native/SDK flows and implement only confirmed local declaration/validation gaps. Current state: PR #1 app lacks an app manifest; Crypto supplies its own; private seed packaging is isolated in PR #6. Outcome: truthful draft answers, declared required reasons, reproducible final-bundle checks. Approach: source/package/API audit, official Apple reference, source manifest and strict final-artifact comparison. Affects declarations/tests/docs only; no runtime, data, model, credentials or backend change. Acceptance: manifest survives Release, current reasons match code, unexpected/missing/changed manifest rejects. Verification: synthetic checker/contract tests, actual Release build/inventory/signature, independent source review. Rollback: revert this branch's declarations/check additions only; never alter stores. No labels submitted or policy published. Open gates: final distribution artifact/report, provider/host retention, SDK/API concern, actual App Store Connect answers.

Branch `feature/app-privacy-manifest` depends on packaging PR #6 (`29c0863`) so its strict release gate can require the newly reviewed manifest. This is a separate diff/PR against that branch, not a merge of PR #4/#5. Base app runtime is PR #1 (`2dd418f`); no claim that this is the installed phone's effective release configuration. Audit November 11, 2026; private journal/audio/archive contents were not needed or inspected.

## Verified app flows

| Path/evidence | Data and destination | Label consequence / limit |
| --- | --- | --- |
| `SupabaseBackup.signIn` / SDK Auth | Email for login, Auth user ID/session; Supabase/email delivery infrastructure | Email Address + User ID, linked, App Functionality. Authentication is not anonymous. Provider/network logging retention not inspected. |
| `SupabaseSnapshots`, `ConversationTurnCapture`, owner-scoped sync | Full speaker-labelled session text, journals, dates/rating/time fields, findings, receipts/revisions; Supabase | Other User Content linked to account. Health/Fitness declarations reflect explicit sleep/wake/health and exercise support; arbitrary freeform details are not automatically separate Sensitive/Financial categories. No HealthKit or bank/payment integration inferred. |
| `FullTranscriptOrganizer`, `HWMTRequest`, `DayMemoryAnswerer`, `OpenAIClient` | Full dialogue or selected saved evidence/questions to OpenAI Responses; results saved locally/cloud as applicable | App Functionality; recent/history/profile context personalizes conversation. `store:false` does not establish no provider retention. |
| `LiveVoiceSession`, retained `OpenAIVoiceInput`/`RealtimeVoiceProtocol` | Microphone audio streamed to OpenAI; contextual saved text sent to voice model; GPT audio returned | Audio Data remains a provisional draft answer, linked, App Functionality; not asserted in the candidate manifest until retention is verified. No biometric voice identification code found. Transport is not evidence of real-time-only deletion. |
| `SavedAudioTranscriber` | Local CAF recovery via SpeechAnalyzer/SpeechTranscriber; model assets may download | On-device recovery is not a Supabase audio upload. Existing dormant `LiveSpeechRecognizer` can use Apple's server recognition on base; PR #5 restricts it on-device. No new Speech behavior here. |
| `CloudSyncService`, `NightlyBackup` | Full journal fields to user-configured HTTPS Google Apps Script when resumed | Owner-paused by default, retained capability. Same journal categories apply if enabled; not a raw audio/session backup. |
| `AppDiagnostics`, `AIUsageLedger` | Fixed technical events, durations, usage/token/cost estimates locally; explicit diagnostic export | Not an automatic remote analytics/crash SDK. Local-only storage is outside Apple's off-device collection definition; later user sharing/host logs must be reviewed separately. |
| `JournalVoiceActivity`, widget/shared intent | Local phase, start time and session ID on lock screen/Dynamic Island | No widget network path or required-reason API found. Session identifier is not a hardware/device ID. No extension manifest invented for unused APIs. |
| `PersonalProfileStore`, timing/recent context | Local derived context; accepted profile decisions backed up, selected context sent to voice | Not local-only end to end. Conservative content category purposes include Product Personalization. No new evolving user.md design implemented. |

No ad SDK, ATT request, IDFA/IDFV use, tracking domain list, location API, contacts/photo library, purchase/payment integration or HealthKit use found in app source/config. This supports a **draft No tracking**, not a guarantee about future hosting/vendors. Ordinary user-entered references to other people/places do not prove access to Contacts/GPS. Review final product features and all vendors before answering No for additional categories.

## Draft App Store Connect answers

**Collect data: Yes. Linked to user: Yes for declared types. Tracking: No based on audited code.** Purposes below are proposed for the candidate, not submitted answers. Cloud storage makes the core journal collection nontransient; permission/optional use alone does not exempt a primary app function from disclosure.

| Apple type | Draft purpose | Evidence / remaining assumption |
| --- | --- | --- |
| Email Address | App Functionality | Login; confirm production Auth/email vendor practices. |
| User ID | App Functionality | Owner-scoped Auth/cloud records; not device fingerprinting. |
| Other User Content | App Functionality + Product Personalization | Dialogue, journal, profile and recall/context. |
| Health; Fitness | App Functionality + Product Personalization | Sleep/wake, Health reflection and user-reported activities; no HealthKit reading. |
| Other Financial Info | Not established; draft-only review | Wealth label alone does not prove targeted salary/assets/debt collection. Generic freeform belongs under Other User Content. |
| Sensitive Info | Not established; draft-only review | No targeted protected-attribute input found. Generic freeform alone does not require every possible category. |
| Audio Data | Proposed App Functionality; provisional | Live microphone reaches external AI; verify actual account/endpoint retention before final declaration. Local fallback files alone are not cloud collection. |

Only five confirmed types (Email Address, User ID, Other User Content, Health, Fitness) are recorded in the app manifest. Audio remains provisional: default OpenAI Live documentation describes abuse-monitoring retention, but actual project/endpoint controls were not inspected. Do not release with this manifest until Audio Data is reconciled with verified vendor practices and added if required. Sensitive/financial categories are not machine-asserted from generic freeform alone, following Apple’s specific guidance. No Advertising/Analytics purpose is asserted. No local diagnostic/usage collection type is asserted solely because a local file exists. **Potential additions before production:** gateway account-linked admissions/usage windows may require Other Usage Data/Product Interaction and associated User ID; actual host/IP/security/access logs may require Other Data Types/diagnostic categories depending on retained fields/purpose. Manual bug-report workflows may require Customer Support/Diagnostics. Inspect actual configuration before finalizing; do not present this table as complete for an undeployed gateway. Incidental arbitrary freeform content and future uploads require product-specific review rather than assuming all possible categories are collected automatically.

## Required-reason API findings and fix

`MirrorJournal/PrivacyInfo.xcprivacy` now declares only supported categories:

| Category / reason | Concrete use | Boundaries |
| --- | --- | --- |
| UserDefaults / CA92.1 | `SupabaseBackup`, `HWMTAnalysis`, `AppFeedback`, `AppDiagnostics`, `NightlyBackup`: app-owned settings/status | No shared App Group, MDM or other-app preference access found; no reason 1C8F.1. |
| SystemBootTime / 35F9.1 | `LiveVoiceSession`, coordinator, `AIUsageLedger`: elapsed requests, playback/silence timers and diagnostics | Uses elapsed differences; does not transmit boot time. Apple's reason permits app-event elapsed intervals off-device. No timestamp/fingerprint purpose added. |
| FileTimestamp / C617.1 | `AppDiagnostics`: file size/modification dates for app-log bounds/rotation; `ProtectedAudioFile`, recovery ledgers: app-owned file attributes/type checks | Only app container paths; no disk-space API/active-keyboard declaration. Not a deletion-policy change. |

SDK manifests do not declare the app's calls. Widget/shared source has no matching calls. Broader `attributesOfItem` APIs are covered by category even where code reads type/size rather than timestamp. Search is not a complete compiler/static-analysis proof; final Apple validation can identify additional linked uses.

## Resolved SDK audit

Pins from root Package.resolved and local checkout HEADs: supabase-swift 2.55.6, swift-crypto 4.5.2, swift-asn1 1.7.4, swift-http-types 1.8.0, swift-clocks 1.1.1, swift-concurrency-extras 1.4.3, swift-issue-reporting 2.1.2, xctest-dynamic-overlay 1.13.1. SwiftPM dependencies are source packages; no new binary SDK/signature is introduced. Test-only dependencies in SDK Package.swift are not automatically app dependencies.

The completed Simulator app has `swift-crypto_Crypto.bundle/PrivacyInfo.xcprivacy`: tracking false, no collected data or required API categories declared by that package. Crypto's BoringSSL-related source targets have manifests too; do not infer every source-target resource is linked in this Apple-platform product. Apple lists BoringSSL/openssl_grpc among SDK requirements; final distribution report must confirm the actual linked SDK/resource/signature inventory. No edits or fabricated vendor manifests made.

**Unresolved SDK concern:** pinned supabase-swift has no xcprivacy manifest in Sources. Its Storage `MultipartFormData.swift:247` calls FileManager.attributesOfItem for upload file size. Optimized app symbols contain Storage/MultipartFormData. App code uses Auth/Data API, not Storage file upload; no invocation of that SDK path was found. Apple's SDK rule says a third-party SDK's required API calls must be declared in that SDK, not covered by the app/another SDK. Therefore the app's C617.1 entry is not claimed to fix this. Before release, obtain a suitable upstream manifest/package, demonstrate approved exclusion of unused module/code with regression review, or resolve through upstream/Apple guidance. Do not patch disposable checkout files or assert that missing SDK manifest universally proves upload rejection. No required-reason matches found by targeted source search in other pinned Swift modules; not a whole-program guarantee.

## Pending PR effects

- **#4 credential gateway:** still undeployed/off. Changes recipient route to an authenticated gateway plus OpenAI; account-linked durable control windows and operator host/access logs need final label/retention review. No end-to-end encryption/zero-retention claim. Does not remove journal/audio disclosure just by moving a key.
- **#5 consent:** explicit phone/server grants and withdrawal; opt-in does not make ongoing primary-function collection exempt. Its dormant recognizer restriction reduces Apple-server risk. No consent code/chosen disclosures copied into this branch.
- **#6 packaging:** required base for resource gate; keeps private seed out of Release. This task adds exactly the app manifest to the approved inventory, requires source-byte match and missing/changed rejection. Existing private exclusions remain.

## Verification and remaining gates

All 25 script tests pass offline, including three manifest contract tests and 11 artifact checker tests. Actual canonical Simulator Release builds successfully; final strict inventory approves 19 files including the byte-matched app manifest and Crypto manifest, with deep/strict signature validation. Native executable runtime is unchanged; no native/full/paid suite rerun for resource-only additions. Packaging PR #6's native baseline remains separate evidence, not a new combined #4/#5 run. Private logs: `/tmp/journal-privacy-label-audit/{manifest-tests.log,artifact-tests.log,all-python-tests.log,release-build.log}`. No real user content used as a fixture.

Generate the final signed device archive, inspect manifests/linked SDKs, run Xcode Organizer **Generate Privacy Report**, reconcile with actual production hosts/retention and final app configuration, then review App Store Connect's current categories/answers and Apple validation results. No archive export, report generation, App Store Connect read/submission or installed-phone test was performed. Public privacy policy URL, actual third-party contracts/configuration, account/deletion/consent/gateway release gates remain separate. No overall compliance or App Store acceptance claim. Independent review corrected unsupported Sensitive/Financial declarations and moved unverified audio retention to an explicit gate; no speculative types remain machine-asserted.

## Primary references checked

- [Apple App privacy details](https://developer.apple.com/app-store/app-privacy-details/): collection/primary functionality/linked-data/tracking and type selection.
- [Apple required reason API policy](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api) and [exact categories/reasons](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype). Apple structured JSON reference was read where Markdown omits possible values.
- [Privacy manifest format](https://developer.apple.com/documentation/bundleresources/privacy-manifest-files), [collected data identifiers](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacycollecteddatatypes/nsprivacycollecteddatatype), [purpose identifiers](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacycollecteddatatypes/nsprivacycollecteddatatypepurposes), [data-use/report workflow](https://developer.apple.com/documentation/bundleresources/describing-data-use-in-privacy-manifests).
- [Apple third-party SDK requirements](https://developer.apple.com/support/third-party-SDK-requirements/).
- [OpenAI data controls](https://developers.openai.com/api/docs/guides/your-data): request storage flags do not establish provider-wide zero retention. Project-specific data controls/contracts were not inspected.
