#!/usr/bin/env python3
"""Guard the boundaries of the native, book-focused Zotero-style architecture."""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
VIEW_WRITE = re.compile(r"(?:modelContext|context)\.(?:save|insert|delete|rollback)\(")
NON_WINDOW = ("Domain", "Application", "Persistence", "Translation")


def boundary_errors(relative, text):
    """Return boundary errors for one Swift file. `relative` is repo-relative."""
    path = Path(relative)
    shown = path.as_posix()
    parts = path.parts
    errors = []
    if len(parts) >= 2 and parts[0] == "Bookshelf" and parts[1] == "Views" and VIEW_WRITE.search(text):
        errors.append(
            f"{shown}: a view writes the database directly. "
            "Save through an Application command such as LibraryCommands.")
    if len(parts) >= 2 and parts[0] == "Bookshelf" and parts[1] in NON_WINDOW and "import SwiftUI" in text:
        errors.append(f"{shown}: non-window code imports SwiftUI. Keep SwiftUI in App and Views.")
    if len(parts) >= 2 and parts[0] == "Bookshelf" and parts[1] == "Translation" and "import SwiftData" in text:
        errors.append(
            f"{shown}: translator code imports SwiftData. "
            "Pass a TranslationHost into the translator. Keep the ModelContext out.")
    if len(parts) >= 2 and parts[0] == "Bookshelf" and parts[1] == "Views" and "LibraryHistory.shared" in text:
        errors.append(
            f"{shown}: a view uses process-wide undo history. Use the window UndoManager.")
    return errors


def source_membership_error(relative, project_text):
    path = Path(relative)
    if path.suffix != ".swift" or not path.as_posix().startswith("Bookshelf/"):
        return None
    if f"/* {path.name} in Sources */ =" in project_text:
        return None
    return (
        f"{path.as_posix()}: absent from Xcode Sources. "
        "Add this file to the Bookshelf target Sources build phase.")


def scan(root):
    root = Path(root)
    errors = []
    base = root / "Bookshelf"
    for path in (base / "Views").rglob("*.swift"):
        errors.extend(boundary_errors(path.relative_to(root), path.read_text()))
    for directory in NON_WINDOW:
        for path in (base / directory).rglob("*.swift"):
            errors.extend(boundary_errors(path.relative_to(root), path.read_text()))
    project = (root / "Bookshelf.xcodeproj/project.pbxproj").read_text()
    for path in base.rglob("*.swift"):
        message = source_membership_error(path.relative_to(root), project)
        if message:
            errors.append(message)
    return errors


def main():
    errors = scan(ROOT)
    if errors:
        print("\n".join(errors), file=sys.stderr)
        raise SystemExit(1)
    print("Architecture boundaries passed: UI commands, non-window core, database-free translators, Xcode source coverage.")


if __name__ == "__main__":
    main()
