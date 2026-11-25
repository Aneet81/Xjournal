"""Local Xjournal task records and Codex lifecycle hooks. No transcript or network access."""

import argparse
from contextlib import closing
import json
from pathlib import Path
import re
import sqlite3
import subprocess
import sys


def git(*arguments):
    return subprocess.check_output(["git", *arguments], text=True).strip()


def locations():
    common = Path(git("rev-parse", "--path-format=absolute", "--git-common-dir"))
    branch = git("rev-parse", "--abbrev-ref", "HEAD")
    workspace = branch if branch != "HEAD" else git("rev-parse", "--show-toplevel")
    return common / "xjournal-task-state" / "tasks.sqlite3", workspace


def read_tasks(database):
    if not database.exists():
        return {}
    with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True, timeout=2)) as connection:
        return {task_id: json.loads(body) for task_id, body in connection.execute(
            "SELECT id, body FROM tasks ORDER BY id"
        )}


def outstanding(task):
    return [item for item in task["checks"] if not item["evidence"]]


def active_task(tasks, workspace):
    return next((key for key, task in tasks.items()
                 if task["workspace"] == workspace and task["state"] == "active"), None)


def update(tasks, workspace, args):
    task_id = args.id
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]{1,63}", task_id):
        raise ValueError("Use a short lowercase task ID with letters, numbers or hyphens.")
    current = active_task(tasks, workspace)
    if args.command == "start":
        if current:
            raise ValueError(f"Finish or explicitly defer {current} first.")
        if task_id in tasks:
            raise ValueError("That task ID already exists. Read or resume it.")
        if not args.objective.strip() or not all(check.strip() for check in args.check):
            raise ValueError("An outcome and observable finish criteria are required.")
        tasks[task_id] = {
            "workspace": workspace,
            "objective": args.objective,
            "state": "active",
            "checks": [{"criterion": check, "evidence": ""} for check in args.check],
        }
        return
    if task_id not in tasks:
        raise ValueError("Unknown task. Run list to see available tasks.")
    task = tasks[task_id]
    if args.command == "resume":
        if task["state"] != "deferred" or current:
            raise ValueError("Resume a deferred task into a workspace with no active task.")
        task.update(state="active", workspace=workspace)
        return
    if current != task_id:
        raise ValueError("This task is not active in this workspace.")
    if args.command == "pass":
        if not 1 <= args.check_number <= len(task["checks"]) or not args.evidence.strip():
            raise ValueError("Provide a valid check number and evidence of what actually passed.")
        task["checks"][args.check_number - 1]["evidence"] = args.evidence
    elif args.command == "finish":
        if outstanding(task):
            raise ValueError("Finish refused. Required checks are still open.")
        task["state"] = "complete"
    elif args.command == "defer":
        if not args.owner_direction.strip():
            raise ValueError("Record the owner's explicit direction for deferral.")
        task.update(state="deferred", deferral=args.owner_direction)


def persist(database, workspace, args):
    database.parent.mkdir(mode=0o700, exist_ok=True)
    # SQLite serializes decisions across processes. Readers see only committed task records.
    with closing(sqlite3.connect(database, timeout=3)) as connection, connection:
        connection.execute("CREATE TABLE IF NOT EXISTS tasks (id TEXT PRIMARY KEY, body TEXT NOT NULL)")
        connection.execute("BEGIN IMMEDIATE")
        tasks = {key: json.loads(body) for key, body in connection.execute("SELECT id, body FROM tasks")}
        update(tasks, workspace, args)
        connection.execute("INSERT OR REPLACE INTO tasks VALUES (?, ?)", (args.id, json.dumps(tasks[args.id])))


def context(tasks, workspace):
    current = active_task(tasks, workspace)
    lines = [
        "Xjournal task guard. Apply the task-continuity rules in AGENTS.md and docs/USER_PROMPT_GUIDE.md.",
        "Compare every new request and every next step you propose against the current outcome and checks.",
        "Before changing direction, tell the owner which required checks would be left open. "
        "Finish authorized work first unless the owner explicitly defers or changes it.",
        "Match requests from new chats to an existing record before opening a duplicate. "
        "For new implementation work, record the observable finish criteria before editing.",
    ]
    if current:
        lines.append(f"Current task {current}.")
    for task_id, task in tasks.items():
        if task["state"] == "complete":
            continue
        lines.append(f"{task_id} [{task['state']}, {task['workspace']}] {task['objective']}")
        if task_id != current:
            continue
        for index, check in enumerate(task["checks"], 1):
            result = f"passed ({check['evidence']})" if check["evidence"] else "pending"
            lines.append(f"  {index}. {check['criterion']} — {result}")
    return "\n".join(lines)


def stop(tasks, workspace, event):
    current = active_task(tasks, workspace)
    message = event.get("last_assistant_message") or ""
    footer = re.search(
        r"(?m)^Task ([a-z0-9-]+) — (complete|deferred|blocked|waiting|discussion)"
        r"(?: — ([^\n]+))?\s*\Z", message,
    )
    problem = None
    if footer:
        task_id, reported, reason = footer.groups()
        task = tasks.get(task_id)
        if not task:
            problem = "The reported task is missing from the project record."
        elif current and current != task_id:
            problem = f"Report the still-active task {current}."
        elif task["workspace"] != workspace:
            problem = f"Task {task_id} belongs to another workspace. Report that without claiming completion here."
        elif reported in {"complete", "deferred"} and task["state"] != reported:
            problem = f"Task {task_id} is {task['state']}. Report its real state."
        elif reported in {"blocked", "waiting", "discussion"}:
            pending = {str(index) for index, item in enumerate(task["checks"], 1) if not item["evidence"]}
            check = re.match(r"check ([0-9]+): (\S.*)", reason or "")
            if task["state"] != "active" or not check or check[1] not in pending:
                problem = "Name an outstanding check by number and explain why it remains open."
    elif current:
        problem = f"Task {current} is still active. Continue authorized steps before ending the turn."

    if problem:
        guidance = (
            problem + " Follow the project task record. End with the plain status line "
            "Task <id> — complete or Task <id> — deferred only when the record agrees. "
            "For a genuine blocker, required owner action, or a discussion-only turn, "
            "use Task <id> — blocked|waiting|discussion — check N: <reason and next action>."
        )
        if event.get("stop_hook_active"):
            return {"systemMessage": guidance}
        return {"decision": "block", "reason": guidance}
    return {}


def run_hook(database, workspace):
    event = json.load(sys.stdin)
    name = event["hook_event_name"]
    tasks = read_tasks(database)
    if name == "Stop":
        return stop(tasks, workspace, event)
    return {"hookSpecificOutput": {"hookEventName": name, "additionalContext": context(tasks, workspace)}}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("list", help="Read the durable project records")
    commands.add_parser("hook", help=argparse.SUPPRESS)
    start = commands.add_parser("start", help="Record the agreed outcome and checks")
    start.add_argument("id")
    start.add_argument("objective")
    start.add_argument("--check", action="append", required=True)
    record = commands.add_parser("pass", help="Record evidence for one check")
    record.add_argument("id")
    record.add_argument("check_number", type=int)
    record.add_argument("evidence")
    for action in ("finish", "defer", "resume"):
        command = commands.add_parser(action)
        command.add_argument("id")
        if action == "defer":
            command.add_argument("owner_direction")
    args = parser.parse_args()
    try:
        database, workspace = locations()
        if args.command == "hook":
            print(json.dumps(run_hook(database, workspace)))
        elif args.command == "list":
            print(json.dumps(read_tasks(database), indent=2))
        else:
            persist(database, workspace, args)
    except (ValueError, OSError, sqlite3.Error, subprocess.CalledProcessError) as error:
        if args.command == "hook":
            print(json.dumps({"systemMessage": f"Xjournal task guard could not read its records: {error}"}))
        else:
            parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
