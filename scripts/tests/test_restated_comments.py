import importlib.util
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location(
    "restated_comments", ROOT / "scripts/check-restated-comments.py")
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


class RestatedCommentTests(unittest.TestCase):
    def test_each_removed_comment_is_rejected(self):
        self.assertEqual(len(checker.RESTATEMENTS), 7)
        for phrase in checker.RESTATEMENTS:
            errors = checker.errors_in("Bookshelf/Example.swift", f"  // {phrase}\n")
            self.assertEqual(len(errors), 1, phrase)
            self.assertIn("Delete it", errors[0])

    def test_a_constraint_comment_stays_allowed(self):
        text = "  // No HTML renderer, attachment loading, or executable/custom-scheme links.\n"
        self.assertEqual(checker.errors_in("Bookshelf/Domain/NoteMarkdown.swift", text), [])

    def test_live_tree_does_not_contain_the_removed_comments(self):
        self.assertEqual(checker.scan(ROOT), [])
