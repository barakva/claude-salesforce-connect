# Changelog

## 0.1.0 — 2026-12-01

First public release.

- **Wizard** (`docs/index.html`): six questions → the recommended path, the reason for it, and a checklist you can copy as markdown. For Path 2, it generates your block list as custom metadata files (copy per file, or download a zip). One static file: no dependencies, no network calls, no tracking. Answers live in the URL, so a link can be shared.
- **Guides:** Path 1 (official connector: 1A Headless 360 directory connector, 1B a standard server as a custom connector, with one shared External Client App section), Path 2 (custom connector), Path 3 (Claude Code + sf CLI), security notes and troubleshooting. Every guide has Prerequisites, Steps, Verify, Security notes, Rollback and Troubleshooting.
- **Template** (`template/`):
  - `ClaudeMcpQueryTool`: one guarded read-only SOQL tool. It checks every object a query can reach, runs the query it rebuilt from the checked tokens as the user (`USER_MODE`), and checks the result's Ids again. Fails closed without block-list records.
  - Hardened after a red-team review and two independent pre-release reviews: required-lookup detail objects, Shared Activities objects, all Chatter objects (feeds, messages, conversations), FieldHistoryArchive, field history/share/tag objects, namespace fields on allowed objects and formula fields are blocked; a polymorphic path that cannot be checked is refused; single-row aggregates run without a forced LIMIT; nesting depth, aliases and literals are validated; results are capped before they can exhaust Apex memory.
  - `ClaudeMcpRecordTool` (optional): creates or updates one record, never deletes. Writes only to an allowlist (core sales and service objects, custom objects). Shares the block list, refuses lookups to blocked records and fields of blocked namespaces, and removes blocked Ids from error text.
  - Block list as custom metadata (`Claude_MCP_Blocked_Object__mdt`): 23 default rows (standard objects that resolved in every org we tested), 7 optional rows for orgs with List Email, Voice, Video calls, Chat, Messaging or Engagement objects.
  - Read-only and read-write server definitions, permission sets `Claude_MCP_User` and `Claude_MCP_Editor`, an example User Access Policy (inactive).
  - Scripts for bash and PowerShell: 2-step `deploy` (with clear messages after a failed step), and `check-servers`, which fails on any active server other than the template's (standard, custom or unknown) unless you `--allow` it, and stops when it cannot read the whole list. A manual leak test (`verify.md`).
- **Claude Code:** permission rules (`settings.json`) that allow reads, ask before token-revealing commands, and deny deploys, data changes, user and org changes (also through `sfdx` and `npx`); a `CLAUDE.md` snippet.
- **Project:** MIT licence, security policy with private reporting, and a contributing guide.
- **Tests:** Python standard library only. `check-servers` decisions on sample responses (Node and PowerShell), template XML and rules, block-list presets in sync with the template and wizard, privacy scan, wizard routing (Python and JavaScript compared on every answer combination), generator output, zip validity, internal links and the guide skeleton. CI on Ubuntu, macOS and Windows.

Tested so far: the template deploys to a Developer Edition org, all 37 Apex tests pass there (91% coverage), and the guard refused every leak-test query as a non-admin user with real email, task and meeting test data. **Not yet run:** the end-to-end leak test (`verify.md`) through a Claude connector. Run it in your sandbox before production.

Product facts checked on 2026-11-30 and 2026-12-01: Claude's Help Center and the Claude Code docs live; Salesforce's hosted MCP server docs through archived copies dated May–November 2026. Setup menu paths and labels (MCP Servers, External Client App) confirmed in a live Developer Edition org on 2026-12-01. Both products change monthly: if a menu path moved, please open an issue.
