#!/usr/bin/env python3
"""Check tracked Markdown purpose statements and current local links; no network."""

from pathlib import Path
import re
import subprocess
import sys
from urllib.parse import unquote, urlsplit


def prose(text):
    """Exclude fenced examples and HTML comments from link/heading inspection."""
    lines = []
    fence = None
    for line in text.splitlines():
        match = re.match(r"^\s{0,3}(`{3,}|~{3,})", line)
        if match:
            marker = match.group(1)
            if fence is None:
                fence = marker
            elif marker[0] == fence[0] and len(marker) >= len(fence):
                fence = None
            lines.append("")
        else:
            lines.append(line if fence is None else "")
    return re.sub(r"<!--[\s\S]*?-->", "", "\n".join(lines))


def headings(text):
    result = set()
    for heading in re.findall(r"^#{1,6}\s+(.+?)\s*#*\s*$", prose(text), re.M):
        heading = re.sub(r"\[([^]]+)\]\([^)]*\)", r"\1", heading).lower()
        base = "".join(c for c in heading if c.isalnum() or c in " _-").replace(" ", "-")
        anchor = base
        suffix = 0
        while anchor in result:
            suffix += 1
            anchor = f"{base}-{suffix}"
        result.add(anchor)
    return result


def check(root, files):
    errors = []
    documents = [Path(f) for f in files if Path(f).suffix.lower() in {".md", ".markdown"}]
    links = 0
    for relative in documents:
        path = root / relative
        text = path.read_text(encoding="utf-8")
        if not re.search(r"^\*\*Document purpose:\*\*\s+\S", "\n".join(prose(text).splitlines()[:20]), re.M):
            errors.append(f"{relative}: missing Document purpose near the top")
        if relative.as_posix().startswith("docs/history/"):
            continue
        for match in re.finditer(r"\]\((<[^>]+>|[^\s)]+)(?:\s+\"[^\"]*\")?\)", prose(text)):
            target = match.group(1).strip("<>")
            url = urlsplit(target)
            if url.scheme or url.netloc or target.startswith("/"):
                continue
            destination = path.parent / unquote(url.path) if url.path else path
            links += 1
            if not destination.exists():
                errors.append(f"{relative}: missing local target {target}")
            elif url.fragment and destination.suffix.lower() in {".md", ".markdown"}:
                if unquote(url.fragment) not in headings(destination.read_text(encoding="utf-8")):
                    errors.append(f"{relative}: missing heading {target}")
    return errors, len(documents), links


def main():
    root = Path(subprocess.check_output(["git", "rev-parse", "--show-toplevel"], text=True).strip())
    files = subprocess.check_output(["git", "ls-files", "-z"], cwd=root).decode().split("\0")
    errors, documents, links = check(root, [f for f in files if f])
    for error in errors:
        print(error, file=sys.stderr)
    print(f"Documentation: {documents} files, {links} current local links, {len(errors)} errors")
    return bool(errors)


if __name__ == "__main__":
    sys.exit(main())
