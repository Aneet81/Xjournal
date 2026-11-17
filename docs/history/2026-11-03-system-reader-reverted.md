# Superseded exact-reading approach — November 3, 2026

**Document purpose:** Historical reference: preserves the rejected and reverted iPhone/system-reader experiment. It is not current operating guidance; follow root AGENTS.md and the current feature contracts.

The owner approved complete original-word reading of requested saved sections, while keeping concise natural discussion and reusing the cached day without extra database or quote-selection calls.

Codex offered native iPhone speech because GPT Live commentary may paraphrase and native speech can receive original text without a quote-generation limit. The owner initially selected the iPhone-reader option, then explicitly withdrew that choice: “revert the iphone reader. Never use iphone voice again, save that.” This latest decision governs.

The uncommitted draft used native speech, a cached-field selector, temporary microphone masking and the existing round button to stop reading. It was never installed on the phone and was fully reverted. Draft tests found and fixed a stopped-synthesizer restart failure; the final retired draft passed 41 focused tests, including native speech completion/restart in Simulator. Those results do not prove the current GPT-only code has complete exact reading. Private draft logs and a recoverable source patch remain ignored in `work/day-memory-readback/`.

Current requirement: preserve GPT voice for all speech. Never introduce Apple/iPhone/system speech or an automatic fallback. The replacement full-section cached readback uses the existing GPT path; OpenAI’s generative speech may paraphrase, so do not promise deterministic verbatim playback without evidence. No database migration or records were changed by this draft.
