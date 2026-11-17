# Superseded raw-dialogue storage decision

**Document purpose:** Historical reference: preserves the superseded owner/day dialogue-source decision. It is not current operating guidance; follow root AGENTS.md and the current feature contracts.

Reference only. On November 6 the owner requested one row per Talk-to-End session without a duplicate collection of caption pieces. [Current decision](../DECISIONS.md#session-source-current-owner-decision) and [current session contract](../TURN_CAPTURE_STAGE.md) supersede the following preserved prior decision. Existing history is retained; no deletion is authorized by this archive.

## Turn-based source: approved target, staged implementation

The owner selected the existing `daily_conversations` table as the eventual permanent dialogue source: one owner/date row, sessions and user/agent turns with speaker/time/session, later sessions appended without replacing earlier ones. Preserve interrupted received text and distinguish known output stoppage from uncertain hearing. Build/test the new path first; keep existing fragments/conversations, no deletion, no historical conversion or production cutover yet. [Implemented stage and limits](../TURN_CAPTURE_STAGE.md).
