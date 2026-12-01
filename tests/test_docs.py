"""Checks the markdown: internal links and anchors resolve, and every path guide follows the fixed skeleton."""
import re
import sys
import unittest
import urllib.parse

sys.path.insert(0, str(__import__("pathlib").Path(__file__).resolve().parent))
from helpers import GUIDES, ROOT, WIZARD, read  # noqa: E402

PATH_GUIDES = ["1-official-connector.md", "2-custom-connector.md", "3-claude-code-cli.md"]
SKELETON = ["Who it's for", "Prerequisites", "Steps", "Verify", "Security notes", "Rollback", "Troubleshooting"]
MARKDOWN = sorted(p for p in ROOT.rglob("*.md") if ".git" not in p.parts)


def strip_code(text):
    text = re.sub(r"^```.*?^```", "", text, flags=re.S | re.M)
    return re.sub(r"`[^`\n]*`", "", text)


def slugs(path):
    """GitHub heading anchors of a markdown file."""
    seen = {}
    out = set()
    for line in strip_code(read(path)).splitlines():
        match = re.match(r"^(#{1,6})\s+(.*?)\s*#*\s*$", line)
        if not match:
            continue
        slug = re.sub(r"[^\w\- ]", "", match.group(2).strip().lower()).replace(" ", "-")
        count = seen.get(slug, 0)
        seen[slug] = count + 1
        out.add(slug if count == 0 else "%s-%d" % (slug, count))
    for anchor in re.findall(r'<a (?:name|id)="([^"]+)"', read(path)):
        out.add(anchor)
    return out


def links(path):
    return re.findall(r"\]\(([^)\s]+)(?:\s+\"[^\"]*\")?\)", strip_code(read(path)))


class LinkTest(unittest.TestCase):
    def test_internal_links_resolve(self):
        self.assertGreater(len(MARKDOWN), 8)
        for path in MARKDOWN:
            for target in links(path):
                if re.match(r"^[a-z]+:", target):
                    continue
                with self.subTest(file=str(path.relative_to(ROOT)), link=target):
                    file_part, _, anchor = target.partition("#")
                    dest = (path.parent / urllib.parse.unquote(file_part)).resolve() if file_part else path
                    self.assertTrue(dest.exists(), "missing file")
                    if anchor and dest.suffix == ".md":
                        self.assertIn(anchor, slugs(dest), "missing anchor")

    def test_repo_links_in_wizard_resolve(self):
        html = read(WIZARD)
        for target in set(re.findall(r'"(guides/[\w.-]+\.md(?:#[\w-]+)?)"', html)):
            file_part, _, anchor = target.partition("#")
            with self.subTest(link=target):
                self.assertTrue((ROOT / file_part).is_file())
                if anchor:
                    self.assertIn(anchor, slugs(ROOT / file_part))

    def test_absolute_repo_links_point_to_existing_files(self):
        prefix = "https://github.com/barakva/claude-salesforce-connect/blob/main/"
        for path in MARKDOWN:
            for target in links(path):
                if target.startswith(prefix):
                    with self.subTest(file=path.name, link=target):
                        self.assertTrue((ROOT / target[len(prefix):].split("#")[0]).exists())


class SkeletonTest(unittest.TestCase):
    def test_path_guides_follow_the_skeleton(self):
        for name in PATH_GUIDES:
            text = read(GUIDES / name)
            headings = [h.strip() for h in re.findall(r"^##\s+(.*)$", strip_code(text), re.M)]
            with self.subTest(guide=name):
                for section in SKELETON:
                    self.assertTrue(any(h.startswith(section) for h in headings), "missing section: " + section)
                positions = [next(i for i, h in enumerate(headings) if h.startswith(s)) for s in SKELETON]
                self.assertEqual(sorted(positions), positions, "sections out of order")

    def test_every_guide_states_costs_and_limits(self):
        for name in PATH_GUIDES[:2]:
            self.assertIn("Flex Credits", read(GUIDES / name), name)
        self.assertIn("guardrail, not a security boundary", read(GUIDES / "2-custom-connector.md"))
        self.assertIn("end of life", read(GUIDES / "3-claude-code-cli.md"))


if __name__ == "__main__":
    unittest.main()
