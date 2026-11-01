# Journal Voice

A personal native SwiftUI iOS journal. Talk with an AI companion, end the conversation, then read the organized day beneath a rating-colored calendar. Both speakers' transcripts and microphone audio are saved privately on the iPhone; journal rows sync to Google Sheets. Supabase is requested but not integrated.

Start with [AGENTS.md](AGENTS.md) for workflow and the document map. [Requirements](REQUIREMENTS.md) describe the product; [Status](docs/STATUS.md) distinguishes implementation, deployment and verification; [Architecture](docs/ARCHITECTURE.md) maps the source.

## Open and run

- Open the root `MirrorJournal.xcodeproj`; scheme `MirrorJournal`. The ignored `outputs/MirrorJournal-iOS` export is obsolete.
- iOS deployment target: 17.0; native Apple frameworks, no package dependencies. Local speech recovery uses iOS 26 APIs; live conversation does not require Apple Intelligence.
- Physical installation needs an active Xcode Apple account and valid profiles for both app and Live Activity extension. This is development distribution, not an App Store release.
- Configure the existing OpenAI key and Sheets URL/token through Let’s Talk → Settings. Credentials belong in Keychain; never paste secrets into tracked files.
- The private 2025 archive is intentionally absent from Git. A fresh clone alone cannot recreate the owner's historical data or credentials.

See [Verification](docs/VERIFICATION.md) for test commands, device checks and backup precautions, and [Google sync](GoogleAppsScript/README.md) for server deployment. Current code: private [Aneet81/Xjournal](https://github.com/Aneet81/Xjournal).
