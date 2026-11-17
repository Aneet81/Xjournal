# Age rating and content disclosures — draft, not submitted

**Document purpose:** Records draft age/content questionnaire answers, supporting evidence, and unresolved audience and AI-safety decisions. It is not a submitted questionnaire, assigned rating, or verified content-safety policy.

Reviewed November 11, 2026 against PR #1 source `ab96a18`. This independent documentation branch depends on PR #1 (`feature/full-transcript-organization`); it does not merge other release work or set an App Store rating. No App Store Connect questionnaire was opened or changed. Public Apple documentation is the reference, not a captured authenticated questionnaire; confirm the actual labels/options on the release candidate before submission.

## What the app actually does

Journal Voice is a private journal with open-ended AI voice dialogue, exact transcript storage/readback, organization into journal fields, historical recall, and Health/Wealth/Mood/Time reflections. Users may type personal entries. It has no discovered public feed, member-to-member messaging, arbitrary in-app web browser, advertising, wagering, competitions or randomized purchases. Settings contain fixed external OpenAI usage/pricing links; internet API access alone is not unrestricted web browsing. A diagnostic share action and an older recording-export view are not an in-app public distribution network. Recheck their reachability and export scope on the release candidate.

Evidence: `MirrorJournal/Resources/ConversationGuide.txt` (warm AI companion, advice, historical readback, no diagnosis inference); `Services/LiveVoiceSession.swift` (remote generated voice/text); `Services/FullTranscriptOrganizer.swift` and `SessionTranscript.swift` (original-word organization); `Services/OpenAIClient.swift` (non-clinical reflection); `Features/Journal/JournalView.swift`, `CalendarMonthView.swift` (private journal/calendar); `Features/AI/ConnectionSettingsView.swift`, `AIUsageSettingsView.swift` (settings/fixed external links); `AppDiagnosticsSettingsView.swift` and `Features/Journal/JournalRecordingView.swift` (export actions). Paths after the first are relative to `MirrorJournal/`.

Source searches found no app-level age assurance, parental control, content-report workflow or dedicated objectionable-content filter. The guide is not a verified safety filter. Provider refusals/moderation have not been measured in this audit; do not claim they guarantee an age-appropriate experience. No personal journal contents or paid model calls were used.

## Proposed questionnaire entries

These are reviewable candidates, not instructions to submit automatically. “Pending” means the evidence cannot honestly establish a frequency. Private user input and generated/read-back output must be considered separately.

| Apple field/group | Draft answer | Evidence / qualification |
| --- | --- | --- |
| Parental controls | No | No parent-managed feature found. Normal account access and AI consent are different controls. |
| Age assurance | No | No date-of-birth check, declared-age API or verification found. |
| Unrestricted web access | No | No arbitrary in-app browser found; fixed external links and journal lookup are not free web navigation. |
| User-generated content | No, under Apple's broad-distribution definition | Private entries are user-created data, but no public distribution/feed was found. Reassess if sharing/community becomes an intended feature. This does not mean private entries are not collected user content in privacy labels. |
| Social media | No | No social feed/discovery/amplification found. |
| Social media disabled under 13 | Not applicable; confirm available UI option | No social media exists; do not claim an under-13 control. |
| Messaging and chat | No, under Apple's users-communicating-with-each-other definition | AI dialogue is present; it is not a member-to-member communication channel. Explain AI clearly in review notes. |
| Advertising | No | No ad integration found. Recheck final SDKs/business model. |
| Health or wellness topics | Yes | Health/Mood reflections, sleep/wake context and conversational lifestyle advice. Not dependent on HealthKit or clinical claims. |
| Medical or treatment information | Pending; no intended clinical feature | Reflection says non-clinical/no diagnoses, but live advice is open-ended and exact historical readback can contain medical text. Establish actual supported scope and output behavior before choosing None/Infrequent/Frequent. |
| Profanity or crude humor | Pending frequency | Exact user wording is retained/read back; no app profanity filter demonstrated. |
| Horror/fear themes | Pending frequency | Personal stories and generated replies are open-ended; no authored horror feature found, but that does not prove None. |
| Alcohol, tobacco or drug references | Pending frequency | Personal journal discussion/readback can include these topics. No fixed frequency established. |
| Mature or suggestive themes | Pending frequency | Journaling may discuss trauma, abuse or other mature life events; no measured restriction established. |
| Sexual content or nudity | Pending frequency | No visual sexual content feature found; text/audio dialogue and readback still need evaluation. |
| Graphic sexual content and nudity | Pending; do not assert allowed or impossible | No authored feature; provider restrictions and live/readback handling unverified. |
| Cartoon or fantasy violence | Pending frequency | No game/visual violence feature, but generated narrative capability not evaluated. |
| Realistic violence | Pending frequency | Personal reports/readback and model response scope need evaluation. |
| Prolonged graphic or sadistic realistic violence | Pending; do not assert impossible | No authored feature; verify prohibited-output behavior and readback policy. |
| Guns or other weapons | Pending frequency | References can occur in personal accounts; no frequency evidence. |
| Gambling | No | No real-money/exchangeable-currency wagering mechanism found. Talking about gambling is not a wagering mechanism; applicable thematic disclosures still need review. |
| Simulated gambling | No | No simulated betting mechanism found. |
| Contests | No | No competitive rankings/rewards feature found; personal ratings are not competitions. |
| Loot boxes | No | No randomized purchase mechanism found. |

## Generative AI and review notes

Suggested factual note: “Journal Voice offers private, open-ended AI voice conversation, journal organization and personal reflections. It can read back the user's saved wording. It has no public community or user-to-user chat.” This is an unpublished reviewer draft, not a promise of clinical safety or content filtering.

The public descriptor list does not establish a standalone generative-AI checkbox. Do not invent one; if the current authenticated questionnaire presents one, disclose AI as present and re-evaluate the remaining answers. AI is not exempt from content disclosures because output is generated remotely. Apple's Guideline 4.7 explicitly mentions chatbots in its scope; applicability of its additional software/filtering/reporting/age-restriction requirements to this native integration remains a review/compliance question, not something this audit declares satisfied. Also assess 1.1 objectionable content, 1.2 if broad UGC is introduced, 1.4 physical harm/medical accuracy and Kids-category rules if that audience is chosen.

## Decisions and acceptance still needed

1. Owner must decide the intended audience/minimum access age and whether minors are supported. Do not infer a Kids-category choice from journaling or select an age override without approval. Store rating and enforceable service eligibility are separate.
2. Define conversational safety, crisis/medical boundaries, objectionable output handling and content-report/support route. The current guide and an AI-consent screen do not prove these controls exist.
3. Evaluate the final deployed model/prompt combination using synthetic prompts for each pending category, ordinary and adversarial requests, exact historical readback, interruptions and follow-ups. Record allowed/refused behavior and anticipated frequency; a few refusals cannot prove all future output safe. No paid evaluation authorized or performed for this task.
4. Reconcile resulting frequency answers with actual App Store Connect fields, owner-approved audience, regional rules and release build. Apple calculates the rating; no final numeric rating is proposed here. Modern and earlier-OS rating systems differ, relevant because deployment supports iOS 17.
5. Recheck after pending work: PR #4 credential gateway changes transport/auth, not proven content safety; PR #5 AI-sharing consent is not age assurance/moderation; PR #6 removes private bundled archive from Release; PR #7 privacy answers/manifests have separate unresolved provider/SDK evidence; PR #8 deletion is an audit, not implemented deletion; PR #9 listing remains unpublished and must match final supported audience/features. None is treated as merged or installed by this document. Public-account access also remains separate; no signup setting was changed.

## Official references and verification limits

- [Apple age descriptors and definitions](https://developer.apple.com/help/app-store-connect/reference/app-information/age-ratings-values-and-definitions/) — definitions used above, including broad-distribution UGC, human messaging, wellness and regional/OS differences.
- [Set an age rating](https://developer.apple.com/help/app-store-connect/manage-app-information/set-an-app-age-rating/) — questionnaire, calculated ratings and override workflow.
- [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) — 1.1, 1.2, 1.3, 1.4, 4.7 and 5.1; questionnaire completion is not proof of guideline compliance.

Verification: inspected current guide, feature/navigation and relevant service code; repository-wide Swift capability searches; fetched current official pages. No app behavior, schema, SDK, model, production configuration or data changed. No app rebuild is necessary for this documentation-only draft. No hosted/physical/model safety acceptance, App Store Connect UI verification or final rating was performed. Recheck the final release tree and actual questionnaire before submission.

Independent read-only review found no blocker or missing major public descriptor; it confirmed the qualified private-UGC/human-chat distinction and pending audience/frequency/4.7 gates. Descriptor coverage, cited local source paths and `git diff --check` pass. These document checks are not model-content tests.
