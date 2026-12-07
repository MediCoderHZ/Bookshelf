#!/usr/bin/env python3
"""Reject comments that repeat the next line and were removed once already."""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

# Each string was a comment whose next lines already said the same thing.
RESTATEMENTS = (
    "Do not reinterpret literal delimiters inside an already formatted code span.",
    "Empty in every record means there is no value to compare or choose.",
    "Choose the metadata fields shown for each type.",
    "A book has one native row drop target for both Finder files and library notes.",
    "Keep the existing whole-ISBN shortcut, without swallowing exclusions.",
    "Keep native text editing undo separate when a text field/editor owns keyboard focus.",
    "Keep primary icons at the requested size, independently of text scaling.",
)


def errors_in(relative, text):
    shown = Path(relative).as_posix()
    errors = []
    for number, line in enumerate(text.splitlines(), start=1):
        for phrase in RESTATEMENTS:
            if phrase in line:
                errors.append(
                    f"{shown}:{number}: this comment restates the next line. Delete it.")
    return errors


def scan(root):
    errors = []
    for path in sorted((Path(root) / "Bookshelf").rglob("*.swift")):
        relative = path.relative_to(root).as_posix()
        errors.extend(errors_in(relative, path.read_text()))
    return errors


def main():
    errors = scan(ROOT)
    if errors:
        print("\n".join(errors), file=sys.stderr)
        raise SystemExit(1)
    print("No removed restating comments have returned.")


if __name__ == "__main__":
    main()
