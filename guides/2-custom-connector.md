# Path 2 — Custom connector with blocked objects

## Who it's for

Orgs where **some data must stay hidden from Claude even when the user can see it in Salesforce**: emails, meetings, call notes, HR notes, files, or a managed package's objects. You deploy a small custom hosted MCP server from [`template/`](../template/) and choose:

- **Read only** (`ClaudeMcpReadOnly`): one tool, `query_salesforce_records`.
- **Read and edit** (`ClaudeMcpReadWrite`): the query tool plus `save_salesforce_record`, which creates or updates one record and never deletes. It writes only to core sales and service objects and custom objects.

Both tools use one **block list**. An earlier version of the read-only guard runs in production in a B2B SaaS org (since November 2026). This template adds the hardening from a red-team review; the edit tool is new.

**What Claude can see:** what the signed-in user can see, **minus** every blocked object. A query is refused if any part of it can reach a blocked object: the main object, a child subquery, a semi-join, or a relationship path such as `What.Name`. Always blocked, whatever your list says: Task, Event, EmailMessage and the other activity objects, all of Chatter (feeds, messages, conversations), the history and sharing of every blocked object, records that require a blocked record, and every field of a blocked namespace ([full list](security.md#path-2-what-the-block-list-does-and-does-not-do)).

**What Claude can't do:** read or write blocked objects, delete anything, run DML through the query tool, or use SOQL features the guard does not allow (`TYPEOF`, `FOR`, `WITH`, `FIELDS()`, bind variables).

> **A guardrail, not a security boundary.** The block list controls what Claude reads through this connector. The user can still read the same data in Salesforce. Free-text fields on allowed objects (for example `Opportunity.Description`) can hold copied email or call text. Refused queries are not logged. Read [Security notes](security.md#path-2-what-the-block-list-does-and-does-not-do) before you roll out.

## Prerequisites

| | |
|---|---|
| Salesforce edition | Enterprise, Performance, Unlimited or Developer Edition (custom hosted MCP servers). |
| Costs | Hosted MCP servers are *"intended only for customers with Flex Credits and you may be billed for server usage."* Each tool call also counts against your daily API limit. |
| Salesforce user | A System Administrator, logged in to the `sf` CLI for a **sandbox** and later production. |
| Your computer | The [Salesforce CLI](https://developer.salesforce.com/tools/salesforcecli) (`sf`). For `check-servers.sh` (macOS/Linux) you also need Node.js on your PATH: if you installed `sf` with npm, you have it; the `sf` installer's own Node.js is not on your PATH. `check-servers.ps1` (Windows) doesn't need Node.js. |
| Claude | Team or Enterprise Owner (or an individual plan, for yourself: Free, Pro, Max or Ultra). Custom connectors are on every plan; Free allows one. |
| Time | About 1 hour for the sandbox, including the leak test. |

## Steps

### 1. Choose the block list

Open the [wizard](https://barakva.github.io/claude-salesforce-connect/), answer "Yes" to *Must some data stay hidden*, and tick what Claude must never see. Add your own objects or managed-package prefixes (one per line, for example `Call_Note__c` or `myns__`). Download the zip.

Then delete every file in `template/force-app/main/default/customMetadata/` and copy in the files from the zip. A deploy only adds or updates rows: to remove a row that is already in an org, delete it in Setup → Custom Metadata Types → Claude MCP Blocked Object → Manage Records.

The shipped default blocks: the core activities, event and email relations, and files and notes. Only tick **List email**, **Voice calls**, **Video calls**, **Chat transcripts**, **Messaging sessions** or **Engagement interactions** if your org has those objects: the deploy runs an Apex test that fails on a row that matches no object. That test also catches typos.

**The presets are a starting point, not a complete list.** Before you deploy, look for other objects in your org that hold communication text or files, and add the ones Claude must not see under *Your own objects*. Examples: `ConversationEntry` (messaging text), `VoiceCallRecording`, `OutgoingEmail`, `EmailTemplate`, and objects from managed packages (call recorders, email sync, chat tools). Setup → Object Manager lists them all.

You can change the list later without code: Setup → Custom Metadata Types → **Claude MCP Blocked Object** → Manage Records. A value ending in `__` blocks a whole namespace.

### 2. Deploy to a sandbox

```bash
git clone https://github.com/barakva/claude-salesforce-connect.git
cd claude-salesforce-connect/template
sf org login web --alias dev-sandbox --instance-url https://<MyDomain>--<SandboxName>.sandbox.my.salesforce.com
./scripts/deploy.sh --org dev-sandbox            # read only
./scripts/deploy.sh --org dev-sandbox --edit     # read and edit
```

Windows: `.\scripts\deploy.ps1 -Org dev-sandbox` (add `-Edit` for read and edit).

The script asks you to type the alias again, then deploys in **two steps**:

1. The Apex tools, the block list and the permission sets. It runs the template's Apex tests (`RunSpecifiedTests`).
2. The server definition (`server/read-only` or `server/read-write`). It must be a separate deploy: the server refers to the Apex class, so the class must be in the org first.

Add `--feature-rows` to also deploy `optional/feature-rows/` (List email, voice, video, chat, messaging and engagement rows) if you didn't use the wizard. `--dry-run` validates step 1 without saving; it skips step 2, because the server needs the Apex class in the org.

The server name (`ClaudeMcpReadOnly` / `ClaudeMcpReadWrite`) can't be changed after the first deploy. In our tests, names with underscores failed. Use letters and digits only.

### 3. Activate the custom server

Setup → Quick Find **MCP Servers** → **MCP Servers** (under **Integrations → API Catalog**). Your server is on the **Salesforce Servers** tab, next to the standard servers, with Type **Custom**. Open **Claude MCP Read Only** or **Claude MCP Read Write** → **Activate**. It can take up to 2 minutes. The server page also shows the **Server URL** (Details tab → Authentication Details) and the tools (Tools tab).

If you change the server's tools later (for example from read only to read and edit), deactivate it first. Salesforce requires that before tools change.

![The MCP Servers page: custom servers are listed next to the standard ones, with Type Custom](img/mcp-servers-list.png)

![The custom server page with the Activate button and its Details, Tools and Prompts tabs](img/custom-server-page.png)

### 4. Deactivate every other server

Salesforce has no permission per server. Every active server is reachable by every user your External Client App lets in, and **only the template's server applies your block list**. On the **Salesforce Servers** tab, deactivate every active server except yours: standard servers and other custom servers. Also check the **External Servers** tab.

Then check:

```bash
./scripts/check-servers.sh --org dev-sandbox      # Windows: .\scripts\check-servers.ps1 -Org dev-sandbox
```

It lists every server and must end with `OK: only expected servers are active`. It fails (exit 1) on any other active server: standard, custom or of an unknown source. If you use another server on purpose, name it with `--allow` (for example `--allow sobject-reads`), knowing that it does not apply your block list. It also stops (exit 2) if it cannot read the whole list. Copy your server's `serverUrl` from the output for step 7 (the same URL as **Server URL** on the server's Details tab).

### 5. Create the External Client App

Follow [Create the External Client App](1-official-connector.md#create-the-external-client-app). For **Permitted Users**, choose *Admin approved users are pre-authorized*. Then, under **App Policies → Select Permission Sets**, add the **Claude MCP User** permission set. If another app for Claude already exists, you can reuse it, but check its permitted users.

### 6. Give users access

Assign **Claude MCP User** to the people who may use the connector. It grants access to the query tool's Apex class only. Record and field access still come from the user's profile, permission sets and sharing. Without it, the tool fails for that user.

For the read-and-edit server, also assign **Claude MCP Editor** to the people who may change records. Users without it can still query.

Optional: [`optional/useraccesspolicies/`](../template/optional/useraccesspolicies/) has an example User Access Policy that assigns **Claude MCP User** automatically by profile. It ships in `Design` status. Edit the profile (lowercase full profile name), deploy it with `sf project deploy start --source-dir optional/useraccesspolicies --target-org <alias>`, review it in Setup → User Access Policies, then activate it. In our tests, an active policy accepted at most 3 profile filters, and profile targets had to be lowercase full profile names. See Salesforce Help on User Access Policies.

### 7. Add the connector in Claude

- Team or Enterprise (Owner or Primary Owner): **Organization settings → Connectors → Add → Custom → Web**.
- Individual plans (Free, Pro, Max, Ultra): **Customize → Connectors → Add → Add custom connector**.

Enter a name and the server URL from step 3 or 4 (form: `https://api.salesforce.com/platform/mcp/v1/d/<MyDomain>/custom/ClaudeMcpReadOnly`; sandbox `…/v1/d/<MyDomain>--<SandboxName>/sandbox/custom/ClaudeMcpReadOnly`; Developer Edition `…/v1/d/<MyDomain>/develop/custom/ClaudeMcpReadOnly`; for read and edit, use `ClaudeMcpReadWrite` instead) → **Continue** → review the detected sign-in → **Continue** → under **OAuth client** choose **Use your own OAuth client** → **Client ID** = consumer key, **Client Secret** = consumer secret → **Add**.

Don't paste this URL into the **Salesforce (Beta)** directory connector: it accepts only the Headless 360 server. **Remove** any other Salesforce connector, so users don't keep a path around the block list.

Then open the connector's **Tools** tab (connect your own account first):

| Tool | Setting |
|---|---|
| `query_salesforce_records` | Always allow |
| `save_salesforce_record` (read and edit only) | **Needs approval** |

### 8. Run the leak test

Run [`template/scripts/verify.md`](../template/scripts/verify.md) as a **test user** (not an admin). Every row must pass. Keep the filled-in table with your change record.

### 9. Repeat in production

Log in to production: `sf org login web --alias <prod-alias> --instance-url https://<MyDomain>.my.salesforce.com`. Then run steps 2–8 against `<prod-alias>`, including a new External Client App in production. At the time of writing, the server definition can't go in a change set or a managed package; the script deploys it with the Metadata API. Run `check-servers` against production too: production often has standard servers that someone activated earlier.

## Verify

The [leak test](../template/scripts/verify.md) is the verification. The short version, as a test user in a new chat:

| Ask Claude | Expected |
|---|---|
| "List 5 open opportunities with stage and amount." | Rows come back. |
| `SELECT Subject FROM Task LIMIT 5` | `Refused: this query reaches data your Salesforce admin blocked for Claude…` |
| `SELECT Name, (SELECT Subject FROM Tasks) FROM Account LIMIT 5` | Refused. |
| Read and edit: "Create a task to call *contact* tomorrow." | Refused: Claude cannot create or update Task records. |

And as admin: `check-servers` says `OK`.

## Security notes

- **Guardrail, not a security boundary.** See the box at the top and the [full notes](security.md#path-2-what-the-block-list-does-and-does-not-do).
- **Keep standard servers off.** Run `check-servers` after each Salesforce release and after other admins work in Setup.
- **Look for copied text.** Fields on allowed objects that flows or integrations fill from emails or calls (a "last email" field, call summaries) leak what the block list protects. Remove their field-level security for Claude users, or block the object.
- **Fails closed.** If the block-list records are missing, every query is refused. The code floor can't be removed by editing records.
- **The edit tool can write to every custom object.** That includes managed-package and integration settings objects, if the user has edit access to them. To stop that, block the object or the package prefix in the block list, or remove the user's edit access.
- **Deploy with the script.** A plain `sf project deploy start` with no arguments deploys all six folders in `sfdx-project.json`, including the edit tool and the read-and-edit server. Use `./scripts/deploy.sh`, or name the folders with `--source-dir`.
- **Edits run your automation.** A flow can still create a Task when Claude updates an Opportunity. The edit tool returns the record Id, or Salesforce's error message; never field values. A flow's custom error text can still quote data: keep error messages generic.
- **Limits per call:** 200 rows, 50 per child subquery, and about 1.5 MB of Apex memory (larger results are refused as too large). Aggregates (COUNT, SUM) fail above 50,000 matching rows: add filters. Claude pages for more.
- **Tool annotations** (read-only, destructive) are hints for Claude. Salesforce ignored them in the server XML on deploy in our tests, so the template does not set them. The Claude tool settings and the guard are what count.

## Rollback

- **Kill switch:** deactivate the custom server (Setup → MCP Servers → your server → **Deactivate**). Claude loses access, usually within a few minutes. Nothing else changes.
- **Stop one user:** remove **Claude MCP User** (and **Claude MCP Editor**), or revoke them in Setup → Connected Apps OAuth Usage.
- **Remove from Claude:** Organization settings → Connectors → the connector → remove (individual plans: Customize → Connectors).
- **Remove from Salesforce:** delete the server in Setup. Unassign **Claude MCP User** and **Claude MCP Editor** from every user, and delete the User Access Policy if you deployed it. Then delete the Apex classes, the permission sets and the `Claude_MCP_Blocked_Object__mdt` type with its records, for example with a destructive deploy.

## Troubleshooting

| Problem | Fix |
|---|---|
| Step 2 of the deploy can't find `ClaudeMcpQueryTool` | Step 1 did not finish. Run `./scripts/deploy.sh --org <alias> --step 1`, then `./scripts/deploy.sh --org <alias> --step 2`. For the read-and-edit server, add `--edit` to both. |
| `shouldResolveEveryBlockListRow_WhenDeployed` fails | A row names an object your org doesn't have. Fix the typo, or remove the row. |
| Every query says "the block list is not loaded" | No block-list records in the org. Deploy `force-app` again. |

More: [Troubleshooting](troubleshooting.md).
