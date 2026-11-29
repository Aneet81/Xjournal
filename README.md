# SELF TALK

**Document purpose:** Introduces SELF TALK and explains how to open and orient yourself in the project. It links to the authoritative behavior, architecture, status, and operating documents rather than serving as a release record.

A native SwiftUI iOS journal for multiple users, each with their own account and private journal. Talk with an AI companion, end the conversation, then read the organized day beneath a rating-colored calendar. Local SwiftData saves first. Approved account-scoped Supabase backup covers journals, four AI pillars and both speakers’ real-journal transcripts; audio stays on the iPhone. Initial Supabase upload requires sign-in and that user’s preview approval. The account-entry candidate requires email sign-in, then a combined AI/cloud choice before journal access. Keep local only remembers the account’s local journaling choice. Sign-out hides the journal. One account stays bound to each installation; verified-email public enrollment is prepared separately from live activation; full account switching remains separate. See [current build](docs/STATUS.md#customer-sign-in-flow).

Start with [AGENTS.md](AGENTS.md) for workflow and the document map. [Requirements](REQUIREMENTS.md) describe the product; [Status](docs/STATUS.md) distinguishes implementation, deployment and verification; [Architecture](docs/ARCHITECTURE.md) maps the source.

See [Development and release workflow](docs/DEVELOPMENT_RELEASE_WORKFLOW.md) for branch, candidate, archive and TestFlight gates.

## Open and run

- Open the root `MirrorJournal.xcodeproj`; scheme `MirrorJournal`. The obsolete `outputs/MirrorJournal-iOS` export was moved to Trash; do not recreate it.
- iOS deployment target: 17.0; native Apple frameworks plus the pinned official supabase-swift client. Local speech recovery uses iOS 26 APIs; live conversation does not require Apple Intelligence.
- Physical installation needs an active Xcode Apple account and valid profiles for both app and Live Activity extension. This is development distribution, not an App Store release. For the verified wireless connection and when a cable is needed, see [device connection guidance](docs/VERIFICATION.md#physical-device-connection-for-installation).
- All builds use the signed-in account’s authenticated AI services; there is no device-key setup or Debug fallback. Credentials belong outside source; never paste secrets into tracked files.
- The private 2025 archive is intentionally absent from Git. Ordinary startup never imports it; explicit account-bound migration helpers remain available, and Release never seeds personal history. Existing stores and cloud restoration are unchanged. Never distribute the personal Debug build. [Release resource gate](docs/RELEASE_RESOURCE_PRIVACY.md).

See [Verification](docs/VERIFICATION.md) for test commands, device checks and backup precautions. Current code: private [Aneet81/Xjournal](https://github.com/Aneet81/Xjournal).

Supabase setup, privacy, migration and first-upload instructions: [docs/SUPABASE.md](docs/SUPABASE.md).

Session saving uses one plain speaker-labelled transcript per Talk, separate from the organized daily journal. Local caption evidence supports recovery; cloud fragment uploads are obsolete. See [contract](docs/TURN_CAPTURE_STAGE.md), [retirement plan](docs/LEGACY_SESSION_RETIREMENT.md) and [actual status](docs/STATUS.md).

The shared implementation candidate and its deployment boundaries are documented in the [runtime dependency audit](docs/UNIFICATION_AUDIT.md). Public service endpoints derive from one Supabase configuration for both app builds. The release verifier rejects empty/private or mismatched service configuration by default; synthetic `--privacy-only` checks do not certify a usable release.
