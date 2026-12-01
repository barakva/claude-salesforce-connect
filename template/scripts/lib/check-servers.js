// Reads the JSON of GET /services/data/vXX.X/api-catalog/mcp-servers on stdin and decides if the org is safe for Path 2.
// Safe = every ACTIVE server is either one of this template's guarded servers or a server named in ALLOW.
// Any other active server (standard, custom or of unknown source) is reachable by every user your
// External Client App authorizes, and it does not apply your block list.
// Exit codes: 0 OK, 1 FAIL (an unexpected active server), 2 the response could not be checked.
"use strict";
const TEMPLATE_SERVERS = ["claudemcpreadonly", "claudemcpreadwrite"];
const lower = v => String(v == null ? "" : v).trim().toLowerCase();
// Standard servers are named "platform.<name>"; --allow accepts the name with or without that prefix.
const norm = v => lower(v).replace(/^platform\./, "");
const allow = (process.env.ALLOW || "").split(",").map(norm).filter(Boolean);

let raw = "";
process.stdin.on("data", c => (raw += c)).on("end", () => {
  let data;
  try { data = JSON.parse(raw); } catch (e) { console.error("Unexpected response:\n" + raw.slice(0, 500)); process.exit(2); }
  const servers = [];
  let morePages = false;
  (function walk(node) {
    if (Array.isArray(node)) return node.forEach(walk);
    if (node && typeof node === "object") {
      // Any object with an "active" flag counts as a server, whatever else it has (fail closed on new shapes).
      if ("active" in node) { servers.push(node); return; }
      for (const [key, value] of Object.entries(node)) {
        if (/next/i.test(key) && value) morePages = true;
        walk(value);
      }
    }
  })(data);
  if (!servers.length) { console.error("No servers found in the response:\n" + raw.slice(0, 500)); process.exit(2); }

  const nameOf = s => s.name || s.developerName || s.apiName || s.label || "?";
  const isActive = s => !(s.active === false || String(s.active).trim().toLowerCase() === "false");
  const bad = [];
  console.log("ACTIVE  SOURCE    NAME                                URL");
  for (const s of servers) {
    const active = isActive(s);
    const source = String(s.source || "UNKNOWN").toUpperCase();
    const name = String(nameOf(s));
    console.log((active ? "yes   " : "no    ") + "  " + source.padEnd(8) + "  " + name.padEnd(34) + "  " + (s.serverUrl || ""));
    // A template server must match by exact name AND be a custom server; anything else needs --allow.
    const expected = (TEMPLATE_SERVERS.includes(lower(name)) && source === "CUSTOM") || allow.includes(norm(name));
    if (active && !expected) bad.push({ name, source });
  }
  if (morePages) {
    console.error("\nINCOMPLETE: the response has more pages, and this script reads only the first one.");
    console.error("Check every server in Setup > MCP Servers (Salesforce Servers and External Servers tabs).");
    process.exit(2);
  }
  if (bad.length) {
    console.log("\nFAIL: " + bad.length + " unexpected active server(s):");
    for (const b of bad) {
      const kind = b.source === "STANDARD" ? "a Salesforce standard server" : b.source === "CUSTOM" ? "a custom server that is not part of this template" : "a server of unknown source (" + b.source + ")";
      console.log("  - " + b.name + ": " + kind);
    }
    console.log("Users of your External Client App can reach every active server, and these do not apply your block list.");
    console.log("Deactivate them (Setup > MCP Servers), or pass --allow <name> if you use one on purpose.");
    process.exit(1);
  }
  console.log("\nOK: only expected servers are active" + (allow.length ? " (this template's servers and " + allow.join(", ") + ")." : " (this template's servers)."));
  console.log("Also check the External Servers tab in Setup > MCP Servers: this list may not include them.");
});
