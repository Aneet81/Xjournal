# Journal Voice

A personal native SwiftUI iOS journal. Talk with an AI companion, end the conversation, then read the organized day beneath a rating-colored calendar. Local SwiftData saves first. Approved owner-only Supabase backup covers journals, four AI pillars and both speakers’ real-journal transcripts; audio stays on the iPhone. Google Sheets continues as an independent journal-only backup. Initial Supabase upload requires sign-in and preview approval.

Start with [AGENTS.md](AGENTS.md) for workflow and the document map. [Requirements](REQUIREMENTS.md) describe the product; [Status](docs/STATUS.md) distinguishes implementation, deployment and verification; [Architecture](docs/ARCHITECTURE.md) maps the source.

## Open and run

- Open the root `MirrorJournal.xcodeproj`; scheme `MirrorJournal`. The obsolete `outputs/MirrorJournal-iOS` export was moved to Trash; do not recreate it.
- iOS deployment target: 17.0; native Apple frameworks plus the pinned official supabase-swift client. Local speech recovery uses iOS 26 APIs; live conversation does not require Apple Intelligence.
- Physical installation needs an active Xcode Apple account and valid profiles for both app and Live Activity extension. This is development distribution, not an App Store release.
- Configure the existing OpenAI key and Sheets URL/token through Let’s Talk → Settings. Credentials belong in Keychain; never paste secrets into tracked files.
- The private 2025 archive is intentionally absent from Git. A fresh clone alone cannot recreate the owner's historical data or credentials.

See [Verification](docs/VERIFICATION.md) for test commands, device checks and backup precautions, and [Google sync](GoogleAppsScript/README.md) for server deployment. Current code: private [Aneet81/Xjournal](https://github.com/Aneet81/Xjournal).

Supabase setup, privacy, migration and first-upload instructions: [docs/SUPABASE.md](docs/SUPABASE.md).

Session-based dialogue saving is implemented locally: one raw cloud row per Talk, separate from the daily organized journal. Caption pieces stay on the phone; new cloud fragment rows are disabled in this build. The session schema and direct session-receipt fix are verified in production. Signed version 1.0/build 4 is installed and launched; physical Talk → End, direct receipt, offline/interruption, timing and HWMT acceptance remain separate. See [contract, rollout and limits](docs/TURN_CAPTURE_STAGE.md) and [current status](docs/STATUS.md).
