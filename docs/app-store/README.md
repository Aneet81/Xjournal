# SELF TALK — App Store draft kit

**Document purpose:** Contains unpublished App Store listing copy, branding/icon proposals, and synthetic screenshot provenance. It guides final submission preparation without representing draft assets or claims as approved distribution materials.

## Brief and provenance

Prepare listing text, icon concept and accurate synthetic UI reference captures without publishing or implying public release. Local candidate visible app name is SELF TALK (`Config/Info.plist`, voice home/header); MirrorJournal is the internal project/target and Xjournal the repository. Keep identity `com.aneet.mirrorjournal`. No tracked AppIcon/xcassets or configured ASSETCATALOG_COMPILER_APPICON_NAME was found. This is not name availability or trademark clearance.

The listing draft originated on PR #9 (`docs/app-store-listing`) from PR #1 `2dd418f`. The isolated `feature/self-talk-name` follow-up targets that listing branch. No open account/gateway/consent/packaging/privacy/deletion PR changes imported. Only draft materials and DEBUG+Simulator synthetic screenshot support belong here; real user data, screenshots/test products and rendered evidence stay outside Git. No installed phone/public build change. Rollback removes this draft/test fixture only.

Acceptance: metadata fits Apple limits, each feature claim is traceable to current source and gated where needed, icon remains a proposal outside app resources, screenshot text is synthetic and real UI is unretouched. Simulator previews are development evidence, never represented as released features or proof of real voice/model/network behavior. Refresh all captures after final release configuration, consent/auth/UI, icon and supported-device decisions. No external AI calls, microphone session or real journal content needed.

## Draft copy

`en-US.json` contains one proposed name/subtitle/description/promo/keyword set. It is **unpublished** and not approved release copy. JSON is a handoff format, not an App Store upload. Category/language values are proposals; pricing/business model, developer name, support/privacy URLs and review contact are not invented.

The description reflects integrated typed-save behavior: original wording is saved first, and new additions can be organized with AI sharing allowed; later journal context/reflection may also use the text. It does not promise offline AI, limitless history/context, perfect verbatim model behavior, exact-clock background execution, fixed two-day deletion, end-to-end encryption, zero provider retention, complete backup, medical benefit or a fully personal evolving agent. Do not add “free,” “no subscription,” “unlimited” or account-deletion claims without the actual release policy/implementation.

## Claim map and release gating

| Draft claim | Current source/evidence | Publication gate |
| --- | --- | --- |
| Voice conversation / End / organized daily journal | LiveVoiceSession, VoiceJournalCoordinator, FullTranscriptOrganizer; existing installed development builds and synthetic organizer tests | Final public credential path (PR #4), consent (PR #5), actual model/phone acceptance and saving/ack rollout. Not publicly released. |
| Calendar, history, rating | JournalView, CalendarMonthView, DayRatingControl; existing UI tests | Final supported devices/layout; fractional recall correction staged in PR #1. |
| Journal sections, wake/sleep fields, typed additions | DailyEntry, InlineDayView/ManualJournalEdit | Preserve actual editing restrictions; copy does not promise unlimited edits. |
| Historical recall and HWMT reflections | DayMemory/Supabase owner readers, HWMTAnalysis/worker | May be incomplete, delayed or fail; selected-time runner/threshold not promised in copy. Verify final server/phone and owner scope. |
| Account-backed backup | SupabaseBackup/SupabaseSnapshots | Public account/auth, approved backup coverage and restore gates. Not “everything automatically restored.” |

## Icon concept

`icon-concept.svg` is an original editable 1024-square concept: open journal + cyan waveform, dark/white/cyan palette from the current UI. No stock/SF-symbol asset or generated model image is used. It is **not** added to app resources, an Asset Catalog or Icon Composer, and no app icon setting is changed. The square background is opaque; leave system corner masking to the platform. Rendered PNG is review evidence outside Git. Owner must approve branding, and the release icon needs actual target integration, platform/appearance variants and final archive validation. A flattened PNG is not a completed modern layered Icon Composer workflow.

## Screenshot plan

1. Voice home — proposed caption “Make space for your day.” Never tap the microphone merely for a screenshot; no fabricated active-call screen.
2. Calendar/daily journal — “Your day, in your words.” Real current UI with fictional sample day; not a claim that the model produced the sample.
3. Manual addition — “Add a thought whenever it comes.” Actual editor; no cloud-save toast/ack invented.

A dedicated lower-sections view is deferred: the automated viewport did not reliably reach it, so those frames are rejected rather than presented as section screenshots. Use current native screenshots rather than redesigned mock screens. Capture no account emails, API keys, diagnostics or private source review. Captions above are **proposals**, not overlays already present in screenshots. Actual dimensions/device/capture result and evidence paths are recorded below once verified. Simulator data uses a fresh unique test ID; preserve all existing simulator containers. No erase/uninstall of an existing simulator or physical app.

## Apple requirements and outstanding decisions

Checked November 11, 2026: [name/subtitle](https://developer.apple.com/help/app-store-connect/reference/app-information/app-information/) max 30 characters; [description/promo/keywords](https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information/) max 4,000 characters / 170 characters / 100 UTF-8 bytes. Keywords must describe the app and must not repeat app/company names or use competitors. [Screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications) vary by supported device/display class; current Simulator dimensions are not automatically a complete submission set. [App icon guidance](https://developer.apple.com/design/human-interface-guidelines/app-icons) requires final platform/appearance treatment; review [adding an app icon](https://developer.apple.com/help/app-store-connect/manage-app-information/add-an-app-icon) with the final Xcode toolchain.

Pending: owner approval of name/style/copy; App Store name/trademark availability; final icon integration; actual screenshot size families and iPad compatibility presentation if needed (target currently declares iPhone only); localization; privacy policy/support URLs and review contact; age-rating and AI-content questionnaire; pricing/service terms; reviewed account/credential/consent/privacy/packaging/deletion release gates. No App Store Connect record was opened/changed, no release readiness or Apple approval claimed.

## Verified draft evidence

Final capture test: **1 Simulator UI case passed, zero failures/skips**, `/tmp/journal-listing-evidence/screenshots-approved.xcresult`. This is screenshot/fixture proof, not new end-to-end voice, model, Supabase acknowledgment or physical-phone proof. Used existing Journal Cleanup UI Verification simulator (A5780B27-963F-4AED-9377-B4F6B9E74CF2), iPhone 17 Pro class/iOS 26.5; current toolchain SDK 27.2. Each launch used a fresh unique JOURNAL_UI_TEST_ID, with fictional preview fields only inside DEBUG+Simulator first-store initialization when JOURNAL_LISTING_PREVIEW=1. Production/ordinary launches are unchanged. Existing app/user stores were not erased or inspected. UI-test app installs are Simulator-only, not physical installations or new source projects.

Approved **draft-reference** files (all visually inspected, unretouched native captures, 1206 × 2622 PNG, no alpha):

- `/tmp/journal-listing-evidence/approved-draft-screenshots/01-voice-home-synthetic.png`
- `/tmp/journal-listing-evidence/approved-draft-screenshots/02-calendar-synthetic.png`
- `/tmp/journal-listing-evidence/approved-draft-screenshots/03-manual-addition-synthetic.png`

The copied attachment inventory/hashes are outside Git at `/tmp/journal-listing-evidence/approved-artifact-inventory.json`. This medium Dynamic Island display size is listed by Apple, but **does not provide the required large-display screenshot set**. Capture final large-display frames on the approved release candidate; do not stretch these images and call them a device capture. Check updated iPhone Duo/SDK timing requirements before submission. No iPad-native screenshots prepared; target is iPhone only, with future compatibility decisions still to review.

Earlier attempts are retained but **not approved**: tab automation did not switch views; a passing attempt had a blank intermediate frame; a lower-section scroll could not make its target hittable. These are capture/automation limits, not diagnosed product defects or grounds to change navigation. Final test uses existing MIRROR_INITIAL_TAB=journal on relaunch and omits the unreliable optional frame. No blank/incorrectly labelled frame belongs to the final set.

Icon review files: original SVG is tracked; `/tmp/journal-listing-evidence/icon-draft-opaque-1024.png` is a visually inspected 1024 × 1024 PNG with no alpha, rendered via Quick Look/format conversion. It remains **unapproved/uninstalled**, not a final Icon Composer asset. Original rasterization with alpha and conversion intermediates are not final assets. No screenshots, xcresult, generated render or personal file is committed.

Metadata lengths verified from JSON: name 13/30; subtitle 29/30; promotional text 131/170; description 1,350/4,000 characters; keywords 84/100 UTF-8 bytes. Character/byte validation is not an App Store Connect save/approval or keyword availability check.

Independent read-only review found no safety or claim blocker; final description uses “recent journal entry” to reflect editing limits. Draft approval is not permission to publish or release.

## SELF TALK naming follow-up

Owner selected SELF TALK for product/display name and draft listing. App PRODUCT_NAME and CFBundleName/DisplayName use SELF TALK; executable/module/wrapper remain MirrorJournal/MirrorJournal/MirrorJournal.app so existing build/test paths stay valid. The extension retains its internal executable/target while displaying SELF TALK. Bundle IDs, signing/team, URL scheme, Keychain services, storage paths and data schema are unchanged. Only the guide's brand reference changes; GPT voice/model and conversational instructions are preserved. No new project, physical-phone installation or data migration.

Earlier reference screenshots were captured under the Journal Voice name and remain historical draft evidence. The naming follow-up regenerated three synthetic UI references; the home capture was visually checked with SELF TALK visible (see Verification). Final supported-size/release UI, consent/auth and icon screenshots still require refresh before publication. Name availability, trademark clearance, owner/legal entity and App Store Connect reservation are not verified or claimed. No live App Store settings changed.
