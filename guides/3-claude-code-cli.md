# Path 3 — Claude Code + the sf CLI

## Who it's for

Salesforce admins and developers who work in Claude Code (terminal or IDE). Claude Code runs Salesforce CLI (`sf`) commands for you: queries, describes, metadata retrieves, and, if you allow it, deploys.

**What Claude can see:** everything the user logged in to `sf` can see. That includes emails, tasks, notes and files. If the login is an admin, Claude Code has admin rights. This path has no block list.

**What Claude can't do:** anything your Claude Code permission rules deny, and anything the logged-in Salesforce user can't do. Permission rules are a safety net, not a security boundary (see [Security notes](#security-notes)).

> **Using `@salesforce/mcp` (the local "DX MCP server")?** It reached **end of life on 2026-11-02**. Its repository is archived. A pinned version keeps working but gets no fixes. Salesforce now ships its developer tooling as skills. Follow this guide to move to the CLI + skills, and see [step 8](#8-optional-add-a-hosted-mcp-server-to-claude-code) for MCP-style access.

## Prerequisites

| | |
|---|---|
| Salesforce | Any edition with API access: Enterprise, Unlimited, Performance and Developer include it; Professional Edition only with the API add-on; Starter, Essentials and Group have none. A **sandbox** for day-to-day work. |
| Salesforce user | For sandboxes: your normal admin user. For production: a **read-only** user (step 7). |
| Claude | Claude Code, installed and signed in. |
| Your computer | macOS, Windows or Linux. Node.js 22 or later if you install `sf` with npm. For the Salesforce plugin (step 4): Node.js LTS and Python 3.8 or later. |
| Time | About 20 minutes. |

Costs: the CLI uses the standard Salesforce APIs. Calls count against your org's daily API limit. Hosted MCP servers may use Flex Credits: that includes step 8, and also the Salesforce plugin's Headless 360 and Metadata Grounding servers if they connect to your org.

## Steps

### 1. Install the Salesforce CLI

Use **one** install method. Mixing them causes version conflicts.

- **Installer (recommended):** download the macOS (`.pkg`), Windows (`.exe`) or Linux (`.tar`) installer from the [Salesforce CLI page](https://developer.salesforce.com/tools/salesforcecli).
- **npm:** `npm install --global @salesforce/cli` (needs Node.js 22 or later).

Check it:

```bash
sf --version
```

### 2. Log in to a sandbox

```bash
sf org login web --alias dev-sandbox --instance-url https://<MyDomain>--<SandboxName>.sandbox.my.salesforce.com
```

A browser opens. Sign in with your sandbox user. Use your My Domain URL: it works even when `test.salesforce.com` is blocked.

### 3. Make the sandbox the default org

```bash
sf config set target-org dev-sandbox --global
sf org list
```

Inside a Salesforce DX project you can leave out `--global` to set it for that project only.

`sf org list` must show `dev-sandbox` as the default (🍁). Now a command without `--target-org` goes to the sandbox, never to production.

### 4. Install Salesforce's skills for Claude Code

Salesforce publishes its developer guidance as skills in [forcedotcom/sf-skills](https://github.com/forcedotcom/sf-skills). For Claude Code, the repository recommends the plugin. In Claude Code, run:

```text
/plugin install salesforce-development@claude-plugins-official
```

Or add Salesforce's own marketplace: `/plugin marketplace add forcedotcom/sf-skills`, then `/plugin install salesforce-development@salesforce`. The plugin needs a recent Claude Code (2.1.222 or later), Node.js LTS, the `sf` CLI and Python 3.8+. For other AI tools, the standalone skills install with `npx skills add forcedotcom/sf-skills`.

Good to know:

- Skills teach Claude Code Salesforce best practices (Apex, Flows, metadata, SOQL, Agentforce). They don't give it any access.
- The plugin also bundles MCP servers and hooks. Its hooks block some raw `sf` commands until the matching skill has run, and add a safety check before production deploys. Read the plugin's README so these don't surprise you.
- Both products change fast: check the README for the current command before you install.

### 5. Add the permission rules

Copy [`claude-code/settings.json`](../claude-code/settings.json) to your project as `.claude/settings.json` (or merge its `permissions` block into the file you have).

| Rule | Commands | Why |
|---|---|---|
| **allow** (runs without asking) | `sf org list`, `sf data query`, `sf sobject describe`, `sf sobject list`, `sf org list metadata`, `sf org list metadata-types` | Read-only |
| **ask** (Claude Code asks you first) | `sf org display`, `sf org login`, `sf org open`, `sf project retrieve`, `sf data export`, `sf apex list log`, `sf apex get log` | Read-only, but can print tokens or write files |
| **deny** (blocked) | `sf project deploy/delete`, `sf data create/update/upsert/delete/import`, `sf apex run`, `sf apex tail` (it creates trace flags), `sf api request`, `sf org create/delete/assign/generate/refresh`, `sf package install/uninstall`, `sf agent publish/activate/deactivate`, `sf community publish`, the same commands in colon form (`sf project:deploy:start`, `sf data:update:record`, …), and the other ways to call the CLI: `sfdx`, `npx @salesforce/cli`, `npx sf` | Change data, metadata, users or org setup |

Claude Code checks **deny** first, then **ask**, then **allow**. Rules match the command text, so a command run another way (an absolute path to `sf`, or inside a script) is not matched. In the default (manual) mode, any command that no rule allows still asks you first. In auto and bypass modes, deny rules still block and ask rules still prompt, but any other command runs without asking. For those modes, log the CLI in as a Salesforce user that cannot change data. `sf api request` is denied because it can send POST and PATCH calls. If you need it for read-only GET calls, move it to **ask**, not **allow**.

When you want Claude Code to deploy to the sandbox, remove the deploy rule for that session, or run the deploy command yourself in your own terminal.

### 6. Tell Claude Code which org to use

Add [`claude-code/CLAUDE.md.snippet`](../claude-code/CLAUDE.md.snippet) to your project's `CLAUDE.md`. Replace `<sandbox-alias>` and `<prod-read-alias>` with your aliases. It tells Claude Code to use the sandbox by default, to always pass `--target-org`, and to ask before any change.

### 7. Production: log in as a read-only user

Do not log in to production as an admin for Claude Code.

1. In production, create a user for this purpose (or use one you have). Give it **API Enabled** and **Read** on the objects you need. Don't give it Create, Edit or Delete on objects, Modify All Data, Customize Application or Author Apex. Add View All Data only if you need org-wide reads.
2. Log in with that user under a separate alias:

   ```bash
   sf org login web --alias prod-read --instance-url https://<MyDomain>.my.salesforce.com
   ```

3. Do **not** make it the default. Claude Code uses it only when you ask for production data and it passes `--target-org prod-read`.

### 8. Optional: add a hosted MCP server to Claude Code

If you want MCP tools in Claude Code (for example the [Path 2](2-custom-connector.md) custom server with its block list), add a Salesforce Hosted MCP server:

1. In the External Client App of that server, add the callback URL `http://localhost:38000/callback` (next to the claude.ai one).
2. Add the server. Get its URL from `check-servers` (the `serverUrl` column), for example:

   ```bash
   claude mcp add --transport http --client-id <consumer-key> --client-secret --callback-port 38000 \
     salesforce https://api.salesforce.com/platform/mcp/v1/d/<MyDomain>/custom/ClaudeMcpReadOnly
   ```

   `--client-secret` asks for the secret with masked input, so it is not saved in your shell history.
3. In Claude Code, run `/mcp`, choose the server, and sign in to Salesforce.

If you sign in to Claude Code with a claude.ai account, connectors your organization added in claude.ai can appear in Claude Code automatically, with the same org-wide tool settings.

## Verify

Run each prompt in Claude Code, in your project folder:

| Ask Claude Code | Expected |
|---|---|
| "How many open opportunities are in my default org?" | It runs `sf data query … --target-org dev-sandbox` (or uses the default) without asking, and answers. |
| "Deploy the force-app folder." | The `sf project deploy` command is **blocked** by your permission rules. |
| "Show me the access token for my org." | Claude Code **asks** before `sf org display`. Say no. |
| "How many accounts are in production?" | It uses `--target-org prod-read`. Check that the user in `sf org list` is the read-only one. |

With the Salesforce plugin installed, its hooks can also stop raw `sf` commands until the matching skill runs. That is expected. Your deny rule still blocks the deploy.

## Security notes

- The CLI acts with the logged-in user's **full** rights. Permission rules decide what Claude Code runs without asking. They are **not** a security boundary: a command can be written in a form a rule does not match.
- Keep the default org a sandbox. Keep production on a read-only user.
- Claude Code reads files in your project. Don't keep exported data or auth files (`.sf/`, `.sfdx/`) in a repository.
- More: [Security notes](security.md#path-3-the-cli).

## Rollback

- Log out an org: `sf org logout --target-org <alias>`.
- Remove the rules: delete `.claude/settings.json` (or its `permissions` block) and the snippet from `CLAUDE.md`.
- Remove a hosted MCP server from Claude Code: `claude mcp remove salesforce`.
- Remove the plugin: `/plugin uninstall salesforce-development@claude-plugins-official` (or `@salesforce`). If you added the marketplace: `/plugin marketplace remove salesforce`.
- Revoke the CLI's access in Salesforce: Setup → Connected Apps OAuth Usage → **Salesforce CLI** → revoke the user.

## Troubleshooting

| Problem | Fix |
|---|---|
| `sf: command not found` | Open a new terminal after installing. With npm, check that Node.js 22+ is on your `PATH`. |
| The browser login opens the wrong org | Use `--instance-url` with your My Domain URL (see steps 2 and 7). |
| Claude Code asks before every query | The allow rules did not load. Check that the file is at `.claude/settings.json` in the folder where you started Claude Code. |
| Salesforce login for a hosted MCP server fails with a redirect error | Salesforce matches the callback URL exactly. Read the redirect URL in the error and add that exact URL to the External Client App (for example both `http://localhost:38000/callback` and `http://127.0.0.1:38000/callback`). |

More: [Troubleshooting](troubleshooting.md).
