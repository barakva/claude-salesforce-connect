"""Checks the Salesforce template: XML, block-list rows vs presets, Apex rules, scripts, privacy."""
import importlib.util
import json
import os
import pathlib
import re
import sys
import unittest
import xml.etree.ElementTree as ET

sys.path.insert(0, str(__import__("pathlib").Path(__file__).resolve().parent))
from helpers import ROOT, TEMPLATE, load_presets, read, repo_files, wizard_block  # noqa: E402

NS = {"m": "http://soap.sforce.com/2006/04/metadata"}
CLASSES = TEMPLATE / "force-app" / "main" / "default" / "classes"
EDIT_CLASSES = TEMPLATE / "optional" / "edit-tool" / "classes"
QUERY_TOOL = CLASSES / "ClaudeMcpQueryTool.cls"


def load_generator():
    spec = importlib.util.spec_from_file_location("generate_rows", ROOT / "tools" / "generate_rows.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class XmlTest(unittest.TestCase):
    def test_every_xml_file_is_well_formed(self):
        files = [p for p in TEMPLATE.rglob("*.xml")]
        self.assertGreater(len(files), 30)
        for path in files:
            with self.subTest(path=path.name):
                ET.parse(path)

    def test_api_versions_match_project(self):
        project = json.loads(read(TEMPLATE / "sfdx-project.json"))
        version = project["sourceApiVersion"]
        for meta in TEMPLATE.rglob("*.cls-meta.xml"):
            with self.subTest(meta=meta.name):
                self.assertEqual(ET.parse(meta).getroot().find("m:apiVersion", NS).text, version)

    def test_package_directories_exist(self):
        project = json.loads(read(TEMPLATE / "sfdx-project.json"))
        self.assertEqual(1, sum(1 for d in project["packageDirectories"] if d.get("default")))
        for directory in project["packageDirectories"]:
            with self.subTest(directory=directory["path"]):
                self.assertTrue((TEMPLATE / directory["path"]).is_dir())


class BlockListTest(unittest.TestCase):
    def setUp(self):
        self.presets = load_presets()
        self.generator = load_generator()

    def test_template_rows_match_presets(self):
        expected = self.generator.expected_files(self.presets)
        actual = set()
        for folder in self.generator.TARGETS.values():
            actual |= set(folder.glob("Claude_MCP_Blocked_Object.*.md-meta.xml"))
        self.assertEqual(sorted(p.name for p in expected), sorted(p.name for p in actual),
                         "Run python3 tools/generate_rows.py")
        for path, xml in expected.items():
            with self.subTest(row=path.name):
                self.assertEqual(xml, read(path), "Run python3 tools/generate_rows.py")

    def test_wizard_embeds_the_same_presets(self):
        self.assertEqual(self.presets, json.loads(wizard_block("presets")), "Run python3 tools/generate_rows.py")

    def test_rows_are_valid_cmdt_records(self):
        names = set()
        for group in self.presets["groups"]:
            self.assertIn(group["location"], ("force-app", "optional"))
            for obj in group["objects"]:
                dev = self.generator.developer_name(obj["name"])
                with self.subTest(obj=obj["name"]):
                    self.assertRegex(dev, r"^[A-Za-z](?:[A-Za-z0-9]|_(?!_))*$")
                    self.assertLessEqual(len(dev), 40)
                    self.assertLessEqual(len(obj["reason"]), 255)
                    self.assertNotIn(obj["name"].lower(), names, "duplicate object")
                    names.add(obj["name"].lower())

    def test_developer_name_rules(self):
        dev = self.generator.developer_name
        self.assertEqual("Call_Note_c", dev("Call_Note__c"))
        self.assertEqual("myns_prefix", dev("myns__"))
        self.assertEqual("myns_Thing_c", dev("myns__Thing__c"))
        self.assertEqual(40, len(dev("A" * 60)))
        self.assertEqual("X_9abc", dev("9abc"))

    def test_locked_group_covers_the_code_floor(self):
        apex = read(QUERY_TOOL)
        floor = re.search(r"CODE_FLOOR = new Set<String>\{(.*?)\};", apex, re.S).group(1)
        floor_names = set(re.findall(r"'([a-z_]+)'", floor))
        locked = {o["name"].lower() for g in self.presets["groups"] if g["locked"] for o in g["objects"]}
        locked |= {n.lower() for g in self.presets["groups"] if g["locked"] for n in g.get("code_only", [])}
        self.assertEqual(floor_names, locked, "The wizard's locked group must list exactly the code floor")

    def test_may_be_absent_matches_apex_test(self):
        apex = read(CLASSES / "ClaudeMcpQueryToolTest.cls")
        in_apex = set(re.findall(r"'([a-z0-9_]+)'", re.search(r"MAY_BE_ABSENT = new Set<String>\{(.*?)\};", apex, re.S).group(1)))
        in_presets = {o["name"].lower() for g in self.presets["groups"] for o in g["objects"] if o.get("may_be_absent")}
        self.assertEqual(in_presets, in_apex)

    def test_default_rows_resolve_in_every_org(self):
        # Feature-dependent objects must stay in optional/, or the deploy test fails on orgs without them.
        feature_dependent = {"voicecall", "videocall", "livechattranscript", "listemail", "listemailsentresult",
                             "messagingsession", "engagementinteraction", "activityfieldhistory", "taskrelation",
                             "taskwhorelation", "eventwhorelation", "emailstatus"}
        for group in self.presets["groups"]:
            if group["location"] == "force-app":
                for obj in group["objects"]:
                    self.assertNotIn(obj["name"].lower(), feature_dependent, obj["name"])


class ApexTest(unittest.TestCase):
    def test_code_floor_prefixes_ship_empty(self):
        apex = read(QUERY_TOOL)
        self.assertIn("CODE_FLOOR_PREFIXES = new Set<String>();", apex)

    def test_tests_use_no_org_specific_profiles_or_objects(self):
        for path in list(CLASSES.glob("*Test.cls")) + list(EDIT_CLASSES.glob("*Test.cls")):
            text = read(path)
            with self.subTest(test=path.name):
                self.assertNotRegex(text, r"Profile\.Name\s*=\s*'(?!Standard User')")
                real_custom = [n for n in re.findall(r"\bFROM\s+(\w+__c)\b", text) if not n.startswith("NoSuch")]
                self.assertEqual([], real_custom, "tests must not query custom objects that only exist in one org")

    def test_no_ticket_or_design_references(self):
        for path in TEMPLATE.rglob("*.cls"):
            text = read(path)
            with self.subTest(cls=path.name):
                self.assertNotRegex(text, r"\(#\d+\)|\bT\d{1,2}\b|validation C\d|build log|docs/designs")

    def test_server_definitions_reference_deployed_invocable_classes(self):
        classes = {p.stem: read(p) for p in list(CLASSES.glob("*.cls")) + list(EDIT_CLASSES.glob("*.cls"))}
        servers = list((TEMPLATE / "server").rglob("*.mcpServerDefinition-meta.xml"))
        self.assertEqual(2, len(servers))
        for server in servers:
            name = server.name.split(".")[0]
            with self.subTest(server=name):
                self.assertRegex(name, r"^[A-Za-z0-9]{2,40}$", "server names: alphanumeric, 2-40, no underscores")
                for operation in ET.parse(server).getroot().iterfind(".//m:operation", NS):
                    self.assertIn(operation.text, classes)
                    self.assertIn("@InvocableMethod", classes[operation.text])
                    self.assertRegex(classes[operation.text], r"global (with sharing )?class " + operation.text)

    def test_permission_sets_grant_existing_classes_only(self):
        classes = {p.stem for p in TEMPLATE.rglob("*.cls")}
        for perm in TEMPLATE.rglob("*.permissionset-meta.xml"):
            for apex in ET.parse(perm).getroot().iterfind(".//m:apexClass", NS):
                self.assertIn(apex.text, classes, perm.name)

    def test_example_user_access_policy_is_safe(self):
        policies = list(TEMPLATE.rglob("*.useraccesspolicy-meta.xml"))
        self.assertEqual(1, len(policies))
        root = ET.parse(policies[0]).getroot()
        self.assertEqual("Design", root.find("m:status", NS).text, "ships inactive")
        profiles = [f for f in root.iterfind("m:userAccessPolicyFilters", NS) if f.find("m:type", NS).text == "Profile"]
        self.assertLessEqual(len(profiles), 3, "an active policy allows at most 3 profile filters")
        for f in profiles:
            target = f.find("m:target", NS).text
            self.assertEqual(target.lower(), target, "profile targets are lowercase full names")

    def test_deploy_scripts_name_real_tests(self):
        tests = {p.stem for p in TEMPLATE.rglob("*Test.cls")}
        for script in ("deploy.sh", "deploy.ps1"):
            text = read(TEMPLATE / "scripts" / script)
            named = set(re.findall(r"\b(ClaudeMcp\w+Test)\b", text))
            with self.subTest(script=script):
                self.assertEqual(tests, named)
                self.assertIn("server/read-only", text)
                self.assertIn("server/read-write", text)


# Generic leaks that must never appear in a public repo.
PLAIN_FORBIDDEN = ["claude.ai/chat/", "claude.ai/project", ".lightning.force.com"]
AUTHOR_FILES = {"LICENSE", "README.md"}

# Maintainers can add their own private words (company, org, people) in a file that is never committed:
# one term per line; terms written "author:<word>" are allowed only in LICENSE and README.md.
PRIVATE_TERMS = pathlib.Path(os.environ.get("CSC_PRIVATE_TERMS",
                                             str(pathlib.Path.home() / ".config" / "claude-salesforce-connect" / "private-terms.txt")))


def private_terms():
    if not PRIVATE_TERMS.is_file():
        return None
    terms = []
    for line in PRIVATE_TERMS.read_text(encoding="utf-8").splitlines():
        line = line.strip().lower()
        if line and not line.startswith("#"):
            author = line.startswith("author:")
            terms.append((line.split(":", 1)[1] if author else line, author))
    return terms


def tokens(text):
    lowered = text.lower()
    found = set(re.findall(r"[a-z0-9_]+", lowered))
    for token in list(found):
        found.update(part for part in token.split("_") if part)
    return found


def looks_like_record_id(token):
    """A 15/18-character Salesforce Id that is not an all-zero test Id."""
    if not re.fullmatch(r"[0-9a-zA-Z]{15}(?:[0-9A-Za-z]{3})?", token):
        return False
    if not (re.search(r"\d", token) and re.search(r"[A-Za-z]", token[:3] + token[3:15])):
        return False
    body = token[3:15]
    return not re.fullmatch(r"0+\d{0,3}", body)


class PrivacyTest(unittest.TestCase):
    def test_no_generic_leaks(self):
        for path in repo_files():
            text = read(path)
            with self.subTest(path=str(path.relative_to(ROOT))):
                for term in PLAIN_FORBIDDEN:
                    if path.name != "test_template.py":
                        self.assertNotIn(term, text)

    def test_no_private_terms(self):
        terms = private_terms()
        if terms is None:
            self.skipTest("no private term list at " + str(PRIVATE_TERMS))
        for path in repo_files():
            text = read(path)
            lowered, words = text.lower(), tokens(text)
            with self.subTest(path=str(path.relative_to(ROOT))):
                for term, author in terms:
                    if author and path.name in AUTHOR_FILES:
                        continue
                    hit = term in words if re.fullmatch(r"[a-z0-9_]+", term) else term in lowered
                    self.assertFalse(hit, "private term found (see your private term list)")

    def test_no_real_record_ids_or_hosts(self):
        for path in repo_files():
            if path.suffix == ".py":
                continue
            text = read(path)
            with self.subTest(path=str(path.relative_to(ROOT))):
                ids = [t for t in re.findall(r"\b[0-9A-Za-z]{15,18}\b", text) if looks_like_record_id(t)]
                self.assertEqual([], ids, "possible real record Id")
                hosts = re.findall(r"(?<![\w.>-])([a-z0-9-]+)(?:--[a-z0-9]+)?\.(?:sandbox\.)?my\.salesforce\.com", text, re.I)
                self.assertEqual([], [h for h in hosts if h.lower() not in ("mydomain", "your-mydomain")],
                                 "use <MyDomain> placeholders")
                emails = re.findall(r"[\w.+-]+@[\w-]+\.[\w.]+", text)
                self.assertEqual([], [e for e in emails if not re.search(r"@(example\.com|anthropic\.com)$", e)])


if __name__ == "__main__":
    unittest.main()
