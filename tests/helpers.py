"""Shared paths and small helpers for the tests (stdlib only)."""
import json
import pathlib
import re
import shutil
import subprocess

ROOT = pathlib.Path(__file__).resolve().parent.parent
TEMPLATE = ROOT / "template"
DOCS = ROOT / "docs"
WIZARD = DOCS / "index.html"
PRESETS = DOCS / "presets.json"
GUIDES = ROOT / "guides"

TEXT_SUFFIXES = {".md", ".json", ".html", ".py", ".sh", ".ps1", ".cls", ".xml", ".yml", ".snippet", ".txt", ""}
SKIP_DIRS = {".git", "__pycache__", ".sf", ".sfdx", "node_modules"}


def repo_files():
    """Every tracked-looking text file in the repo."""
    for path in sorted(ROOT.rglob("*")):
        if path.is_file() and not (set(path.relative_to(ROOT).parts) & SKIP_DIRS) and path.suffix in TEXT_SUFFIXES:
            yield path


def read(path):
    return path.read_text(encoding="utf-8")


def load_presets():
    return json.loads(read(PRESETS))


def wizard_block(block_id):
    """Text of a <script id="..."> block in the wizard."""
    html = read(WIZARD)
    match = re.search(r'<script[^>]*id="' + re.escape(block_id) + r'"[^>]*>\n?(.*?)\n?</script>', html, re.S)
    if not match:
        raise AssertionError("wizard has no script block " + block_id)
    return match.group(1)


def node():
    return shutil.which("node")


def run_node(script, *args):
    """Runs a JS snippet with Core loaded from the wizard; returns parsed JSON from stdout."""
    core = wizard_block("core")
    program = core + "\n;(function(){\n" + script + "\n})();"
    out = subprocess.run([node(), "-e", program, "--"] + [str(a) for a in args],
                         capture_output=True, text=True, encoding="utf-8", timeout=60)
    if out.returncode != 0:
        raise AssertionError("node failed: " + out.stderr[-2000:])
    return json.loads(out.stdout)
