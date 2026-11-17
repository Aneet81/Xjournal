**Document purpose:** Historical reference: preserves pre-consolidation repository instructions. The original body below is retained as evidence, not current instructions; begin new work with the repository-root AGENTS.md.

# Journal Voice repository workflow

- Canonical repository: `git@github.com:Aneet81/Xjournal.git` (private).
- The owner requests that each completed change be committed and pushed to this repository after relevant verification. This is standing authorization to push completed work; report any push failure or work left unpushed.
- Use focused commits with descriptions of the actual change. Do not force-push or overwrite unrelated work.
- Before committing, inspect the staged diff. Never commit credentials, personal journal data, transcripts, recordings, device backups, or build/test artifacts. Keep the existing private-file exclusions in `.gitignore`.
- Report the pushed commit and distinguish code verification from installation and physical-phone verification.
