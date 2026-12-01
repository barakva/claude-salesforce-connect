#!/usr/bin/env python3
"""Write the block-list CMDT rows in template/ from docs/presets.json.

Groups with "location": "force-app" go to template/force-app/main/default/customMetadata/
(deployed by default). Groups with "location": "optional" go to
template/optional/feature-rows/customMetadata/ (deploy only if your org has the feature).

It also embeds presets.json in the wizard (docs/index.html), which builds the same files in
the browser. tests/test_template.py and tests/test_wizard.py check that all copies stay in sync. Usage: python3 tools/generate_rows.py
"""
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
PRESETS = ROOT / "docs" / "presets.json"
WIZARD = ROOT / "docs" / "index.html"
EMBED_START = '<script type="application/json" id="presets">\n'
EMBED_END = "\n</script>"
TARGETS = {
    "force-app": ROOT / "template" / "force-app" / "main" / "default" / "customMetadata",
    "optional": ROOT / "template" / "optional" / "feature-rows" / "customMetadata",
}
TYPE = "Claude_MCP_Blocked_Object"


def developer_name(api_name):
    """CMDT record name: letters, digits and single underscores, starts with a letter, max 40 chars."""
    name = api_name[:-2] + "_prefix" if api_name.endswith("__") else api_name
    name = re.sub(r"[^A-Za-z0-9_]", "_", name)
    name = re.sub(r"_+", "_", name).strip("_")
    if not name or not name[0].isalpha():
        name = "X_" + name
    return name[:40].rstrip("_")


def escape(text):
    return (text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
            .replace('"', "&quot;").replace("'", "&apos;"))


def row_xml(api_name, reason):
    label = api_name[:40]
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<CustomMetadata xmlns="http://soap.sforce.com/2006/04/metadata" '
        'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsd="http://www.w3.org/2001/XMLSchema">\n'
        f"    <label>{escape(label)}</label>\n"
        "    <protected>false</protected>\n"
        "    <values>\n"
        "        <field>Object_API_Name__c</field>\n"
        f'        <value xsi:type="xsd:string">{escape(api_name)}</value>\n'
        "    </values>\n"
        "    <values>\n"
        "        <field>Reason__c</field>\n"
        f'        <value xsi:type="xsd:string">{escape(reason[:255])}</value>\n'
        "    </values>\n"
        "</CustomMetadata>\n"
    )


def expected_files(presets):
    """{path: xml} for every row in presets.json."""
    files = {}
    for group in presets["groups"]:
        folder = TARGETS[group["location"]]
        for obj in group["objects"]:
            path = folder / f"{TYPE}.{developer_name(obj['name'])}.md-meta.xml"
            files[path] = row_xml(obj["name"], obj["reason"])
    return files


def embed_presets(html, presets):
    """Returns the wizard HTML with presets.json embedded (the page makes no network calls)."""
    start = html.index(EMBED_START) + len(EMBED_START)
    end = html.index(EMBED_END, start)
    return html[:start] + json.dumps(presets, indent=2, ensure_ascii=False) + html[end:]


def main():
    presets = json.loads(PRESETS.read_text(encoding="utf-8"))
    html = WIZARD.read_text(encoding="utf-8")
    with open(WIZARD, "w", encoding="utf-8", newline="\n") as handle:
        handle.write(embed_presets(html, presets))
    files = expected_files(presets)
    for folder in TARGETS.values():
        folder.mkdir(parents=True, exist_ok=True)
        for old in folder.glob(f"{TYPE}.*.md-meta.xml"):
            if old not in files:
                old.unlink()
                print("removed", old.relative_to(ROOT))
    for path, xml in files.items():
        with open(path, "w", encoding="utf-8", newline="\n") as handle:
            handle.write(xml)
    print(f"wrote {len(files)} rows and embedded presets in docs/index.html")
    return 0


if __name__ == "__main__":
    sys.exit(main())
