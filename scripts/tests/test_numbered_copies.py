import importlib.util
import json
import shutil
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location(
    "numbered_copies", ROOT / "scripts/check-numbered-copies.py")
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


class NumberedCopyTests(unittest.TestCase):
    def manifest_entries(self):
        manifest = json.loads(
            (ROOT / "Archive/2026-11-15-numbered-copies/manifest.json").read_text())
        return manifest["files"]

    def test_archived_original_paths_are_rejected(self):
        """The 2026-11-15 copies were committed beside the live files."""
        entries = self.manifest_entries()
        self.assertEqual(len(entries), 35)
        for entry in entries:
            message = checker.violation(entry["original_path"])
            self.assertIsNotNone(message, entry["original_path"])
            canonical = Path(entry["canonical_path_at_archive"]).name
            self.assertIn(canonical, message)
            self.assertIn("Delete this file", message)

    def test_archive_paths_stay_allowed(self):
        for entry in self.manifest_entries():
            self.assertIsNone(checker.violation(entry["archived_path"]))

    def test_planted_real_copy_fails_the_scan(self):
        entry = self.manifest_entries()[0]
        source = ROOT / entry["archived_path"]
        with tempfile.TemporaryDirectory() as directory:
            planted = Path(directory) / entry["original_path"]
            planted.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, planted)
            errors = checker.scan(Path(directory))
        self.assertEqual(len(errors), 1)
        self.assertIn(entry["original_path"], errors[0])

    def test_live_tree_has_no_numbered_copies(self):
        self.assertEqual(checker.scan(ROOT), [])
