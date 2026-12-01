"""Checks the wizard (docs/index.html): routing rules, block-list generator, zip writer, no network use."""
import base64
import importlib.util
import io
import itertools
import json
import re
import sys
import unittest
import zipfile

sys.path.insert(0, str(__import__("pathlib").Path(__file__).resolve().parent))
from helpers import PRESETS, ROOT, WIZARD, load_presets, node, read, run_node, wizard_block  # noqa: E402


def rules():
    return json.loads(wizard_block("rules"))


def route(table, answers):
    """Python twin of Core.route: first matching primary rule, plus every matching modifier."""
    def matches(when):
        return all(answers.get(key) in values for key, values in when.items())
    primary = next((r for r in table["primary"] if matches(r["when"])), None)
    modifiers = [m for m in table["modifiers"]
                 if matches(m["when"]) and not (m.get("add") and primary and m["add"] == primary["path"])]
    return primary, modifiers


def all_answers(table):
    keys = [q["id"] for q in table["questions"]]
    for combo in itertools.product(*[q["options"] for q in table["questions"]]):
        yield dict(zip(keys, combo))


BASE = {"surface": "claude_app", "access": "read", "hide": "no", "edition": "enterprise", "approved": "no", "plan": "team"}

# The routing table from the design (Path 2 offers read-only and read-write servers).
CASES = [
    ({"edition": "professional"}, "3", "cli"),
    ({"edition": "professional", "hide": "yes"}, "3", "cli"),
    ({"surface": "claude_code"}, "3", "cli"),
    ({"surface": "claude_code", "hide": "yes", "access": "edit"}, "3", "cli"),
    ({"hide": "yes", "access": "read"}, "2", "read-only"),
    ({"hide": "yes", "access": "edit"}, "2", "read-write"),
    ({"hide": "yes", "access": "read", "approved": "yes"}, "2", "read-only"),
    ({"access": "read", "approved": "yes"}, "1B", "sobject-reads"),
    ({"access": "read", "approved": "no"}, "1B", "sobject-reads"),
    ({"access": "read", "approved": "unknown"}, "1B", "sobject-reads"),
    ({"access": "edit", "approved": "yes"}, "1A", "headless-360"),
    ({"access": "edit", "approved": "no"}, "1B", "sobject-mutations"),
    ({"access": "edit", "approved": "unknown"}, "1B", "sobject-mutations"),
    ({"access": "edit", "approved": "yes", "plan": "individual"}, "1B", "sobject-mutations"),
]


class RoutingTest(unittest.TestCase):
    def test_design_routing_table(self):
        table = rules()
        for change, path, variant in CASES:
            answers = dict(BASE, **change)
            with self.subTest(answers=change):
                primary, _ = route(table, answers)
                self.assertEqual((path, variant), (primary["path"], primary["variant"]))

    def test_modifiers(self):
        table = rules()
        _, mods = route(table, dict(BASE, surface="both"))
        self.assertEqual(["both-surfaces"], [m["id"] for m in mods])
        _, mods = route(table, dict(BASE, plan="individual"))
        self.assertEqual(["individual-plan"], [m["id"] for m in mods])
        _, mods = route(table, dict(BASE, surface="both", edition="professional"))
        self.assertEqual(["edition-business-users"], [m["id"] for m in mods], "no duplicate Path 3 when the primary path is already 3")
        _, mods = route(table, dict(BASE, edition="professional"))
        self.assertEqual(["edition-business-users"], [m["id"] for m in mods], "say that business users have no path")
        _, mods = route(table, dict(BASE, surface="claude_code", edition="professional"))
        self.assertEqual([], [m["id"] for m in mods], "Claude Code users are served by Path 3")
        _, mods = route(table, dict(BASE, surface="both", hide="yes"))
        self.assertEqual(["both-surfaces", "cli-no-block-list"], [m["id"] for m in mods], "warn: Path 3 has no block list")
        _, mods = route(table, dict(BASE, edition="professional", hide="yes"))
        self.assertEqual(["edition-business-users", "edition-no-block-list"], [m["id"] for m in mods])

    def test_every_answer_combination_has_a_path(self):
        table = rules()
        for answers in all_answers(table):
            with self.subTest(answers=answers):
                self.assertIsNotNone(route(table, answers)[0])

    def test_rules_only_use_known_questions_and_options(self):
        table = rules()
        options = {q["id"]: set(q["options"]) for q in table["questions"]}
        for rule in table["primary"] + table["modifiers"]:
            for key, values in rule["when"].items():
                self.assertIn(key, options, rule["id"])
                self.assertLessEqual(set(values), options[key], rule["id"])
            self.assertTrue(rule["why"].strip(), rule["id"])
        for rule in table["primary"]:
            self.assertIn(rule["path"], ("1A", "1B", "2", "3"))

    @unittest.skipUnless(node(), "node not installed")
    def test_javascript_router_matches_python(self):
        table = rules()
        combos = list(all_answers(table))
        js = run_node("""
            var table = JSON.parse(require('fs').readFileSync(process.argv[1], 'utf8').match(/id="rules">\\r?\\n([\\s\\S]*?)\\r?\\n<\\/script>/)[1]);
            var combos = JSON.parse(process.argv[2]);
            process.stdout.write(JSON.stringify(combos.map(function (a) {
                var r = Core.route(table, a);
                return [r.primary && r.primary.id, r.modifiers.map(function (m) { return m.id; })];
            })));
        """, WIZARD, json.dumps(combos))
        for answers, (primary_id, modifier_ids) in zip(combos, js):
            primary, mods = route(table, answers)
            with self.subTest(answers=answers):
                self.assertEqual(primary["id"], primary_id)
                self.assertEqual([m["id"] for m in mods], modifier_ids)


@unittest.skipUnless(node(), "node not installed")
class GeneratorTest(unittest.TestCase):
    def test_javascript_rows_equal_template_rows(self):
        spec = importlib.util.spec_from_file_location("generate_rows", ROOT / "tools" / "generate_rows.py")
        generator = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(generator)
        presets = load_presets()
        expected = {p.name: xml for p, xml in generator.expected_files(presets).items()}
        all_groups = [g["id"] for g in presets["groups"]]
        files = run_node("""
            var presets = JSON.parse(require('fs').readFileSync(process.argv[1], 'utf8'));
            var built = Core.buildRows(presets, JSON.parse(process.argv[2]), []);
            process.stdout.write(JSON.stringify(built.files));
        """, PRESETS, json.dumps(all_groups))
        self.assertEqual(sorted(expected), sorted(f["name"].split("/", 1)[1] for f in files))
        for f in files:
            self.assertEqual(expected[f["name"].split("/", 1)[1]], f["text"], f["name"])

    def test_custom_names_locked_groups_and_errors(self):
        result = run_node("""
            var presets = JSON.parse(require('fs').readFileSync(process.argv[1], 'utf8'));
            var built = Core.buildRows(presets, [], ['Call_Note__c', ' myns__ ', 'call_note__c', 'Bad Name', 'x__y__z__',
                'a', 'Thing_', 'ns__Obj__c', 'VoiceCall', 'Task', 'Very_Long_Custom_Object_Name_That_Is_Truncated__c',
                'Very_Long_Custom_Object_Name_That_Is_Truncated_Two__c', '<script>__c']);
            process.stdout.write(JSON.stringify({ names: built.files.map(function (f) { return f.name; }),
                objects: built.files.map(function (f) { return f.object; }), errors: built.errors,
                xml: built.files[built.files.length - 1].text }));
        """, PRESETS)
        locked = [o["name"] for g in load_presets()["groups"] if g["locked"] for o in g["objects"]]
        self.assertEqual(locked, result["objects"][:len(locked)], "locked rows are always included")
        self.assertIn("Call_Note__c", result["objects"])
        self.assertIn("myns__", result["objects"])
        self.assertEqual(1, sum(1 for o in result["objects"] if o.lower() == "call_note__c"), "no duplicates")
        self.assertEqual(1, sum(1 for o in result["objects"] if o.lower() == "task"), "custom Task merges with locked row")
        self.assertEqual(len(result["names"]), len({n.lower() for n in result["names"]}), "file names are unique")
        for name in result["names"]:
            dev = name.split(".")[1]
            self.assertRegex(dev, r"^[A-Za-z](?:[A-Za-z0-9]|_(?!_))*$")
            self.assertLessEqual(len(dev), 40)
        self.assertEqual(4, len(result["errors"]), result["errors"])
        for bad in ("Bad Name", "x__y__z__", "Thing_", "<script>__c"):
            self.assertTrue(any(e.startswith(bad) for e in result["errors"]), bad)
        self.assertNotIn("<script>", "".join(result["names"]))

    def test_zip_is_valid(self):
        b64 = run_node("""
            var files = [{ name: 'customMetadata/A.md-meta.xml', text: '<a>é</a>' }, { name: 'HOW-TO-USE.txt', text: 'x'.repeat(5000) }];
            process.stdout.write(JSON.stringify(Buffer.from(Core.zipBytes(files, new Date(2026, 10, 30, 12, 0, 0))).toString('base64')));
        """)
        archive = zipfile.ZipFile(io.BytesIO(base64.b64decode(b64)))
        self.assertIsNone(archive.testzip())
        self.assertEqual(["customMetadata/A.md-meta.xml", "HOW-TO-USE.txt"], archive.namelist())
        self.assertEqual("<a>é</a>", archive.read("customMetadata/A.md-meta.xml").decode("utf-8"))
        self.assertEqual((2026, 11, 30, 12, 0, 0), archive.infolist()[0].date_time)


class SafetyTest(unittest.TestCase):
    def test_no_network_or_external_resources(self):
        html = read(WIZARD)
        self.assertIn("Content-Security-Policy", html)
        self.assertRegex(html, r"default-src 'none'")
        for pattern in (r"<script[^>]+src=", r"<link[^>]+href=", r"\bfetch\(", r"XMLHttpRequest", r"sendBeacon",
                        r"WebSocket", r"\bimport\(", r"localStorage", r"sessionStorage", r"document\.cookie", r"@import"):
            with self.subTest(pattern=pattern):
                self.assertIsNone(re.search(pattern, html))

    def test_user_text_is_never_inserted_as_html(self):
        ui = read(WIZARD).split('<script id="core">', 1)[1]
        for line in ui.splitlines():
            if "html:" in line or "innerHTML" in line:
                with self.subTest(line=line.strip()):
                    self.assertNotRegex(line, r"state\.custom|\.value\b")

    def test_guide_links_point_to_existing_guides(self):
        html = read(WIZARD)
        for path in set(re.findall(r'"(guides/[\w.-]+\.md)', html)):
            with self.subTest(path=path):
                self.assertTrue((ROOT / path).is_file())


if __name__ == "__main__":
    unittest.main()
