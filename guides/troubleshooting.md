# Troubleshooting

Find the message or symptom, then apply the fix. The path numbers show where each problem happens.

## Connecting from Claude (Paths 1 and 2)

| Symptom | Likely cause | Fix |
|---|---|---|
| "Authorization with the MCP server failed" right after the Salesforce login | The server is not active, or the External Client App lacks the `mcp_api` scope | Activate the server (Setup → MCP Servers). Check the app's OAuth scopes. Changes to an External Client App can take up to 30 minutes. |
| `invalid_client_id`, or the login page of the wrong org opens | The server URL uses the generic form, and your org blocks `login.salesforce.com` / `test.salesforce.com`, or the sandbox uses enhanced domains | Use the My Domain form of the server URL: `https://api.salesforce.com/platform/mcp/v1/d/<MyDomain>/…` (sandbox: `…/v1/d/<MyDomain>--<SandboxName>/sandbox/…`; Developer Edition: `…/v1/d/<MyDomain>/develop/…`). Or copy the `serverUrl` that `check-servers` prints. Remove and re-add the connector. |
| "URL does not match expected format" when you paste a custom server URL into the **Salesforce (Beta)** connector | The directory connector accepts only the Headless 360 server | Add the custom server as a **custom connector** (Add → Custom → Web) with your own OAuth client. |
| You need to change the URL or client ID of a connector | Claude connectors can't be edited after you add them | Remove the connector and add it again. Users connect again. |
| The connector's **Tools** tab is empty | Claude lists tools only after someone connects | Connect your own account first (Customize → Connectors → Connect), then open the Tools tab again. |
| Claude Enterprise refuses a connector URL that another connector already uses (for example the same server in sandbox and production) | Duplicate URL | A community workaround: add a harmless query string to one URL, for example `?org=sandbox`. |
| The connector worked, then stopped after a sandbox refresh | The refresh can remove the External Client App's settings | Check the app in the sandbox and create it again if needed, then reconnect. |
| You connect several orgs from one Claude account and logins mix up | One External Client App per org | Create a separate External Client App (and consumer key) in each org. |
| Experience Cloud (community) users can't connect | Not supported by hosted MCP servers | Use internal Salesforce users. |

## The custom connector template (Path 2)

| Symptom | Likely cause | Fix |
|---|---|---|
| Step 2 of the deploy fails: the server can't find `ClaudeMcpQueryTool` | The server was deployed before the Apex class, or in the same deploy | Deploy step 1 first and wait until it succeeds. Then run `./scripts/deploy.sh --org <alias> --step 2` (add `--edit` for the read-and-edit server). |
| Deploy fails on the server name | In our tests, server names with underscores failed: use letters and digits only. Salesforce: "you can edit the label and description, but not the name" | Keep `ClaudeMcpReadOnly` / `ClaudeMcpReadWrite`, or pick a new name without underscores. |
| Apex test `shouldResolveEveryBlockListRow_WhenDeployed` fails | A block-list row names an object your org does not have (a typo, or a feature like Voice or List Email that is not enabled) | Fix the name, or remove the row. Rows for optional features belong in `optional/feature-rows/` only if you have them. |
| Every query returns "Refused: the block list is not loaded" | No `Claude_MCP_Blocked_Object__mdt` records in the org | Deploy `force-app` again (it contains the default rows). The tool fails closed on purpose. |
| A user's query fails with an access error, but yours works | The user lacks the **Claude MCP User** permission set (Apex class access) | Assign the permission set. For edits, also **Claude MCP Editor**. |
| "Refused: COUNT() is not supported here" | The guard needs a field in COUNT | Claude retries with `COUNT(Id)`. Nothing to fix. |
| "Refused: LIMIT and OFFSET cannot be used with COUNT, SUM…" | A total without GROUP BY returns one row, and SOQL does not allow LIMIT there | Claude drops the LIMIT. Nothing to fix. |
| "Refused: Claude cannot create or update … records" for an object you want to allow | The edit tool writes only to an allowlist | Add the object's API name (lowercase) to `WRITABLE_STANDARD` in `ClaudeMcpRecordTool`, then deploy again. Custom objects are allowed already. |
| Claude says "More rows exist" | Results are capped at 200 rows per call | Claude can page with `WHERE Id > '<last Id>' ORDER BY Id`, or summarize with COUNT/SUM/GROUP BY. |
| A query on an allowed object is refused | The query reaches a blocked object through a subquery or a relationship (for example `What`, `LinkedEntity`), or a result value looks like the Id of a blocked record | Ask for the fields without that relationship. If a refusal is wrong, please open an issue with the query. |
| The tool annotations (read-only, destructive) show the default values in Claude | Annotations in the server XML are ignored on deploy | Optional: set them with the Tooling API (`McpServerToolDefinition`). They are hints only; the Claude tool settings and the guard are what count. |
| The custom server returns 404 after a Salesforce release | URL or server state changed (some orgs saw this after the Summer '26 upgrade) | Run `check-servers` to get the current `serverUrl` and active state. Compare with the URL in your connector. If it persists, open a Salesforce Support case. |
| You can't add or change the server's tools in Setup | Salesforce requires the server to be inactive while tools change | Deactivate the server, change the tools (or deploy the new server definition), activate it again. Plan a short outage. |
| `check-servers` says `NOT_FOUND` | The server-list REST resource needs API v67.0 or later | Keep the default (`--api 67.0`) or use a later version. |
| User Access Policy deploy fails with status `Draft` | In our tests, only `Design` and `Active` were accepted | Keep `Design` until you have reviewed it. |
| User Access Policy can't be activated | In our tests, an active policy accepted at most 3 profile filters, and profile targets had to be lowercase full profile names | Split into several policies of up to 3 profiles each. |

## Claude Code and the CLI (Path 3)

| Symptom | Likely cause | Fix |
|---|---|---|
| `sf: command not found` | The CLI is not on your `PATH` | Open a new terminal. With npm, check Node.js 22+. Don't mix the installer and npm. |
| A Claude Code MCP server fails to start in time | Slow start (for example `npx` downloads) | Set `MCP_TIMEOUT` (milliseconds) before you start Claude Code, or install the package globally. |
| `@salesforce/mcp` stopped getting fixes | It reached end of life on 2026-11-02 | Move to the CLI + Salesforce skills, and optionally a hosted MCP server: see [Path 3](3-claude-code-cli.md). |
| Claude Code asks before every `sf data query` | The allow rules did not load | Put the file at `.claude/settings.json` in the folder where you start Claude Code. |

## Costs and limits

| Symptom | Fix |
|---|---|
| You see Flex Credits usage, or API limit warnings | Hosted MCP servers may consume Flex Credits and count against the daily API limit. Watch Setup → Company Information (API requests) and your Flex Credits usage. Narrow who has access. |
| Transaction Security policies don't stop MCP calls | Known limitation: API event policies don't apply to hosted MCP calls. Control access with the server choice, the permission set and Claude's tool settings. |

Still stuck? Open an issue with the exact message, the path you use, and what you already tried. Please remove org names, URLs and Ids first.
