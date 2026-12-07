import importlib.util
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location(
    "architecture", ROOT / "scripts/check-architecture.py")
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


class ArchitectureBoundaryTests(unittest.TestCase):
    def test_documented_boundary_breaks_are_rejected(self):
        view = checker.boundary_errors(
            "Bookshelf/Views/Library/ContentView.swift",
            "try modelContext.save()\ncontext.insert(book)\nLibraryHistory.shared\n")
        self.assertEqual(len(view), 2)
        self.assertIn("LibraryCommands", view[0])
        self.assertIn("UndoManager", view[1])
        swiftui = checker.boundary_errors(
            "Bookshelf/Domain/BookValues.swift", "import SwiftUI\n")
        self.assertIn("Keep SwiftUI in App and Views", swiftui[0])
        translator = checker.boundary_errors(
            "Bookshelf/Translation/TranslatorStore.swift", "import SwiftData\n")
        self.assertIn("TranslationHost", translator[0])
        missing = checker.source_membership_error(
            "Bookshelf/Application/LibraryCommands.swift", "")
        self.assertIn("Sources build phase", missing)

    def test_command_save_and_app_swiftui_stay_allowed(self):
        self.assertEqual(checker.boundary_errors(
            "Bookshelf/Views/Library/ContentView.swift",
            "try LibraryCommands(context: modelContext).save(draft, expected: nil)\n"), [])
        self.assertEqual(checker.boundary_errors(
            "Bookshelf/App/BookshelfApp.swift", "import SwiftUI\n"), [])
        self.assertIsNone(checker.source_membership_error(
            "Bookshelf/Application/LibraryCommands.swift",
            "/* LibraryCommands.swift in Sources */ = {isa = PBXBuildFile; };"))

    def test_live_tree_passes(self):
        self.assertEqual(checker.scan(ROOT), [])
