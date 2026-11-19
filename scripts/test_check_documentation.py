import importlib.util
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("documentation", Path(__file__).with_name("check_documentation.py"))
documentation = importlib.util.module_from_spec(spec)
spec.loader.exec_module(documentation)

PURPOSE = "# Example\n\n**Document purpose:** Synthetic test document.\n\n"


class DocumentationChecks(unittest.TestCase):
    def check(self, files):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name, body in files.items():
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(body)
            return documentation.check(root, files)[0]

    def test_relative_and_encoded_paths_and_duplicate_headings(self):
        self.assertEqual(self.check({
            "README.md": PURPOSE + "[other](docs/My%20Guide.md#same-1)",
            "docs/My Guide.md": PURPOSE + "## Same\n\n## Same\n",
        }), [])

    def test_missing_purpose_fails(self):
        self.assertIn("missing Document purpose", self.check({"README.md": "# No purpose"})[0])

    def test_missing_file_fails(self):
        self.assertIn("missing local target", self.check({"README.md": PURPOSE + "[bad](missing.md)"})[0])

    def test_missing_heading_fails(self):
        self.assertIn("missing heading", self.check({"README.md": PURPOSE + "[bad](#missing)"})[0])

    def test_historical_links_preserved_but_purpose_required(self):
        self.assertEqual(self.check({"docs/history/old.md": PURPOSE + "[old](removed.md)"}), [])
        self.assertTrue(self.check({"docs/history/old.md": "# No purpose"}))

    def test_examples_comments_and_external_links_are_not_local_links(self):
        self.assertEqual(self.check({"README.md": PURPOSE +
            "```md\n[example](missing.md)\n```\n<!-- [example](missing.md) -->\n"
            "[remote](https://example.invalid/missing.md)\n"}), [])

    def test_fenced_purpose_does_not_satisfy_rule(self):
        self.assertTrue(self.check({"README.md": "```md\n" + PURPOSE + "\n```"}))

    def test_stale_pr_status_fails_in_living_document(self):
        for claim in (
            "PR #31 recovery follow-up is open and not part of this baseline.",
            "**Original first proposal, partially addressed by open PR #31:**",
            "[PR #123](https://example.invalid/pull/123) remains pending.",
            "PR #748 is merged.",
        ):
            with self.subTest(claim=claim):
                errors = self.check({"docs/ARCHITECTURE.md": PURPOSE + claim})
                self.assertEqual(len(errors), 1)
                self.assertIn("docs/ARCHITECTURE.md:5: keep current PR status", errors[0])

    def test_status_link_and_historical_evidence_pass(self):
        self.assertEqual(self.check({
            "docs/STATUS.md": PURPOSE + "## Current delivery baseline\nPR #31 is merged.",
            "docs/ARCHITECTURE.md": PURPOSE
                + "See [Status](STATUS.md#current-delivery-baseline).\n"
                + "PR #31 was open at the November 15 audit.\n"
                + "## Historical candidate\n### At the time\nOpen PR #31 adds checks.\n",
            "docs/history/old.md": PURPOSE + "PR #31 is open.",
        }), [])

    def test_pr_status_check_resumes_after_historical_subsections(self):
        errors = self.check({"docs/ARCHITECTURE.md": PURPOSE
            + "## Historical candidate\n### At the time\nOpen PR #31 adds checks.\n"
            + "## Current notes\nPR #456 is open.\n"})
        self.assertEqual(len(errors), 1)
        self.assertIn("docs/ARCHITECTURE.md:9:", errors[0])


if __name__ == "__main__":
    unittest.main()
