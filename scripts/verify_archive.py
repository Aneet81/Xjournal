"""Read-only, cell-by-cell DOCX/archive comparison; never print journal text."""
import argparse
import json
import re
import zipfile
from datetime import date, timedelta
from pathlib import Path
from xml.etree import ElementTree as ET

parser = argparse.ArgumentParser()
parser.add_argument("docx", type=Path)
parser.add_argument("archive", type=Path)
args = parser.parse_args()
ns = {"w": "http://schemas.openxmlformats.org/wordprocessingml/2006/main"}
with zipfile.ZipFile(args.docx) as source:
    root = ET.fromstring(source.read("word/document.xml"))
tables = root.findall("./w:body/w:tbl", ns)
assert len(tables) == 1, "Expected exactly one source table"

def cell_text(cell):
    paragraphs = []
    for paragraph in cell.findall("./w:p", ns):
        chunks = []
        for node in paragraph.iter():
            if node.tag == f"{{{ns['w']}}}t":
                chunks.append(node.text or "")
            elif node.tag in (f"{{{ns['w']}}}br", f"{{{ns['w']}}}cr"):
                chunks.append("\n")
            elif node.tag == f"{{{ns['w']}}}tab":
                chunks.append("\t")
        text = "".join(chunks).strip()
        if text:
            paragraphs.append(text)
    return "\n".join(paragraphs)

rows = [[cell_text(cell) for cell in row.findall("./w:tc", ns)]
        for row in tables[0].findall("./w:tr", ns)]
fields = ["wakeUp", "studyHours", "workHours", "didRight", "learned",
          "forTomorrow", "journal", "didWrong", "bedtime"]
archive = json.loads(args.archive.read_text())["entries"]
assert len(rows) - 1 == len(archive), "Source and archive row counts differ"
assert len(rows[0]) == 10, "Unexpected header width"
mismatches = []
checked = 0
for index, (row, entry) in enumerate(zip(rows[1:], archive)):
    expected = date(2025, 8, 26) + timedelta(days=index)
    assert entry["date"] == expected.isoformat(), f"Archive date mismatch at row {index + 2}"
    assert len(row) == 10, f"Source column count mismatch at row {index + 2}"
    if row[0].strip():
        numbers = [int(n) for n in re.findall(r"(?<!\d)(\d{1,2})(?!\d)", row[0]) if 1 <= int(n) <= 31]
        assert numbers and numbers[0] == expected.day, f"Source date placement mismatch at row {index + 2}"
    for field, value in zip(fields, row[1:]):
        checked += 1
        if entry[field] != value:
            mismatches.append({"date": entry["date"], "field": field})
print(json.dumps({"rows": len(archive), "cells_checked": checked,
                  "mismatches": mismatches, "headers": rows[0]}, indent=2))
raise SystemExit(1 if mismatches else 0)
