import importlib.util
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("isbn_owner", ROOT / "scripts/check-isbn-owner.py")
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)

# Copies of the helpers that disagreed before ISBN.identity and ISBN.stripped.
PAST_CONVERTER = """
    let prefix = "978" + isbn.prefix(9)
    let digits = prefix.compactMap(\\.wholeNumberValue)
"""
PAST_SEARCH_SEPARATORS = """
      .filter { !$0.isWhitespace && !"-‐‑‒–—−".contains($0) }
"""
PAST_INPUT_SEPARATORS = """
      .filter { !$0.isWhitespace && !"-‐‑–—".contains($0) }
"""


class ISBNOwnerTests(unittest.TestCase):
    def test_past_converter_and_separator_copies_are_rejected(self):
        converter = checker.errors_for(
            "Bookshelf/Translation/MetadataSearchService.swift", PAST_CONVERTER)
        self.assertTrue(converter)
        self.assertIn("ISBN.identity", converter[0])
        search = checker.errors_for(
            "Bookshelf/Domain/LibraryTextSearch.swift", PAST_SEARCH_SEPARATORS)
        self.assertTrue(search)
        self.assertIn("ISBN.stripped", search[0])
        narrower = checker.errors_for(
            "Bookshelf/Domain/BookValues.swift", PAST_INPUT_SEPARATORS)
        self.assertTrue(narrower)
        self.assertIn("ISBN.separators", narrower[0])

    def test_placeholder_dash_is_not_an_isbn_separator(self):
        self.assertEqual(checker.errors_for(
            "Bookshelf/Views/Library/LibraryReviewViews.swift", 'Text("—")'), [])

    def test_live_tree_has_one_owner(self):
        self.assertEqual(checker.scan(ROOT), [])

    def test_planted_past_converter_fails_the_scan(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "Bookshelf/Translation/MetadataSearchService.swift"
            path.parent.mkdir(parents=True)
            path.write_text(PAST_CONVERTER)
            errors = checker.scan(Path(directory))
        self.assertEqual(len(errors), 1)
        self.assertIn("MetadataSearchService.swift", errors[0])
