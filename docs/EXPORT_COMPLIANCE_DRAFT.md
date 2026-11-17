# Encryption and export compliance — unpublished draft

**Document purpose:** Records a source-specific encryption inventory and draft export-questionnaire guidance. It does not provide a legal classification, filed declaration, or clearance for the final distribution artifact.

## Scope and decision

November 11, 2026. Audited integrated PR #11 source `b3aea449082f30bedc3fd88467394c020bbb3c51`, which includes PR #4 gateway and PR #5 consent. The original inventory targeted PR #11. November 15 integration now includes the reviewed gateway/consent parent and main packaging/privacy/name work; the original build evidence below remains tied to its stated source, not a new distribution archive. This is an engineering inventory and draft questionnaire aid, not an ECCN, exemption, license, legal opinion or App Store Connect submission.

**Confirmed:** the app uses cryptography. Inspected iOS paths use Apple OS networking/security/CryptoKit facilities; no proprietary cryptographic algorithm or app-managed bulk-content cipher was found. Swift Crypto's resolved Apple-platform path re-exports CryptoKit; its name and repository's vendored BoringSSL do not establish a separately bundled cipher in this iOS build. **Proposed path for confirmation:** Apple OS-only documentation treatment. Do not automatically encode that proposal as an exemption: `ITSAppUsesNonExemptEncryption` and `ITSEncryptionExportComplianceCode` remain absent, unchanged, pending final artifact/jurisdiction/account determination. An absent key is not a security defect; it leaves the upload questionnaire to App Store Connect.

## Source and dependency inventory

Paths are relative to repository root; resolved SDKs were inspected in the existing canonical DerivedData checkouts, with every tracked checkout clean and HEAD matching Package.resolved.

| Component | Actual cryptographic use/evidence | Interpretation and limit |
| --- | --- | --- |
| Live voice, organizer, recall, Supabase paths | Foundation URLSession HTTPS/WSS; `LiveVoiceSession.swift`, `AIRequestGateway.swift`, `OpenAIClient.swift`; gateway URL requires HTTPS and maps voice to WSS | OS-managed encrypted transport. Actual negotiated cipher suites/server ingress were not probed; no production request was made. Disabled/optional paths still belong in the inventory. |
| Capture, receipts, evidence, sync and diagnostics | CryptoKit SHA256 in ConversationTurnCapture, VoiceOrganizationRecovery, SupabaseSnapshots/Backup, HWMTBatching, ProfileEvidence, AIUsageLedger, AppDiagnostics, archive/time-repair helpers | Hashes for identity/integrity, not encryption of journal text. No authored AES, ChaCha, custom VPN/secure-messaging cipher or user-selectable encryption toolkit found in app code. |
| Credentials and local data protection | `KeychainStore.swift`: Security SecItem APIs and AfterFirstUnlockThisDeviceOnly; `ProtectedAudioFile.swift`/AISharingConsent and other files: iOS file-protection attributes; SwiftData storage | Apple OS facilities. File protection is not app-managed end-to-end encryption and does not establish cloud/backup retention or encryption guarantees. |
| Supabase Auth | Pinned `Sources/Auth/Internal/PKCE.swift` imports Crypto and hashes code verifier with SHA256; JWTAlgorithm.swift verifies RS256 using Security SecKeyVerifySignature; JWK+RSA builds public-key DER | Authentication/signature/integrity purposes; not journal-content encryption. RSA verification is available SDK functionality, not proof that every login invokes it. JWT base64 decoding itself is not encryption. |
| Swift Crypto | Pinned Package.swift has development=false; non-Apple platform dependency conditions select BoringSSL/XKCP wrappers; Crypto SHA2 sources re-export CryptoKit when CRYPTO_IN_SWIFTPM and not FORCE_BUILD_API; resolved README explains Apple delegation | iOS 17+ has CryptoKit. App does not select CryptoExtras or FORCE_BUILD_API. Release build graph and symbol checks support OS delegation. CryptoExtras/force-build/platform changes require re-audit. Compiling filenames such as AES-GCM_boring.swift under conditional compilation does not prove that implementation was linked. |
| Other resolved packages | Versions/revisions below; no separate crypto engine found in their selected app paths | Resolution is not linkage. Supabase's CryptoSwift/secp256k1 declarations belong to its IntegrationTests target, not this app's product; neither appears in this app's lockfile/build graph. swift-asn1 is resolved encoding support, not itself evidence of a confidentiality cipher. |
| Live Activity extension | WidgetKit/ActivityKit/AppIntents UI; no app-authored crypto/network calls or Supabase package product dependency | Audited separately; app's encryption use must still be declared for the app product. OS/framework internals are not a claim that no cryptography exists anywhere in the extension runtime. |
| Gateway/backend/dashboard | Node crypto SHA256 owner hashes/randomUUID and platform HTTPS/WSS; remote Auth/provider services | Server-side code is not embedded in the iOS bundle. Separate server software/distribution, hosting TLS, vendor at-rest behavior and jurisdictions are outside an iPhone binary classification; no live configuration changed or audited as a legal determination. |

### Exact resolved versions

| Package | Version | Revision |
| --- | --- | --- |
| supabase-swift | 2.55.6 | `63fa5a8c650fad12a14543186024bd3214a65d9c` |
| swift-crypto | 4.5.2 | `da9d28d69ebe3894b18376c8f2395c2f37b8448f` |
| swift-asn1 | 1.7.4 | `917b472dbe53ba699cbb0495f9a95a084bc6364d` |
| swift-clocks | 1.1.1 | `82440fa0a8b1c381a6d1e8e0fc7bbba53ec63204` |
| swift-concurrency-extras | 1.4.3 | `8a4260f7373493435bd21194585c95b72bfdd401` |
| swift-http-types | 1.8.0 | `bff4b6903cdc99dda49649dd52f46c11cfd3ed50` |
| swift-issue-reporting | 2.1.2 | `b23bb4493c439d3e05152bc167014235ba3d47fc` |
| xctest-dynamic-overlay | 1.13.1 | `d9308ad679143c26a30dec52daefe82f54af2b82` |

## Draft answers — confirm exact authenticated questionnaire wording

No App Store Connect export questionnaire, agreements, prior declarations or distribution territory settings were accessed. The questions below are conceptual answers to map to the actual current UI; they are not an assertion that each is a current standalone checkbox.

| Question / decision | Draft answer and basis |
| --- | --- |
| Does the app use/access/incorporate encryption? | **Yes.** HTTPS/WSS and Apple security services count; do not answer “no encryption” because implementation is delegated to iOS. |
| Proprietary/non-standard cryptographic algorithm? | **No found in the inspected iOS source and selected dependencies.** Reconfirm final archive; no custom algorithm is proposed. |
| Encryption limited to Apple OS, or independent standard algorithms? | **OS-only treatment is the evidence-supported candidate for this inspected build.** Explicitly include SDK PKCE/Security and Swift Crypto's Apple delegation; do not infer an independent BoringSSL engine just from the package checkout. If final artifact selects CryptoExtras/forced API/another engine, reassess. |
| Is information security the app's primary function? | **No as a product description:** private journaling, conversation and reflection. This alone does not assign an EAR classification or license exception. |
| Documentation/exemption answer and Info.plist Boolean | **Pending final responsible determination.** Apple's table says OS-only use does not require App Store Connect encryption documentation. If that treatment is confirmed for the final app and dependencies, `ITSAppUsesNonExemptEncryption=false` is the technical representation of no *non-exempt* encryption, not a claim of no crypto. Do not set false merely to suppress questions. Otherwise use the applicable declaration workflow. |
| Apple compliance code | **Do not invent/populate.** Only use a code actually issued by Apple if documentation is required and approved. |
| France distribution / French declaration | **Undecided.** Owner must identify intended territories and responsible entity. Apple's table distinguishes OS-only from independently implemented standard/proprietary cryptography, with a French declaration condition for France. Verify actual applicability with current ANSSI process if that branch applies; this audit neither claims nor submits an exemption/declaration. |
| US ECCN / CCATS / ENC / annual self-classification reporting | **Not determined.** Apple upload-documentation treatment is not a BIS classification or blanket reporting waiver. Review actual product/entity/export facts and current 740.17/742.15 reporting criteria; neither “always annual report” nor “nothing ever required” follows just from OS-only metadata. |
| Other countries, restricted destinations/end users and reexports | **Unresolved owner/legal review.** No worldwide eligibility inferred; export origin, legal seller/entity, distribution territories and relevant restrictions must be established before submission. |

## Official guidance and how it applies

- [Apple export overview](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance/) treats OS and third-party crypto as part of the determination; seller responsibility and country-specific requirements remain.
- [Apple algorithm/documentation table](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption/) supports the proposed OS-only upload-documentation path; independent standard/proprietary implementations change the path, with France-specific documentation conditions.
- [Apple Info.plist key](https://developer.apple.com/documentation/bundleresources/information-property-list/itsappusesnonexemptencryption) and [compliance workflow](https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations) explain the Boolean, absent-key questionnaire and Apple-issued code. No code or Boolean changed here.
- [Swift Crypto vendor implementation](https://github.com/apple/swift-crypto/blob/da9d28d69ebe3894b18376c8f2395c2f37b8448f/README.md#implementation), [pinned package](https://github.com/apple/swift-crypto/blob/da9d28d69ebe3894b18376c8f2395c2f37b8448f/Package.swift), [Supabase package](https://github.com/supabase/supabase-swift/blob/63fa5a8c650fad12a14543186024bd3214a65d9c/Package.swift) and pinned Auth/Internal source establish selected dependency behavior rather than guessing from names.
- [BIS confidentiality guidance](https://www.bis.gov/learn-support/encryption-controls/cryptography-for-data-confidentiality) distinguishes authentication/signature/integrity from confidentiality. That distinction helps characterize SDK hashes/signatures; it does not remove HTTPS/WSS confidentiality from the product assessment or assign EAR99 to this whole app.
- [BIS current EAR 740](https://www.bis.gov/regulations/ear/740), [mass-market guidance](https://www.bis.gov/learn-support/encryption-controls/mass-market), [reporting guidance](https://www.bis.gov/learn-support/encryption-controls/annual-self-classification) and [2021 reporting changes](https://www.bis.gov/media/documents/table-changes-enc-wa2019-rule-final-version.pdf) require checking applicable classification/reporting conditions and exceptions rather than applying a universal annual-report rule. No filing or classification performed.
- [ANSSI crypto formalities](https://cyber.gouv.fr/reglementation/reglementation-identite-confiance-numerique/controles-reglementaires-cryptographie/controle-moyen-de-cryptologie/controle-rglementaire-cryptographie-demarches/) and [forms](https://cyber.gouv.fr/reglementation/reglementation-identite-confiance-numerique/controles-reglementaires-cryptographie/controle-moyen-de-cryptologie/controle-reglementaire-cryptographie-formulaires/) describe France's separate process; availability and supplier facts are not known here. No French clearance is claimed.

## Built metadata and verification

Fresh generic iOS Simulator **Release build succeeded** from a clean tracked source tree at b3aea44, using canonical `work/SessionSavingDerivedData`, root project and existing identity. No dependency install/update, device install, provider call or production request. Build log: `/tmp/journal-export-release-build.log`. Existing signed-extension stripping warning remains; no compiler error. This is not an iPhone distribution archive, App Store validation or a legal classification.

| Built unit | Identity / version | Non-exempt key | Apple compliance code |
| --- | --- | --- | --- |
| App | `com.aneet.mirrorjournal`, 1.0 / build 1 | Absent | Absent |
| Live Activity extension | `com.aneet.mirrorjournal.liveactivity`, 1.0 / build 1 | Absent | Absent |

Build 1 is this local Release configuration's default, not the installed phone version. Config/Info.plist and Config/JournalVoiceActivity-Info.plist agree with generated metadata; no export declaration keys were added through project settings. App links OS CryptoKit and Security. Extension has no such direct linked framework entries. No CCrypto/BoringSSL/CryptoExtras symbol names were found in either inspected fat binary; source conditions/build graph also select the OS path. Symbol absence alone is not exhaustive proof against stripped/inlined cryptography. Signatures verify for app and extension; vtool identifies Simulator architectures. Evidence JSON, hashes, linked libraries, selected symbols and platform outputs: `/tmp/journal-export-evidence/` (not committed).

No runtime/test logic changed, so no unit-suite rerun is claimed for this audit. Local code behavior and synthetic regression results remain those of PR #11, not new export-validation tests. No confirmed metadata defect justifies setting a legal-answer Boolean now. Documentation/source-path/dependency consistency and whitespace checks pass. Independent read-only review found no confirmed blocker or inaccurate exemption claim; final archive/territory/classification determination remains a gate, not completed legal review.

## Before any submission

1. Owner establishes legal seller/exporter, intended territories (including France), and responsible classification/reporting determination. Check prior approved App Store Connect declarations without assuming they exist or apply to a changed binary.
2. Integrate/review final release prerequisites, especially PR #6 private resources and PR #7 privacy manifest, without mixing those changes here. Dependency/crypto changes invalidate this inventory until rechecked. Public signup, consent and credential deployment remain separate.
3. Build the exact intended signed device archive/export; inspect every app/extension/embedded dependency and generated plist again. Confirm the OS-only candidate or document a different path; obtain any required authority/Apple documentation before setting export metadata.
4. Only after that determination, make the appropriate Info.plist change or declaration assignment as a separate concrete reviewed action. Submission/upload, policy statements, Apple code generation and government filings require their own authorized workflow. Nothing was submitted or cleared here.
