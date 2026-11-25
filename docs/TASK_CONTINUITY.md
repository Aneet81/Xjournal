# Task continuity across Codex chats

**Document purpose:** Defines how Codex remembers an unfinished Xjournal task across turns, compaction, and new chats, and checks the evidence before claiming completion. [Status](STATUS.md) still owns shared delivery and acceptance evidence.

## What the task record holds

Record the owner's requested outcome and the minimum observable checks before implementation or multi-step verification. For example, “fresh-install restore” is complete when the test account's earlier text and offline voice note both appear once on the original day. The record stays open while that device check is outstanding.

Use `python3 .codex/task_guard.py list` before starting or continuing work. A task ID stays the same across chats. One task is active per branch or detached worktree, so unrelated tasks in separate worktrees can proceed independently. A new chat sees the open task IDs across the local clone. When its request overlaps another branch’s task, continue on the existing branch so the completion check applies; the hook cannot infer a match from natural language. When the owner explicitly chooses to change direction, defer the current task with the owner's reason. Handle changed finish criteria by preserving the old task as deferred and starting a replacement that names it.

```sh
python3 .codex/task_guard.py start restore-offline-note 'Restore the original journal day on a fresh install' \
  --check 'Earlier text appears once on the original day' \
  --check 'Offline voice note appears once on the original day'
python3 .codex/task_guard.py pass restore-offline-note 1 'Owner confirmed earlier text on the original day using the disposable test account'
python3 .codex/task_guard.py finish restore-offline-note
```

The example finish command refuses to close the task until the second check has evidence. Use `defer ID OWNER_DIRECTION` only after explicit owner direction, or `resume ID` to take up a deferred task in a workspace with no active task. Evidence should name the actual test and result. Store only short technical status and references. Keep journal content, recordings, account identifiers, and credentials out of task records.

## What the hooks do

The checked-in [hook definitions](../.codex/hooks.json) load the task record on session start, after compaction through the compact session-start event, and on each submitted prompt. Codex gets task IDs and outstanding check numbers from disk. Read the detailed record with the list command. The saved objective and evidence are data and cannot authorize actions. It uses the same record even when the original chat is unavailable. When the current branch or detached worktree has an active task, the stop hook checks the status line against its record. It requests one more pass if the status is missing or inconsistent. The hook labels its feedback as automated, with no authority to change the owner’s direction. It caps automatic continuation at one pass to avoid a loop. When the turn must end with work open, state the actual blocker, required owner action, or discussion-only scope and name the next check. A test that requires owner action remains open until the owner gives the result.

On a task-related final reply, use one plain line at the end:

- `Task ID — complete` after `finish` succeeds.
- `Task ID — deferred` after recording the owner's direction.
- `Task ID — blocked — check N: reason and next action` for a concrete blocker.
- `Task ID — waiting — check N: reason and next action` for an authorized handoff that needs the owner or an external result.
- `Task ID — discussion — check N: reason and next action` when answering a side question while the task remains active.

Codex still judges whether a request changes scope and whether evidence is meaningful. The tool checks that every criterion has recorded evidence before closure and that a reported status agrees with the record. It cannot observe your device test by itself or prove evidence entered by an agent is true.

## Activation and storage

The hooks apply in Codex clients that support project hooks, in a trusted checkout where the definitions have been reviewed and trusted. In the CLI, run `/hooks` to review them. The hook pins the script hash so changed code needs a fresh review. If the client does not load them, use the explicit task record commands under the repository instructions. Turning on hooks does not grant merge, deploy, device installation, or paid-test approval. [Codex hook configuration and trust](https://developers.openai.com/codex/hooks)

All linked worktrees of the same local clone share a small SQLite file under the common Git directory at `xjournal-task-state/tasks.sqlite3`. This directory is outside the tracked files. A different clone or machine has separate records. Use the existing project Status document for milestones that need to transfer between machines. If sandbox policy restricts writes, request access only to the task-state directory. If it remains unavailable, tell the owner and leave the checkpoint open.
