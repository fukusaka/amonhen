#!/usr/bin/env python3
"""Write "What is missing" in docs/frontends.md (and docs/ja) from its tables.

The tables are the source. Run it after changing a mark; --check only reports. It also checks that both languages
have the same marks and that every △ outside the CLI column says what is missing.
"""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APPS = ["macOS", "GTK4", "Windows", "iOS"]
FRONTS = ["macOS", "GTK4", "Windows", "VSCode", "CLI", "TUI", "iOS"]
BEGIN, END = "<!-- gaps: written by scripts/frontend-gaps.py -->", "<!-- /gaps -->"
TEXT = {
    "docs/frontends.md": {
        "none": "No app has these yet",
        "all": "everything",
        "sep": " / ",
        "colon": ": ",
        "besides": "besides the above",
        "nothing": "nothing else",
        "paren": " (",
        "close": ")",
    },
    "docs/ja/frontends.md": {
        "none": "どのアプリにもまだない",
        "all": "すべて",
        "sep": " / ",
        "colon": ": ",
        "besides": "上のほかに",
        "nothing": "ほかにはない",
        "paren": "（",
        "close": "）",
    },
}


def slug(title):
    return re.sub(r"[^\w\- ]", "", title.lower()).replace(" ", "-")


def parse(text):
    """[(chapter, [(name, {front: mark})], notes)]"""
    chapters = []
    for part in re.split(r"(?m)^## ", text)[1:]:
        title = part.split("\n", 1)[0]
        rows = []
        for line in part.split("\n"):
            cells = [c.strip() for c in re.split(r"(?<!\\)\|", line)[1:-1]]
            if len(cells) == 8 and cells[1] in ("✓", "△", "—", "n/a"):
                rows.append((cells[0], dict(zip(FRONTS, cells[1:]))))
        if rows:
            chapters.append((title, rows, part))
    return chapters


def gaps(chapters, words):
    def short(name):
        return name.split(words["paren"])[0]

    def lines(pick):
        out = []
        for title, rows, _ in chapters:
            found = [("△ " if m == "△" else "") + short(n) for n, marks in rows if (m := pick(marks)) in ("—", "△")]
            if not found:
                continue
            link = f"- [{title}](#{slug(title)}){words['colon']}"
            rest = [pick(marks) for _, marks in rows if pick(marks) not in ("skip", "—")]
            if len(found) > 3 and not rest:
                out.append(link + words["all"])
            elif len(found) > 3:
                out += [link.rstrip(": "), *(f"  - {name}" for name in found)]
            else:
                out.append(link + words["sep"].join(found))
        return out

    def nowhere(marks):
        return all(marks[f] in ("—", "△") for f in APPS)

    out = [f"**{words['none']}**", ""]
    out += lines(lambda m: m["macOS"] if nowhere(m) else "✓")
    for front in FRONTS:

        def pick(marks, front=front):
            mark = marks[front]
            if mark == "n/a" or nowhere(marks):
                return "skip"
            return "✓" if front == "CLI" and mark == "△" else mark

        found = lines(pick)
        out += ["", f"**{front}**{words['paren']}{words['besides']}{words['close']}", ""]
        out += found or [f"- {words['nothing']}"]
    return "\n".join(out)


def explained(chapters, words):
    """△ with no note under the table."""
    missing = []
    for title, rows, part in chapters:
        for name, marks in rows:
            note = re.search(rf"(?m)^\*\*{re.escape(name.split(words["paren"])[0])}\*\*\n\n((?:- .*\n?)+)", part)
            said = set()
            for line in note[1].split("\n") if note else []:
                if "△" in line:
                    said |= set(re.split(r", |・", line[2:].split(":")[0]))
            missing += [f"{title}: {name}: {f}" for f in FRONTS if marks[f] == "△" and f != "CLI" and f not in said]
            if note and any(marks.get(f) != "△" for f in said):
                missing.append(f"{title}: {name}: △ in the note but not in the table")
    return missing


def main():
    check = "--check" in sys.argv[1:]
    problems, marks = [], []
    for path, words in TEXT.items():
        file = ROOT / path
        text = file.read_text(encoding="utf-8")
        chapters = parse(text)
        marks.append([[list(m.values()) for _, m in rows] for _, rows, _ in chapters])
        problems += [f"{path}: {p}" for p in explained(chapters, words)]
        before, rest = text.split(BEGIN)
        after = rest.split(END)[1]
        new = f"{before}{BEGIN}\n\n{gaps(chapters, words)}\n\n{END}{after}"
        if new != text:
            if check:
                problems.append(f"{path}: What is missing is out of date; run scripts/frontend-gaps.py")
            else:
                file.write_text(new, encoding="utf-8")
    if marks[0] != marks[1]:
        problems.append("the marks differ between the two languages")
    print("\n".join(problems) or "ok")
    return bool(problems)


if __name__ == "__main__":
    sys.exit(main())
