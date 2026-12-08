#!/usr/bin/env python3
"""Reject Finder numbered copies outside Archive/."""
import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
NUMBERED_NAME = re.compile(r"^(?P<stem>.*) \d+(?P<ext>\.[^/]+)$")
SKIP_DIRECTORIES = {".git", ".build", "work", "DerivedData"}


def violation(relative):
    """Return an error for a Finder copy, or None when the path is allowed."""
    path = Path(relative)
    if "Archive" in path.parts:
        return None
    match = NUMBERED_NAME.match(path.name)
    if match is None:
        return None
    canonical = f"{match.group('stem')}{match.group('ext')}"
    shown = path.as_posix()
    return (
        f"{shown}: numbered copy of {canonical}. "
        f"Delete this file. Keep {canonical}. History stays in git or Archive/."
    )


def scan(root):
    errors = []
    for directory, dirnames, filenames in os.walk(root):
        dirnames[:] = [name for name in dirnames if name not in SKIP_DIRECTORIES]
        relative_directory = Path(directory).relative_to(root)
        for name in filenames:
            relative = relative_directory / name
            message = violation(relative)
            if message:
                errors.append(message)
    return errors


def main():
    errors = scan(ROOT)
    if errors:
        print("\n".join(errors), file=sys.stderr)
        raise SystemExit(1)
    print("No numbered copies outside Archive/.")


if __name__ == "__main__":
    main()
