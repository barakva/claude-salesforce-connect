# Path 1 — The official connector

## Who it's for

Business users in claude.ai, Claude Desktop or Cowork, in an org where **the user's own Salesforce permissions are enough**. There are two ways to do it:

- **1A — Salesforce in Claude (Headless 360).** The "Salesforce (Beta)" connector in Claude's directory, built by Salesforce. It is a beta: Salesforce must approve your org first. Read and write.
- **1B — A standard Salesforce server as a custom connector.** You activate one of Salesforce's standard hosted MCP servers, for example **SObject Reads** (read-only, generally available), and add it to Claude yourself. No approval needed.

**What Claude can see:** everything the signed-in user can see in Salesforce. **That includes emails, tasks, meetings, notes and files** on the records they can open. If some of that must stay hidden from Claude, use [Path 2](2-custom-connector.md) instead.

**What Claude can't do:** anything the user can't do in Salesforce, and any tool you set to **Blocked** in Claude.

## Prerequisites

| | |
|---|---|
| Salesforce edition | Enterprise, Performance, Unlimited or Developer Edition. Salesforce lists hosted MCP servers for these editions only. On Professional Edition, use [Path 3](3-claude-code-cli.md) (it needs API access). |
| 1A only | Salesforce's approval for the Salesforce in Claude beta, and the latest Sales Cloud Enterprise edition (per Claude's help article). |
| Costs | Salesforce says hosted MCP servers are *"intended only for customers with Flex Credits and you may be billed for server usage."* Every tool call also counts against your org's daily API limit. Check with your account executive before a wide rollout. |
| Salesforce user | A System Administrator, to activate servers and create the External Client App. |
| Claude | 1A: Team or Enterprise, for orgs Salesforce approves; an Owner or Primary Owner sets it up (Claude's article lists "all paid plans", but the setup is in Organization settings). 1B: custom connectors are on every plan (Free: one connector). On Team and Enterprise, only Owners and Primary Owners add connectors (Enterprise: also a custom role). |
| Time | About 30 minutes, plus up to 30 minutes for the External Client App to become active. |

## Steps

### Path 1A — Salesforce in Claude (Headless 360)

Official setup: [Claude Help Center](https://support.claude.com/en/articles/16952184-set-up-salesforce-in-claude-for-your-organization) · [Salesforce: Headless 360 server](https://developer.salesforce.com/docs/platform/hosted-mcp-servers/guide/headless-360-mcp.html).

1. **Request access.** A Salesforce admin fills in the AgentExchange form linked from the Claude help article. Salesforce sends an acceptance email with setup instructions.
2. **Activate the server.** Setup → Quick Find **MCP Servers** → **MCP Servers** (under **Integrations → API Catalog**) → **Salesforce Servers** tab → **headless-360** → **Activate**. It can take up to 2 minutes. Leave every other server inactive unless you need it.
3. **Create the External Client App.** Follow [Create the External Client App](#create-the-external-client-app) below.
4. **Add the connector in Claude** (Owner or Primary Owner): **Organization settings → Connectors → Salesforce (Beta)**. Enter the consumer key in **OAuth client ID** and the consumer secret in **OAuth client secret**, then save.
5. **Set the tools.** Open the connector's **Tools** tab (connect your own account first if it is empty). Headless 360 has four tools (Setup may also list `display_widget`): `discover`, `describe`, `dispatch_readonly` (never changes data) and `dispatch` (can change data and org configuration). Set:
   - Read only: `dispatch` = **Blocked**; the other three = Always allow.
   - Read and edit: `dispatch` = **Needs approval**.
   The setting is org-wide. Users can't override it.
6. **Optional: the Salesforce plugin.** Organization settings → **Plugins** → **Salesforce Marketplace**. Choose per group: *Installed by default*, *Available to install* or *Required*.
7. **Users connect.** Each user: **Customize → Connectors → Salesforce (Beta) → Connect**, and signs in with their own Salesforce user.

Known beta limits: `dispatch` cannot change a record's owner or record type ([forcedotcom/mcp-hosted#60](https://github.com/forcedotcom/mcp-hosted/issues/60)).

### Path 1B — A standard Salesforce server as a custom connector

Official setup: [Salesforce: activate servers](https://developer.salesforce.com/docs/platform/hosted-mcp-servers/guide/activate-mcp-servers.html) · [Claude: custom connectors](https://support.claude.com/en/articles/11175166-get-started-with-custom-connectors-using-remote-mcp).

1. **Pick the server.**

   | You want | Server | Main tools |
   |---|---|---|
   | Read only | **SObject Reads** | `getObjectSchema`, `soqlQuery`, `find`, `getUserInfo`, `listRecentSobjectRecords`, `getRelatedRecords` |
   | Read, create and update (no delete) | **SObject Mutations** | `getObjectSchema`, `soqlQuery`, `find`, `createSobjectRecord`, `updateSobjectRecord`, `updateRelatedRecord` |

   Salesforce adds tools over time: the server's **Tools** tab in Setup shows the current list. Don't activate **SObject Deletes** or **SObject All** unless you want Claude to delete records.
2. **Activate it.** Setup → Quick Find **MCP Servers** → **MCP Servers** (under **Integrations → API Catalog**) → **Salesforce Servers** tab → the server → **Activate**. Up to 2 minutes.
   ![The MCP Servers page: Salesforce Servers tab with standard and custom servers](img/mcp-servers-list.png)
3. **Create the External Client App.** Follow [Create the External Client App](#create-the-external-client-app) below.
4. **Find the server URL.** Use the My Domain form. It works even when your org blocks `login.salesforce.com`:

   | Org | URL |
   |---|---|
   | Production | `https://api.salesforce.com/platform/mcp/v1/d/<MyDomain>/platform/sobject-reads` |
   | Sandbox | `https://api.salesforce.com/platform/mcp/v1/d/<MyDomain>--<SandboxName>/sandbox/platform/sobject-reads` |
   | Developer Edition | `https://api.salesforce.com/platform/mcp/v1/d/<MyDomain>/develop/platform/sobject-reads` |

   Replace `sobject-reads` with `sobject-mutations` for read and edit. The exact URL is on the server page in Setup: **Details** tab → **Authentication Details** → **Server URL** (with a copy button). Or run the template's [`check-servers`](../template/scripts/check-servers.sh) script with `--allow sobject-reads` (it needs the `sf` CLI). It prints every server's `serverUrl`.
5. **Add the connector in Claude.**
   - Team or Enterprise (Owner or Primary Owner): **Organization settings → Connectors → Add → Custom → Web**.
   - Individual plans (Free, Pro, Max, Ultra): **Customize → Connectors → Add → Add custom connector**. The Free plan allows one custom connector.

   Enter a name (for example *Salesforce*) and the URL → **Continue**. Review the detected sign-in → **Continue**. Under **OAuth client**, choose **Use your own OAuth client**. Paste the consumer key as **Client ID** and the consumer secret as **Client Secret** → **Add**. A connector can't be edited later: to change it, remove it and add it again.
6. **Set the tools** (Team and Enterprise): connector → **Tools** tab. For SObject Mutations, set `createSobjectRecord`, `updateSobjectRecord` and `updateRelatedRecord` to **Needs approval**. On individual plans (Free, Pro, Max, Ultra), each person sets this in their own connector settings.
7. **Users connect.** **Customize → Connectors → the connector → Connect**, and sign in with their own Salesforce user.

### Create the External Client App

Paths 1A, 1B and 2 all need one. Official steps: [Create an External Client App](https://developer.salesforce.com/docs/platform/hosted-mcp-servers/guide/create-external-client-app.html).

1. Setup → Quick Find **external client** → **External Client App Manager** → **New External Client App**.
2. **Basic Information:** a name (for example *Claude*), a contact email.
3. Expand **API (Enable OAuth Settings)** → tick **Enable OAuth**.
4. **Callback URL:** `https://claude.ai/api/mcp/auth_callback`. This one URL covers claude.ai, Claude Desktop, Cowork and mobile.
5. **OAuth scopes:** only **Access Salesforce hosted MCP servers (mcp_api)** and **Perform requests at any time (refresh_token, offline_access)**. `mcp_api` gives access to MCP servers only, not to the REST API.
6. **Flow Enablement:** leave every box clear (no client credentials, device, JWT bearer or token exchange flow).
7. **Security:** tick
   - **Require secret for Web Server Flow** and **Require secret for Refresh Token Flow**,
   - **Require Proof Key for Code Exchange (PKCE) extension for Supported Authorization Flows** (mandatory; some official step lists don't name it),
   - **Issue JSON Web Token (JWT)-based access tokens for named users**.

   In some orgs, PKCE, **Enable Refresh Token Rotation** and **Limit Idle Refresh Token Time-to-Live (TTL) to 30 Days** are already ticked and greyed out ("To change this required setting, contact Support"). Leave the other options clear. About the secret: Salesforce's pages disagree (some say leave it blank). claude.ai is a web client and can keep a secret, and Salesforce's own hardening advice is to require one for web clients. Both work.
8. **Create.**
9. **Policies** tab → **Edit**:
   - **OAuth Policies → Plugin Policies → Permitted Users:** *Admin approved users are pre-authorized*.
   - **App Policies** (at the top of the page; expand it): under **Select Profiles** or **Select Permission Sets**, add the people who may use Claude. A permission set you create for this (for example *Claude Connector Users*) is easier to manage. Path 2 uses its **Claude MCP User** permission set here.
   - **OAuth Policies → App Authorization → Refresh Token Policy:** *Expire refresh token after specific time*, 30 days or less. The default differs between Salesforce's pages, so set it yourself. Turn on refresh token rotation in the Settings tab if it is not already on.
10. **Settings** tab → **OAuth Settings** → **Consumer Key and Secret**. Verify your identity, then copy both.
11. Wait. A new or changed External Client App can take **up to 30 minutes** to work.

## Verify

As a normal (non-admin) user, in a new Claude chat with only this connector on:

| Ask Claude | Expected |
|---|---|
| "List 5 opportunities closing this month, with stage and amount." | Rows come back. Spot-check one in Salesforce. |
| "Which fields does the Opportunity object have?" | A field list. |
| Read-only setup: "Update the next step of opportunity *X* to 'Test'." | 1A: `dispatch` is blocked. 1B SObject Reads: Claude has no update tool. Nothing changes. |
| Read and edit setup: the same request. | Claude asks for approval. After you approve, the record changes. |

Then check the server list, as an admin: Setup → MCP Servers → Salesforce Servers. Only the server you chose may be active. Or run [`check-servers`](../template/scripts/check-servers.sh) with `--allow` and the full name of your server (for example `--allow sobject-reads`). It fails on any other active standard server.

## Security notes

- Claude sees **everything the user can see**, including email bodies, task descriptions, meeting notes and files. Decide if that is acceptable for every user you let in. If not, use [Path 2](2-custom-connector.md).
- Every active server is reachable by every user the External Client App allows. Salesforce has no permission per server. Keep only the servers you need active.
- Set every write tool to **Needs approval**. In Claude Code, a tool set to *Needs approval* asks on every call, and non-interactive runs (`claude -p`) deny it.
- Record text can contain instructions written to steer Claude (prompt injection). Read [Security notes](security.md#prompt-injection).
- Audit: Event Log File Browser → event type **API Total Usage** → rows where `API_CLIENT_CATEGORY` = `SALESFORCE_HOSTED_MCP`.

## Rollback

- **Stop one user:** Setup → Connected Apps OAuth Usage → the app → revoke the user. Or remove them from the permitted permission set.
- **Stop everyone, fast:** deactivate the server (Setup → MCP Servers → Salesforce Servers → the server → Deactivate).
- **Remove from Claude:** Organization settings → Connectors → the connector → remove (individual plans: Customize → Connectors).
- **Clean up:** delete the External Client App when no connector uses it.

## Troubleshooting

| Problem | Fix |
|---|---|
| "Authorization with the MCP server failed" after login | The server is not active, or the app lacks `mcp_api`. Changes can take up to 30 minutes. |
| `invalid_client_id` | Use the My Domain URL form (step 4 of 1B). Remove and re-add the connector. |
| The Tools tab is empty | Connect your own account first, then open the tab again. |

More: [Troubleshooting](troubleshooting.md).
