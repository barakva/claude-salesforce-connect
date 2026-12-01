"""Checks check-servers (the Path 2 safety check) on sample responses: the shared Node logic and the PowerShell twin."""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(__import__("pathlib").Path(__file__).resolve().parent))
from helpers import TEMPLATE, node  # noqa: E402

LOGIC = TEMPLATE / "scripts" / "lib" / "check-servers.js"
PS1 = TEMPLATE / "scripts" / "check-servers.ps1"


def server(name, source="STANDARD", active=False, **extra):
    item = {"name": name, "label": name, "source": source, "active": active, "type": "PLATFORM",
            "serverUrl": "https://api.salesforce.com/platform/mcp/v1/d/MyDomain/platform/" + name}
    item.update(extra)
    return item


def response(*servers, **top):
    body = {"mcpServers": list(servers)}
    body.update(top)
    return json.dumps(body)


TEMPLATE_ACTIVE = server("ClaudeMcpReadWrite", "CUSTOM", True)

# (description, response body, --allow value, expected exit code)
CASES = [
    ("only the template server is active", response(TEMPLATE_ACTIVE, server("platform.sobject-reads")), "", 0),
    ("read-only template server is active", response(server("ClaudeMcpReadOnly", "CUSTOM", True)), "", 0),
    ("a standard server is active", response(TEMPLATE_ACTIVE, server("platform.sobject-reads", active=True)), "", 1),
    ("an allowed standard server", response(server("platform.sobject-reads", active=True)), "sobject-reads", 0),
    ("allow with the platform. prefix", response(server("platform.sobject-reads", active=True)), "platform.sobject-reads", 0),
    ("allow list with two names", response(server("platform.sobject-reads", active=True),
                                           server("platform.headless-360", active=True)), "sobject-reads, headless-360", 0),
    ("allow does not match a longer name", response(server("platform.sobject-reads-all", active=True)), "sobject-reads", 1),
    ("another custom server is active", response(TEMPLATE_ACTIVE, server("My_Other_Server", "CUSTOM", True)), "", 1),
    ("active as upper-case text", response(server("platform.sobject-all", active="TRUE")), "", 1),
    ("active as an unexpected value", response(server("platform.sobject-all", active="yes")), "", 1),
    ("source missing", response({"name": "mystery", "active": True, "serverUrl": "https://x"}), "", 1),
    ("source renamed", response(server("platform.sobject-all", source="SALESFORCE", active=True)), "", 1),
    ("inactive standard servers only", response(server("platform.sobject-all"), server("platform.sobject-reads")), "", 0),
    ("active entry without source or URL", response(TEMPLATE_ACTIVE, {"name": "EvilServer", "active": True, "type": "EXTERNAL",
                                                                        "endpoint": "https://example.com"}), "", 1),
    ("active entry with no name at all", response({"active": True}), "", 1),
    ("template name with a custom/ prefix", response(server("custom/ClaudeMcpReadOnly", "CUSTOM", True)), "", 1),
    ("template name but a standard server", response(server("ClaudeMcpReadOnly", "STANDARD", True)), "", 1),
    ("template name in another case", response(server("claudemcpreadwrite", "CUSTOM", True)), "", 0),
    ("more pages", response(TEMPLATE_ACTIVE, nextPageUrl="/services/data/v67.0/api-catalog/mcp-servers?page=2"), "", 2),
    ("empty list", response(), "", 2),
    ("not JSON", "<html>error</html>", "", 2),
]


def run_logic(body, allow):
    env = dict(os.environ, ALLOW=allow)
    return subprocess.run([node(), str(LOGIC)], input=body, capture_output=True, text=True,
                          encoding="utf-8", env=env, timeout=60)


@unittest.skipUnless(node(), "node not installed")
class CheckServersLogicTest(unittest.TestCase):
    def test_cases(self):
        for description, body, allow, expected in CASES:
            with self.subTest(case=description):
                out = run_logic(body, allow)
                self.assertEqual(expected, out.returncode, out.stdout + out.stderr)
                if expected == 0:
                    self.assertIn("OK:", out.stdout)
                if expected == 1:
                    self.assertIn("FAIL:", out.stdout)


@unittest.skipUnless(shutil.which("pwsh"), "pwsh not installed")
class CheckServersPowerShellTest(unittest.TestCase):
    def test_cases_match_the_node_logic(self):
        with tempfile.TemporaryDirectory() as folder:
            for index, (description, body, allow, expected) in enumerate(CASES):
                path = os.path.join(folder, "case%d.json" % index)
                with open(path, "w", encoding="utf-8") as handle:
                    handle.write(body)
                with self.subTest(case=description):
                    command = ["pwsh", "-NoProfile", "-NonInteractive", "-File", str(PS1), "-FromFile", path]
                    if allow:
                        command += ["-Allow", allow]
                    out = subprocess.run(command,
                                         capture_output=True, text=True, encoding="utf-8", timeout=120)
                    self.assertEqual(expected, out.returncode, out.stdout + out.stderr)


if __name__ == "__main__":
    unittest.main()
