#!/usr/bin/env python3
"""Keep ISBN equivalence in ISBN.identity and ISBN.stripped."""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OWNER = "Bookshelf/Domain/BookValues.swift"
UNICODE_DASH = "‐‑‒–—−"
SEPARATOR_LITERAL = re.compile(r'"([^"\n]*[' + UNICODE_DASH + r'][^"\n]*)"')


def separator_literals(text):
    dashes = "-" + UNICODE_DASH
    found = []
    for match in SEPARATOR_LITERAL.finditer(text):
        value = match.group(1)
        if ("-" in value and any(character in UNICODE_DASH for character in value)
                and all(character in dashes for character in value)):
            found.append(value)
    return found


def errors_for(relative, text):
    """Return errors for one Swift file. `relative` uses repo-relative slashes."""
    shown = Path(relative).as_posix()
    errors = []
    owns_isbn = shown == OWNER
    if "prefix(9)" in text and "978" in text and not owns_isbn:
        errors.append(
            f"{shown}: ISBN-10 to ISBN-13 conversion belongs in ISBN.identity. "
            "Delete this copy and call ISBN.identity.")
    literals = separator_literals(text)
    if owns_isbn:
        if literals != [] and "static let separators" not in text:
            errors.append(
                f"{shown}: ISBN separators belong in ISBN.separators. "
                "Call ISBN.stripped from validated input and search.")
        elif len(literals) > 1:
            errors.append(
                f"{shown}: keep one ISBN.separators value. Call ISBN.stripped everywhere else.")
    elif literals:
        errors.append(
            f"{shown}: ISBN separators belong in ISBN.separators. Call ISBN.stripped.")
    return errors


def scan(root):
    base = root / "Bookshelf"
    if not base.is_dir():
        return []
    errors = []
    for path in sorted(base.rglob("*.swift")):
        relative = path.relative_to(root).as_posix()
        errors.extend(errors_for(relative, path.read_text()))
    return errors


def main():
    errors = scan(ROOT)
    if errors:
        print("\n".join(errors), file=sys.stderr)
        raise SystemExit(1)
    print("ISBN equivalence has one owner.")


if __name__ == "__main__":
    main()
