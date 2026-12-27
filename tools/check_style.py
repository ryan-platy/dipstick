"""Check the repo against docs/STYLE.md. Exit 1 on any problem.

Dashes are checked in every text file. Banned words are checked in Markdown only,
since code can use them in identifiers and comments.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
TEXT = {".md", ".py", ".pyw", ".swift", ".sh", ".plist", ".txt", ".json", ".yml", ".yaml"}
DASHES = re.compile("[\u2013\u2014]|&mdash;|&ndash;|&#821[12];")
BANNED = re.compile(
    r"\b(simply|just|seamless(ly)?|effortless(ly)?|powerful|robust|genuinely|honestly|"
    r"under the hood|worth noting|leverag(e|es|ing)|utiliz(e|es|ation))\b",
    re.I,
)
SKIP = {".git", "build", "__pycache__"}


def main():
    problems = []
    for p in ROOT.rglob("*"):
        if p.is_dir() or p.suffix.lower() not in TEXT or SKIP & set(p.relative_to(ROOT).parts):
            continue
        if p.name in ("STYLE.md", "check_style.py"):
            continue
        for n, line in enumerate(p.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
            rel = p.relative_to(ROOT)
            if DASHES.search(line):
                problems.append(f"{rel}:{n}: dash: {line.strip()[:90]}")
            if p.suffix == ".md" and (m := BANNED.search(line)):
                problems.append(f"{rel}:{n}: avoid \"{m.group(0)}\": {line.strip()[:90]}")
    print("\n".join(problems) or "Style check passed.")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
