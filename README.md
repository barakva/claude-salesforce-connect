# claude-salesforce-connect

**Connect Claude to Salesforce the right way for your org.** A question-first guide for Salesforce admins: answer a few questions, get the right connection path and a step-by-step checklist with exact Setup menu paths.

**[Open the wizard →](https://barakva.github.io/claude-salesforce-connect/)** It runs only in your browser: no tracking, nothing is sent anywhere.

There are three ways to connect Claude to Salesforce today. Most guides skip one question: **what should Claude be allowed to see?**

On most paths, Claude sees everything the signed-in user sees, including emails, tasks, meeting notes and files. If that's too much, you need Path 2: a custom connector with a block list. This repo helps you choose, and ships a deployable template for Path 2.

## Pick your path in 60 seconds

| If… | Use | Guide |
|---|---|---|
| Business users in the Claude app, and the user's own permissions are enough | **Path 1 — the official connector.** 1A: the "Salesforce (Beta)" directory connector (Headless 360, needs Salesforce approval). 1B: a standard Salesforce server (for example SObject Reads) added as a custom connector | [1-official-connector.md](guides/1-official-connector.md) |
| Some data must stay hidden from Claude (emails, meetings, call notes, files) | **Path 2 — a custom connector with blocked objects.** Read-only, or read and edit. A deployable template with a block list you choose | [2-custom-connector.md](guides/2-custom-connector.md) |
| You work in Claude Code, or your edition has no hosted MCP servers | **Path 3 — Claude Code + the sf CLI**, with Salesforce's skills and safe permission rules | [3-claude-code-cli.md](guides/3-claude-code-cli.md) |

Most orgs end up with two: Path 1 or 2 for business users, and Path 3 for the admin team.

Not sure? The [wizard](https://barakva.github.io/claude-salesforce-connect/) asks six questions and takes about a minute.

## Before you start: four facts

- **Claude always acts as the signed-in user.** Salesforce applies that user's object access, field-level security and sharing on every path.
- **Paths 1 and 2 run on Salesforce Hosted MCP Servers** (Enterprise Edition and above, and Developer Edition). Usage may consume **Flex Credits** and counts against your daily API limit.
- **Salesforce has no permission per MCP server.** Every active server is reachable by every user your External Client App lets in. For Path 2, deactivate every other server. The template's `check-servers` script checks this.
- **The local `@salesforce/mcp` server reached end of life on 2026-11-02.** Path 3 shows the replacement.

Read the [security notes](guides/security.md) before you roll out. Path 2 is a guardrail, not a security boundary.

## The custom connector template (Path 2)

An earlier read-only version runs in production in a B2B SaaS org. This template is hardened after a red-team review and independent code reviews, and adds an optional edit tool.

**Status (v0.1.0):** tested in a Developer Edition org. All 37 Apex tests pass, and a live leak test as a real non-admin user, with real email, task and meeting test data, returned none of it. The test through a Claude connector has not been run for this release: run [verify.md](template/scripts/verify.md) in your sandbox before production.

[`template/`](template/) is an SFDX project you can deploy as is:

- **`query_salesforce_records`** runs one read-only SOQL query as the signed-in user. A guard checks every object the query touches (subqueries, semi-joins, relationship paths) against your block list, runs only the query it checked, and checks the result again. Emails, tasks, meetings, Chatter and the history of blocked objects are always blocked.
- **`save_salesforce_record`** (optional) creates or updates one record. It never deletes, and it refuses blocked objects and lookups to blocked records.
- **Your block list** is custom metadata (`Claude_MCP_Blocked_Object__mdt`). Change it without a code change. The wizard generates it for you.
- A 2-step deploy script, a `check-servers` script, and a [leak test](template/scripts/verify.md) to run as a test user.

```bash
cd template
./scripts/deploy.sh --org <sandbox-alias>          # read-only;  add --edit for read and edit
./scripts/check-servers.sh --org <sandbox-alias>   # fails if any other server is active
```

Windows: `.\scripts\deploy.ps1 -Org <sandbox-alias>` and `.\scripts\check-servers.ps1 -Org <sandbox-alias>`.

## What's in the repo

| Folder | Contents |
|---|---|
| [`docs/`](docs/) | The wizard (`index.html`, one file, no dependencies) and the block-list presets |
| [`guides/`](guides/) | The three path guides, [security notes](guides/security.md) and [troubleshooting](guides/troubleshooting.md) |
| [`template/`](template/) | Path 2: Apex tools and tests, block list, permission sets, server definitions, scripts |
| [`claude-code/`](claude-code/) | Path 3: `settings.json` permission rules and a `CLAUDE.md` snippet |
| [`tests/`](tests/) | Python tests (standard library only): template, `check-servers` decisions, wizard routing and generator, docs links |

Run the tests: `python3 -m unittest discover -s tests -v`. Node.js runs the wizard and `check-servers` tests, and PowerShell 7 the PowerShell test; each is skipped when missing.

## Keep it current

Both products change every month. Every guide links the official page behind each step, and the [CHANGELOG](CHANGELOG.md) says when the product facts were last checked. If a menu path changed, please open an issue or a pull request (see [CONTRIBUTING](CONTRIBUTING.md)). Found a way past the guard? Report it privately: see [SECURITY.md](SECURITY.md).

## Credits

Built by Barak Vanunu, a Salesforce admin, from a connector that runs in production. MIT licensed. Not affiliated with Salesforce or Anthropic.

**Support:** a community project, maintained on a best-effort basis. There is no SLA. Questions and fixes are welcome as issues and pull requests.
